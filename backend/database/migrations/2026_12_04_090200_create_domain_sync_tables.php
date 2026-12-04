<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

/**
 * Server-side mirror of the Flutter/Drift domain tables.
 *
 * Every row is owned by exactly one user (`user_id`) and keeps the
 * client-generated UUID in `id`. A local auto-increment `row_id` is used as
 * the physical primary key so composite ownership can never be confused.
 *
 * No foreign keys are declared on purpose: an offline-first push may split
 * parent/child rows across two HTTP batches, and soft-deleted rows must remain
 * referenceable. Referential checks live in the sync validator instead.
 */
return new class extends Migration
{
    public function up(): void
    {
        Schema::create('products', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->string('name', 120);
            $table->integer('default_price_centavos');
            $table->integer('capital_centavos');
            $table->integer('sort_order')->default(0);
            $table->boolean('archived')->default(false);
            $table->string('image_hash', 64)->nullable();
            $table->string('image_mime', 32)->nullable();
            $table->dateTime('image_updated_at', 6)->nullable();
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
        });

        Schema::create('capital_history', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->uuid('product_id');
            $table->integer('old_centavos');
            $table->integer('new_centavos');
            $table->dateTime('changed_at', 6);
            $table->dateTime('updated_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'product_id']);
        });

        Schema::create('restock_purchases', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->dateTime('date', 6);
            $table->integer('amount_centavos');
            $table->string('note', 500)->nullable();
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
        });

        Schema::create('stock_batches', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->uuid('product_id');
            $table->dateTime('date', 6);
            $table->integer('initial_grams');
            $table->integer('remaining_grams');
            $table->integer('cost_per_kg_centavos');
            $table->integer('total_cost_centavos');
            $table->string('supplier_note', 500)->nullable();
            $table->uuid('restock_purchase_id')->nullable();
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'product_id']);
        });

        Schema::create('sales', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->dateTime('created_at', 6);
            $table->integer('exact_total_centavos');
            $table->integer('charged_centavos');
            $table->integer('paid_centavos');
            $table->integer('change_centavos');
            $table->boolean('voided')->default(false);
            $table->dateTime('edited_at', 6)->nullable();
            $table->integer('edit_count')->default(0);
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'created_at']);
        });

        Schema::create('sale_items', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->uuid('sale_id');
            $table->uuid('product_id');
            $table->string('product_name_snapshot', 120);
            $table->integer('grams');
            $table->integer('price_per_kg_centavos');
            $table->integer('capital_per_kg_centavos');
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'sale_id']);
        });

        Schema::create('sale_edits', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->uuid('sale_id');
            $table->dateTime('edited_at', 6);
            $table->json('before_json');
            $table->json('after_json');
            $table->string('reason', 255)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'sale_id']);
        });

        Schema::create('expenses', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->dateTime('date', 6);
            $table->string('type', 20);
            $table->integer('amount_centavos');
            $table->string('note', 500)->nullable();
            $table->uuid('product_id')->nullable();
            $table->integer('grams')->nullable();
            $table->integer('capital_per_kg_centavos')->nullable();
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'date']);
        });

        Schema::create('payouts', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->dateTime('date', 6);
            $table->integer('to_parents_centavos');
            $table->integer('salary_centavos');
            $table->integer('reserve_centavos');
            $table->boolean('locked')->default(false);
            $table->dateTime('updated_at', 6)->nullable();
            $table->dateTime('deleted_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
            $table->index(['user_id', 'date']);
        });

        Schema::create('settings', function (Blueprint $table) {
            $table->bigIncrements('row_id');
            $table->unsignedBigInteger('user_id')->index();
            $table->uuid('id');
            $table->string('salary_mode', 16);
            $table->integer('salary_percent_basis_points');
            $table->integer('fixed_daily_salary_centavos');
            $table->dateTime('updated_at', 6)->nullable();
            $table->string('last_device_id', 64)->nullable();
            $table->dateTime('synced_at', 6)->nullable();

            $table->unique(['user_id', 'id']);
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('settings');
        Schema::dropIfExists('payouts');
        Schema::dropIfExists('expenses');
        Schema::dropIfExists('sale_edits');
        Schema::dropIfExists('sale_items');
        Schema::dropIfExists('sales');
        Schema::dropIfExists('stock_batches');
        Schema::dropIfExists('restock_purchases');
        Schema::dropIfExists('capital_history');
        Schema::dropIfExists('products');
    }
};
