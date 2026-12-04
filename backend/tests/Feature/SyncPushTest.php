<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;

class SyncPushTest extends SyncTestCase
{
    use RefreshDatabase;

    public function test_applies_product_upsert_and_records_change_and_ledger(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload();

        $response = $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ]);

        $response->assertOk()
            ->assertJsonPath('results.0.status', 'applied')
            ->assertJsonPath('results.0.client_mutation_id', fn (string $v) => $v !== '')
            ->assertJsonPath('server_instance_id', fn (string $v) => $v !== '');

        $this->assertIsInt($response->json('server_seq'));
        $this->assertIsInt($response->json('results.0.server_seq'));

        $this->assertDatabaseHas('products', [
            'user_id' => $user->id,
            'id' => $payload['id'],
            'name' => 'Latundan',
            'default_price_centavos' => 9000,
        ]);

        $this->assertDatabaseHas('sync_changes', [
            'user_id' => $user->id,
            'entity_type' => 'products',
            'entity_id' => $payload['id'],
            'op' => 'upsert',
        ]);

        $this->assertDatabaseHas('sync_mutations', [
            'user_id' => $user->id,
            'entity_type' => 'products',
            'entity_id' => $payload['id'],
            'status' => 'applied',
        ]);
    }

    public function test_replaying_same_mutation_id_returns_identical_ack(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload();
        $mutation = $this->mutation('products', $payload['id'], $payload);

        $first = $this->pushMutations($user, [$mutation]);
        $second = $this->pushMutations($user, [$mutation]);

        $first->assertOk();
        $second->assertOk();

        $this->assertSame(
            $first->json('results.0'),
            $second->json('results.0'),
            'Retries after a lost response must replay byte-identical acks.',
        );

        $this->assertSame(1, DB::table('products')->where('user_id', $user->id)->count());
        $this->assertSame(1, DB::table('sync_changes')->where('user_id', $user->id)->count());
    }

    public function test_newer_payload_wins_lww(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload(['name' => 'Old name']);

        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ])->assertOk();

        $newer = $this->productPayload([
            'id' => $payload['id'],
            'name' => 'New name',
            'updated_at' => '2026-12-01T12:00:00.000000Z',
        ]);
        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $newer),
        ])->assertOk()->assertJsonPath('results.0.status', 'applied');

        $this->assertDatabaseHas('products', [
            'user_id' => $user->id,
            'id' => $payload['id'],
            'name' => 'New name',
        ]);
    }

    public function test_older_payload_returns_conflict_stale_with_server_record(): void
    {
        $user = $this->makeUser();
        $current = $this->productPayload([
            'name' => 'Server current',
            'updated_at' => '2026-12-01T12:00:00.000000Z',
        ]);

        $this->pushMutations($user, [
            $this->mutation('products', $current['id'], $current),
        ])->assertOk();

        $stale = $this->productPayload([
            'id' => $current['id'],
            'name' => 'Stale edit',
            'updated_at' => '2026-12-01T09:00:00.000000Z',
        ]);

        $response = $this->pushMutations($user, [
            $this->mutation('products', $current['id'], $stale),
        ]);

        $response->assertOk()->assertJsonPath('results.0.status', 'conflict_stale');

        $record = $response->json('results.0.server_record');
        $this->assertNotNull($record);
        $this->assertSame('products', $record['entity_type']);
        $this->assertSame($current['id'], $record['entity_id']);
        $this->assertSame('Server current', $record['payload']['name']);
        $this->assertSame('2026-12-01T12:00:00.000000Z', $record['updated_at']);
        $this->assertNull($record['deleted_at']);
        $this->assertIsInt($record['server_seq']);
    }

    public function test_identical_payload_with_new_mutation_id_is_duplicate_ignored(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload();

        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ])->assertOk();

        $response = $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload),
        ]);

        $response->assertOk()->assertJsonPath('results.0.status', 'duplicate_ignored');
        $this->assertSame(1, DB::table('products')->where('user_id', $user->id)->count());
        $this->assertSame(1, DB::table('sync_changes')->where('user_id', $user->id)->count());
    }

    public function test_soft_delete_tombstone_is_applied(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload([
            'deleted_at' => '2026-12-01T10:00:00.000000Z',
        ]);

        $this->pushMutations($user, [
            $this->mutation('products', $payload['id'], $payload, 'delete'),
        ])->assertOk()->assertJsonPath('results.0.status', 'applied');

        $this->assertDatabaseHas('products', [
            'user_id' => $user->id,
            'id' => $payload['id'],
        ]);

        $row = DB::table('products')->where('user_id', $user->id)->where('id', $payload['id'])->first();
        $this->assertNotNull($row->deleted_at);

        $change = DB::table('sync_changes')->where('entity_id', $payload['id'])->first();
        $this->assertNotNull($change->deleted_at);
    }

    public function test_unknown_entity_type_is_validation_error(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload();

        $this->pushMutations($user, [
            $this->mutation('treasury_bonds', $payload['id'], $payload),
        ])->assertOk()->assertJsonPath('results.0.status', 'validation_error');

        $this->assertSame(0, DB::table('sync_changes')->count());
    }

    public function test_payload_id_mismatch_is_validation_error(): void
    {
        $user = $this->makeUser();
        $payload = $this->productPayload();

        $this->pushMutations($user, [
            $this->mutation('products', $this->uuid(), $payload),
        ])->assertOk()->assertJsonPath('results.0.status', 'validation_error');
    }

    public function test_invalid_payload_shapes_become_validation_errors(): void
    {
        $user = $this->makeUser();

        $floatingCents = $this->productPayload(['default_price_centavos' => 9000.5]);
        $negativeCents = $this->productPayload(['capital_centavos' => -5]);

        $sale = $this->salePayload(['paid_centavos' => 4000, 'charged_centavos' => 5000, 'change_centavos' => 0]);
        $zeroGrams = $this->saleItemPayload(['grams' => 0]);

        $response = $this->pushMutations($user, [
            $this->mutation('products', $floatingCents['id'], $floatingCents),
            $this->mutation('products', $negativeCents['id'], $negativeCents),
            $this->mutation('sales', $sale['id'], $sale),
            $this->mutation('sale_items', $zeroGrams['id'], $zeroGrams),
        ]);

        $response->assertOk();
        $this->assertSame([
            'validation_error',
            'validation_error',
            'validation_error',
            'validation_error',
        ], array_column($response->json('results'), 'status'));
    }

    public function test_delete_op_on_append_only_entity_is_rejected(): void
    {
        $user = $this->makeUser();
        $payload = $this->saleEditPayload();

        $this->pushMutations($user, [
            $this->mutation('sale_edits', $payload['id'], $payload, 'delete'),
        ])->assertOk()->assertJsonPath('results.0.status', 'validation_error');
    }

    public function test_append_only_entities_union_merge_without_overwrite(): void
    {
        $user = $this->makeUser();
        $payload = $this->saleEditPayload();

        $this->pushMutations($user, [
            $this->mutation('sale_edits', $payload['id'], $payload),
        ])->assertOk()->assertJsonPath('results.0.status', 'applied');

        // Same UUID pushed again through a different mutation id: the audit
        // ledger must keep exactly one row (union merge by UUID).
        $this->pushMutations($user, [
            $this->mutation('sale_edits', $payload['id'], $payload),
        ])->assertOk()->assertJsonPath('results.0.status', 'duplicate_ignored');

        $this->assertSame(1, DB::table('sale_edits')->where('user_id', $user->id)->count());
    }

    public function test_capital_history_appends_with_canonical_timestamps(): void
    {
        $user = $this->makeUser();
        $payload = $this->capitalHistoryPayload([
            'changed_at' => '2026-12-01T09:30:00.5Z',
            'updated_at' => '2026-12-01T09:30:00.5Z',
        ]);

        $this->pushMutations($user, [
            $this->mutation('capital_history', $payload['id'], $payload),
        ])->assertOk()->assertJsonPath('results.0.status', 'applied');

        $row = DB::table('capital_history')->where('user_id', $user->id)->first();
        $this->assertSame('2026-12-01 09:30:00.500000', $row->changed_at);
        $this->assertSame('2026-12-01 09:30:00.500000', $row->updated_at);
    }

    public function test_sale_edits_change_feed_uses_edited_at_as_timestamp(): void
    {
        $user = $this->makeUser();
        $payload = $this->saleEditPayload([
            'edited_at' => '2026-12-01T09:00:00.250000Z',
        ]);

        $this->pushMutations($user, [
            $this->mutation('sale_edits', $payload['id'], $payload),
        ])->assertOk();

        $change = DB::table('sync_changes')->where('entity_id', $payload['id'])->first();
        $this->assertSame('2026-12-01 09:00:00.250000', $change->updated_at);
        $this->assertNull($change->deleted_at);

        $this->assertSame(
            ['charged_centavos' => 4500],
            json_decode($change->payload, true)['before_json'],
        );
    }

    public function test_mutation_ids_are_scoped_per_user(): void
    {
        $alice = $this->makeUser();
        $bob = $this->makeUser();
        $payload = $this->productPayload();

        $mutation = $this->mutation('products', $payload['id'], $payload);

        $this->pushMutations($alice, [$mutation], 'device-alice')->assertOk();
        $this->pushMutations($bob, [$mutation], 'device-bob')->assertOk();

        // Same (user, entity) pair is still unique per user: Bob applied his
        // own copy of the row.
        $this->assertSame(2, DB::table('products')->count());
    }

    public function test_locked_day_rejects_post_lock_modifications(): void
    {
        $user = $this->makeUser();

        // Manila stall: 2026-12-01 local day starts at 2026-11-30T16:00Z.
        $sale = $this->salePayload([
            'created_at' => '2026-12-01T02:00:00.000000Z',
            'updated_at' => '2026-12-01T02:05:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('sales', $sale['id'], $sale)])
            ->assertOk()->assertJsonPath('results.0.status', 'applied');

        // Lock the day at 06:00Z.
        $payout = $this->payoutPayload([
            'date' => '2026-11-30T16:00:00.000000Z',
            'locked' => true,
            'updated_at' => '2026-12-01T06:00:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('payouts', $payout['id'], $payout)])
            ->assertOk()->assertJsonPath('results.0.status', 'applied');

        // Post-lock void attempt: rejected as a validation error.
        $voided = $this->salePayload([
            'id' => $sale['id'],
            'created_at' => $sale['created_at'],
            'voided' => true,
            'updated_at' => '2026-12-01T07:00:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('sales', $sale['id'], $voided)])
            ->assertOk()->assertJsonPath('results.0.status', 'validation_error');

        // Pre-lock edit (edit happened before the payout was locked): allowed.
        $preLockEdit = $this->salePayload([
            'id' => $sale['id'],
            'created_at' => $sale['created_at'],
            'charged_centavos' => 4000,
            'paid_centavos' => 4000,
            'change_centavos' => 0,
            'edit_count' => 1,
            'edited_at' => '2026-12-01T03:00:00.000000Z',
            'updated_at' => '2026-12-01T03:00:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('sales', $sale['id'], $preLockEdit)])
            ->assertOk()->assertJsonPath('results.0.status', 'applied');
    }

    public function test_locked_day_allows_new_inserts_but_rejects_expense_edits(): void
    {
        $user = $this->makeUser();

        $payout = $this->payoutPayload([
            'date' => '2026-11-30T16:00:00.000000Z',
            'locked' => true,
            'updated_at' => '2026-12-01T06:00:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('payouts', $payout['id'], $payout)])
            ->assertOk()->assertJsonPath('results.0.status', 'applied');

        // A brand-new expense created offline during the day must still land.
        $newExpense = $this->expensePayload([
            'date' => '2026-12-01T03:00:00.000000Z',
            'updated_at' => '2026-12-01T03:00:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('expenses', $newExpense['id'], $newExpense)])
            ->assertOk()->assertJsonPath('results.0.status', 'applied');

        // Editing that expense after the lock: rejected.
        $edited = $this->expensePayload([
            'id' => $newExpense['id'],
            'date' => $newExpense['date'],
            'amount_centavos' => 9999,
            'updated_at' => '2026-12-01T07:00:00.000000Z',
        ]);
        $this->pushMutations($user, [$this->mutation('expenses', $newExpense['id'], $edited)])
            ->assertOk()->assertJsonPath('results.0.status', 'validation_error');
    }

    public function test_unauthenticated_push_is_rejected(): void
    {
        $payload = $this->productPayload();

        $this->postJson('/api/v1/sync/push', [
            'device_id' => 'device-A',
            'mutations' => [$this->mutation('products', $payload['id'], $payload)],
        ])->assertUnauthorized();
    }

    public function test_missing_mutations_key_fails_envelope_validation(): void
    {
        $user = $this->makeUser();

        $this->withToken($this->bearerFor($user))
            ->postJson('/api/v1/sync/push', ['device_id' => 'device-A'])
            ->assertStatus(422);
    }
}
