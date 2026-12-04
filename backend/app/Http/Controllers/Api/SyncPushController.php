<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Http\Requests\PushSyncRequest;
use App\Sync\SyncPushService;
use Illuminate\Http\JsonResponse;

/**
 * POST /api/v1/sync/push — applies an offline outbox batch.
 */
class SyncPushController extends Controller
{
    public function __invoke(PushSyncRequest $request, SyncPushService $service): JsonResponse
    {
        return response()->json($service->push(
            $request->user(),
            (string) $request->validated('device_id'),
            $request->validated('mutations'),
        ));
    }
}
