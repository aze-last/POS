<?php

use App\Http\Controllers\Api\AuthController;
use App\Http\Controllers\Api\HealthController;
use App\Http\Controllers\Api\ProductImageController;
use App\Http\Controllers\Api\SyncPullController;
use App\Http\Controllers\Api\SyncPushController;
use App\Http\Controllers\Api\UserController;
use Illuminate\Support\Facades\Route;

/**
 * Wire contract for the Flutter sync client. Route paths, methods and JSON
 * shapes are consumed by lib/data/services/laravel_api_client.dart and must
 * never change without a coordinated client release.
 */
Route::prefix('v1')->group(function (): void {
    Route::get('/health', HealthController::class);

    Route::middleware('throttle:20,1')->group(function (): void {
        Route::post('/auth/register', [AuthController::class, 'register']);
        Route::post('/auth/login', [AuthController::class, 'login']);
    });

    Route::middleware('auth:sanctum')->group(function (): void {
        Route::post('/auth/logout', [AuthController::class, 'logout']);

        Route::post('/sync/push', SyncPushController::class);
        Route::get('/sync/pull', SyncPullController::class);

        Route::post('/products/{productUuid}/image', [ProductImageController::class, 'upload']);
        Route::get('/products/{productUuid}/image', [ProductImageController::class, 'download']);
    });
});

// Simple identity echo kept for diagnostics (no closures: route:cache works).
Route::get('/user', UserController::class)->middleware('auth:sanctum');
