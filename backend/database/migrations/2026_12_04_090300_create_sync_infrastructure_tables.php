<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        // Idempotency ledger: one row per (user, client_mutation_id). The full
        // acknowledgement is stored so a retry after a lost HTTP response gets
        // byte-identical results instead of re-evaluating LWW.
        Schema::create('sync_mutations', function (Blueprint $table) {
            $table->bigIncrements('id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('client_mutation_id');
            $table->string('entity_type', 32);
            $table->uuid('entity_id');
            $table->string('op', 8);
            $table->string('status', 24);
            $table->unsignedBigInteger('server_seq')->nullable();
            $table->json('response');
            $table->timestamp('created_at')->nullable();

            $table->unique(['user_id', 'client_mutation_id']);
            $table->index(['user_id', 'entity_id']);
        });

        // Monotonic per-user change feed consumed by GET /sync/pull. `seq` is a
        // global auto-increment: per-user sequences may contain gaps, which is
        // harmless because clients only compare "greater than since_seq".
        Schema::create('sync_changes', function (Blueprint $table) {
            $table->bigIncrements('seq');
            $table->unsignedBigInteger('user_id');
            $table->string('entity_type', 32);
            $table->uuid('entity_id');
            $table->string('op', 8);
            $table->json('payload');
            $table->dateTime('updated_at', 6);
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('device_id', 64)->nullable();
            $table->timestamp('created_at')->nullable();

            $table->index(['user_id', 'seq']);
            $table->index(['user_id', 'entity_type', 'entity_id']);
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('sync_changes');
        Schema::dropIfExists('sync_mutations');
    }
};
