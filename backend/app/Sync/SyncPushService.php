<?php

namespace App\Sync;

use App\Models\User;
use App\Support\DateTimes;
use App\Support\ServerMeta;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

/**
 * Applies an offline outbox batch: `POST /api/v1/sync/push`.
 *
 * Guarantees:
 * - one acknowledgement per mutation (the client matches by client_mutation_id)
 * - `(user_id, client_mutation_id)` idempotency; retries after a lost HTTP
 *   response replay the stored, byte-identical ack
 * - append-only entities (`sale_edits`, `capital_history`) merge by union
 * - mutable entities resolve by Last-Write-Wins on the mutation's UTC
 *   `updated_at`, with `device_id` as the tie-breaker
 * - locked payout days are guarded server-side (see LockedDayGuard)
 *
 * The whole batch commits atomically: any PHP-level failure rolls everything
 * back and the client retries; replays are idempotent.
 */
final class SyncPushService
{
    private const MAX_MUTATIONS_PER_REQUEST = 200;

    public function push(User $user, string $deviceId, array $mutations): array
    {
        if (count($mutations) > self::MAX_MUTATIONS_PER_REQUEST) {
            abort(422, 'Too many mutations in one push batch.');
        }

        $result = DB::transaction(function () use ($user, $deviceId, $mutations): array {
            $acks = [];

            foreach ($mutations as $raw) {
                $acks[] = $this->process($user, $deviceId, $raw);
            }

            $maxSeq = DB::table('sync_changes')->max('seq');

            return [
                'server_instance_id' => ServerMeta::instanceId(),
                'server_seq' => $maxSeq === null ? 0 : (int) $maxSeq,
                'results' => $acks,
            ];
        }, 3);

        return $result;
    }

    /**
     * @return array<string, mixed> the acknowledgement (also persisted)
     */
    private function process(User $user, string $deviceId, mixed $raw): array
    {
        $raw = is_array($raw) ? $raw : [];

        $mutationId = self::rawString($raw, 'client_mutation_id');
        $entityType = self::rawString($raw, 'entity_type');
        $entityId = self::rawString($raw, 'entity_id');
        $op = self::rawString($raw, 'op');
        $mutationUpdatedAt = self::rawString($raw, 'updated_at');
        $payload = is_array($raw['payload'] ?? null) ? $raw['payload'] : null;

        // Idempotent replay wins over everything else: a retry after a lost
        // response must return the exact previous acknowledgement.
        if ($mutationId !== '') {
            $stored = DB::table('sync_mutations')
                ->where('user_id', $user->id)
                ->where('client_mutation_id', $mutationId)
                ->first();

            if ($stored !== null) {
                $replayed = json_decode((string) $stored->response, true);

                if (is_array($replayed)) {
                    return $replayed;
                }
            }
        }

        if ($mutationId === '' || $entityType === '' || $entityId === '' || $op === '') {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: 'Missing required mutation fields.');
        }

        if ($payload === null) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: 'Mutation payload must be an object.');
        }

        if (! in_array($op, ['upsert', 'delete'], true)) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: "Unknown op [{$op}].");
        }

        if (! EntityRegistry::exists($entityType)) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: "Unknown entity type [{$entityType}].");
        }

        if (! Str::isUuid($entityId)) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: 'entity_id must be a UUID.');
        }

        if (($payload['id'] ?? null) !== $entityId) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: 'payload.id must match entity_id.');
        }

        try {
            $normalized = EntitySchema::normalize($entityType, $payload);
        } catch (PayloadValidationException $e) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: $e->getMessage());
        }

        if (DateTimes::parse($mutationUpdatedAt) === null) {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: 'updated_at must be an ISO-8601 timestamp.');
        }

        if (EntityRegistry::isAppendOnly($entityType)) {
            return $this->processAppendOnly($user, $deviceId, $mutationId, $entityType, $entityId, $op, $normalized);
        }

        return $this->processMutable($user, $deviceId, $mutationId, $entityType, $entityId, $op, $normalized);
    }

    /**
     * Append-only ledgers merge by union: insert when absent, otherwise
     * report the existing row. They are never overwritten or deleted.
     */
    private function processAppendOnly(
        User $user,
        string $deviceId,
        string $mutationId,
        string $entityType,
        string $entityId,
        string $op,
        array $normalized,
    ): array {
        if ($op === 'delete') {
            return $this->ack($mutationId, $entityType, $entityId, 'validation_error',
                error: "Append-only entity [{$entityType}] cannot be deleted.");
        }

        $table = EntityRegistry::table($entityType);

        $existing = DB::table($table)
            ->where('user_id', $user->id)
            ->where('id', $entityId)
            ->first();

        if ($existing !== null) {
            return $this->store($user, $mutationId, $entityType, $entityId, $op,
                $this->ack($mutationId, $entityType, $entityId, 'duplicate_ignored'));
        }

        // Append-only record timestamps: sale_edits has no updated_at column,
        // so the change feed keys on edited_at.
        $recordTs = $entityType === 'sale_edits'
            ? (string) $normalized['edited_at']
            : (string) $normalized['updated_at'];

        $columns = EntitySchema::toColumns($entityType, $normalized) + [
            'user_id' => $user->id,
            'id' => $entityId,
            'last_device_id' => $deviceId,
            'synced_at' => DateTimes::nowDb(),
        ];

        DB::table($table)->insert($columns);

        $seq = SyncChangeLog::record(
            $user->id,
            $entityType,
            $entityId,
            'upsert',
            $normalized,
            $recordTs,
            null,
            $deviceId,
        );

        return $this->store($user, $mutationId, $entityType, $entityId, $op,
            $this->ack($mutationId, $entityType, $entityId, 'applied', serverSeq: $seq));
    }

    /**
     * Mutable entities: Last-Write-Wins with locked-day protection.
     */
    private function processMutable(
        User $user,
        string $deviceId,
        string $mutationId,
        string $entityType,
        string $entityId,
        string $op,
        array $normalized,
    ): array {
        $table = EntityRegistry::table($entityType);

        $existing = DB::table($table)
            ->where('user_id', $user->id)
            ->where('id', $entityId)
            ->first();

        $recordTs = (string) $normalized['updated_at'];

        if ($existing !== null) {
            $existingTs = DateTimes::parse($existing->updated_at);
            $incomingTs = DateTimes::parse($recordTs);

            if ($incomingTs !== null && $existingTs !== null) {
                if ($incomingTs->lessThan($existingTs)) {
                    return $this->store($user, $mutationId, $entityType, $entityId, $op,
                        $this->ack($mutationId, $entityType, $entityId, 'conflict_stale',
                            serverRecord: $this->serverRecord($user->id, $entityType, $existing)));
                }

                if ($incomingTs->equalTo($existingTs)) {
                    $identical = EntitySchema::toPayload($entityType, $existing) === $normalized;

                    if ($identical) {
                        return $this->store($user, $mutationId, $entityType, $entityId, $op,
                            $this->ack($mutationId, $entityType, $entityId, 'duplicate_ignored'));
                    }

                    // Deterministic tie-break for concurrent equal timestamps.
                    if (strcmp($deviceId, (string) ($existing->last_device_id ?? '')) <= 0) {
                        return $this->store($user, $mutationId, $entityType, $entityId, $op,
                            $this->ack($mutationId, $entityType, $entityId, 'conflict_stale',
                                serverRecord: $this->serverRecord($user->id, $entityType, $existing)));
                    }
                }
            }

            // A real modification of a settled record is rejected server-side.
            $reason = LockedDayGuard::rejectionReason($user->id, $entityType, $normalized, $recordTs);

            if ($reason !== null) {
                return $this->store($user, $mutationId, $entityType, $entityId, $op,
                    $this->ack($mutationId, $entityType, $entityId, 'validation_error', error: $reason));
            }
        }

        $columns = EntitySchema::toColumns($entityType, $normalized);

        // A delete op always leaves a tombstone even if the payload omitted it.
        if ($op === 'delete' && EntityRegistry::hasDeletedAt($entityType) && empty($columns['deleted_at'])) {
            $columns['deleted_at'] = DateTimes::toDb($recordTs);
        }

        $columns += [
            'user_id' => $user->id,
            'id' => $entityId,
            'last_device_id' => $deviceId,
            'synced_at' => DateTimes::nowDb(),
        ];

        // Server-side image state: the client's image_hash is authoritative,
        // but a changed hash invalidates the previously stored file metadata.
        if ($entityType === 'products' && $existing !== null) {
            $newHash = $normalized['image_hash'];
            $oldHash = $existing->image_hash;

            if ((string) ($newHash ?? '') !== (string) ($oldHash ?? '')) {
                $columns['image_mime'] = null;
                $columns['image_updated_at'] = null;
            } else {
                unset($columns['image_hash']);
            }
        }

        if ($existing === null) {
            DB::table($table)->insert($columns);
        } else {
            DB::table($table)
                ->where('user_id', $user->id)
                ->where('id', $entityId)
                ->update($columns);
        }

        $deletedAtIso = EntityRegistry::hasDeletedAt($entityType)
            ? ($normalized['deleted_at'] ?? ($op === 'delete' ? $recordTs : null))
            : null;

        $seq = SyncChangeLog::record(
            $user->id,
            $entityType,
            $entityId,
            $op,
            $normalized,
            $recordTs,
            $deletedAtIso,
            $deviceId,
        );

        return $this->store($user, $mutationId, $entityType, $entityId, $op,
            $this->ack($mutationId, $entityType, $entityId, 'applied', serverSeq: $seq));
    }

    /**
     * The record the client must roll back to (mirror of a pull record).
     *
     * @param  object  $existing  domain row
     * @return array<string, mixed>
     */
    private function serverRecord(int $userId, string $entityType, object $existing): array
    {
        return [
            'server_seq' => SyncChangeLog::latestSeqFor($userId, $entityType, (string) $existing->id),
            'entity_type' => $entityType,
            'entity_id' => (string) $existing->id,
            'updated_at' => DateTimes::toIso($existing->updated_at)
                ?? DateTimes::toIso(DateTimes::nowDb()),
            'deleted_at' => EntityRegistry::hasDeletedAt($entityType) && $existing->deleted_at !== null
                ? DateTimes::toIso($existing->deleted_at)
                : null,
            'payload' => EntitySchema::toPayload($entityType, $existing),
        ];
    }

    /**
     * Persists the acknowledgement for idempotent replays and returns it.
     */
    private function store(
        User $user,
        string $mutationId,
        string $entityType,
        string $entityId,
        string $op,
        array $ack,
    ): array {
        DB::table('sync_mutations')->insert([
            'user_id' => $user->id,
            'client_mutation_id' => $mutationId,
            'entity_type' => $entityType,
            'entity_id' => $entityId,
            'op' => $op,
            'status' => $ack['status'],
            'server_seq' => $ack['server_seq'] ?? null,
            'response' => json_encode($ack),
            'created_at' => now(),
        ]);

        return $ack;
    }

    /**
     * @param  array<string, mixed>  $ack
     * @return array<string, mixed>
     */
    private function ack(
        string $mutationId,
        string $entityType,
        string $entityId,
        string $status,
        ?int $serverSeq = null,
        ?array $serverRecord = null,
        ?string $error = null,
    ): array {
        $ack = [
            'client_mutation_id' => $mutationId,
            'entity_type' => $entityType,
            'entity_id' => $entityId,
            'status' => $status,
        ];

        if ($serverSeq !== null) {
            $ack['server_seq'] = $serverSeq;
        }

        if ($serverRecord !== null) {
            $ack['server_record'] = $serverRecord;
        }

        if ($error !== null) {
            $ack['error'] = $error;
        }

        return $ack;
    }

    /**
     * @param  array<string, mixed>  $raw
     */
    private static function rawString(array $raw, string $key): string
    {
        $value = $raw[$key] ?? null;

        return is_string($value) ? $value : '';
    }
}
