<?php

namespace App\Sync;

use InvalidArgumentException;

/**
 * Thrown when a pushed mutation payload violates the sync contract.
 *
 * The push endpoint converts this into a `validation_error` acknowledgement
 * instead of failing the whole HTTP request, so one bad row can never poison
 * an entire offline outbox batch.
 */
final class PayloadValidationException extends InvalidArgumentException
{
    //
}
