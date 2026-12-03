@extends('layouts.admin-tailadmin')

@section('title', 'Shared games')

@section('content')
<style>
  .shared-game-grid { display: grid; gap: 1.5rem; grid-template-columns: minmax(0, 1fr); }
  .shared-game-balances { display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: .5rem 1rem; margin-block: 1rem; }
  .shared-game-balances dd { margin: 0; text-align: end; font-variant-numeric: tabular-nums; }
  .shared-game-table { overflow-x: auto; }
  .shared-game-table table { width: 100%; }
  .shared-game-table th, .shared-game-table td { padding-inline: .6rem; text-align: start; }
  .shared-game-table tbody th { white-space: nowrap; }
  .shared-game-table caption { text-align: start; margin-bottom: .5rem; }
  .shared-game-panel fieldset { min-width: 0; }
  .shared-game-panel input, .shared-game-panel select, .shared-game-panel textarea {
    border: 1px solid var(--color-gray-300, #d0d5dd);
    padding-inline: .75rem;
  }
  .dark .shared-game-panel input, .dark .shared-game-panel select, .dark .shared-game-panel textarea {
    border-color: var(--color-gray-700, #344054);
  }
  .shared-game-panel input:focus-visible, .shared-game-panel select:focus-visible, .shared-game-panel textarea:focus-visible {
    outline: 2px solid var(--color-brand-500, #465fff);
    outline-offset: 2px;
  }
  @media (min-width: 1280px) {
    .shared-games-mobile-title { display: none; }
    .shared-game-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  }
</style>
<div class="admin-page-shell shared-games">
  <header class="mb-4">
    <h1 class="admin-page-title shared-games-mobile-title">Shared games</h1>
    <p>GD Live and Talkieo share these rounds, treasury balances and commissions.</p>
  </header>

  @if (session('shared_game_notice'))
    <div class="alert alert-success" role="status">{{ session('shared_game_notice') }}</div>
  @endif

  <div class="shared-game-grid">
  @foreach ($games as $panel)
    @php
      $game = $panel['game'];
      $account = $panel['account'];
      $round = $panel['round'];
      $validation = $errors->getBag($game->value);
      $treasuryValidation = $errors->getBag($game->value.'_treasury');
      $units = function ($value) {
          $whole = number_format(abs(intdiv((int) $value, 1000000)));
          $fraction = rtrim(str_pad((string) abs((int) $value % 1000000), 6, '0', STR_PAD_LEFT), '0');
          return ($value < 0 ? '-' : '').$whole.($fraction === '' ? '' : '.'.$fraction);
      };
    @endphp
    <section class="shared-game-panel" aria-labelledby="{{ $game->value }}-heading">
      <div class="card">
        <div class="card-body">
          <h2 class="h4" id="{{ $game->value }}-heading">{{ $game->label() }}</h2>
          <p>{{ ! $game->shared() ? 'Legacy mode' : ($account->paused ? 'Betting paused' : 'Shared betting active') }}</p>
          <a class="btn btn-light border mt-2" href="{{ route($game === \App\Services\SharedGames\Game::TeenPatti ? 'admin.games.teen-patti.dashboard' : 'admin.games.seven-up-down.dashboard') }}#gd-live-ledger">
            {{ $game->label() }} GD Live ledger
          </a>

          <dl class="shared-game-balances">
            <dt>Treasury</dt><dd>{{ $units($account->treasury) }} units</dd>
            <dt>Commission</dt><dd>{{ $units($account->commission) }} units</dd>
            @if ($round)
              <dt>Latest round</dt><dd>{{ ucfirst($round['status']) }}</dd>
              @foreach ($round['totals'] as $pot => $amount)
                <dt>Pot {{ $pot }}</dt><dd>{{ $units($amount) }} units</dd>
              @endforeach
            @endif
          </dl>

          <details class="mb-4" @if ($treasuryValidation->any()) open @endif>
            <summary>Adjust treasury</summary>
            @if ($panel['opening_recorded'])
              <form class="mt-3" method="post" action="{{ route('admin.games.shared.treasury', ['game' => $game->value]) }}">
                @csrf
                <input type="hidden" name="treasury_reference" value="{{ \Illuminate\Support\Str::uuid() }}">
                @if ($treasuryValidation->has('treasury_reference'))
                  <div class="alert alert-danger" role="alert">{{ $treasuryValidation->first('treasury_reference') }}</div>
                @endif
                <div class="mb-3">
                  <label class="form-label" for="{{ $game->value }}-treasury_action">Action</label>
                  <select class="form-select w-full" id="{{ $game->value }}-treasury_action" name="treasury_action" required
                    @if ($treasuryValidation->has('treasury_action')) aria-invalid="true" aria-describedby="{{ $game->value }}-treasury_action-error" @endif>
                    <option value="">Choose an action</option>
                    <option value="add" @selected($treasuryValidation->any() && old('treasury_action') === 'add')>Add funds</option>
                    <option value="withdraw" @selected($treasuryValidation->any() && old('treasury_action') === 'withdraw')>Withdraw funds</option>
                  </select>
                  @if ($treasuryValidation->has('treasury_action'))
                    <div class="text-danger" id="{{ $game->value }}-treasury_action-error">{{ $treasuryValidation->first('treasury_action') }}</div>
                  @endif
                </div>
                <div class="mb-3">
                  <label class="form-label" for="{{ $game->value }}-treasury_amount">Amount (shared units)</label>
                  <input class="form-control w-full" id="{{ $game->value }}-treasury_amount" name="treasury_amount" type="number"
                    min="0.000001" max="1000000000" step="0.000001" required
                    value="{{ $treasuryValidation->any() ? old('treasury_amount') : '' }}"
                    @if ($treasuryValidation->has('treasury_amount')) aria-invalid="true" aria-describedby="{{ $game->value }}-treasury_amount-error" @endif>
                  @if ($treasuryValidation->has('treasury_amount'))
                    <div class="text-danger" role="alert" id="{{ $game->value }}-treasury_amount-error">{{ $treasuryValidation->first('treasury_amount') }}</div>
                  @endif
                </div>
                <div class="mb-3">
                  <label class="form-label" for="{{ $game->value }}-treasury_reason">Reason</label>
                  <textarea class="form-control w-full" id="{{ $game->value }}-treasury_reason" name="treasury_reason" rows="2" maxlength="500" required
                    @if ($treasuryValidation->has('treasury_reason')) aria-invalid="true" aria-describedby="{{ $game->value }}-treasury_reason-error" @endif>{{ $treasuryValidation->any() ? old('treasury_reason') : '' }}</textarea>
                  @if ($treasuryValidation->has('treasury_reason'))
                    <div class="text-danger" id="{{ $game->value }}-treasury_reason-error">{{ $treasuryValidation->first('treasury_reason') }}</div>
                  @endif
                </div>
                <button class="btn btn-primary" type="submit">Apply {{ $game->label() }} treasury adjustment</button>
              </form>
            @else
              <p class="mt-2">Record the opening balances in Round settings to adjust the treasury.</p>
            @endif
          </details>

          <div class="shared-game-table">
            <table class="table table-sm">
              <caption>Accepted bets and commission by app</caption>
              <thead><tr><th scope="col">App</th><th scope="col">Bets</th><th scope="col">Stake (units)</th><th scope="col">Commission (units)</th><th scope="col">Awaiting settlement</th></tr></thead>
              <tbody>
                @foreach (['gd_live' => 'GD Live', 'talkieo' => 'Talkieo'] as $app => $label)
                  <tr>
                    <th scope="row">{{ $label }}</th>
                    <td>{{ $panel['apps'][$app]->bets ?? 0 }}</td>
                    <td>{{ $units($panel['apps'][$app]->stake ?? 0) }}</td>
                    <td>{{ $units($panel['apps'][$app]->commission ?? 0) }}</td>
                    <td>
                      @if (isset($panel['sync'][$app]))
                        {{ $panel['sync'][$app]->pending }}
                        <small class="d-block text-muted">{{ \Illuminate\Support\Carbon::parse($panel['sync'][$app]->seen_at)->diffForHumans() }}</small>
                      @else
                        Awaiting sync
                      @endif
                    </td>
                  </tr>
                @endforeach
              </tbody>
            </table>
          </div>

          <h3 class="h5 mt-3">Round settings</h3>
          <form method="post" action="{{ route('admin.games.shared.update', ['game' => $game->value]) }}">
            @csrf
            @if ($validation->any())
              <ul class="alert alert-danger" role="alert">
                @foreach ($validation->all() as $message)<li>{{ $message }}</li>@endforeach
              </ul>
            @endif
            <p id="{{ $game->value }}-rate-help">Enter engine units per local coin. Rates take effect on the next round.</p>
            @foreach (['gd_live' => 'GD Live rate', 'talkieo' => 'Talkieo rate'] as $field => $label)
              <div class="mb-3">
                <label for="{{ $game->value }}-{{ $field }}" class="form-label">{{ $label }}</label>
                <input id="{{ $game->value }}-{{ $field }}" name="{{ $field }}" type="number" required
                  min="0.0001" max="100" step="0.0001" class="form-control w-full"
                  aria-describedby="{{ $game->value }}-rate-help{{ $validation->has($field) ? ' '.$game->value.'-'.$field.'-error' : '' }}"
                  @if ($validation->has($field)) aria-invalid="true" @endif
                  value="{{ $validation->any() ? old($field) : $panel['rates'][$field] / 10000 }}">
                @if ($validation->has($field))
                  <div id="{{ $game->value }}-{{ $field }}-error" class="text-danger">{{ $validation->first($field) }}</div>
                @endif
              </div>
            @endforeach
            @if ($panel['can_open'])
              <fieldset class="mb-3">
                <legend class="h6">Opening balances</legend>
                <p>Enter both approved balances in engine units. Enter zero in both fields to start with empty balances.</p>
                @foreach (['opening_treasury' => 'Opening treasury', 'opening_commission' => 'Opening commission'] as $field => $label)
                  <div class="mb-2">
                    <label for="{{ $game->value }}-{{ $field }}" class="form-label">{{ $label }}</label>
                    <input id="{{ $game->value }}-{{ $field }}" name="{{ $field }}" type="number"
                      min="0" max="1000000000" step="0.000001" class="form-control w-full"
                      @if ($validation->has($field)) aria-invalid="true" aria-describedby="{{ $game->value }}-{{ $field }}-error" @endif
                      value="{{ $validation->any() ? old($field) : '' }}">
                    @if ($validation->has($field))
                      <div id="{{ $game->value }}-{{ $field }}-error" class="text-danger">{{ $validation->first($field) }}</div>
                    @endif
                  </div>
                @endforeach
              </fieldset>
            @endif
            <div class="mb-3">
              <label for="{{ $game->value }}-paused" class="form-label">Betting state</label>
              <select id="{{ $game->value }}-paused" name="paused" class="form-select w-full"
                @if ($validation->has('paused')) aria-invalid="true" aria-describedby="{{ $game->value }}-paused-error" @endif>
                <option value="1" @selected($account->paused)>Paused</option>
                <option value="0" @selected(! $account->paused) @disabled(! $game->shared())>Open</option>
              </select>
              @if ($validation->has('paused'))
                <div id="{{ $game->value }}-paused-error" class="text-danger">{{ $validation->first('paused') }}</div>
              @endif
            </div>
            <button class="btn btn-primary" type="submit">Save {{ $game->label() }} settings</button>
          </form>

          <details class="mt-4">
            <summary>Recent ledger entries</summary>
            <ul class="mt-2">
            @forelse ($panel['ledger'] as $entry)
              @if ($entry->event === 'treasury_adjustment')
                @php($details = json_decode($entry->details, true))
                <li class="mb-2 break-words">
                  {{ $entry->treasury_delta > 0 ? 'Funds added' : 'Funds withdrawn' }} · {{ $units(abs($entry->treasury_delta)) }} units<br>
                  <small>{{ $details['reason'] }} · Admin #{{ $details['admin_id'] }} · {{ $entry->created_at }}</small>
                </li>
              @else
                <li>{{ ucfirst($entry->event) }} · Treasury {{ $units($entry->treasury_delta) }} · Commission {{ $units($entry->commission_delta) }}</li>
              @endif
            @empty
              <li>No entries yet.</li>
            @endforelse
            </ul>
          </details>
        </div>
      </div>
    </section>
  @endforeach
  </div>
</div>
@endsection
