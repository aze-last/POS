<?php

namespace App\Support;

use Carbon\CarbonImmutable;
use DateTimeInterface;

/**
 * UTC datetime helpers for the sync API.
 *
 * The Flutter client sends ISO-8601 UTC timestamps with microsecond precision.
 * MySQL DATETIME(6) and SQLite both accept the "Y-m-d H:i:s.u" representation,
 * so values are bound as strings instead of Carbon objects to stop Laravel's
 * query grammar from truncating microseconds.
 */
final class DateTimes
{
    public static function nowDb(): string
    {
        return self::toDb(now()) ?? now()->format('Y-m-d H:i:s.u');
    }

    public static function toDb(DateTimeInterface|string|null $value): ?string
    {
        if ($value === null || $value === '') {
            return null;
        }

        return CarbonImmutable::parse($value)
            ->utc()
            ->format('Y-m-d H:i:s.u');
    }

    public static function toIso(DateTimeInterface|string|null $value): ?string
    {
        if ($value === null || $value === '') {
            return null;
        }

        return CarbonImmutable::parse($value)
            ->utc()
            ->format('Y-m-d\TH:i:s.u\Z');
    }

    public static function parse(DateTimeInterface|string|null $value): ?CarbonImmutable
    {
        if ($value === null || $value === '') {
            return null;
        }

        return CarbonImmutable::parse($value)->utc();
    }
}
