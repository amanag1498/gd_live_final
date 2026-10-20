<?php

namespace App\Http\Controllers\Admin;

use App\Http\Controllers\Controller;
use App\Models\CallEarningLedger;
use App\Models\CallSession;
use App\Models\Host;
use App\Models\LiveRoom;
use App\Models\LiveRoomGiftEarningLedger;
use App\Models\LiveRoomParticipant;
use App\Models\User;
use App\Models\UserLevel;
use App\Models\UserLevelHistory;
use Carbon\Carbon;
use Carbon\CarbonPeriod;
use DateInterval;
use DatePeriod;
use Illuminate\Database\Eloquent\Builder;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Symfony\Component\HttpFoundation\StreamedResponse;

class ReportsController extends Controller
{
    public function hosts(Request $request)
    {
        $timezone = (string) config('app.timezone', 'Asia/Kolkata');
        $hostId = $request->integer('host_id');
        $search = trim((string) $request->query('q', ''));
        $range = $request->input('range', 'daily');
        $from = $request->date('from', null, $timezone) ?: now($timezone)->subDays(6)->startOfDay();
        $to = $request->date('to', null, $timezone) ?: now($timezone)->endOfDay();
        $from = $from->copy()->startOfDay();
        $to = $to->copy()->endOfDay();

        $hosts = $this->hostReportQuery($request)
            ->with(['user', 'agency'])
            ->when($hostId, fn ($query) => $query->whereKey($hostId))
            ->when($search !== '', function ($query) use ($search) {
                $query->where(function ($query) use ($search) {
                    $query->whereHas('user', fn ($user) => $user->where('name', 'like', "%{$search}%"))
                        ->orWhere('stage_name', 'like', "%{$search}%");
                    if (ctype_digit($search)) {
                        $query->orWhere('user_id', (int) $search);
                    }
                });
            })
            ->orderBy('id', 'desc')
            ->when(! $hostId, fn ($query) => $query->limit(500))
            ->get();
        $hostsById = $hosts->keyBy('id');
        if ($hostId && ! $hostsById->has($hostId)) {
            abort_unless($search !== '' && $this->hostReportQuery($request)->whereKey($hostId)->exists(), 404);
        }
        $reportHostIds = $hosts->pluck('id')->unique()->values();

        $rooms = LiveRoom::query()
            ->whereIn('host_id', $reportHostIds)
            ->whereNotNull('started_at')
            ->where('started_at', '<=', $to)
            ->where(function ($query) use ($from) {
                $query->where('ended_at', '>=', $from)
                    ->orWhere(function ($query) use ($from) {
                        $query->whereNull('ended_at')
                            ->where('last_activity_at', '>=', $from);
                    })
                    ->orWhere(function ($query) use ($from) {
                        $query->whereNull('ended_at')
                            ->whereNull('last_activity_at')
                            ->where('started_at', '>=', $from);
                    });
            })
            ->get(['id', 'host_id', 'started_at', 'ended_at', 'last_activity_at']);
        $roomsByHost = $rooms->groupBy('host_id');
        $emptyRooms = collect();

        $giftAgg = LiveRoomGiftEarningLedger::query()
            ->whereIn('host_id', $reportHostIds)
            ->whereBetween('created_at', [$from, $to])
            ->selectRaw('host_id, DATE(created_at) as d, SUM(total_coins) as gift_coins, COUNT(*) as gift_events, SUM(host_payout_coins) as host_earnings, SUM(agency_payout_coins) as agency_earnings')
            ->groupBy('host_id', 'd')
            ->get()
            ->keyBy(fn ($row) => $row->d.':'.$row->host_id);

        $pkAgg = LiveRoomGiftEarningLedger::query()
            ->join('live_room_gifts', 'live_room_gifts.id', '=', 'live_room_gift_earning_ledgers.live_room_gift_id')
            ->join('live_room_pk_events', function ($join) {
                $join->on('live_room_pk_events.wallet_transaction_id', '=', 'live_room_gifts.transaction_id')
                    ->where('live_room_pk_events.event_type', '=', 'gift');
            })
            ->whereIn('live_room_gift_earning_ledgers.host_id', $reportHostIds)
            ->whereBetween('live_room_gift_earning_ledgers.created_at', [$from, $to])
            ->selectRaw('live_room_gift_earning_ledgers.host_id as host_id, DATE(live_room_gift_earning_ledgers.created_at) as d, SUM(live_room_gift_earning_ledgers.total_coins) as pk_coins, COUNT(live_room_pk_events.id) as pk_events')
            ->groupBy('host_id', 'd')
            ->get()
            ->keyBy(fn ($row) => $row->d.':'.$row->host_id);

        $callAgg = CallEarningLedger::query()
            ->join('call_sessions', 'call_sessions.id', '=', 'call_earning_ledgers.call_session_id')
            ->whereIn('call_earning_ledgers.host_id', $reportHostIds)
            ->where('call_sessions.status', 'ended')
            ->where('call_earning_ledgers.total_coins', '>', 0)
            ->whereBetween('call_earning_ledgers.created_at', [$from, $to])
            ->selectRaw('call_earning_ledgers.host_id as host_id, DATE(call_earning_ledgers.created_at) as d, SUM(call_earning_ledgers.total_coins) as call_coins, COUNT(*) as call_count, SUM(call_earning_ledgers.host_earning) as host_earning, SUM(call_earning_ledgers.agency_earning) as agency_earning, SUM(CASE WHEN call_sessions.type = "video" THEN call_earning_ledgers.billable_minutes ELSE 0 END) as video_call_minutes, SUM(CASE WHEN call_sessions.type = "video" THEN call_earning_ledgers.total_coins ELSE 0 END) as video_call_coins')
            ->groupBy('call_earning_ledgers.host_id', 'd')
            ->get()
            ->keyBy(fn ($row) => $row->d.':'.$row->host_id);

        $partAgg = LiveRoomParticipant::query()
            ->selectRaw('live_rooms.host_id as host_id,
                         DATE(live_room_participants.joined_at) as d,
                         COUNT(*) as participants_total,
                         COUNT(DISTINCT '.$this->participantIdentitySql().') as participants_unique')
            ->join('live_rooms', 'live_rooms.id', '=', 'live_room_participants.live_room_id')
            ->whereIn('live_rooms.host_id', $reportHostIds)
            ->whereBetween('live_room_participants.joined_at', [$from, $to])
            ->groupBy('live_rooms.host_id', 'd')
            ->get()
            ->keyBy(fn ($row) => $row->d.':'.$row->host_id);

        $days = collect();
        $period = new DatePeriod(
            $from->copy()->startOfDay(),
            new DateInterval('P1D'),
            $to->copy()->startOfDay()->addDay()
        );

        foreach ($period as $dt) {
            $key = $dt->format('Y-m-d');
            $dayFrom = Carbon::parse($key, config('app.timezone'))->startOfDay()->max($from);
            $dayTo = Carbon::parse($key, config('app.timezone'))->endOfDay()->min($to);
            foreach ($reportHostIds as $hid) {
                $host = $hostsById->get($hid);
                if (! $host) {
                    continue;
                }

                $aggregateKey = $key.':'.$hid;
                $gift = $giftAgg->get($aggregateKey);
                $pk = $pkAgg->get($aggregateKey);
                $call = $callAgg->get($aggregateKey);
                $participants = $partAgg->get($aggregateKey);
                $hostRooms = $roomsByHost->get($hid, $emptyRooms);

                $giftCoins = (int) ($gift->gift_coins ?? 0);
                $pkCoins = (int) ($pk->pk_coins ?? 0);
                $roomGiftCoins = max(0, $giftCoins - $pkCoins);
                $grossCoins = (int) ($call->video_call_coins ?? 0) + $roomGiftCoins + $pkCoins;

                $days->push([
                    'date' => $key,
                    'host_id' => $hid,
                    'host_user_id' => $host->user_id,
                    'rooms' => $this->countOverlappingRooms($hostRooms, $dayFrom, $dayTo),
                    'duration_min' => $this->sumLiveRoomMinutes($hostRooms, $dayFrom, $dayTo),
                    'participants_total' => (int) ($participants->participants_total ?? 0),
                    'participants_unique' => (int) ($participants->participants_unique ?? 0),
                    'call_count' => (int) ($call->call_count ?? 0),
                    'video_call_minutes' => (int) ($call->video_call_minutes ?? 0),
                    'video_call_coins' => (int) ($call->video_call_coins ?? 0),
                    'room_gift_coins' => $roomGiftCoins,
                    'gift_coins' => $giftCoins,
                    'gift_events' => (int) ($gift->gift_events ?? 0),
                    'pk_coins' => $pkCoins,
                    'pk_events' => (int) ($pk->pk_events ?? 0),
                    'gross_coins' => $grossCoins,
                ]);
            }
        }

        $rows = $days;

        if ($range === 'weekly') {
            $rows = $rows
                ->groupBy(fn ($row) => Carbon::parse($row['date'])->startOfWeek(Carbon::MONDAY)->format('Y-m-d'))
                ->flatMap(function ($weekRows, $weekStart) use ($roomsByHost, $emptyRooms, $from, $to) {
                    $weekFrom = Carbon::parse($weekStart, config('app.timezone'))->startOfDay()->max($from);
                    $weekTo = $weekFrom->copy()->endOfWeek(Carbon::SUNDAY)->endOfDay()->min($to);

                    return $weekRows->groupBy('host_id')->map(function ($group) use ($weekStart, $weekFrom, $weekTo, $roomsByHost, $emptyRooms) {
                        $grossCoins = (int) $group->sum('gross_coins');
                        $hostRooms = $roomsByHost->get($group->first()['host_id'], $emptyRooms);

                        return [
                            'week_start' => $weekStart,
                            'host_id' => $group->first()['host_id'],
                            'host_user_id' => $group->first()['host_user_id'],
                            'rooms' => $this->countOverlappingRooms($hostRooms, $weekFrom, $weekTo),
                            'duration_min' => $this->sumLiveRoomMinutes($hostRooms, $weekFrom, $weekTo),
                            'participants_total' => (int) $group->sum('participants_total'),
                            'participants_unique' => (int) $group->sum('participants_unique'),
                            'call_count' => (int) $group->sum('call_count'),
                            'video_call_minutes' => (int) $group->sum('video_call_minutes'),
                            'video_call_coins' => (int) $group->sum('video_call_coins'),
                            'room_gift_coins' => (int) $group->sum('room_gift_coins'),
                            'gift_coins' => (int) $group->sum('gift_coins'),
                            'gift_events' => (int) $group->sum('gift_events'),
                            'pk_coins' => (int) $group->sum('pk_coins'),
                            'pk_events' => (int) $group->sum('pk_events'),
                            'gross_coins' => $grossCoins,
                        ];
                    })->values();
                })
                ->values();
        } else {
            $rows = $rows->values();
        }

        return view('admin.reports.hosts', [
            'rows' => $rows,
            'hosts' => $hosts,
            'hostId' => $hostId,
            'search' => $search,
            'range' => $range,
            'from' => $from,
            'to' => $to,
            ...$this->hostReportViewData(),
        ]);
    }

    public function hostsCsv(Request $request): StreamedResponse
    {
        $request->merge(['range' => $request->input('range', 'daily')]);
        $view = $this->hosts($request);
        $data = $view->getData();
        $rows = collect($data['rows']);

        $filename = 'host-report-'.$data['range'].'-'.now()->format('Ymd_His').'.csv';
        $headers = [
            'Content-Type' => 'text/csv',
            'Content-Disposition' => "attachment; filename=\"{$filename}\"",
        ];

        return response()->stream(function () use ($rows, $data) {
            $out = fopen('php://output', 'w');
            fputcsv($out, $data['range'] === 'weekly'
                ? ['week_start', 'host_user_id', 'rooms', 'duration_min', 'participants_total', 'participants_unique', 'call_count', 'video_call_minutes', 'video_call_coins', 'room_gift_coins', 'gift_coins', 'gift_events', 'pk_coins', 'pk_events', 'gross_coins']
                : ['date', 'host_user_id', 'rooms', 'duration_min', 'participants_total', 'participants_unique', 'call_count', 'video_call_minutes', 'video_call_coins', 'room_gift_coins', 'gift_coins', 'gift_events', 'pk_coins', 'pk_events', 'gross_coins']
            );

            foreach ($rows as $row) {
                if ($data['range'] === 'weekly') {
                    fputcsv($out, [
                        $row['week_start'],
                        $row['host_user_id'],
                        $row['rooms'],
                        $row['duration_min'],
                        $row['participants_total'],
                        $row['participants_unique'],
                        $row['call_count'],
                        $row['video_call_minutes'],
                        $row['video_call_coins'],
                        $row['room_gift_coins'],
                        $row['gift_coins'],
                        $row['gift_events'],
                        $row['pk_coins'],
                        $row['pk_events'],
                        $row['gross_coins'],
                    ]);
                } else {
                    fputcsv($out, [
                        $row['date'],
                        $row['host_user_id'],
                        $row['rooms'],
                        $row['duration_min'],
                        $row['participants_total'],
                        $row['participants_unique'],
                        $row['call_count'],
                        $row['video_call_minutes'],
                        $row['video_call_coins'],
                        $row['room_gift_coins'],
                        $row['gift_coins'],
                        $row['gift_events'],
                        $row['pk_coins'],
                        $row['pk_events'],
                        $row['gross_coins'],
                    ]);
                }
            }
            fclose($out);
        }, 200, $headers);
    }

    public function hostShow(Host $host, Request $request)
    {
        $this->authorizeHostReport($request, $host);

        $timezone = (string) config('app.timezone', 'Asia/Kolkata');
        $from = $request->date('from', null, $timezone) ?: now($timezone)->subDays(6)->startOfDay();
        $to = $request->date('to', null, $timezone) ?: now($timezone)->endOfDay();
        $from = $from->copy()->startOfDay();
        $to = $to->copy()->endOfDay();

        $host->load(['user', 'agency', 'followers.user']);

        $callSessionsBase = CallSession::query()
            ->with(['caller', 'receiver', 'agency'])
            ->where('host_id', $host->id)
            ->whereBetween('created_at', [$from, $to]);
        $callBase = $this->hostCallEarningRangeQuery($host->id, $from, $to);

        $liveBase = $this->hostLiveRoomRangeQuery($host->id, $from, $to);

        $giftBase = $this->hostNonPkGiftRangeQuery($host->id, $from, $to);
        $pkBase = LiveRoomGiftEarningLedger::query()
            ->join('live_room_gifts', 'live_room_gifts.id', '=', 'live_room_gift_earning_ledgers.live_room_gift_id')
            ->join('live_room_pk_events', function ($join) {
                $join->on('live_room_pk_events.wallet_transaction_id', '=', 'live_room_gifts.transaction_id')
                    ->where('live_room_pk_events.event_type', '=', 'gift');
            })
            ->where('live_room_gift_earning_ledgers.host_id', $host->id)
            ->whereBetween('live_room_gift_earning_ledgers.created_at', [$from, $to]);

        $roomIds = (clone $liveBase)->pluck('id');
        $participantsBase = LiveRoomParticipant::query()->whereIn('live_room_id', $roomIds);

        $weeklyBreakdown = collect(CarbonPeriod::create($from->copy()->startOfWeek(Carbon::MONDAY), '1 week', $to))
            ->map(function ($weekStart) use ($host, $to) {
                $weekFrom = $weekStart->copy()->startOfDay();
                $weekTo = $weekStart->copy()->endOfWeek(Carbon::SUNDAY)->endOfDay()->min($to);

                $calls = $this->hostCallEarningRangeQuery($host->id, $weekFrom, $weekTo);
                $liveRooms = $this->hostLiveRoomRangeQuery($host->id, $weekFrom, $weekTo);
                $liveGifts = $this->hostNonPkGiftRangeQuery($host->id, $weekFrom, $weekTo);
                $pkGifts = LiveRoomGiftEarningLedger::query()
                    ->join('live_room_gifts', 'live_room_gifts.id', '=', 'live_room_gift_earning_ledgers.live_room_gift_id')
                    ->join('live_room_pk_events', function ($join) {
                        $join->on('live_room_pk_events.wallet_transaction_id', '=', 'live_room_gifts.transaction_id')
                            ->where('live_room_pk_events.event_type', '=', 'gift');
                    })
                    ->where('live_room_gift_earning_ledgers.host_id', $host->id)
                    ->whereBetween('live_room_gift_earning_ledgers.created_at', [$weekFrom, $weekTo]);

                return [
                    'week_start' => $weekFrom->format('Y-m-d'),
                    'calls' => (int) (clone $calls)->count(),
                    'video_calls' => (int) (clone $calls)->where('call_sessions.type', 'video')->count(),
                    'minutes' => (int) (clone $calls)->sum('call_earning_ledgers.billable_minutes'),
                    'call_coins' => (int) (clone $calls)->sum('call_earning_ledgers.total_coins'),
                    'host_earnings' => (int) (clone $calls)->sum('call_earning_ledgers.host_earning'),
                    'agency_earnings' => (int) (clone $calls)->sum('call_earning_ledgers.agency_earning'),
                    'live_rooms' => (int) (clone $liveRooms)->count(),
                    'live_minutes' => $this->sumLiveRoomMinutes((clone $liveRooms)->get(), $weekFrom, $weekTo),
                    'live_gift_coins' => (int) (clone $liveGifts)->sum('live_room_gift_earning_ledgers.total_coins'),
                    'live_host_earnings' => (int) (clone $liveGifts)->sum('live_room_gift_earning_ledgers.host_payout_coins'),
                    'live_agency_earnings' => (int) (clone $liveGifts)->sum('live_room_gift_earning_ledgers.agency_payout_coins'),
                    'pk_gift_coins' => (int) (clone $pkGifts)->sum('live_room_gift_earning_ledgers.total_coins'),
                    'pk_host_earnings' => (int) (clone $pkGifts)->sum('live_room_gift_earning_ledgers.host_payout_coins'),
                    'pk_agency_earnings' => (int) (clone $pkGifts)->sum('live_room_gift_earning_ledgers.agency_payout_coins'),
                    'pk_event_count' => (int) (clone $pkGifts)->count(),
                ];
            })
            ->filter(fn (array $row) => collect($row)->except('week_start')->sum() > 0)
            ->values();

        $report = [
            'host' => $host,
            'from' => $from,
            'to' => $to,
            'summary' => [
                'followers' => (int) $host->followers()->count(),
                'calls' => (int) (clone $callBase)->count(),
                'video_calls' => (int) (clone $callBase)->where('call_sessions.type', 'video')->count(),
                'completed_calls' => (int) (clone $callBase)->count(),
                'failed_calls' => (int) (clone $callSessionsBase)->whereIn('status', ['failed', 'missed', 'rejected'])->count(),
                'minutes' => (int) (clone $callBase)->sum('call_earning_ledgers.billable_minutes'),
                'call_coins' => (int) (clone $callBase)->sum('call_earning_ledgers.total_coins'),
                'host_earnings' => (int) (clone $callBase)->sum('call_earning_ledgers.host_earning'),
                'agency_earnings' => (int) (clone $callBase)->sum('call_earning_ledgers.agency_earning'),
                'live_rooms' => (int) (clone $liveBase)->count(),
                'live_minutes' => $this->sumLiveRoomMinutes((clone $liveBase)->get(), $from, $to),
                'live_gift_coins' => (int) (clone $giftBase)->sum('live_room_gift_earning_ledgers.total_coins'),
                'live_host_earnings' => (int) (clone $giftBase)->sum('live_room_gift_earning_ledgers.host_payout_coins'),
                'live_agency_earnings' => (int) (clone $giftBase)->sum('live_room_gift_earning_ledgers.agency_payout_coins'),
                'pk_gift_coins' => (int) (clone $pkBase)->sum('live_room_gift_earning_ledgers.total_coins'),
                'pk_host_earnings' => (int) (clone $pkBase)->sum('live_room_gift_earning_ledgers.host_payout_coins'),
                'pk_agency_earnings' => (int) (clone $pkBase)->sum('live_room_gift_earning_ledgers.agency_payout_coins'),
                'pk_event_count' => (int) (clone $pkBase)->count(),
                'participants_total' => (int) LiveRoomParticipant::query()
                    ->whereIn('live_room_id', $roomIds)
                    ->count(),
                'participants_unique' => (int) $participantsBase
                    ->get(['user_id', 'session_id'])
                    ->map(fn ($row) => $row->user_id ? 'user:'.$row->user_id : 'sess:'.$row->session_id)
                    ->filter()
                    ->unique()
                    ->count(),
            ],
            'weekly_breakdown' => $weeklyBreakdown,
            'recent_calls' => (clone $callSessionsBase)->latest('id')->limit(20)->get(),
            'recent_live_rooms' => (clone $liveBase)->latest('started_at')->limit(20)->get(),
            'followers' => $host->followers()->with('user')->latest('id')->limit(20)->get(),
        ];

        return view('admin.reports.host-show', [
            'report' => $report,
            ...$this->hostReportViewData($host),
        ]);
    }

    protected function hostReportQuery(Request $request): Builder
    {
        return Host::query();
    }

    protected function authorizeHostReport(Request $request, Host $host): void {}

    protected function hostReportViewData(?Host $host = null): array
    {
        return [
            'reportLayout' => 'layouts.admin-tailadmin',
            'hostReportsRouteName' => 'admin.reports.hosts',
            'hostReportsCsvRouteName' => 'admin.reports.hosts.csv',
            'hostReportShowRouteName' => 'admin.reports.hosts.show',
            'hostActionRoute' => $host ? route('admin.hosts.edit', $host) : null,
            'hostActionLabel' => 'Edit Host',
        ];
    }

    public function levels(Request $request)
    {
        $q = User::query()->with('level');
        if ($search = $request->string('q')->toString()) {
            $q->where(function ($query) use ($search) {
                $query->where('name', 'like', "%{$search}%")
                    ->orWhere('email', 'like', "%{$search}%");
            });
        }
        if ($request->filled('level_id')) {
            $q->where('level_id', $request->integer('level_id'));
        }

        $topSpenders = $q->orderByDesc('lifetime_spend_coins')->paginate(25)->withQueryString();
        $levels = UserLevel::query()->orderBy('sort_order')->get();
        $distribution = User::query()
            ->selectRaw('level_id, COUNT(*) as total')
            ->groupBy('level_id')
            ->pluck('total', 'level_id');
        $history = UserLevelHistory::query()
            ->with(['user', 'oldLevel', 'newLevel'])
            ->latest('id')
            ->limit(50)
            ->get();

        return view('admin.reports.levels', compact('topSpenders', 'levels', 'distribution', 'history'));
    }

    private function participantIdentitySql(): string
    {
        return match (DB::connection()->getDriverName()) {
            'sqlite', 'pgsql' => "COALESCE(CAST(user_id AS TEXT), 'sess:' || session_id)",
            default => "COALESCE(CAST(user_id AS CHAR), CONCAT('sess:', session_id))",
        };
    }

    private function hostLiveRoomRangeQuery(int $hostId, Carbon $from, Carbon $to)
    {
        return LiveRoom::query()
            ->where('host_id', $hostId)
            ->whereNotNull('started_at')
            ->where('started_at', '<=', $to)
            ->whereRaw('COALESCE(ended_at, last_activity_at, started_at) >= ?', [$from->toDateTimeString()]);
    }

    private function hostCallEarningRangeQuery(int $hostId, Carbon $from, Carbon $to)
    {
        return CallEarningLedger::query()
            ->join('call_sessions', 'call_sessions.id', '=', 'call_earning_ledgers.call_session_id')
            ->where('call_earning_ledgers.host_id', $hostId)
            ->where('call_sessions.status', 'ended')
            ->where('call_earning_ledgers.total_coins', '>', 0)
            ->whereBetween('call_earning_ledgers.created_at', [$from, $to]);
    }

    private function hostNonPkGiftRangeQuery(int $hostId, Carbon $from, Carbon $to)
    {
        return LiveRoomGiftEarningLedger::query()
            ->join('live_room_gifts', 'live_room_gifts.id', '=', 'live_room_gift_earning_ledgers.live_room_gift_id')
            ->leftJoin('live_room_pk_events', function ($join) {
                $join->on('live_room_pk_events.wallet_transaction_id', '=', 'live_room_gifts.transaction_id')
                    ->where('live_room_pk_events.event_type', '=', 'gift');
            })
            ->whereNull('live_room_pk_events.id')
            ->where('live_room_gift_earning_ledgers.host_id', $hostId)
            ->whereBetween('live_room_gift_earning_ledgers.created_at', [$from, $to]);
    }

    private function sumLiveRoomMinutes($rooms, Carbon $from, Carbon $to): int
    {
        return (int) $rooms->sum(function (LiveRoom $room) use ($from, $to) {
            $roomStart = $room->started_at?->copy();
            $roomEnd = ($room->ended_at ?? $room->last_activity_at ?? $room->started_at)?->copy();

            if (! $roomStart || ! $roomEnd) {
                return 0;
            }

            $effectiveStart = $roomStart->greaterThan($from) ? $roomStart : $from->copy();
            $effectiveEnd = $roomEnd->lessThan($to) ? $roomEnd : $to->copy();

            if ($effectiveEnd->lessThanOrEqualTo($effectiveStart)) {
                return 0;
            }

            return (int) floor($effectiveStart->diffInSeconds($effectiveEnd) / 60);
        });
    }

    private function countOverlappingRooms($rooms, Carbon $from, Carbon $to): int
    {
        return (int) $rooms->filter(function (LiveRoom $room) use ($from, $to) {
            $roomStart = $room->started_at?->copy();
            $roomEnd = ($room->ended_at ?? $room->last_activity_at ?? $room->started_at)?->copy();

            return $roomStart
                && $roomEnd
                && $roomStart->lessThanOrEqualTo($to)
                && $roomEnd->greaterThan($from);
        })->count();
    }
}
