<?php

namespace App\Http\Requests;

use Illuminate\Foundation\Http\FormRequest;

/**
 * Envelope validation only. Individual mutation shells are validated inside
 * SyncPushService and answered with per-mutation `validation_error` acks so
 * one malformed row can never poison the whole batch.
 */
class PushSyncRequest extends FormRequest
{
    /**
     * @return array<string, list<mixed>>
     */
    public function rules(): array
    {
        return [
            'device_id' => ['required', 'string', 'max:64'],
            // The client omits the key entirely when it has no stored id.
            'server_instance_id' => ['nullable', 'string', 'max:64'],
            'mutations' => ['required', 'array', 'max:200'],
        ];
    }
}
