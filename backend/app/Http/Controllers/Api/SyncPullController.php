<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Http\Requests\PullSyncRequest;
use App\Sync\SyncPullService;
use Illuminate\Http\JsonResponse;

/**
 * GET /api/v1/sync/pull?since_seq=&limit= — incremental change feed.
 */
class SyncPullController extends Controller
{
    public function __invoke(PullSyncRequest $request, SyncPullService $service): JsonResponse
    {
        return response()->json($service->pull(
            $request->user(),
            (int) $request->validated('since_seq'),
            (int) ($request->validated('limit') ?? 200),
        ));
    }
}
