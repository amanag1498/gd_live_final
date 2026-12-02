<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Services\SharedGames\Engine;
use App\Services\SharedGames\Game;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;

class SharedGameEngineController extends Controller
{
    public function __invoke(Request $request, Game $game, string $operation, Engine $engine): JsonResponse
    {
        abort_unless(config('shared_games.host'), 404);
        $token = (string) config('shared_games.token');
        abort_unless(strlen($token) >= 32 && hash_equals($token, (string) $request->bearerToken()), 403);

        if ($operation === 'status') {
            $data = $request->validate(['ids' => ['present', 'array', 'max:200'], 'ids.*' => ['integer', 'min:1']]);

            return response()->json(['data' => $engine->status($game, 'talkieo', array_map('intval', $data['ids']))]);
        }

        if ($operation === 'refund') {
            $data = $request->validate([
                'local_bet_id' => ['required', 'integer', 'min:1'], 'round_key' => ['required', 'string', 'max:64'],
                'min_version' => ['sometimes', 'integer', 'min:0'],
                'note' => ['present', 'nullable', 'string', 'max:500'], 'actor_id' => ['present', 'nullable', 'integer', 'min:1'],
            ]);

            return response()->json(['data' => $engine->refund($game, 'talkieo', $data)]);
        }

        if ($operation === 'ack') {
            $data = $request->validate(['round_key' => ['present', 'nullable', 'string', 'max:64'], 'pending' => ['required', 'integer', 'min:0']]);
            $engine->acknowledge($game, 'talkieo', $data['round_key'], (int) $data['pending']);

            return response()->json(['ok' => true]);
        }

        $data = $request->validate([
            'local_bet_id' => ['required', 'integer', 'min:1'], 'round_key' => ['required', 'string', 'max:64'],
            'participant' => ['required', 'string', 'size:64'],
            'min_version' => ['sometimes', 'integer', 'min:0'],
            'pot' => ['required', 'string', 'max:8'], 'amount' => ['required', 'integer', 'min:1', 'max:1000000000'],
        ]);
        $data['local_bet_id'] = (int) $data['local_bet_id'];
        $data['amount'] = (int) $data['amount'];

        return response()->json(['data' => $engine->submit($game, 'talkieo', $data)]);
    }
}
