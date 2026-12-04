<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;

/**
 * GET /api/v1/user — Bearer-token identity echo for diagnostics.
 */
class UserController extends Controller
{
    public function __invoke(Request $request): JsonResponse
    {
        $user = $request->user();

        return response()->json([
            'uuid' => $user?->uuid,
            'email' => $user?->email,
            'name' => $user?->name,
        ]);
    }
}
