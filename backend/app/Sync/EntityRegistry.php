<?php

namespace App\Sync;

use InvalidArgumentException;

/**
 * The ten syncable entities, mirroring the Flutter client's OutboxWriter.
 *
 * Entity type strings are part of the wire contract and must never be renamed
 * without a client release that understands the new name.
 */
final class EntityRegistry
{
    /** @var array<string, string> */
    public const TABLES = [
        'products' => 'products',
        'capital_history' => 'capital_history',
        'restock_purchases' => 'restock_purchases',
        'stock_batches' => 'stock_batches',
        'sales' => 'sales',
        'sale_items' => 'sale_items',
        'sale_edits' => 'sale_edits',
        'expenses' => 'expenses',
        'payouts' => 'payouts',
        'settings' => 'settings',
    ];

    /**
     * Immutable ledgers merged by union. They are insert-only and never
     * overwritten or deleted, even if a later mutation reuses the UUID.
     *
     * @var list<string>
     */
    public const APPEND_ONLY = [
        'sale_edits',
        'capital_history',
    ];

    /**
     * Tables without a soft-delete tombstone column.
     *
     * @var list<string>
     */
    public const WITHOUT_DELETED_AT = [
        'sale_edits',
        'capital_history',
        'settings',
    ];

    public static function exists(string $entityType): bool
    {
        return isset(self::TABLES[$entityType]);
    }

    public static function table(string $entityType): string
    {
        return self::TABLES[$entityType]
            ?? throw new InvalidArgumentException("Unknown sync entity [{$entityType}].");
    }

    public static function isAppendOnly(string $entityType): bool
    {
        return in_array($entityType, self::APPEND_ONLY, true);
    }

    public static function hasDeletedAt(string $entityType): bool
    {
        return ! in_array($entityType, self::WITHOUT_DELETED_AT, true);
    }
}
