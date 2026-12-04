<?php

namespace App\Http\Requests;

use Illuminate\Foundation\Http\FormRequest;

class UploadProductImageRequest extends FormRequest
{
    /**
     * @return array<string, list<mixed>>
     */
    public function rules(): array
    {
        return [
            'image_hash' => [
                'required',
                'string',
                'size:64',
                'regex:/^[a-f0-9]{64}$/i',
            ],
            // The Flutter client compresses to JPEG before upload; the size
            // limit is a server-side safety net, not the primary control.
            'image' => [
                'required',
                'file',
                'mimes:jpg,jpeg',
                'max:'.(int) config('sync.product_image_max_kb', 5120),
            ],
        ];
    }
}
