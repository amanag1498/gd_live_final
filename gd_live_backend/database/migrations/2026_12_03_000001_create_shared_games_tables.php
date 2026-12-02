<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::create('shared_game_accounts', function (Blueprint $table) {
            $table->string('game', 32)->primary();
            $table->boolean('paused')->default(true);
            $table->json('rates');
            $table->bigInteger('treasury')->default(0);
            $table->bigInteger('commission')->default(0);
            $table->unsignedBigInteger('version')->default(0);
        });

        foreach (['teen_patti', 'seven_up_down'] as $game) {
            DB::table('shared_game_accounts')->insert([
                'game' => $game, 'rates' => json_encode(['gd_live' => 10_000, 'talkieo' => 1_000]),
            ]);
        }

        Schema::create('shared_game_rounds', function (Blueprint $table) {
            $table->id();
            $table->string('game', 32)->index();
            $table->string('round_key', 64)->unique();
            $table->string('status', 16);
            $table->unsignedBigInteger('starts');
            $table->unsignedBigInteger('locks');
            $table->unsignedBigInteger('ends');
            $table->unsignedBigInteger('display_until');
            $table->json('rules');
            $table->json('totals');
            $table->unsignedInteger('bet_count')->default(0);
            $table->unsignedInteger('participant_count')->default(0);
            $table->json('result')->nullable();
        });

        Schema::create('shared_game_receipts', function (Blueprint $table) {
            $table->id();
            $table->string('game', 32);
            $table->string('app', 16);
            $table->unsignedBigInteger('local_bet_id');
            $table->string('round_key', 64)->index();
            $table->string('pot', 8);
            $table->string('participant', 64);
            $table->unsignedBigInteger('amount');
            $table->unsignedBigInteger('stake')->default(0);
            $table->unsignedBigInteger('commission')->default(0);
            $table->string('status', 16);
            $table->unsignedBigInteger('payout')->default(0);
            $table->unique(['game', 'app', 'local_bet_id'], 'shared_game_app_bet');
            $table->index(['round_key', 'participant'], 'shared_game_round_participant');
        });

        Schema::create('shared_game_ledger', function (Blueprint $table) {
            $table->id();
            $table->string('game', 32)->index();
            $table->string('event', 24);
            $table->string('reference', 100);
            $table->bigInteger('treasury_delta');
            $table->bigInteger('commission_delta');
            $table->json('details')->nullable();
            $table->timestamp('created_at');
            $table->unique(['game', 'event', 'reference'], 'shared_game_ledger_event');
        });

        Schema::create('shared_game_app_states', function (Blueprint $table) {
            $table->string('game', 32);
            $table->string('app', 16);
            $table->string('round_key', 64)->nullable();
            $table->unsignedBigInteger('pending');
            $table->timestamp('seen_at');
            $table->primary(['game', 'app']);
        });

        Schema::create('shared_game_local_bets', function (Blueprint $table) {
            $table->id();
            $table->string('game', 32);
            $table->unsignedBigInteger('bet_id');
            $table->unsignedBigInteger('user_id');
            $table->string('request_key', 120)->nullable();
            $table->string('status', 16)->default('pending');
            $table->timestamps();
            $table->unique(['game', 'bet_id']);
            $table->unique(['game', 'user_id', 'request_key'], 'shared_game_local_request');
            $table->index(['game', 'status', 'id'], 'shared_game_local_pending');
        });

        Schema::create('shared_game_local_states', function (Blueprint $table) {
            $table->string('game', 32)->primary();
            $table->unsignedBigInteger('version');
            $table->json('snapshot');
            $table->string('notified_round', 64)->nullable();
            $table->timestamp('synced_at');
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('shared_game_local_states');
        Schema::dropIfExists('shared_game_local_bets');
        Schema::dropIfExists('shared_game_app_states');
        Schema::dropIfExists('shared_game_ledger');
        Schema::dropIfExists('shared_game_receipts');
        Schema::dropIfExists('shared_game_rounds');
        Schema::dropIfExists('shared_game_accounts');
    }
};
