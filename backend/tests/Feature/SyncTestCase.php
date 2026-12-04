<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\TestCase as BaseTestCase;
use Illuminate\Testing\TestResponse;

/**
 * Shared fixture + payload builders for the sync API feature tests.
 *
 * Payload shapes mirror OutboxWriter in the Flutter client exactly.
 */
abstract class SyncTestCase extends BaseTestCase
{
    protected int $seq = 0;

    /**
     * Sanctum's RequestGuard caches its resolved user for the lifetime of
     * the container, which spans every request inside one test. Reset the
     * guards before each request so every call re-validates its own bearer
     * token exactly like a production HTTP request would.
     */
    public function call($method, $uri, $parameters = [], $cookies = [], $files = [], $server = [], $content = null)
    {
        $this->app->make('auth')->forgetGuards();

        return parent::call($method, $uri, $parameters, $cookies, $files, $server, $content);
    }

    protected function nextIso(): string
    {
        $minute = ++$this->seq;

        return sprintf('2026-12-01T%02d:%02d:00.000000Z', 8 + intdiv($minute, 60), $minute % 60);
    }

    protected function isoAt(string $utc): string
    {
        return $utc;
    }

    protected function makeUser(): User
    {
        return User::factory()->create();
    }

    protected function bearerFor(User $user, string $deviceId = 'device-A'): string
    {
        $token = $user->createToken('POS');
        $token->accessToken->device_id = $deviceId;
        $token->accessToken->save();

        return $token->plainTextToken;
    }

    protected function withDevice(User $user, string $deviceId = 'device-A'): static
    {
        $this->withToken($this->bearerFor($user, $deviceId));

        return $this;
    }

    protected function pushMutations(User $user, array $mutations, string $deviceId = 'device-A'): TestResponse
    {
        return $this->withToken($this->bearerFor($user, $deviceId))
            ->postJson('/api/v1/sync/push', [
                'device_id' => $deviceId,
                'mutations' => $mutations,
            ]);
    }

    protected function pull(User $user, int $sinceSeq = 0, int $limit = 200): TestResponse
    {
        return $this->withToken($this->bearerFor($user))
            ->getJson("/api/v1/sync/pull?since_seq={$sinceSeq}&limit={$limit}");
    }

    protected function mutation(
        string $entityType,
        string $entityId,
        array $payload,
        string $op = 'upsert',
        ?string $updatedAt = null,
        ?string $mutationId = null,
    ): array {
        return [
            'client_mutation_id' => $mutationId ?? $this->uuid(),
            'entity_type' => $entityType,
            'entity_id' => $entityId,
            'op' => $op,
            'updated_at' => $updatedAt ?? ($payload['updated_at'] ?? $this->nextIso()),
            'payload' => $payload,
        ];
    }

    protected function uuid(): string
    {
        return sprintf(
            '%08x-%04x-4%03x-8%03x-%012x',
            random_int(0, 0x7FFFFFFF),
            random_int(0, 0xFFFF),
            random_int(0, 0xFFF),
            random_int(0, 0xFFF),
            random_int(0, 0xFFFFFFFFFFFF),
        );
    }

    // ------------------------------------------------------------------
    // Entity payload builders (keys match the Flutter OutboxWriter).
    // ------------------------------------------------------------------

    protected function productPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'name' => 'Latundan',
            'default_price_centavos' => 9000,
            'capital_centavos' => 6000,
            'sort_order' => 0,
            'archived' => false,
            'image_hash' => null,
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function capitalHistoryPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'product_id' => $this->uuid(),
            'old_centavos' => 6000,
            'new_centavos' => 6500,
            'changed_at' => $this->nextIso(),
            'updated_at' => $this->nextIso(),
        ], $overrides);
    }

    protected function restockPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'date' => $this->nextIso(),
            'amount_centavos' => 120000,
            'note' => 'Friday market run',
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function stockBatchPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'product_id' => $this->uuid(),
            'date' => $this->nextIso(),
            'initial_grams' => 50000,
            'remaining_grams' => 50000,
            'cost_per_kg_centavos' => 6000,
            'total_cost_centavos' => 300000,
            'supplier_note' => null,
            'restock_purchase_id' => null,
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function salePayload(array $overrides = []): array
    {
        $paid = $overrides['paid_centavos'] ?? 5000;
        $charged = $overrides['charged_centavos'] ?? 5000;

        return array_merge([
            'id' => $this->uuid(),
            'created_at' => $this->nextIso(),
            'exact_total_centavos' => 4500,
            'charged_centavos' => $charged,
            'paid_centavos' => $paid,
            'change_centavos' => $paid - $charged,
            'voided' => false,
            'edited_at' => null,
            'edit_count' => 0,
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function saleItemPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'sale_id' => $this->uuid(),
            'product_id' => $this->uuid(),
            'product_name_snapshot' => 'Latundan',
            'grams' => 500,
            'price_per_kg_centavos' => 9000,
            'capital_per_kg_centavos' => 6000,
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function saleEditPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'sale_id' => $this->uuid(),
            'edited_at' => $this->nextIso(),
            'before_json' => ['charged_centavos' => 4500],
            'after_json' => ['charged_centavos' => 4000],
            'reason' => 'Customer discount',
        ], $overrides);
    }

    protected function expensePayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'date' => $this->nextIso(),
            'type' => 'transport',
            'amount_centavos' => 5000,
            'note' => null,
            'product_id' => null,
            'grams' => null,
            'capital_per_kg_centavos' => null,
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function payoutPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'date' => $this->nextIso(),
            'to_parents_centavos' => 30000,
            'salary_centavos' => 15000,
            'reserve_centavos' => 5000,
            'locked' => true,
            'updated_at' => $this->nextIso(),
            'deleted_at' => null,
        ], $overrides);
    }

    protected function settingsPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => $this->uuid(),
            'salary_mode' => 'percent',
            'salary_percent_basis_points' => 3000,
            'fixed_daily_salary_centavos' => 0,
            'updated_at' => $this->nextIso(),
        ], $overrides);
    }
}
