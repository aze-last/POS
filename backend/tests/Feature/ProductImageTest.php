<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;

class ProductImageTest extends SyncTestCase
{
    use RefreshDatabase;

    public function test_upload_stores_image_and_broadcasts_new_change(): void
    {
        Storage::fake('local');

        $user = $this->makeUser();
        $payload = $this->productPayload();
        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ])->assertOk();

        $changesBefore = DB::table('sync_changes')->where('user_id', $user->id)->count();

        $response = $this->withToken($this->bearerFor($user))
            ->post("/api/v1/products/{$payload['id']}/image", [
                'image_hash' => str_repeat('a', 64),
                'image' => UploadedFile::fake()->image('photo.jpg', 64, 64),
            ]);

        $response->assertOk();

        $expectedPath = config('sync.product_images_path').'/'.$user->uuid.'/'.$payload['id'].'.jpg';
        Storage::disk('local')->assertExists($expectedPath);

        $row = DB::table('products')
            ->where('user_id', $user->id)
            ->where('id', $payload['id'])
            ->first();
        $this->assertSame(str_repeat('a', 64), $row->image_hash);
        $this->assertSame('image/jpeg', $row->image_mime);
        $this->assertNotNull($row->image_updated_at);
        $this->assertNotNull($row->updated_at);

        // The upload must broadcast the product again so devices that pulled
        // the pre-image payload retry the download.
        $this->assertGreaterThan($changesBefore, DB::table('sync_changes')->where('user_id', $user->id)->count());
    }

    public function test_upload_for_missing_product_is_404(): void
    {
        Storage::fake('local');
        $user = $this->makeUser();

        $this->withToken($this->bearerFor($user))
            ->post('/api/v1/products/'.$this->uuid().'/image', [
                'image_hash' => str_repeat('a', 64),
                'image' => UploadedFile::fake()->image('photo.jpg'),
            ])
            ->assertNotFound();
    }

    public function test_upload_rejects_non_image_and_oversized_files(): void
    {
        Storage::fake('local');
        $user = $this->makeUser();
        $token = $this->bearerFor($user);

        $payload = $this->productPayload();
        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ])->assertOk();

        $this->withToken($token)
            ->post("/api/v1/products/{$payload['id']}/image", [
                'image_hash' => str_repeat('a', 64),
                'image' => UploadedFile::fake()->create('notes.txt', 10, 'text/plain'),
            ])
            ->assertStatus(422);

        $this->withToken($token)
            ->post("/api/v1/products/{$payload['id']}/image", [
                'image_hash' => str_repeat('a', 64),
                'image' => UploadedFile::fake()->create('huge.jpg', 6000, 'image/jpeg'),
            ])
            ->assertStatus(422);

        $this->withToken($token)
            ->post("/api/v1/products/{$payload['id']}/image", [
                'image_hash' => 'short',
                'image' => UploadedFile::fake()->image('photo.jpg'),
            ])
            ->assertStatus(422);
    }

    public function test_download_returns_bytes_to_owner_only(): void
    {
        Storage::fake('local');

        $owner = $this->makeUser();
        $stranger = $this->makeUser();

        $payload = $this->productPayload();
        $this->pushMutations($owner, [
            $this->mutation('products', $payload['id'], $payload),
        ], 'device-owner')->assertOk();

        Storage::disk('local')->put(
            config('sync.product_images_path').'/'.$owner->uuid.'/'.$payload['id'].'.jpg',
            'jpeg-bytes-here',
        );
        DB::table('products')
            ->where('user_id', $owner->id)
            ->where('id', $payload['id'])
            ->update(['image_hash' => str_repeat('a', 64)]);

        $this->withToken($this->bearerFor($owner, 'device-owner'))
            ->get("/api/v1/products/{$payload['id']}/image")
            ->assertOk()
            ->assertHeader('Content-Type', 'image/jpeg');

        // Stranger must never see another user's product image.
        $this->withToken($this->bearerFor($stranger, 'device-stranger'))
            ->get("/api/v1/products/{$payload['id']}/image")
            ->assertNotFound();
    }

    public function test_download_returns_404_when_image_missing(): void
    {
        Storage::fake('local');
        $user = $this->makeUser();

        $payload = $this->productPayload();
        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ])->assertOk();

        $this->withToken($this->bearerFor($user))
            ->get("/api/v1/products/{$payload['id']}/image")
            ->assertNotFound();
    }

    public function test_image_endpoints_require_authentication(): void
    {
        $anyUuid = $this->uuid();

        $this->get("/api/v1/products/{$anyUuid}/image")->assertUnauthorized();
        $this->post("/api/v1/products/{$anyUuid}/image")->assertUnauthorized();
    }
}
