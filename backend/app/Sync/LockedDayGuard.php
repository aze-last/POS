<?php

namespace App\Sync;

use App\Support\DateTimes;
use Carbon\CarbonImmutable;
use Illuminate\Support\Facades\DB;

/**
 * Server-side backstop for locked payout days.
 *
 * The Flutter app blocks edit/void/delete on days whose payout is locked,
 * but an offline device can legitimately hold an unpushed change made
 * *before* the lock existed. To never strand that work, a pushed change is
 * only rejected when it would modify a settled record with a timestamp
 * NEWER than the lock itself (i.e. tampering with an already-paid-out day).
 *
 * Brand-new inserts always pass, and `sale_edits` (append-only audit rows)
 * are never blocked: preserving every audit entry outranks the day guard.
 */
final class LockedDayGuard
{
    /**
     * Returns a rejection message when the change must not be applied,
     * or null when the day is not locked (or the change pre-dates the lock).
     *
     * @param  array<string, mixed>  $payload  normalised payload
     */
    public static function rejectionReason(
        int $userId,
        string $entityType,
        array $payload,
        string $recordTsIso,
    ): ?string {
        $dayTimestamp = match ($entityType) {
            'sales' => $payload['created_at'] ?? null,
            'expenses' => $payload['date'] ?? null,
            'sale_items' => self::saleCreatedAt($userId, (string) ($payload['sale_id'] ?? '')),
            default => null,
        };

        if (! is_string($dayTimestamp) || $dayTimestamp === '') {
            return null;
        }

        $lockedPayout = self::lockedPayoutFor($userId, $dayTimestamp);

        if ($lockedPayout === null) {
            return null;
        }

        $recordTs = DateTimes::parse($recordTsIso);
        $lockTs = DateTimes::parse($lockedPayout->updated_at);

        if ($recordTs !== null && $lockTs !== null && $recordTs->gt($lockTs)) {
            return 'This day is paid out. Reopen it first.';
        }

        return null;
    }

    /**
     * The locked payout covering the stall-local calendar day of $timestamp.
     */
    private static function lockedPayoutFor(int $userId, string $timestampIso): ?object
    {
        $timezone = (string) config('sync.timezone', 'Asia/Manila');

        $localDay = CarbonImmutable::parse($timestampIso)
            ->utc()
            ->setTimezone($timezone);

        $startUtc = DateTimes::toDb($localDay->startOfDay()->utc());
        $endUtc = DateTimes::toDb($localDay->startOfDay()->addDay()->utc());

        return DB::table('payouts')
            ->where('user_id', $userId)
            ->where('locked', true)
            ->whereNull('deleted_at')
            ->where('date', '>=', $startUtc)
            ->where('date', '<', $endUtc)
            ->first();
    }

    private static function saleCreatedAt(int $userId, string $saleId): ?string
    {
        if ($saleId === '') {
            return null;
        }

        $createdAt = DB::table('sales')
            ->where('user_id', $userId)
            ->where('id', $saleId)
            ->value('created_at');

        return is_string($createdAt) ? $createdAt : null;
    }
}
