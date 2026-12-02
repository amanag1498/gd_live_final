<?php

namespace App\Services\SharedGames;

class Connection
{
    public function __construct(private Engine $engine) {}

    public function submit(Game $game, array $bet): array
    {
        return $this->engine->submit($game, 'gd_live', $bet);
    }

    public function refund(Game $game, array $request): array
    {
        return $this->engine->refund($game, 'gd_live', $request);
    }

    public function status(Game $game, array $ids): array
    {
        return $this->engine->status($game, 'gd_live', $ids);
    }

    public function acknowledge(Game $game, ?string $roundKey, int $pending): void
    {
        $this->engine->acknowledge($game, 'gd_live', $roundKey, $pending);
    }
}
