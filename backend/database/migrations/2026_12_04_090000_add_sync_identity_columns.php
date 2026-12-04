<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('users', function (Blueprint $table) {
            // Public, stable identifier used by the Flutter client. The numeric
            // primary key never leaves the server.
            $table->uuid('uuid')->unique();
        });

        Schema::table('personal_access_tokens', function (Blueprint $table) {
            // Sanctum tokens are scoped to the device that created them so a
            // lost phone can be revoked without signing out every device.
            $table->string('device_id', 64)->nullable()->index();
        });
    }

    public function down(): void
    {
        Schema::table('personal_access_tokens', function (Blueprint $table) {
            $table->dropColumn('device_id');
        });

        Schema::table('users', function (Blueprint $table) {
            $table->dropUnique(['uuid']);
            $table->dropColumn('uuid');
        });
    }
};
