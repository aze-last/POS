<?php

namespace Tests\Unit;

use App\Support\DateTimes;
use App\Sync\EntitySchema;
use App\Sync\PayloadValidationException;
use PHPUnit\Framework\TestCase;

class EntitySchemaTest extends TestCase
{
    // ------------------------------------------------------------------
    // Normalisation: types are strict because the Flutter client applies
    // pulled payloads with hard casts (`as int`, `as String`).
    // ------------------------------------------------------------------

    public function test_normalizes_product_payload_with_canonical_dates(): void
    {
        $normalized = EntitySchema::normalize('products', [
            'id' => '11111111-1111-4111-8111-111111111111',
            'name' => '  Latundan  ',
            'default_price_centavos' => 9000,
            'capital_centavos' => 6000,
            'sort_order' => 2,
            'archived' => false,
            'image_hash' => null,
            'updated_at' => '2026-12-04T10:00:00.123Z',
            'deleted_at' => null,
            'unknown_future_field' => 'ignored',
        ]);

        $this->assertSame('Latundan', $normalized['name']);
        $this->assertSame(9000, $normalized['default_price_centavos']);
        $this->assertFalse($normalized['archived']);
        $this->assertNull($normalized['image_hash']);
        $this->assertSame('2026-12-04T10:00:00.123000Z', $normalized['updated_at']);
        $this->assertNull($normalized['deleted_at']);
        $this->assertArrayNotHasKey('unknown_future_field', $normalized);
    }

    public function test_rejects_float_centavos(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('products', [
            'id' => '11111111-1111-4111-8111-111111111111',
            'name' => 'Saba',
            'default_price_centavos' => 9000.5,
            'capital_centavos' => 6000,
            'sort_order' => 0,
            'archived' => false,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_rejects_numeric_string_cents(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('restock_purchases', [
            'id' => '22222222-2222-4222-8222-222222222222',
            'date' => '2026-12-04T10:00:00Z',
            'amount_centavos' => '10000',
            'note' => null,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_rejects_missing_required_field(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('payouts', [
            'id' => '33333333-3333-4333-8333-333333333333',
            'date' => '2026-12-04T10:00:00Z',
            'to_parents_centavos' => 0,
            'salary_centavos' => 0,
            // reserve_centavos missing
            'locked' => true,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_rejects_invalid_uuid_reference(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('sale_items', [
            'id' => '44444444-4444-4444-8444-444444444444',
            'sale_id' => 'not-a-uuid',
            'product_id' => '55555555-5555-4555-8555-555555555555',
            'product_name_snapshot' => 'Saba',
            'grams' => 500,
            'price_per_kg_centavos' => 9000,
            'capital_per_kg_centavos' => 6000,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_rejects_invalid_date_string(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('restock_purchases', [
            'id' => '22222222-2222-4222-8222-222222222222',
            'date' => 'yesterday noon',
            'amount_centavos' => 10000,
            'note' => null,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_rejects_unknown_entity_type(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('hackers', []);
    }

    public function test_accepts_json_fields_as_array_or_string(): void
    {
        $asArray = EntitySchema::normalize('sale_edits', [
            'id' => '66666666-6666-4666-8666-666666666666',
            'sale_id' => '77777777-7777-4777-8777-777777777777',
            'edited_at' => '2026-12-04T10:00:00Z',
            'before_json' => ['charged_centavos' => 100],
            'after_json' => ['charged_centavos' => 90],
            'reason' => null,
        ]);
        $this->assertSame(['charged_centavos' => 100], $asArray['before_json']);

        $asString = EntitySchema::normalize('sale_edits', [
            'id' => '66666666-6666-4666-8666-666666666666',
            'sale_id' => '77777777-7777-4777-8777-777777777777',
            'edited_at' => '2026-12-04T10:00:00Z',
            'before_json' => '{"charged_centavos":100}',
            'after_json' => '{"charged_centavos":90}',
            'reason' => null,
        ]);
        $this->assertSame('{"charged_centavos":100}', $asString['before_json']);
    }

    // ------------------------------------------------------------------
    // Cross-field business rules mirrored from the client repositories.
    // ------------------------------------------------------------------

    public function test_sale_paid_must_cover_charged(): void
    {
        $this->expectException(PayloadValidationException::class);
        $this->expectExceptionMessage('paid');

        EntitySchema::normalize('sales', [
            'id' => '88888888-8888-4888-8888-888888888888',
            'created_at' => '2026-12-04T10:00:00Z',
            'exact_total_centavos' => 4500,
            'charged_centavos' => 4500,
            'paid_centavos' => 4000,
            'change_centavos' => 0,
            'voided' => false,
            'edited_at' => null,
            'edit_count' => 0,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_sale_change_must_equal_paid_minus_charged(): void
    {
        $this->expectException(PayloadValidationException::class);
        $this->expectExceptionMessage('change');

        EntitySchema::normalize('sales', [
            'id' => '88888888-8888-4888-8888-888888888888',
            'created_at' => '2026-12-04T10:00:00Z',
            'exact_total_centavos' => 4500,
            'charged_centavos' => 4500,
            'paid_centavos' => 5000,
            'change_centavos' => 100,
            'voided' => false,
            'edited_at' => null,
            'edit_count' => 0,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_charged_must_be_positive(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('sales', [
            'id' => '88888888-8888-4888-8888-888888888888',
            'created_at' => '2026-12-04T10:00:00Z',
            'exact_total_centavos' => 4500,
            'charged_centavos' => 0,
            'paid_centavos' => 0,
            'change_centavos' => 0,
            'voided' => false,
            'edited_at' => null,
            'edit_count' => 0,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_payout_reserve_may_be_negative(): void
    {
        $normalized = EntitySchema::normalize('payouts', [
            'id' => '33333333-3333-4333-8333-333333333333',
            'date' => '2026-12-04T10:00:00Z',
            'to_parents_centavos' => 5000,
            'salary_centavos' => 1000,
            'reserve_centavos' => -2500,
            'locked' => true,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);

        $this->assertSame(-2500, $normalized['reserve_centavos']);
    }

    public function test_spoilage_expense_requires_product_grams_and_capital(): void
    {
        $this->expectException(PayloadValidationException::class);
        $this->expectExceptionMessage('Spoilage');

        EntitySchema::normalize('expenses', [
            'id' => '99999999-9999-4999-8999-999999999999',
            'date' => '2026-12-04T10:00:00Z',
            'type' => 'spoilage',
            'amount_centavos' => 3000,
            'note' => null,
            'product_id' => null,
            'grams' => null,
            'capital_per_kg_centavos' => null,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_general_expense_must_not_carry_spoilage_fields(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('expenses', [
            'id' => '99999999-9999-4999-8999-999999999999',
            'date' => '2026-12-04T10:00:00Z',
            'type' => 'transport',
            'amount_centavos' => 3000,
            'note' => null,
            'product_id' => '55555555-5555-4555-8555-555555555555',
            'grams' => 500,
            'capital_per_kg_centavos' => 6000,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_expense_type_is_restricted(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('expenses', [
            'id' => '99999999-9999-4999-8999-999999999999',
            'date' => '2026-12-04T10:00:00Z',
            'type' => 'bribe',
            'amount_centavos' => 3000,
            'note' => null,
            'product_id' => null,
            'grams' => null,
            'capital_per_kg_centavos' => null,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_salary_mode_is_restricted(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('settings', [
            'id' => 'aaaa0000-0000-4000-8000-000000000000',
            'salary_mode' => 'hourly',
            'salary_percent_basis_points' => 3000,
            'fixed_daily_salary_centavos' => 0,
            'updated_at' => '2026-12-04T10:00:00Z',
        ]);
    }

    public function test_zero_gram_sale_item_is_rejected(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('sale_items', [
            'id' => '44444444-4444-4444-8444-444444444444',
            'sale_id' => '77777777-7777-4777-8777-777777777777',
            'product_id' => '55555555-5555-4555-8555-555555555555',
            'product_name_snapshot' => 'Saba',
            'grams' => 0,
            'price_per_kg_centavos' => 9000,
            'capital_per_kg_centavos' => 6000,
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);
    }

    public function test_zero_capital_history_new_value_is_rejected(): void
    {
        $this->expectException(PayloadValidationException::class);

        EntitySchema::normalize('capital_history', [
            'id' => 'bbbb0000-0000-4000-8000-000000000000',
            'product_id' => '55555555-5555-4555-8555-555555555555',
            'old_centavos' => 6000,
            'new_centavos' => 0,
            'changed_at' => '2026-12-04T10:00:00Z',
            'updated_at' => '2026-12-04T10:00:00Z',
        ]);
    }

    // ------------------------------------------------------------------
    // Column mapping: normalized payload -> domain table columns.
    // ------------------------------------------------------------------

    public function test_maps_payload_to_columns_with_db_dates_and_json(): void
    {
        $normalized = EntitySchema::normalize('sale_edits', [
            'id' => '66666666-6666-4666-8666-666666666666',
            'sale_id' => '77777777-7777-4777-8777-777777777777',
            'edited_at' => '2026-12-04T10:00:00.5Z',
            'before_json' => ['a' => 1],
            'after_json' => ['a' => 2],
            'reason' => 'price fix',
        ]);

        $columns = EntitySchema::toColumns('sale_edits', $normalized);

        $this->assertSame('2026-12-04 10:00:00.500000', $columns['edited_at']);
        $this->assertSame('{"a":1}', $columns['before_json']);
        $this->assertSame('{"a":2}', $columns['after_json']);
        $this->assertSame('price fix', $columns['reason']);
        $this->assertArrayNotHasKey('id', $columns);
    }

    public function test_columns_exclude_client_only_keys(): void
    {
        $normalized = EntitySchema::normalize('products', [
            'id' => '11111111-1111-4111-8111-111111111111',
            'name' => 'Saba',
            'default_price_centavos' => 9000,
            'capital_centavos' => 6000,
            'sort_order' => 0,
            'archived' => false,
            'image_hash' => 'abc123',
            'updated_at' => '2026-12-04T10:00:00Z',
            'deleted_at' => null,
        ]);

        $columns = EntitySchema::toColumns('products', $normalized);

        $this->assertSame('2026-12-04 10:00:00.000000', $columns['updated_at']);
        $this->assertSame('abc123', $columns['image_hash']);
        $this->assertArrayNotHasKey('image_mime', $columns);
        $this->assertArrayNotHasKey('image_updated_at', $columns);
    }

    // ------------------------------------------------------------------
    // Reverse mapping: domain row -> client payload (pull + stale records).
    // ------------------------------------------------------------------

    public function test_rebuilds_product_payload_from_row(): void
    {
        $payload = EntitySchema::toPayload('products', (object) [
            'id' => '11111111-1111-4111-8111-111111111111',
            'name' => 'Saba',
            'default_price_centavos' => 9000,
            'capital_centavos' => 6000,
            'sort_order' => 1,
            'archived' => false,
            'image_hash' => 'deadbeef',
            'updated_at' => '2026-12-04 10:00:00.123456',
            'deleted_at' => null,
        ]);

        $this->assertSame([
            'id' => '11111111-1111-4111-8111-111111111111',
            'name' => 'Saba',
            'default_price_centavos' => 9000,
            'capital_centavos' => 6000,
            'sort_order' => 1,
            'archived' => false,
            'image_hash' => 'deadbeef',
            'updated_at' => '2026-12-04T10:00:00.123456Z',
            'deleted_at' => null,
        ], $payload);
    }

    public function test_rebuilds_sale_edit_payload_from_row(): void
    {
        $payload = EntitySchema::toPayload('sale_edits', (object) [
            'id' => '66666666-6666-4666-8666-666666666666',
            'sale_id' => '77777777-7777-4777-8777-777777777777',
            'edited_at' => '2026-12-04 10:00:00.000000',
            'before_json' => '{"a":1}',
            'after_json' => '{"a":2}',
            'reason' => null,
        ]);

        $this->assertSame(
            '2026-12-04T10:00:00.000000Z',
            $payload['edited_at'],
        );
        $this->assertSame(['a' => 1], $payload['before_json']);
        $this->assertSame(['a' => 2], $payload['after_json']);
        $this->assertArrayNotHasKey('updated_at', $payload);
        $this->assertArrayNotHasKey('deleted_at', $payload);
    }

    public function test_payload_matches_push_contract_for_every_entity(): void
    {
        $samples = [
            'products' => [
                'id', 'name', 'default_price_centavos', 'capital_centavos',
                'sort_order', 'archived', 'image_hash', 'updated_at', 'deleted_at',
            ],
            'capital_history' => [
                'id', 'product_id', 'old_centavos', 'new_centavos',
                'changed_at', 'updated_at',
            ],
            'restock_purchases' => [
                'id', 'date', 'amount_centavos', 'note', 'updated_at', 'deleted_at',
            ],
            'stock_batches' => [
                'id', 'product_id', 'date', 'initial_grams', 'remaining_grams',
                'cost_per_kg_centavos', 'total_cost_centavos', 'supplier_note',
                'restock_purchase_id', 'updated_at', 'deleted_at',
            ],
            'sales' => [
                'id', 'created_at', 'exact_total_centavos', 'charged_centavos',
                'paid_centavos', 'change_centavos', 'voided', 'edited_at',
                'edit_count', 'updated_at', 'deleted_at',
            ],
            'sale_items' => [
                'id', 'sale_id', 'product_id', 'product_name_snapshot', 'grams',
                'price_per_kg_centavos', 'capital_per_kg_centavos',
                'updated_at', 'deleted_at',
            ],
            'sale_edits' => [
                'id', 'sale_id', 'edited_at', 'before_json', 'after_json', 'reason',
            ],
            'expenses' => [
                'id', 'date', 'type', 'amount_centavos', 'note', 'product_id',
                'grams', 'capital_per_kg_centavos', 'updated_at', 'deleted_at',
            ],
            'payouts' => [
                'id', 'date', 'to_parents_centavos', 'salary_centavos',
                'reserve_centavos', 'locked', 'updated_at', 'deleted_at',
            ],
            'settings' => [
                'id', 'salary_mode', 'salary_percent_basis_points',
                'fixed_daily_salary_centavos', 'updated_at',
            ],
        ];

        foreach ($samples as $entityType => $expectedKeys) {
            $this->assertSame(
                $expectedKeys,
                array_keys(EntitySchema::fields($entityType)),
                "Payload key contract mismatch for {$entityType}.",
            );
        }
    }

    public function test_date_times_now_db_has_microseconds(): void
    {
        $this->assertMatchesRegularExpression(
            '/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{6}$/',
            DateTimes::nowDb(),
        );
    }
}
