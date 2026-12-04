<?php

namespace App\Support;

use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

/**
 * Per-install metadata stored in the database.
 *
 * `server_instance_id` identifies this database, not this code checkout. A
 * wiped/re-migrated database intentionally gets a new ID so every phone can
 * detect the replacement and run its relink + re-upload flow.
 */
final class ServerMeta
{
    public const INSTANCE_ID_KEY = 'server_instance_id';

    public static function instanceId(): string
    {
        $existing = DB::table('server_meta')
            ->where('key', self::INSTANCE_ID_KEY)
            ->value('value');

        if (is_string($existing) && $existing !== '') {
            return $existing;
        }

        $id = (string) Str::uuid();

        try {
            DB::table('server_meta')->insert([
                'key' => self::INSTANCE_ID_KEY,
                'value' => $id,
                'created_at' => now(),
                'updated_at' => now(),
            ]);

            return $id;
        } catch (QueryException) {
            // Another request won the insert race. Read its value.
            $value = DB::table('server_meta')
                ->where('key', self::INSTANCE_ID_KEY)
                ->value('value');

            if (is_string($value) && $value !== '') {
                return $value;
            }

            throw new \RuntimeException('Unable to initialise server_instance_id.');
        }
    }
}
