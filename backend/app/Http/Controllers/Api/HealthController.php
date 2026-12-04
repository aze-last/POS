<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Support\ServerMeta;
use Illuminate\Http\JsonResponse;
use Illuminate\Support\Facades\DB;

/**
 * GET /api/v1/health — unauthenticated reachability + identity probe used by
 * the Flutter client before saving an API base URL and after any 401.
 */
class HealthController extends Controller
{
    public function __invoke(): JsonResponse
    {
        return response()->json([
            'status' => 'ok',
            'server_instance_id' => ServerMeta::instanceId(),
            'api_version' => (string) config('sync.api_version', '1'),
            'has_users' => (bool) DB::table('users')->exists(),
        ]);
    }
}
