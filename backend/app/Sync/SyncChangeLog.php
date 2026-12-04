<?php

namespace App\Sync;

use App\Support\DateTimes;
use Illuminate\Support\Facades\DB;

/**
 * Append-only per-user change feed backing `GET /api/v1/sync/pull`.
 *
 * Every applied mutation writes exactly one row; `seq` is a global
 * auto-increment so per-user sequences may contain gaps. Clients only
 * compare "greater than since_seq", so gaps are harmless.
 */
final class SyncChangeLog
{
    /**
     * Records one change and returns its server_seq.
     *
     * @param  array<string, mixed>  $payload
     */
    public static function record(
        int $userId,
        string $entityType,
        string $entityId,
        string $op,
        array $payload,
        string $updatedAtIso,
        ?string $deletedAtIso,
        ?string $deviceId,
    ): int {
        DB::table('sync_changes')->insert([
            'user_id' => $userId,
            'entity_type' => $entityType,
            'entity_id' => $entityId,
            'op' => $op,
            'payload' => json_encode($payload),
            'updated_at' => DateTimes::toDb($updatedAtIso),
            'deleted_at' => $deletedAtIso === null ? null : DateTimes::toDb($deletedAtIso),
            'device_id' => $deviceId,
            'created_at' => now(),
        ]);

        return (int) DB::getPdo()->lastInsertId();
    }

    /**
     * Latest seq ever recorded for one entity row (0 when unknown).
     */
    public static function latestSeqFor(int $userId, string $entityType, string $entityId): int
    {
        $seq = DB::table('sync_changes')
            ->where('user_id', $userId)
            ->where('entity_type', $entityType)
            ->where('entity_id', $entityId)
            ->max('seq');

        return $seq === null ? 0 : (int) $seq;
    }
}
