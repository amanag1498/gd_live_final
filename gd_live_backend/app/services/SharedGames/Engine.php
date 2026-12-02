<?php

namespace App\Services\SharedGames;

use App\Services\SevenUpDownService;
use App\Services\TeenPattiService;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use RuntimeException;

class Engine
{
    public const SCALE = 1_000_000;
    public const RATE_SCALE = 10_000;
    public const APPS = ['gd_live', 'talkieo'];

    public function __construct(private TeenPattiService $teenPatti, private SevenUpDownService $lucky7) {}

    public function account(Game $game, bool $lock = false): object
    {
        return DB::table('shared_game_accounts')->where('game', $game->value)->when($lock, fn ($query) => $query->lockForUpdate())->first();
    }

    public function configure(Game $game, array $rates, bool $paused, int $adminId, ?array $opening = null): void
    {
        DB::transaction(function () use ($game, $rates, $paused, $adminId, $opening) {
            $account = $this->account($game, true);
            $beforeFirstRound = ! $this->rounds($game)->exists();
            if ($opening !== null) {
                abort_unless($beforeFirstRound && ! $this->hasOpeningBalances($game), 409, 'Opening balances are already recorded.');
                $this->ledger($game, 'opening', 'opening', $opening['treasury'], $opening['commission'], ['admin_id' => $adminId]);
            }

            $this->ledger($game, 'settings', (string) Str::ulid(), 0, 0, [
                'admin_id' => $adminId, 'old_rates' => $this->decode($account->rates),
                'rates' => $rates, 'was_paused' => (bool) $account->paused, 'paused' => $paused,
            ]);
            DB::table('shared_game_accounts')->where('game', $game->value)->update(['rates' => json_encode($rates), 'paused' => $paused]);
            $this->bump($game);
        }, 3);
    }

    public function tick(Game $game): void
    {
        DB::transaction(function () use ($game) {
            $account = $this->account($game, true);
            $round = $this->rounds($game)->latest('id')->first();
            $now = now()->timestamp;

            if ($round && in_array($round->status, ['open', 'locked'], true)) {
                if ($now >= $round->ends) {
                    $this->settle($game, $round, (int) $account->treasury);
                } elseif ($round->status === 'open' && $now >= $round->locks) {
                    $this->rounds($game)->where('id', $round->id)->update(['status' => 'locked']);
                    $this->bump($game);
                }

                return;
            }

            if (! $account->paused && (! $round || $now >= $round->display_until)) {
                $this->open($game, $account, $now);
            }
        }, 3);
    }

    public function adjustTreasury(Game $game, int $delta, string $reference, string $reason, int $adminId): bool
    {
        return DB::transaction(function () use ($game, $delta, $reference, $reason, $adminId) {
            $account = $this->account($game, true);
            $existing = DB::table('shared_game_ledger')->where('game', $game->value)
                ->where('event', 'treasury_adjustment')->where('reference', $reference)->first();
            if ($existing) {
                $details = $this->decode($existing->details);
                abort_unless((int) $existing->treasury_delta === $delta && $details['admin_id'] === $adminId
                    && $details['reason'] === $reason, 409, 'This adjustment reference has already been used.');

                return false;
            }

            abort_unless($this->hasOpeningBalances($game), 409, 'Record the opening balances before adjusting the treasury.');
            $before = (int) $account->treasury;
            abort_if($delta === 0 || $delta > PHP_INT_MAX - $before, 409, 'The adjustment is outside the allowed balance range.');
            $after = $before + $delta;
            abort_if($after < 0, 409, 'The withdrawal exceeds the treasury balance.');
            if ($delta < 0) {
                $round = $this->rounds($game)->whereIn('status', ['open', 'locked'])->latest('id')->first();
                if ($round) {
                    $multipliers = $this->decode($round->rules)['multipliers'];
                    foreach ($this->decode($round->totals) as $pot => $stake) {
                        abort_if($stake * $multipliers[$pot] > $after, 409, 'This withdrawal would leave the current round underfunded.');
                    }
                }
            }

            $this->ledger($game, 'treasury_adjustment', $reference, $delta, 0, [
                'admin_id' => $adminId, 'reason' => $reason, 'treasury_before' => $before, 'treasury_after' => $after,
            ]);
            $this->bump($game);

            return true;
        }, 3);
    }

    public function submit(Game $game, string $app, array $bet): array
    {
        return DB::transaction(function () use ($game, $app, $bet) {
            $account = $this->account($game, true);
            $query = $this->receipts($game, $app)->where('local_bet_id', $bet['local_bet_id']);
            $existing = $query->first();
            if ($existing) {
                abort_unless(
                    $existing->round_key === $bet['round_key'] && $existing->pot === $bet['pot'] && (int) $existing->amount === $bet['amount'] && $existing->participant === $bet['participant'],
                    409, 'Bet reference already exists with different details.',
                );

                return (array) $existing;
            }

            abort_if(($bet['min_version'] ?? 0) > $account->version, 503, 'Shared engine history is behind this app.');
            unset($bet['min_version']);
            $round = $this->rounds($game)->where('round_key', $bet['round_key'])->first();
            $now = now()->timestamp;
            $accepted = $round && $round->status === 'open' && ! $account->paused
                && $now >= $round->starts + 2 && $now < $round->locks
                && in_array($bet['pot'], $game->pots(), true);
            $stake = 0;
            $commission = 0;
            if ($accepted) {
                $rate = $this->decode($round->rules)['rates'][$app];
                $stake = $bet['amount'] * $rate * intdiv(self::SCALE, self::RATE_SCALE);
                $totals = $this->decode($round->totals);
                $accepted = array_sum($totals) + $stake <= 100_000_000_000_000;
                if ($accepted) {
                    $commission = intdiv($stake, 20);
                    $totals[$bet['pot']] += $stake;
                    $knownPlayer = $this->receipts($game, $app)->where('round_key', $round->round_key)
                        ->where('participant', $bet['participant'])->where('status', 'accepted')->exists();
                    $this->rounds($game)->where('id', $round->id)->update([
                        'totals' => json_encode($totals), 'bet_count' => $round->bet_count + 1,
                        'participant_count' => $round->participant_count + (int) ! $knownPlayer,
                    ]);
                    $this->ledger($game, 'allocation', $this->reference($app, $bet['local_bet_id']), $stake - $commission, $commission);
                    $this->bump($game);
                }
            }

            return (array) DB::table('shared_game_receipts')->where('id', DB::table('shared_game_receipts')->insertGetId([
                ...$bet, 'game' => $game->value, 'app' => $app, 'status' => $accepted ? 'accepted' : 'rejected',
                'stake' => $accepted ? $stake : 0, 'commission' => $commission,
            ]))->first();
        }, 3);
    }

    public function refund(Game $game, string $app, array $request): array
    {
        return DB::transaction(function () use ($game, $app, $request) {
            $account = $this->account($game, true);
            abort_if(($request['min_version'] ?? 0) > $account->version, 503, 'Shared engine history is behind this app.');
            $query = $this->receipts($game, $app)->where('local_bet_id', $request['local_bet_id']);
            $bet = $query->first();
            if (! $bet || $bet->round_key !== $request['round_key']) {
                return ['denied' => 'The shared engine could not match this bet.'];
            }
            if ($bet->status === 'refunded') {
                return ['receipt' => (array) $bet];
            }
            if (! in_array($bet->status, ['accepted', 'lost'], true)) {
                return ['denied' => 'Only accepted or losing bets can be refunded.'];
            }

            $treasuryDebit = $bet->stake - $bet->commission;
            if ($treasuryDebit > $account->treasury) {
                return ['denied' => 'The shared treasury cannot cover this refund.'];
            }

            if ($bet->status === 'accepted') {
                $round = $this->rounds($game)->where('round_key', $bet->round_key)->first();
                if (! $round || ! in_array($round->status, ['open', 'locked'], true) || now()->timestamp >= $round->ends) {
                    return ['denied' => 'The round is settling. Try again once the result is available.'];
                }

                $hasOtherBets = $this->receipts($game, $app)->where('round_key', $bet->round_key)
                    ->where('participant', $bet->participant)->where('status', 'accepted')->where('id', '<>', $bet->id)->exists();
                $totals = $this->decode($round->totals);
                $totals[$bet->pot] -= $bet->stake;
                $this->rounds($game)->where('id', $round->id)->update([
                    'totals' => json_encode($totals), 'bet_count' => $round->bet_count - 1,
                    'participant_count' => $round->participant_count - (int) ! $hasOtherBets,
                ]);
            }

            $this->ledger($game, 'refund', $this->reference($app, $bet->local_bet_id), -$treasuryDebit, -$bet->commission, [
                'actor_id' => $request['actor_id'], 'note' => $request['note'], 'round_key' => $bet->round_key,
            ]);
            $query->update(['status' => 'refunded']);
            $this->bump($game);

            return ['receipt' => (array) $query->first()];
        }, 3);
    }

    public function status(Game $game, string $app, array $ids): array
    {
        return DB::transaction(function () use ($game, $app, $ids) {
            $account = $this->account($game, true);
            $current = $this->rounds($game)->latest('id')->first();
            $history = $this->rounds($game)->whereIn('status', ['settled', 'cancelled'])->latest('id')->limit(10)->get();
            $receipts = $this->receipts($game, $app)->whereIn('local_bet_id', $ids)->get();

            return [
                'version' => (int) $account->version,
                'paused' => (bool) $account->paused,
                'round' => $current ? $this->roundData($current) : null,
                'history' => $history->map(fn ($round) => $this->roundData($round))->all(),
                'receipts' => $receipts->map(fn ($receipt) => (array) $receipt)->all(),
            ];
        }, 3);
    }

    public function acknowledge(Game $game, string $app, ?string $roundKey, int $pending): void
    {
        DB::table('shared_game_app_states')->upsert([
            'game' => $game->value, 'app' => $app, 'round_key' => $roundKey,
            'pending' => $pending, 'seen_at' => now(),
        ], ['game', 'app'], ['round_key', 'pending', 'seen_at']);
    }

    public function bothAppsReady(Game $game): bool
    {
        return DB::table('shared_game_app_states')->where('game', $game->value)
            ->whereIn('app', self::APPS)->where('seen_at', '>=', now()->subSeconds(5))->count() === count(self::APPS);
    }

    public function hasOpeningBalances(Game $game): bool
    {
        return DB::table('shared_game_ledger')->where('game', $game->value)->where('event', 'opening')->exists();
    }

    public function dashboard(Game $game): array
    {
        $account = $this->account($game);
        $round = $this->rounds($game)->latest('id')->first();
        $openingRecorded = $this->hasOpeningBalances($game);

        return [
            'game' => $game, 'account' => $account, 'rates' => $this->decode($account->rates),
            'round' => $round ? $this->roundData($round) : null,
            'apps' => $this->receipts($game)->whereIn('status', ['accepted', 'won', 'lost'])
                ->selectRaw('app, count(*) as bets, sum(stake) as stake, sum(commission) as commission')
                ->groupBy('app')->get()->keyBy('app'),
            'sync' => DB::table('shared_game_app_states')->where('game', $game->value)->get()->keyBy('app'),
            'ledger' => DB::table('shared_game_ledger')->where('game', $game->value)->latest('id')->limit(15)->get(),
            'can_open' => ! $round && ! $openingRecorded,
            'opening_recorded' => $openingRecorded,
        ];
    }

    private function open(Game $game, object $account, int $now): void
    {
        $teen = $game === Game::TeenPatti;
        $service = $teen ? $this->teenPatti : $this->lucky7;
        $duration = $service->roundDurationSeconds();
        $lock = $service->bettingLockSeconds();
        $ends = $now + $duration + ($teen ? $lock : 0);
        $multipliers = $teen ? array_fill_keys($game->pots(), $service->payoutMultiplier()) : $service->potMultipliers();
        if (max($multipliers) > 255) {
            throw new RuntimeException('Shared game multipliers must be at most 255.');
        }

        $this->rounds($game)->insert([
            'game' => $game->value, 'round_key' => 'shared_'.Str::lower((string) Str::ulid()),
            'status' => 'open', 'starts' => $now, 'locks' => $teen ? $now + $duration : $ends - $lock,
            'ends' => $ends, 'display_until' => $ends + $service->resultDisplaySeconds(),
            'totals' => json_encode(array_fill_keys($game->pots(), 0)),
            'rules' => json_encode([
                'rates' => $this->decode($account->rates), 'duration' => $duration, 'lock' => $lock,
                'display' => $service->resultDisplaySeconds(), 'multipliers' => $multipliers,
                'mode' => $service->winningStrategyMode(), 'weights' => $teen ? [] : $service->outcomeWeights(),
            ]),
        ]);
        $this->bump($game);
    }

    private function settle(Game $game, object $round, int $treasury): void
    {
        $rules = $this->decode($round->rules);
        $totals = $this->decode($round->totals);
        $empty = array_sum($totals) === 0;
        $decision = $game === Game::TeenPatti
            ? $this->teenPatti->decideWinner($totals, $empty, $rules['multipliers']['A'], $rules['mode'], $treasury)
            : $this->lucky7->decideWinner($totals, $empty, $rules['multipliers'], $rules['mode'], $treasury, $rules['weights']);
        $pot = $decision['pot'];
        $multiplier = $rules['multipliers'][$pot];
        $cancelled = $totals[$pot] * $multiplier > $treasury;
        $result = ['settled_at' => now()->timestamp, 'winning_pot' => $cancelled ? null : $pot, 'decision' => $decision['meta']];
        if (! $cancelled && $game === Game::TeenPatti) {
            $result += $this->teenPatti->buildCardReveal();
        } elseif (! $cancelled) {
            [$one, $two] = $this->lucky7->diceForPot($pot);
            $result += ['dice_one' => $one, 'dice_two' => $two, 'dice_total' => $one + $two, 'winning_multiplier' => $multiplier];
        }

        $receipts = $this->receipts($game)->where('round_key', $round->round_key)->where('status', 'accepted');
        if ($cancelled) {
            $receipts->eachById(function ($bet) use ($game) {
                $this->ledger($game, 'refund', $this->reference($bet->app, $bet->local_bet_id), $bet->commission - $bet->stake, -$bet->commission);
                DB::table('shared_game_receipts')->where('id', $bet->id)->update(['status' => 'refunded']);
            });
        } else {
            $this->ledger($game, 'payout', $round->round_key, -$totals[$pot] * $multiplier, 0, ['pot' => $pot]);
            (clone $receipts)->where('pot', '<>', $pot)->update(['status' => 'lost']);
            $receipts->where('pot', $pot)->update(['status' => 'won', 'payout' => DB::raw('amount * '.(int) $multiplier)]);
        }

        $this->rounds($game)->where('id', $round->id)->update([
            'status' => $cancelled ? 'cancelled' : 'settled', 'result' => json_encode($result),
            'display_until' => max($round->display_until, now()->timestamp + $rules['display']),
        ]);
        $this->bump($game);
    }

    private function roundData(object $round): array
    {
        $data = (array) $round;
        foreach (['rules', 'totals', 'result'] as $field) {
            $data[$field] = $this->decode($round->{$field});
        }
        $data['bet_count'] = (int) $round->bet_count;
        $data['participant_count'] = (int) $round->participant_count;

        return $data;
    }

    private function ledger(Game $game, string $event, string $reference, int $treasury, int $commission, array $details = []): void
    {
        DB::table('shared_game_ledger')->insert([
            'game' => $game->value, 'event' => $event, 'reference' => $reference,
            'treasury_delta' => $treasury, 'commission_delta' => $commission,
            'details' => json_encode($details), 'created_at' => now(),
        ]);
        DB::table('shared_game_accounts')->where('game', $game->value)
            ->incrementEach(['treasury' => $treasury, 'commission' => $commission]);
    }

    private function bump(Game $game): void
    {
        DB::table('shared_game_accounts')->where('game', $game->value)->increment('version');
    }

    private function reference(string $app, int $id): string
    {
        return $app.':'.$id;
    }

    private function rounds(Game $game)
    {
        return DB::table('shared_game_rounds')->where('game', $game->value);
    }

    private function receipts(Game $game, ?string $app = null)
    {
        return DB::table('shared_game_receipts')->where('game', $game->value)->when($app, fn ($query) => $query->where('app', $app));
    }

    private function decode(?string $value): array
    {
        return $value === null ? [] : json_decode($value, true, flags: JSON_THROW_ON_ERROR);
    }
}
