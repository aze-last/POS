<?php

namespace App\Sync;

use App\Support\DateTimes;
use Illuminate\Support\Str;

/**
 * Field-level contract for the ten sync entities.
 *
 * The Flutter client applies pulled payloads with hard casts (`as int`,
 * `as String`), so this schema is intentionally strict: centavos and grams
 * must be JSON integers, timestamps are canonicalised to ISO-8601 UTC with
 * microseconds, and unknown keys are dropped for forward compatibility.
 *
 * The key order per entity mirrors `OutboxWriter` in the client and is part
 * of the wire contract (see tests/Unit/EntitySchemaTest.php).
 */
final class EntitySchema
{
    /**
     * Field types: int | string | bool | date | uuid | json.
     *
     * @var array<string, array<string, array{type: string, nullable: bool, max?: int}>>
     */
    private const FIELDS = [
        'products' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'name' => ['type' => 'string', 'nullable' => false, 'max' => 120],
            'default_price_centavos' => ['type' => 'int', 'nullable' => false],
            'capital_centavos' => ['type' => 'int', 'nullable' => false],
            'sort_order' => ['type' => 'int', 'nullable' => false],
            'archived' => ['type' => 'bool', 'nullable' => false],
            'image_hash' => ['type' => 'string', 'nullable' => true, 'max' => 64],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'capital_history' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'product_id' => ['type' => 'uuid', 'nullable' => false],
            'old_centavos' => ['type' => 'int', 'nullable' => false],
            'new_centavos' => ['type' => 'int', 'nullable' => false],
            'changed_at' => ['type' => 'date', 'nullable' => false],
            'updated_at' => ['type' => 'date', 'nullable' => false],
        ],
        'restock_purchases' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'date' => ['type' => 'date', 'nullable' => false],
            'amount_centavos' => ['type' => 'int', 'nullable' => false],
            'note' => ['type' => 'string', 'nullable' => true, 'max' => 500],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'stock_batches' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'product_id' => ['type' => 'uuid', 'nullable' => false],
            'date' => ['type' => 'date', 'nullable' => false],
            'initial_grams' => ['type' => 'int', 'nullable' => false],
            'remaining_grams' => ['type' => 'int', 'nullable' => false],
            'cost_per_kg_centavos' => ['type' => 'int', 'nullable' => false],
            'total_cost_centavos' => ['type' => 'int', 'nullable' => false],
            'supplier_note' => ['type' => 'string', 'nullable' => true, 'max' => 500],
            'restock_purchase_id' => ['type' => 'uuid', 'nullable' => true],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'sales' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'created_at' => ['type' => 'date', 'nullable' => false],
            'exact_total_centavos' => ['type' => 'int', 'nullable' => false],
            'charged_centavos' => ['type' => 'int', 'nullable' => false],
            'paid_centavos' => ['type' => 'int', 'nullable' => false],
            'change_centavos' => ['type' => 'int', 'nullable' => false],
            'voided' => ['type' => 'bool', 'nullable' => false],
            'edited_at' => ['type' => 'date', 'nullable' => true],
            'edit_count' => ['type' => 'int', 'nullable' => false],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'sale_items' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'sale_id' => ['type' => 'uuid', 'nullable' => false],
            'product_id' => ['type' => 'uuid', 'nullable' => false],
            'product_name_snapshot' => ['type' => 'string', 'nullable' => false, 'max' => 120],
            'grams' => ['type' => 'int', 'nullable' => false],
            'price_per_kg_centavos' => ['type' => 'int', 'nullable' => false],
            'capital_per_kg_centavos' => ['type' => 'int', 'nullable' => false],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'sale_edits' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'sale_id' => ['type' => 'uuid', 'nullable' => false],
            'edited_at' => ['type' => 'date', 'nullable' => false],
            'before_json' => ['type' => 'json', 'nullable' => false],
            'after_json' => ['type' => 'json', 'nullable' => false],
            'reason' => ['type' => 'string', 'nullable' => true, 'max' => 255],
        ],
        'expenses' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'date' => ['type' => 'date', 'nullable' => false],
            'type' => ['type' => 'string', 'nullable' => false, 'max' => 20],
            'amount_centavos' => ['type' => 'int', 'nullable' => false],
            'note' => ['type' => 'string', 'nullable' => true, 'max' => 500],
            'product_id' => ['type' => 'uuid', 'nullable' => true],
            'grams' => ['type' => 'int', 'nullable' => true],
            'capital_per_kg_centavos' => ['type' => 'int', 'nullable' => true],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'payouts' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'date' => ['type' => 'date', 'nullable' => false],
            'to_parents_centavos' => ['type' => 'int', 'nullable' => false],
            'salary_centavos' => ['type' => 'int', 'nullable' => false],
            'reserve_centavos' => ['type' => 'int', 'nullable' => false],
            'locked' => ['type' => 'bool', 'nullable' => false],
            'updated_at' => ['type' => 'date', 'nullable' => false],
            'deleted_at' => ['type' => 'date', 'nullable' => true],
        ],
        'settings' => [
            'id' => ['type' => 'uuid', 'nullable' => false],
            'salary_mode' => ['type' => 'string', 'nullable' => false, 'max' => 16],
            'salary_percent_basis_points' => ['type' => 'int', 'nullable' => false],
            'fixed_daily_salary_centavos' => ['type' => 'int', 'nullable' => false],
            'updated_at' => ['type' => 'date', 'nullable' => false],
        ],
    ];

    /**
     * @return array<string, array{type: string, nullable: bool, max?: int}>
     */
    public static function fields(string $entityType): array
    {
        return self::FIELDS[$entityType]
            ?? throw new PayloadValidationException("Unknown sync entity [{$entityType}].");
    }

    /**
     * Validates and canonicalises a pushed payload.
     *
     * @param  array<string, mixed>  $payload
     * @return array<string, mixed>
     *
     * @throws PayloadValidationException
     */
    public static function normalize(string $entityType, array $payload): array
    {
        $normalized = [];

        foreach (self::fields($entityType) as $name => $spec) {
            $normalized[$name] = self::normalizeField($entityType, $name, $spec, $payload[$name] ?? null);
        }

        self::assertValid($entityType, $normalized);

        return $normalized;
    }

    /**
     * Cross-field business rules mirrored from the client repositories.
     *
     * @param  array<string, mixed>  $normalized
     *
     * @throws PayloadValidationException
     */
    public static function assertValid(string $entityType, array $normalized): void
    {
        match ($entityType) {
            'products' => self::requirePositive($normalized, 'default_price_centavos', 'capital_centavos')
                && self::requireNonNegative($normalized, 'sort_order'),
            'capital_history' => self::requireNonNegative($normalized, 'old_centavos')
                && self::requirePositive($normalized, 'new_centavos'),
            'restock_purchases' => self::requirePositive($normalized, 'amount_centavos'),
            'stock_batches' => self::requirePositive(
                $normalized,
                'initial_grams',
                'cost_per_kg_centavos',
                'total_cost_centavos',
            ) && self::requireNonNegative($normalized, 'remaining_grams'),
            'sales' => self::requirePositive($normalized, 'exact_total_centavos', 'charged_centavos')
                && self::requireNonNegative($normalized, 'edit_count')
                && self::assertSaleArithmetic($normalized),
            'sale_items' => self::requirePositive(
                $normalized,
                'grams',
                'price_per_kg_centavos',
                'capital_per_kg_centavos',
            ),
            'expenses' => self::requirePositive($normalized, 'amount_centavos')
                && self::assertExpenseShape($normalized),
            'payouts' => self::requireNonNegative($normalized, 'to_parents_centavos', 'salary_centavos'),
            'settings' => self::requireNonNegative(
                $normalized,
                'salary_percent_basis_points',
                'fixed_daily_salary_centavos',
            ) && self::assertInList($normalized, 'salary_mode', ['percent', 'fixed']),
            default => null,
        };
    }

    /**
     * Domain table row -> canonical client payload (pull feed and
     * `conflict_stale` server records).
     *
     * @param  object|array<string, mixed>  $row
     * @return array<string, mixed>
     */
    public static function toPayload(string $entityType, object|array $row): array
    {
        $get = is_object($row)
            ? fn (string $key): mixed => $row->{$key} ?? null
            : fn (string $key): mixed => $row[$key] ?? null;

        $payload = [];

        foreach (self::fields($entityType) as $name => $spec) {
            $value = $get($name);

            $payload[$name] = match ($spec['type']) {
                'date' => $value === null ? null : DateTimes::toIso($value),
                'int' => $value === null ? null : (int) $value,
                'bool' => $value === null ? null : (bool) $value,
                'json' => is_string($value) ? (json_decode($value, true) ?? $value) : $value,
                default => $value === null ? null : (string) $value,
            };
        }

        return $payload;
    }

    /**
     * Canonical payload -> domain table columns (without ownership and audit
     * columns: `user_id`, `id`, `last_device_id`, `synced_at`).
     *
     * @param  array<string, mixed>  $normalized
     * @return array<string, mixed>
     */
    public static function toColumns(string $entityType, array $normalized): array
    {
        $columns = [];

        foreach (self::fields($entityType) as $name => $spec) {
            if ($name === 'id') {
                continue;
            }

            $value = $normalized[$name];

            $columns[$name] = match ($spec['type']) {
                'date' => $value === null ? null : DateTimes::toDb($value),
                'json' => is_array($value) ? json_encode($value) : $value,
                default => $value,
            };
        }

        return $columns;
    }

    /**
     * @param  array<string, mixed>  $payload
     *
     * @throws PayloadValidationException
     */
    private static function normalizeField(string $entityType, string $name, array $spec, mixed $value): mixed
    {
        if ($value === null) {
            if ($spec['nullable']) {
                return null;
            }

            throw new PayloadValidationException("[{$entityType}].{$name} is required.");
        }

        return match ($spec['type']) {
            'int' => self::normalizeInt($entityType, $name, $value),
            'bool' => self::normalizeBool($entityType, $name, $value),
            'string' => self::normalizeString($entityType, $name, $spec, $value),
            'date' => self::normalizeDate($entityType, $name, $value),
            'uuid' => self::normalizeUuid($entityType, $name, $value),
            'json' => self::normalizeJson($entityType, $name, $value),
        };
    }

    private static function normalizeInt(string $entityType, string $name, mixed $value): int
    {
        if (! is_int($value)) {
            throw new PayloadValidationException("[{$entityType}].{$name} must be an integer.");
        }

        return $value;
    }

    private static function normalizeBool(string $entityType, string $name, mixed $value): bool
    {
        if (! is_bool($value)) {
            throw new PayloadValidationException("[{$entityType}].{$name} must be a boolean.");
        }

        return $value;
    }

    /**
     * @param  array{max?: int}  $spec
     */
    private static function normalizeString(string $entityType, string $name, array $spec, mixed $value): string
    {
        if (! is_string($value)) {
            throw new PayloadValidationException("[{$entityType}].{$name} must be a string.");
        }

        $trimmed = trim($value);

        if (isset($spec['max']) && Str::length($trimmed) > $spec['max']) {
            throw new PayloadValidationException(
                "[{$entityType}].{$name} may not be longer than {$spec['max']} characters.",
            );
        }

        return $trimmed;
    }

    private static function normalizeDate(string $entityType, string $name, mixed $value): string
    {
        if (! is_string($value)) {
            throw new PayloadValidationException("[{$entityType}].{$name} must be an ISO-8601 date string.");
        }

        // Strict ISO-8601 shape check: the client always serialises UTC
        // timestamps, and Carbon's natural-language parsing ("yesterday
        // noon") must never accept arbitrary prose as a business date.
        $isoPattern = '/^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:?\d{2})?)?$/';

        if (preg_match($isoPattern, $value) !== 1) {
            throw new PayloadValidationException("[{$entityType}].{$name} is not a valid ISO-8601 date.");
        }

        try {
            return DateTimes::toIso($value)
                ?? throw new PayloadValidationException("[{$entityType}].{$name} is not a valid date.");
        } catch (\Throwable) {
            throw new PayloadValidationException("[{$entityType}].{$name} is not a valid date.");
        }
    }

    private static function normalizeUuid(string $entityType, string $name, mixed $value): string
    {
        if (! is_string($value) || ! Str::isUuid($value)) {
            throw new PayloadValidationException("[{$entityType}].{$name} must be a UUID.");
        }

        return $value;
    }

    private static function normalizeJson(string $entityType, string $name, mixed $value): mixed
    {
        if (is_array($value) || is_string($value)) {
            return $value;
        }

        throw new PayloadValidationException("[{$entityType}].{$name} must be JSON object/array or string.");
    }

    /**
     * @param  array<string, mixed>  $row
     * @param  list<string>  $names
     */
    private static function requirePositive(array $row, string ...$names): bool
    {
        foreach ($names as $name) {
            if (($row[$name] ?? null) <= 0) {
                throw new PayloadValidationException("[{$name}] must be greater than 0.");
            }
        }

        return true;
    }

    /**
     * @param  array<string, mixed>  $row
     * @param  list<string>  $names
     */
    private static function requireNonNegative(array $row, string ...$names): bool
    {
        foreach ($names as $name) {
            if (($row[$name] ?? null) < 0) {
                throw new PayloadValidationException("[{$name}] must not be negative.");
            }
        }

        return true;
    }

    /**
     * @param  array<string, mixed>  $row
     */
    private static function assertSaleArithmetic(array $row): bool
    {
        if ($row['paid_centavos'] < $row['charged_centavos']) {
            throw new PayloadValidationException(
                '[paid_centavos] must be greater than or equal to [charged_centavos].',
            );
        }

        if ($row['change_centavos'] !== $row['paid_centavos'] - $row['charged_centavos']) {
            throw new PayloadValidationException(
                '[change_centavos] must equal paid_centavos minus charged_centavos.',
            );
        }

        return true;
    }

    /**
     * @param  array<string, mixed>  $row
     * @param  list<string>  $allowed
     */
    private static function assertInList(array $row, string $name, array $allowed): bool
    {
        if (! in_array($row[$name] ?? null, $allowed, true)) {
            throw new PayloadValidationException(
                '['.$name.'] must be one of: '.implode(', ', $allowed).'.',
            );
        }

        return true;
    }

    /**
     * @param  array<string, mixed>  $row
     */
    private static function assertExpenseShape(array $row): bool
    {
        if (! in_array($row['type'], ['transport', 'spoilage', 'other'], true)) {
            throw new PayloadValidationException(
                '[type] must be one of: transport, spoilage, other.',
            );
        }

        if ($row['type'] === 'spoilage') {
            if ($row['product_id'] === null || $row['grams'] === null || $row['capital_per_kg_centavos'] === null) {
                throw new PayloadValidationException(
                    'Spoilage expenses require product_id, grams and capital_per_kg_centavos.',
                );
            }

            if ($row['grams'] <= 0 || $row['capital_per_kg_centavos'] <= 0) {
                throw new PayloadValidationException(
                    'Spoilage grams and capital_per_kg_centavos must be greater than 0.',
                );
            }

            return true;
        }

        if ($row['product_id'] !== null || $row['grams'] !== null || $row['capital_per_kg_centavos'] !== null) {
            throw new PayloadValidationException(
                'Only spoilage expenses may carry product_id, grams or capital_per_kg_centavos.',
            );
        }

        return true;
    }
}
