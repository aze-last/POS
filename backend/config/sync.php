<?php

return [

    /*
    |--------------------------------------------------------------------------
    | Sync API Version
    |--------------------------------------------------------------------------
    |
    | Reported by GET /api/v1/health. The Flutter client treats a missing value
    | as "1", but returning it explicitly keeps older clients forward-compatible.
    |
    */

    'api_version' => '1',

    /*
    |--------------------------------------------------------------------------
    | Registration Policy
    |--------------------------------------------------------------------------
    |
    | When this value is non-empty, every new account must present a matching
    | `invite_code`. When it is empty, registration is only open while the
    | users table is empty (first-run setup). Existing installs therefore
    | cannot be joined by strangers even if the server is publicly reachable.
    |
    */

    'registration_invite_code' => env('REGISTRATION_INVITE_CODE', ''),

    /*
    |--------------------------------------------------------------------------
    | Stall Timezone
    |--------------------------------------------------------------------------
    |
    | Locked-day checks need to map UTC timestamps back to the stall's local
    | calendar day. The Flutter app stores local dates and serialises them as
    | UTC, so the server must use the same zone to compare payouts with sales
    | and expenses. Keep this aligned with the phone's timezone.
    |
    */

    'timezone' => env('SYNC_TIMEZONE', 'Asia/Manila'),

    /*
    |--------------------------------------------------------------------------
    | Product Images
    |--------------------------------------------------------------------------
    |
    | Images are stored privately on the `local` disk and streamed only to the
    | authenticated owner. The Flutter client compresses photos before upload;
    | this limit is a safety net, not the primary compression control.
    |
    */

    'product_image_max_kb' => (int) env('SYNC_PRODUCT_IMAGE_MAX_KB', 5120),

    'product_images_path' => 'product-images',

];
