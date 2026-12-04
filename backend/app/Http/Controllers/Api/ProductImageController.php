<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Http\Requests\UploadProductImageRequest;
use App\Support\DateTimes;
use App\Sync\EntitySchema;
use App\Sync\SyncChangeLog;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;

/**
 * Binary product photo transfer, keyed by the product UUID and scoped to the
 * authenticated owner:
 * - POST /api/v1/products/{uuid}/image  (multipart: image_hash + image)
 * - GET  /api/v1/products/{uuid}/image  (raw bytes, 404 when absent)
 *
 * An upload also re-broadcasts the product on the change feed so devices
 * that already pulled the pre-image payload retry the download.
 */
class ProductImageController extends Controller
{
    public function upload(UploadProductImageRequest $request, string $productUuid): JsonResponse
    {
        $user = $request->user();

        $product = DB::table('products')
            ->where('user_id', $user->id)
            ->where('id', $productUuid)
            ->first();

        if ($product === null) {
            abort(404, 'Product not found.');
        }

        $imageHash = (string) $request->validated('image_hash');
        $path = $this->path($user->uuid, $productUuid);

        Storage::disk('local')->put($path, (string) $request->file('image')->getContent());

        // Bump the product's updated_at so later LWW comparisons stay
        // consistent with the broadcast below. Server clock wins, unless the
        // stored timestamp is already ahead (clock skew) — then nudge by 1µs.
        $bumped = DateTimes::nowDb();
        $current = DateTimes::parse($product->updated_at);

        if ($current !== null && DateTimes::parse($bumped)?->lessThanOrEqualTo($current)) {
            $bumped = $current->addMicrosecond()->format('Y-m-d H:i:s.u');
        }

        $deviceId = $request->user()->currentAccessToken()?->device_id;

        DB::table('products')
            ->where('user_id', $user->id)
            ->where('id', $productUuid)
            ->update([
                'image_hash' => $imageHash,
                'image_mime' => 'image/jpeg',
                'image_updated_at' => DateTimes::nowDb(),
                'updated_at' => $bumped,
                'last_device_id' => $deviceId,
                'synced_at' => DateTimes::nowDb(),
            ]);

        $fresh = DB::table('products')
            ->where('user_id', $user->id)
            ->where('id', $productUuid)
            ->first();

        SyncChangeLog::record(
            $user->id,
            'products',
            $productUuid,
            'upsert',
            EntitySchema::toPayload('products', $fresh),
            (string) DateTimes::toIso($bumped),
            $fresh->deleted_at === null ? null : DateTimes::toIso($fresh->deleted_at),
            $deviceId,
        );

        return response()->json([
            'status' => 'ok',
            'image_hash' => $imageHash,
        ]);
    }

    public function download(Request $request, string $productUuid): mixed
    {
        $user = $request->user();

        $product = DB::table('products')
            ->where('user_id', $user->id)
            ->where('id', $productUuid)
            ->first();

        if ($product === null || empty($product->image_hash)) {
            abort(404, 'Product image not found.');
        }

        $path = $this->path($user->uuid, $productUuid);

        if (! Storage::disk('local')->exists($path)) {
            abort(404, 'Product image not found.');
        }

        return Storage::disk('local')->response($path, "product_{$productUuid}.jpg", [
            'Content-Type' => $product->image_mime ?? 'image/jpeg',
            'Cache-Control' => 'private, no-store',
        ]);
    }

    private function path(string $userUuid, string $productUuid): string
    {
        return config('sync.product_images_path', 'product-images')
            .'/'.$userUuid
            .'/'.$productUuid.'.jpg';
    }
}
