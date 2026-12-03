<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\SharedGames\Connection;
use App\Services\SharedGames\Engine;
use App\Services\SharedGames\Game;
use App\Services\SharedGames\LocalGames;
use App\Services\WalletService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Redis;
use RuntimeException;
use Symfony\Component\HttpKernel\Exception\HttpException;
use Spatie\Permission\Models\Role;
use Tests\TestCase;

class SharedGamesTest extends TestCase
{
    use RefreshDatabase;

    public function test_normalized_stakes_and_rates_are_versioned_between_rounds(): void
    {
        $game = Game::TeenPatti;
        $engine = app(Engine::class);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 1000], false, 1, ['treasury' => 500_000_000, 'commission' => 0]);
        $engine->tick($game);
        $round = $engine->status($game, 'gd_live', [])['round'];
        $this->travel(2)->seconds();
        $one = ['local_bet_id' => 1, 'round_key' => $round['round_key'], 'pot' => 'A', 'amount' => 50, 'participant' => str_repeat('a', 64)];
        $two = [...$one, 'pot' => 'B', 'amount' => 500, 'participant' => str_repeat('b', 64)];
        $engine->submit($game, 'gd_live', $one);
        $engine->submit($game, 'gd_live', $one);
        $engine->submit($game, 'talkieo', $two);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 2000], false, 1);

        $status = $engine->status($game, 'talkieo', [1]);
        $this->assertSame(['A' => 50_000_000, 'B' => 50_000_000, 'C' => 0], $status['round']['totals']);
        $this->assertSame(2_500_000, $status['receipts'][0]['commission']);
        $this->assertSame(5_000_000, (int) $engine->account($game)->commission);
        $this->assertSame(1_000, $status['round']['rules']['rates']['talkieo']);

        $this->travel(2)->minutes();
        $engine->tick($game);
        $gdResult = $engine->status($game, 'gd_live', [])['round']['result'];
        $this->assertSame($gdResult, $engine->status($game, 'talkieo', [])['round']['result']);
        $this->travel(2)->minutes();
        $engine->tick($game);
        $this->assertSame(2_000, $engine->status($game, 'talkieo', [])['round']['rules']['rates']['talkieo']);
        $this->assertNotSame('rejected', $engine->submit($game, 'talkieo', $two)['status']);
    }

    public function test_local_wallet_settles_once_and_replays_the_original_request_after_rollover(): void
    {
        $game = Game::Lucky7;
        config([
            'shared_games.host' => true, 'shared_games.enabled.seven_up_down' => true,
            'games.seven_up_down.winning_strategy_mode' => 'highest_bet', 'games.seven_up_down.multiplier_seven' => 4,
        ]);
        Redis::shouldReceive('publish')->once()->andThrow(new RuntimeException('Redis unavailable after payout'));
        $engine = app(Engine::class);
        $local = app(LocalGames::class);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 1000], false, 1, ['treasury' => 500_000_000, 'commission' => 0]);
        $engine->tick($game);
        $local->sync($game);
        $user = User::factory()->create();
        $wallet = WalletService::getOrCreate($user);
        $wallet->update(['balance' => 100]);
        $settings = ['min_bet' => 10, 'max_bet' => 5000];

        $this->travel(2)->seconds();
        $first = $local->placeBet($game, $user, 'SEVEN', 50, 'same-tap', $settings);
        $this->assertSame(50, (int) $wallet->fresh()->balance);
        $this->travel(30)->seconds();
        $engine->tick($game);
        $local->sync($game);
        $local->sync($game);
        $this->assertSame(250, (int) $wallet->fresh()->balance);
        $result = $local->snapshot($game, $settings, $user);
        $this->assertSame(7, $result['round']['dice_total']);
        $this->assertSame($result['round']['round_key'], $result['shared_wallet_round']);
        $this->assertGreaterThan(0, $result['shared_wallet_revision']);

        $this->travel(20)->seconds();
        $engine->tick($game);
        $local->sync($game);
        $retry = $local->placeBet($game, $user, 'SEVEN', 50, 'same-tap', $settings);
        $this->assertTrue($retry['already_processed']);
        $this->assertSame($first['bet']['id'], $retry['bet']['id']);
        $this->assertSame(1, $game->payoutModel()::count());
        $this->assertSame(250, (int) $wallet->fresh()->balance);
    }

    public function test_host_rejection_after_a_local_snapshot_refunds_once(): void
    {
        $game = Game::TeenPatti;
        $engine = app(Engine::class);
        $local = app(LocalGames::class);
        $rates = ['gd_live' => 10000, 'talkieo' => 1000];
        $engine->configure($game, $rates, false, 1);
        $engine->tick($game);
        $local->sync($game);
        $user = User::factory()->create();
        $wallet = WalletService::getOrCreate($user);
        $wallet->update(['balance' => 100]);
        $this->travel(2)->seconds();
        $engine->configure($game, $rates, true, 1);

        for ($attempt = 0; $attempt < 2; $attempt++) {
            try {
                $local->placeBet($game, $user, 'A', 50, 'rejected-tap', ['min_bet' => 10, 'max_bet' => 5000]);
                $this->fail('Expected a rejected bet.');
            } catch (HttpException $error) {
                $this->assertSame(409, $error->getStatusCode());
            }
        }
        $this->assertSame(100, (int) $wallet->fresh()->balance);
        $this->assertSame(1, $game->betModel()::count());
        $this->assertSame(0, (int) $engine->account($game)->commission);
        $this->assertSame(0, (int) $user->fresh()->lifetime_spend_coins);
    }

    public function test_unfunded_round_refunds_stake_and_reverses_commission(): void
    {
        $game = Game::TeenPatti;
        config(['shared_games.host' => true, 'games.teen_patti.winning_strategy_mode' => 'highest_bet']);
        Redis::shouldReceive('publish')->once()->andReturn(1);
        $engine = app(Engine::class);
        $local = app(LocalGames::class);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 1000], false, 1, ['treasury' => 0, 'commission' => 0]);
        $engine->tick($game);
        $local->sync($game);
        $user = User::factory()->create();
        $wallet = WalletService::getOrCreate($user);
        $wallet->update(['balance' => 100]);
        $settings = ['min_bet' => 10, 'max_bet' => 5000];
        $this->travel(2)->seconds();
        $bet = $local->placeBet($game, $user, 'A', 50, 'underfunded', $settings);
        $this->assertSame(50, (int) $wallet->fresh()->balance);

        $this->travel(90)->seconds();
        $engine->tick($game);
        $local->sync($game);
        $local->sync($game);
        $this->assertSame(100, (int) $wallet->fresh()->balance);
        $this->assertSame('refunded', $game->betModel()::findOrFail($bet['bet']['id'])->status);
        $this->assertSame('cancelled', $local->snapshot($game, $settings, $user)['round']['status']);
        $this->assertSame(0, (int) $engine->account($game)->treasury);
        $this->assertSame(0, (int) $engine->account($game)->commission);
    }

    public function test_pending_bet_blocks_a_new_tap_and_keeps_the_original_request_id(): void
    {
        $game = Game::TeenPatti;
        $engine = app(Engine::class);
        $connection = new class($engine) extends Connection
        {
            private bool $dropReply = true;

            public function submit(Game $game, array $bet): array
            {
                $receipt = parent::submit($game, $bet);
                if ($this->dropReply) {
                    $this->dropReply = false;
                    throw new RuntimeException('Lost response after accepted bet');
                }
                return $receipt;
            }
        };
        $local = new LocalGames($connection);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 1000], false, 1);
        $engine->tick($game);
        $local->sync($game);
        $this->travel(2)->seconds();
        $user = User::factory()->create();
        $wallet = WalletService::getOrCreate($user);
        $wallet->update(['balance' => 100]);
        $settings = ['min_bet' => 10, 'max_bet' => 5000];
        foreach (['0' => 503, 'another-tap' => 409] as $key => $expected) {
            try {
                $local->placeBet($game, $user, 'A', 50, (string) $key, $settings);
                $this->fail('Expected a pending bet response.');
            } catch (HttpException $error) {
                $this->assertSame($expected, $error->getStatusCode());
            }
        }
        $this->assertSame(50, (int) $wallet->fresh()->balance);
        $this->assertSame(0, (int) $user->fresh()->lifetime_spend_coins);
        $local->sync($game);
        $retry = $local->placeBet($game, $user, 'A', 50, '0', $settings);
        $this->assertTrue($retry['already_processed']);
        $this->assertSame(0, (int) $user->fresh()->lifetime_spend_coins);
        $this->assertSame(1, $game->betModel()::count());
    }

    public function test_losing_bet_refund_recovers_after_host_commit_and_preserves_the_original_result(): void
    {
        $game = Game::TeenPatti;
        config(['games.teen_patti.winning_strategy_mode' => 'highest_bet']);
        Redis::shouldReceive('publish')->once()->andReturn(1);
        $engine = app(Engine::class);
        $connection = new class($engine) extends Connection
        {
            private bool $dropReply = true;

            public function refund(Game $game, array $request): array
            {
                $result = parent::refund($game, $request);
                if ($this->dropReply) {
                    $this->dropReply = false;
                    throw new RuntimeException('Lost response after upstream refund');
                }
                return $result;
            }
        };
        $local = new LocalGames($connection);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 1000], false, 7, ['treasury' => 500_000_000, 'commission' => 0]);
        $engine->tick($game);
        $local->sync($game);
        $this->travel(2)->seconds();
        $user = User::factory()->create();
        $wallet = WalletService::getOrCreate($user);
        $wallet->update(['balance' => 200]);
        $settings = ['min_bet' => 10, 'max_bet' => 5000];
        $won = $local->placeBet($game, $user, 'A', 100, 'win', $settings);
        $lost = $local->placeBet($game, $user, 'B', 50, 'lose', $settings);
        $this->travel(90)->seconds();
        $engine->tick($game);
        $local->sync($game);
        $balance = (int) $wallet->fresh()->balance;
        $result = $engine->status($game, 'gd_live', [])['round']['result'];
        $bet = $game->betModel()::findOrFail($lost['bet']['id']);
        try {
            $local->refund($game, $bet, 'Operator correction', 7);
            $this->fail('Expected a pending refund response.');
        } catch (HttpException $error) {
            $this->assertSame(503, $error->getStatusCode());
        }
        $this->assertSame($balance, (int) $wallet->fresh()->balance);
        $local->sync($game);
        $local->sync($game);
        $this->assertSame('refunded', $local->refund($game, $bet, null, 7)->status);
        $this->assertSame($balance + 50, (int) $wallet->fresh()->balance);
        $this->assertSame($result, $engine->status($game, 'gd_live', [])['round']['result']);
        $this->assertDatabaseCount('teen_patti_payouts', 1);
        $entry = DB::table('shared_game_ledger')->where('event', 'refund')->sole();
        $this->assertSame(7, json_decode($entry->details, true)['actor_id']);
        $denied = $engine->refund($game, 'gd_live', ['local_bet_id' => $won['bet']['id'], 'round_key' => $bet->meta['round_key']]);
        $this->assertArrayHasKey('denied', $denied);
    }

    public function test_shared_mode_cannot_fall_back_after_a_round_and_rejects_an_older_engine_restore(): void
    {
        $game = Game::TeenPatti;
        $engine = app(Engine::class);
        $local = app(LocalGames::class);
        $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 1000], false, 1);
        $engine->tick($game);
        $local->sync($game);
        config(['shared_games.enabled.teen_patti' => false]);
        $this->assertTrue($game->shared());

        $round = $engine->status($game, 'gd_live', [])['round'];
        try {
            $engine->submit($game, 'gd_live', [
                'local_bet_id' => 1, 'round_key' => $round['round_key'], 'pot' => 'A', 'amount' => 50,
                'participant' => str_repeat('a', 64), 'min_version' => $engine->account($game)->version + 1,
            ]);
            $this->fail('Expected a transient error from the restored host.');
        } catch (HttpException $error) {
            $this->assertSame(503, $error->getStatusCode());
        }
        $this->assertDatabaseCount('shared_game_receipts', 0);
    }

    public function test_talkieo_api_credentials_derive_app_identity(): void
    {
        config(['shared_games.host' => true, 'shared_games.token' => str_repeat('a', 32)]);
        $url = '/api/internal/shared-games/teen_patti/status';
        $this->postJson($url, ['ids' => []])->assertForbidden();
        $this->withToken(str_repeat('a', 32))->postJson($url, ['ids' => []])->assertOk()->assertJsonPath('data.paused', true);
    }

    public function test_gd_admin_configures_both_games_and_records_opening_balances(): void
    {
        config(['shared_games.host' => true]);
        $admin = User::factory()->create();
        $admin->assignRole(Role::findOrCreate('admin', 'web'));
        $this->actingAs($admin)->get(route('admin.games.shared.index'))
            ->assertOk()->assertSee('Teen Patti')->assertSee('Lucky 7');
        $this->post(route('admin.games.shared.update', ['game' => 'teen_patti']), [
            'gd_live' => '1', 'talkieo' => '0.125', 'paused' => '1',
            'opening_treasury' => '80.125', 'opening_commission' => '4.5',
        ])->assertSessionHasNoErrors()->assertRedirect(route('admin.games.shared.index'));
        $account = app(Engine::class)->account(Game::TeenPatti);
        $this->assertSame(80_125_000, (int) $account->treasury);
        $this->assertSame(4_500_000, (int) $account->commission);
        $this->assertSame(1250, json_decode($account->rates, true)['talkieo']);

        config(['shared_games.enabled.teen_patti' => true]);
        $open = ['gd_live' => '1', 'talkieo' => '0.125', 'paused' => '0'];
        $this->post(route('admin.games.shared.update', ['game' => 'teen_patti']), $open)
            ->assertSessionHasErrorsIn('teen_patti', 'paused');
        $engine = app(Engine::class);
        $engine->acknowledge(Game::TeenPatti, 'gd_live', null, 0);
        $engine->acknowledge(Game::TeenPatti, 'talkieo', null, 0);
        $this->post(route('admin.games.shared.update', ['game' => 'teen_patti']), $open)->assertSessionHasNoErrors();
        $this->assertFalse((bool) $engine->account(Game::TeenPatti)->paused);
    }

    public function test_shared_navigation_preserves_both_existing_game_ledgers(): void
    {
        config(['shared_games.host' => true, 'shared_games.enabled.teen_patti' => true, 'shared_games.enabled.seven_up_down' => true]);
        $admin = User::factory()->create();
        $admin->assignRole(Role::findOrCreate('admin', 'web'));
        $engine = app(Engine::class);
        $local = app(LocalGames::class);

        foreach (['teen-patti' => Game::TeenPatti, 'seven-up-down' => Game::Lucky7] as $route => $game) {
            $legacyAccount = DB::table($game->value.'_financial_accounts')->where('game_key', $game->value)->first();
            DB::table($game->value.'_financial_ledger_entries')->insert([
                $game->value.'_financial_account_id' => $legacyAccount->id,
                'event_key' => 'previous-audit', 'event_type' => 'bet_allocation',
                'treasury_delta_coins' => 19875, 'commission_delta_coins' => 25,
                'treasury_balance_after_coins' => 19875, 'commission_balance_after_coins' => 25,
                'occurred_at' => now(),
            ]);
            $engine->configure($game, ['gd_live' => 10000, 'talkieo' => 2000], false, $admin->id);
            $engine->tick($game);
            $local->sync($game);

            $this->actingAs($admin)->get(route('admin.games.'.$route.'.dashboard'))->assertOk()
                ->assertSee('Previous GD Live treasury and commission entries in GD Live coins.')
                ->assertSee('19,875')
                ->assertDontSee(route('admin.games.'.$route.'.tick'));
        }

        $gamesMenu = collect(\App\Support\PanelNavigation::admin())->firstWhere('title', 'Games');
        $this->assertContains('admin.games.shared.index', array_column($gamesMenu['items'], 'route'));
        $this->get(route('admin.games.shared.index'))->assertOk()
            ->assertSee('Teen Patti GD Live ledger')->assertSee('Lucky 7 GD Live ledger');
    }

    public function test_admin_treasury_adjustments_are_audited_and_replays_do_not_change_the_balance(): void
    {
        config(['shared_games.host' => true]);
        $game = Game::Lucky7;
        $engine = app(Engine::class);
        $admin = User::factory()->create();
        $url = route('admin.games.shared.treasury', ['game' => $game->value]);
        $addition = [
            'treasury_action' => 'add', 'treasury_amount' => '25.125', 'treasury_reason' => 'Reserve top-up',
            'treasury_reference' => (string) \Illuminate\Support\Str::uuid(),
        ];

        $this->actingAs(User::factory()->create())->post($url, $addition)->assertForbidden();
        $admin->assignRole(Role::findOrCreate('admin', 'web'));
        $this->actingAs($admin)->post($url, $addition)->assertSessionHasErrorsIn('seven_up_down_treasury', 'treasury_amount');
        $engine->configure($game, ['gd_live' => 10_000, 'talkieo' => 2_000], true, $admin->id, ['treasury' => 100_000_000, 'commission' => 3_000_000]);

        $this->post($url, $addition)->assertSessionHasNoErrors();
        $this->post($url, $addition)->assertSessionHas('shared_game_notice', 'Lucky 7 treasury adjustment was already applied.');
        $this->post($url, [...$addition, 'treasury_amount' => '99'])
            ->assertSessionHasErrorsIn('seven_up_down_treasury', 'treasury_amount');
        $withdrawal = [
            'treasury_action' => 'withdraw', 'treasury_amount' => '15.000001', 'treasury_reason' => 'Reserve transferred',
            'treasury_reference' => (string) \Illuminate\Support\Str::uuid(),
        ];
        $this->post($url, [...$withdrawal, 'treasury_amount' => '200'])->assertSessionHasErrorsIn('seven_up_down_treasury', 'treasury_amount');
        $this->post($url, $withdrawal)->assertSessionHasNoErrors();

        $account = $engine->account($game);
        $this->assertSame(110_124_999, (int) $account->treasury);
        $this->assertSame(3_000_000, (int) $account->commission);
        $audit = DB::table('shared_game_ledger')->where('event', 'treasury_adjustment')->orderBy('id')->get();
        $this->assertCount(2, $audit);
        $this->assertSame([
            'admin_id' => $admin->id, 'reason' => 'Reserve transferred', 'treasury_before' => 125_125_000, 'treasury_after' => 110_124_999,
        ], json_decode($audit[1]->details, true));
        $this->get(route('admin.games.shared.index'))->assertOk()->assertSee('Funds withdrawn')->assertSee('Reserve transferred');
    }

    public function test_treasury_withdrawal_cannot_remove_funds_reserved_by_an_open_round(): void
    {
        config(['games.teen_patti.payout_multiplier' => 3]);
        $game = Game::TeenPatti;
        $engine = app(Engine::class);
        $engine->configure($game, ['gd_live' => 10_000, 'talkieo' => 2_000], false, 1, ['treasury' => 500_000_000, 'commission' => 0]);
        $engine->tick($game);
        $round = $engine->status($game, 'gd_live', [])['round'];
        $this->travel(2)->seconds();
        $engine->submit($game, 'gd_live', [
            'local_bet_id' => 1, 'round_key' => $round['round_key'], 'pot' => 'A', 'amount' => 100,
            'participant' => str_repeat('a', 64),
        ]);
        try {
            $engine->adjustTreasury($game, -296_000_000, 'too-much', 'Test active liability', 1);
            $this->fail('The round needs at least 300 treasury units.');
        } catch (HttpException $error) {
            $this->assertSame(409, $error->getStatusCode());
        }
        $this->assertSame(595_000_000, (int) $engine->account($game)->treasury);
        $this->assertTrue($engine->adjustTreasury($game, -295_000_000, 'within-limit', 'Test exact active liability', 1));
        $this->assertSame(300_000_000, (int) $engine->account($game)->treasury);
    }
}
