<?php

namespace App\Http\Controllers\Admin;

use App\Http\Controllers\Controller;
use App\Services\SharedGames\Engine;
use App\Services\SharedGames\Game;
use Illuminate\Http\Request;
use Illuminate\Validation\ValidationException;

class SharedGamesAdminController extends Controller
{
    public function index(Engine $engine)
    {
        abort_unless(config('shared_games.host'), 404);

        return view('admin.games.shared.index', [
            'games' => array_map($engine->dashboard(...), Game::cases()),
        ]);
    }

    public function update(Request $request, Game $game, Engine $engine)
    {
        abort_unless(config('shared_games.host'), 404);
        $data = $request->validateWithBag($game->value, [
            'gd_live' => ['required', 'numeric', 'decimal:0,4', 'min:0.0001', 'max:100'],
            'talkieo' => ['required', 'numeric', 'decimal:0,4', 'min:0.0001', 'max:100'],
            'paused' => ['required', 'boolean'],
            'opening_treasury' => ['nullable', 'required_with:opening_commission', 'numeric', 'decimal:0,6', 'min:0', 'max:1000000000'],
            'opening_commission' => ['nullable', 'required_with:opening_treasury', 'numeric', 'decimal:0,6', 'min:0', 'max:1000000000'],
        ]);
        $opening = isset($data['opening_treasury'], $data['opening_commission']) ? [
            'treasury' => $this->scale($data['opening_treasury'], 6),
            'commission' => $this->scale($data['opening_commission'], 6),
        ] : null;
        if (! $data['paused'] && (! $game->shared() || ! $engine->bothAppsReady($game))) {
            throw ValidationException::withMessages(['paused' => 'Start shared workers on both app servers before resuming.'])->errorBag($game->value);
        }
        if (! $data['paused'] && $opening === null && ! $engine->hasOpeningBalances($game)) {
            throw ValidationException::withMessages(['paused' => 'Record the approved opening balances before resuming.'])->errorBag($game->value);
        }

        $engine->configure($game, [
            'gd_live' => $this->scale($data['gd_live'], 4),
            'talkieo' => $this->scale($data['talkieo'], 4),
        ], (bool) $data['paused'], (int) $request->user()->id, $opening);

        return redirect()->route('admin.games.shared.index')->with('shared_game_notice', $game->label().' settings saved.');
    }

    private function scale(string $value, int $places): int
    {
        [$whole, $fraction] = array_pad(explode('.', ltrim($value, '+'), 2), 2, '');

        return (int) ($whole.str_pad($fraction, $places, '0'));
    }
}
