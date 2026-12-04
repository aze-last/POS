<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;

class SyncPullTest extends SyncTestCase
{
    use RefreshDatabase;

    public function test_empty_pull_returns_zero_cursor(): void
    {
        $user = $this->makeUser();

        $response = $this->pull($user);

        $response->assertOk()
            ->assertJsonPath('next_seq', 0)
            ->assertJsonPath('has_more', false)
            ->assertJsonPath('changes', [])
            ->assertJsonPath('server_instance_id', fn (string $v) => $v !== '');
    }

    public function test_pull_pages_changes_in_seq_order(): void
    {
        $user = $this->makeUser();

        $payloads = [
            $this->productPayload(),
            $this->productPayload(),
            $this->productPayload(),
        ];
        $ids = array_column($payloads, 'id');

        $this->pushMutations($user, array_map(
            fn (array $p) => $this->mutation('products', $p['id'], $p),
            $payloads,
        ))->assertOk();

        $page1 = $this->pull($user, 0, 2);
        $page1->assertOk()
            ->assertJsonPath('has_more', true);

        $this->assertCount(2, $page1->json('changes'));
        $this->assertSame($ids[0], $page1->json('changes.0.entity_id'));
        $this->assertSame($ids[1], $page1->json('changes.1.entity_id'));
        $this->assertLessThan(
            $page1->json('changes.1.server_seq'),
            $page1->json('changes.0.server_seq'),
        );

        $page2 = $this->pull($user, (int) $page1->json('next_seq'), 2);
        $page2->assertOk()
            ->assertJsonPath('has_more', false)
            ->assertJsonPath('changes.0.entity_id', $ids[2]);
    }

    public function test_change_record_matches_client_contract(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload([
            'updated_at' => '2026-12-01T09:15:00.123456Z',
        ]);

        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ])->assertOk();

        $change = $this->pull($user)->json('changes.0');

        $this->assertSame('products', $change['entity_type']);
        $this->assertSame($payload['id'], $change['entity_id']);
        $this->assertSame('2026-12-01T09:15:00.123456Z', $change['updated_at']);
        $this->assertNull($change['deleted_at']);
        $this->assertIsInt($change['server_seq']);

        $body = $change['payload'];
        $this->assertSame('Latundan', $body['name']);
        $this->assertSame(9000, $body['default_price_centavos']);
        $this->assertSame(6000, $body['capital_centavos']);
        $this->assertSame(0, $body['sort_order']);
        $this->assertFalse($body['archived']);
        $this->assertNull($body['image_hash']);
        $this->assertNull($body['deleted_at']);
        $this->assertSame('2026-12-01T09:15:00.123456Z', $body['updated_at']);
    }

    public function test_pull_is_scoped_to_the_authenticated_user(): void
    {
        $alice = $this->makeUser();
        $bob = $this->makeUser();

        $aliceProduct = $this->productPayload(['name' => 'Alice only']);
        $this->pushMutations($alice, [
            $this->mutation('products', $aliceProduct['id'], $aliceProduct),
        ], 'device-alice')->assertOk();

        $bobProduct = $this->productPayload(['name' => 'Bob only']);
        $this->pushMutations($bob, [
            $this->mutation('products', $bobProduct['id'], $bobProduct),
        ], 'device-bob')->assertOk();

        $alicePage = $this->pull($alice)->json('changes');
        $this->assertCount(1, $alicePage);
        $this->assertSame($aliceProduct['id'], $alicePage[0]['entity_id']);
        $this->assertSame('Alice only', $alicePage[0]['payload']['name']);

        $bobPage = $this->pull($bob)->json('changes');
        $this->assertCount(1, $bobPage);
        $this->assertSame($bobProduct['id'], $bobPage[0]['entity_id']);
    }

    public function test_sale_edit_records_carry_object_json_fields(): void
    {
        $user = $this->makeUser();
        $payload = $this->saleEditPayload([
            'before_json' => ['lines' => [['grams' => 500]]],
            'after_json' => ['lines' => [['grams' => 750]]],
        ]);

        $this->pushMutations($user, [
            $this->mutation('sale_edits', $payload['id'], $payload),
        ])->assertOk();

        $change = $this->pull($user)->json('changes.0');

        $this->assertSame('sale_edits', $change['entity_type']);
        $this->assertSame(['lines' => [['grams' => 500]]], $change['payload']['before_json']);
        $this->assertSame(['lines' => [['grams' => 750]]], $change['payload']['after_json']);
        $this->assertSame($payload['edited_at'], $change['updated_at']);
        $this->assertArrayNotHasKey('updated_at', $change['payload']);
    }

    public function test_settings_changes_have_null_deleted_at(): void
    {
        $user = $this->makeUser();
        $payload = $this->settingsPayload();

        $this->pushMutations($user, [
            $this->mutation('settings', $payload['id'], $payload),
        ])->assertOk();

        $change = $this->pull($user)->json('changes.0');

        $this->assertSame('settings', $change['entity_type']);
        $this->assertNull($change['deleted_at']);
        $this->assertSame('percent', $change['payload']['salary_mode']);
    }

    public function test_since_seq_beyond_latest_returns_empty(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload();

        $push = $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ]);
        $push->assertOk();

        $latest = (int) $push->json('server_seq');

        $this->pull($user, $latest + 1000)
            ->assertOk()
            ->assertJsonPath('changes', [])
            ->assertJsonPath('has_more', false);
    }

    public function test_pull_requires_authentication_and_valid_query(): void
    {
        $this->getJson('/api/v1/sync/pull?since_seq=0&limit=10')->assertUnauthorized();

        $user = $this->makeUser();
        $this->withToken($this->bearerFor($user))
            ->getJson('/api/v1/sync/pull?since_seq=not-a-number')
            ->assertStatus(422);

        $this->withToken($this->bearerFor($user))
            ->getJson('/api/v1/sync/pull?since_seq=-1')
            ->assertStatus(422);
    }
}
