<?php

namespace App\Sync;

use App\Models\User;
use App\Support\DateTimes;
use App\Support\ServerMeta;
use Illuminate\Support\Facades\DB;

/**
 * Serves the incremental change feed: `GET /api/v1/sync/pull`.
 *
 * The client advances its cursor to `next_seq` inside its own SQLite
 * transaction, so `next_seq` must be the seq of the LAST returned change
 * (or the caller's `since_seq` when nothing matched).
 */
final class SyncPullService
{
    private const DEFAULT_LIMIT = 200;

    public function pull(User $user, int $sinceSeq, int $limit): array
    {
        $limit = max(1, min(500, $limit));

        // One extra row reveals whether another page exists.
        $rows = DB::table('sync_changes')
            ->where('user_id', $user->id)
            ->where('seq', '>', $sinceSeq)
            ->orderBy('seq')
            ->limit($limit + 1)
            ->get();

        $hasMore = $rows->count() > $limit;
        $page = $rows->take($limit);

        $changes = [];
        $lastSeq = $sinceSeq;

        foreach ($page as $row) {
            $lastSeq = (int) $row->seq;

            $changes[] = [
                'server_seq' => $lastSeq,
                'entity_type' => $row->entity_type,
                'entity_id' => $row->entity_id,
                'updated_at' => DateTimes::toIso($row->updated_at)
                    ?? DateTimes::toIso(DateTimes::nowDb()),
                'deleted_at' => $row->deleted_at === null
                    ? null
                    : DateTimes::toIso($row->deleted_at),
                'payload' => json_decode((string) $row->payload, true) ?? [],
            ];
        }

        $nextSeq = $lastSeq;

        return [
            'server_instance_id' => ServerMeta::instanceId(),
            'next_seq' => $nextSeq,
            'has_more' => $hasMore,
            'changes' => $changes,
        ];
    }
}
