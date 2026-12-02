<?php

use App\Http\Controllers\Api\AccountDeletionController;
use App\Http\Controllers\Api\AdminModerationController;
use App\Http\Controllers\Api\AppleIapNotificationController;
use App\Http\Controllers\Api\ApplicationApiController;
use App\Http\Controllers\Api\BannerController;
use App\Http\Controllers\Api\BannerTrackingController;
use App\Http\Controllers\Api\CallController;
use App\Http\Controllers\Api\CallReportApiController;
use App\Http\Controllers\Api\DashboardLeaderboardController;
use App\Http\Controllers\Api\EntryPackController;
use App\Http\Controllers\Api\FortuneWheelController;
use App\Http\Controllers\Api\GreedyGameController;
use App\Http\Controllers\Api\HostFollowController;
use App\Http\Controllers\Api\HostModerationController;
use App\Http\Controllers\Api\LevelController;
use App\Http\Controllers\Api\LiveRoomController;
use App\Http\Controllers\Api\LiveRoomGiftController;
use App\Http\Controllers\Api\LiveRoomIngestController;
use App\Http\Controllers\Api\LiveRoomPkController;
use App\Http\Controllers\Api\LiveRoomSeatRequestController;
use App\Http\Controllers\Api\MetaAppEventController;
use App\Http\Controllers\Api\NotificationApiController;
use App\Http\Controllers\Api\OpsController;
use App\Http\Controllers\Api\PlanController;
use App\Http\Controllers\Api\PresenceController;
use App\Http\Controllers\Api\ProfileController;
use App\Http\Controllers\Api\PushTokenController;
use App\Http\Controllers\Api\RazorpayWebhookController;
use App\Http\Controllers\Api\RechargeOrderController;
use App\Http\Controllers\Api\RechargePlanController;
use App\Http\Controllers\Api\SevenUpDownController;
use App\Http\Controllers\Api\SubscriptionController;
use App\Http\Controllers\Api\TeenPattiController;
use App\Http\Controllers\Api\UnblockRequestController;
use App\Http\Controllers\Api\UserBlockController;
use App\Http\Controllers\Api\UserReportController;
use App\Http\Controllers\Api\WalletApiController;
use App\Http\Controllers\Api\WsModerationController;
use App\Http\Controllers\Auth\DemoAuthApiController;
use App\Http\Controllers\Auth\FirebaseAuthApiController;
use App\Models\UserSubscription;
use App\Services\AppSettingsService;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Route;

Route::get('/ping', fn () => response()->json(['ok' => true, 'ts' => now()]));
Route::get('/app-config', fn (Request $request, AppSettingsService $settings) => response()->json([
    'ok' => true,
    'data' => $settings->publicAppPayload(
        $request->user('sanctum'),
        (($code = (int) $request->header('X-App-Version-Code', 0)) > 0 ? $code : null),
        $request->header('X-Client-Platform'),
    ),
]));
Route::get('/app/settings', fn (Request $request, AppSettingsService $settings) => response()->json([
    'ok' => true,
    'data' => $settings->publicAppPayload(
        $request->user('sanctum'),
        (($code = (int) $request->header('X-App-Version-Code', 0)) > 0 ? $code : null),
        $request->header('X-Client-Platform'),
    ),
]));
Route::get('/banners', [BannerController::class, 'index']);
Route::get('/health/live', [OpsController::class, 'live']);
Route::get('/health/ready', [OpsController::class, 'ready']);
Route::get('/metrics', [OpsController::class, 'metrics']);
Route::get('/recharge/plans', [RechargePlanController::class, 'index'])->middleware('feature_enabled:wallet_recharge_enabled');
Route::get('/games/teen-patti/public-snapshot', [TeenPattiController::class, 'publicSnapshot'])->middleware('feature_enabled:teen_patti_enabled,false');
Route::get('/games/greedy/public-snapshot', [GreedyGameController::class, 'publicSnapshot'])->middleware('feature_enabled:greedy_enabled,false');
Route::get('/games/seven-up-down/public-snapshot', [SevenUpDownController::class, 'publicSnapshot'])->middleware('feature_enabled:seven_up_down_enabled,false');
Route::get('/levels', [LevelController::class, 'index']);

// host/admin only
Route::middleware(['auth:sanctum', 'throttle:240,1'])->group(function () {
    Route::delete('/account', AccountDeletionController::class)->middleware('throttle:3,60');
    Route::get('/live/rooms', [LiveRoomController::class, 'index'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms', [LiveRoomController::class, 'createOrStart'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{live_room:room_id}/heartbeat', [LiveRoomController::class, 'heartbeat'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{live_room:room_id}/end', [LiveRoomController::class, 'end'])->middleware('live_room_feature_enabled');
    Route::get('/live/rooms/{room_id}/seat-requests', [LiveRoomSeatRequestController::class, 'index'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/seat-requests', [LiveRoomSeatRequestController::class, 'store'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/seat-requests/invite', [LiveRoomSeatRequestController::class, 'invite'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/seat-requests/{id}/accept', [LiveRoomSeatRequestController::class, 'accept'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/seat-requests/{id}/reject', [LiveRoomSeatRequestController::class, 'reject'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/seat-requests/{id}/cancel', [LiveRoomSeatRequestController::class, 'cancel'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/speakers/{user_id}/remove', [LiveRoomSeatRequestController::class, 'removeSpeaker'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/speakers/{user_id}/mute', [LiveRoomSeatRequestController::class, 'muteSpeaker'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/speakers/{user_id}/unmute', [LiveRoomSeatRequestController::class, 'unmuteSpeaker'])->middleware('live_room_feature_enabled');
    Route::get('/live/rooms/{room_id}/speakers', [LiveRoomSeatRequestController::class, 'speakers'])->middleware('live_room_feature_enabled');
    Route::get('/gifts', [LiveRoomGiftController::class, 'index'])->middleware('feature_enabled:gifts_enabled');
    Route::post('/live/rooms/{room_id}/gifts', [LiveRoomGiftController::class, 'store'])->middleware(['feature_enabled:gifts_enabled', 'live_room_feature_enabled']);
    Route::get('/notifications', [NotificationApiController::class, 'index']);
    Route::get('/notifications/unread-count', [NotificationApiController::class, 'unreadCount']); // NEW
    Route::post('/notifications/read', [NotificationApiController::class, 'markManyRead']);        // NEW
    Route::post('/notifications/{id}/read', [NotificationApiController::class, 'markRead']);
    Route::post('/notifications/read-all', [NotificationApiController::class, 'markAllRead']);
    Route::post('/push/register', [PushTokenController::class, 'register']);
    Route::post('/push/unregister', [PushTokenController::class, 'unregister']);
    Route::post('/marketing/meta-events', [MetaAppEventController::class, 'store'])->middleware('throttle:60,1');

    Route::get('/plans', [PlanController::class, 'index'])->middleware('feature_enabled:subscriptions_enabled');
    Route::post('/subscriptions', [SubscriptionController::class, 'purchase'])->middleware('feature_enabled:subscriptions_enabled');
    Route::get('/subscriptions/me', [SubscriptionController::class, 'mine'])->middleware('feature_enabled:subscriptions_enabled');
    Route::post('/subscriptions/{id}/cancel', [SubscriptionController::class, 'cancel'])->middleware('feature_enabled:subscriptions_enabled');
    Route::get('/subscriptions/welcome-tip', [\App\Http\Controllers\Api\SubscriptionController::class, 'welcomeTip'])->middleware('feature_enabled:subscriptions_enabled');
    Route::post('/subscriptions/welcome-tip/ack', [\App\Http\Controllers\Api\SubscriptionController::class, 'ackWelcomeTip'])->middleware('feature_enabled:subscriptions_enabled');
    Route::get('/profile', [ProfileController::class, 'show']);
    Route::get('/profile/users/{user}', [ProfileController::class, 'publicShow']);
    Route::get('/profile/host-earnings-report', [ProfileController::class, 'hostEarningsReport']);
    Route::get('/dashboard/leaderboards', [DashboardLeaderboardController::class, 'index'])->withoutMiddleware('throttle:60,1')->middleware('throttle:240,1');
    Route::put('/profile', [ProfileController::class, 'update']);
    Route::post('/profile/avatar', [ProfileController::class, 'avatar']);
    Route::get('/me/blocked-users', [UserBlockController::class, 'index']);
    Route::post('/me/blocked-users/{user}', [UserBlockController::class, 'store']);
    Route::delete('/me/blocked-users/{user}', [UserBlockController::class, 'destroy']);
    Route::post('/app/activity', function (Request $request) {
        $result = app(\App\Services\AppActivityService::class)->recordDailyActivity($request->user());

        return response()->json([
            'ok' => true,
            'data' => [
                'streak_updated' => (bool) ($result['updated'] ?? false),
                'current_login_streak_days' => (int) ($result['current_login_streak_days'] ?? 0),
                'max_login_streak_days' => (int) ($result['max_login_streak_days'] ?? 0),
            ],
        ]);
    });
    Route::get('/me/following', [HostFollowController::class, 'following']);
    Route::get('/me/followers', [HostFollowController::class, 'followers']);
    Route::get('/hosts/{host}/follow-state', [HostFollowController::class, 'state']);
    Route::get('/hosts/by-user/{user}/follow-state', [HostFollowController::class, 'stateByUser']);
    Route::post('/hosts/{host}/follow', [HostFollowController::class, 'follow']);
    Route::delete('/hosts/{host}/follow', [HostFollowController::class, 'unfollow']);
    Route::get('/me/applications', [ApplicationApiController::class, 'index']);
    Route::post('/agency/apply', [ApplicationApiController::class, 'applyAgency']);
    Route::post('/host/apply', [ApplicationApiController::class, 'applyHost']);
    Route::get('/wallet/summary', [WalletApiController::class, 'summary']);
    Route::get('/wallet/transactions', [WalletApiController::class, 'transactions']);
    Route::get('/games/teen-patti', [TeenPattiController::class, 'snapshot'])->middleware('feature_enabled:teen_patti_enabled');
    Route::get('/games/teen-patti/history', [TeenPattiController::class, 'history'])->middleware('feature_enabled:teen_patti_enabled');
    Route::post('/games/teen-patti/bets', [TeenPattiController::class, 'placeBet'])->middleware('feature_enabled:teen_patti_enabled');
    Route::get('/games/greedy', [GreedyGameController::class, 'snapshot'])->middleware('feature_enabled:greedy_enabled');
    Route::get('/games/greedy/history', [GreedyGameController::class, 'history'])->middleware('feature_enabled:greedy_enabled');
    Route::post('/games/greedy/bets', [GreedyGameController::class, 'placeBet'])->middleware('feature_enabled:greedy_enabled');
    Route::get('/games/seven-up-down', [SevenUpDownController::class, 'snapshot'])->middleware('feature_enabled:seven_up_down_enabled');
    Route::get('/games/seven-up-down/history', [SevenUpDownController::class, 'history'])->middleware('feature_enabled:seven_up_down_enabled');
    Route::post('/games/seven-up-down/bets', [SevenUpDownController::class, 'placeBet'])->middleware('feature_enabled:seven_up_down_enabled');
    Route::get('/games/fortune-wheel', [FortuneWheelController::class, 'snapshot'])->middleware('feature_enabled:fortune_wheel_enabled');
    Route::post('/games/fortune-wheel/spin', [FortuneWheelController::class, 'spin'])->middleware('feature_enabled:fortune_wheel_enabled');
    Route::get('/games/fortune-wheel/history', [FortuneWheelController::class, 'history'])->middleware('feature_enabled:fortune_wheel_enabled');
    Route::get('/entry-packs', [EntryPackController::class, 'index'])->middleware('feature_enabled:entry_effects_enabled');
    Route::post('/entry-packs/{entryPack}/purchase', [EntryPackController::class, 'purchase'])->middleware('feature_enabled:entry_effects_enabled');
    Route::get('/me/entry-pack', [EntryPackController::class, 'mine'])->middleware('feature_enabled:entry_effects_enabled');
    Route::post('/me/entry-pack/{entryPack}/activate', [EntryPackController::class, 'activate'])->middleware('feature_enabled:entry_effects_enabled');
    Route::post('/live/rooms/{room_id}/pk/invite', [LiveRoomPkController::class, 'invite'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::post('/live/rooms/{room_id}/pk/{battle_id}/accept', [LiveRoomPkController::class, 'accept'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::post('/live/rooms/{room_id}/pk/{battle_id}/reject', [LiveRoomPkController::class, 'reject'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::post('/live/rooms/{room_id}/pk/{battle_id}/cancel', [LiveRoomPkController::class, 'cancel'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::post('/live/rooms/{room_id}/pk/{battle_id}/end', [LiveRoomPkController::class, 'end'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::get('/live/rooms/{room_id}/pk/active', [LiveRoomPkController::class, 'active'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::get('/live/rooms/{room_id}/pk/history', [LiveRoomPkController::class, 'history'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::get('/live/rooms/{room_id}/pk/{battle_id}/media-token', [LiveRoomPkController::class, 'mediaToken'])->middleware(['feature_enabled:pk_battles_enabled', 'live_room_feature_enabled']);
    Route::get('/host/blocked-users', [HostModerationController::class, 'blockedUsers']);
    Route::post('/host/block-user', [HostModerationController::class, 'blockUser']);
    Route::post('/host/unblock-user', [HostModerationController::class, 'unblockUser']);
    Route::post('/host/kick-user', [HostModerationController::class, 'kickUser']);
    Route::get('/host/moderation-history', [HostModerationController::class, 'history']);
    Route::get('/host/unblock-requests', [HostModerationController::class, 'unblockRequests']);
    Route::post('/host/unblock-requests/{id}/approve', [HostModerationController::class, 'approveUnblockRequest']);
    Route::post('/host/unblock-requests/{id}/reject', [HostModerationController::class, 'rejectUnblockRequest']);
    Route::post('/reports', [UserReportController::class, 'store'])->middleware('throttle:10,1');
    Route::get('/reports/my', [UserReportController::class, 'mine']);
    Route::post('/unblock-requests', [UnblockRequestController::class, 'store'])->middleware('throttle:5,1');
    Route::get('/unblock-requests/my', [UnblockRequestController::class, 'mine']);
    Route::get('/recharge/orders', [RechargeOrderController::class, 'index'])->middleware('feature_enabled:wallet_recharge_enabled');
    Route::post('/recharge/orders', [RechargeOrderController::class, 'store'])->middleware('feature_enabled:wallet_recharge_enabled');
    Route::post('/recharge/orders/{orderId}/verify', [RechargeOrderController::class, 'verify'])->middleware('feature_enabled:wallet_recharge_enabled');
    Route::post('/recharge/apple/verify', [RechargeOrderController::class, 'verifyApple'])->middleware('feature_enabled:wallet_recharge_enabled');

    Route::post('/live/rooms/{room_id}/request-call', [CallController::class, 'requestFromLiveRoom'])->middleware(['feature_enabled:host_calling_enabled', 'live_room_feature_enabled']);
    Route::post('/calls/{call}/accept', [CallController::class, 'accept'])->middleware('feature_enabled:host_calling_enabled');
    Route::post('/calls/{call}/reject', [CallController::class, 'reject'])->middleware('feature_enabled:host_calling_enabled');
    Route::post('/calls/{call}/end', [CallController::class, 'end'])->middleware('feature_enabled:host_calling_enabled');
    Route::get('/calls/history', [CallController::class, 'history'])->middleware('feature_enabled:host_calling_enabled');
    Route::get('/calls/{call}/token', [CallController::class, 'token'])->middleware('feature_enabled:host_calling_enabled');

    Route::get('/admin/calls', [CallReportApiController::class, 'adminCalls']);
    Route::get('/admin/calls/summary', [CallReportApiController::class, 'adminSummary']);
    Route::get('/admin/calls/export', [CallReportApiController::class, 'adminExport']);
    Route::get('/agency/calls', [CallReportApiController::class, 'agencyCalls']);
    Route::get('/agency/calls/summary', [CallReportApiController::class, 'agencySummary']);
    Route::get('/agency/calls/export', [CallReportApiController::class, 'agencyExport']);
    Route::get('/host/calls', [CallReportApiController::class, 'hostCalls']);
    Route::get('/host/calls/summary', [CallReportApiController::class, 'hostSummary']);
    Route::get('/admin/blocked-users', [AdminModerationController::class, 'blockedUsers']);
    Route::post('/admin/unblock-user', [AdminModerationController::class, 'unblockUser']);
    Route::get('/admin/personal-blocks', [AdminModerationController::class, 'personalBlocks']);
    Route::delete('/admin/personal-blocks/{id}', [AdminModerationController::class, 'destroyPersonalBlock']);
    Route::get('/admin/reports', [AdminModerationController::class, 'reports']);
    Route::post('/admin/reports/{id}/review', [AdminModerationController::class, 'reviewReport']);
    Route::get('/admin/moderation-history', [AdminModerationController::class, 'history']);
    Route::get('/admin/moderation-rules', [AdminModerationController::class, 'rules']);
    Route::post('/admin/moderation-rules', [AdminModerationController::class, 'storeRule']);
    Route::put('/admin/moderation-rules/{id}', [AdminModerationController::class, 'updateRule']);
    Route::delete('/admin/moderation-rules/{id}', [AdminModerationController::class, 'deleteRule']);
    Route::get('/admin/moderation-analytics', [AdminModerationController::class, 'analytics']);

});

Route::middleware(['auth:sanctum', 'throttle:240,1', 'feature_enabled:host_calling_enabled'])->group(function () {
    Route::post('/ws/presence', [PresenceController::class, 'socketStatus']);
});

Route::middleware('throttle:120,1')->group(function () {
    Route::get('/live/rooms/{room_id}/access', [LiveRoomIngestController::class, 'access'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/join', [LiveRoomIngestController::class, 'join'])->middleware('live_room_feature_enabled');
    Route::post('/live/rooms/{room_id}/leave', [LiveRoomIngestController::class, 'leave'])->middleware('live_room_feature_enabled');
});

Route::middleware('throttle:240,1')->group(function () {
    Route::post('/banners/{banner}/impression', [BannerTrackingController::class, 'impression']);
    Route::post('/banners/{banner}/click', [BannerTrackingController::class, 'click']);
});

Route::post('/auth/firebase/login', [FirebaseAuthApiController::class, 'login']);
Route::post('/auth/demo/login', DemoAuthApiController::class)->middleware('throttle:5,1');
Route::post('/payments/razorpay/webhook', RazorpayWebhookController::class)->middleware('throttle:120,1');
Route::post('/payments/apple/notifications', AppleIapNotificationController::class)->middleware('throttle:120,1');
Route::middleware('auth:sanctum')->post('/auth/logout', [FirebaseAuthApiController::class, 'logout']);

// Example of an authenticated API route:
Route::middleware('auth:sanctum')->get('/me', fn (\Illuminate\Http\Request $r) => $r->user());
Route::middleware('auth:sanctum')->get('/ws/verify', function (\Illuminate\Http\Request $r) {
    $u = $r->user();
    $u->loadMissing('level');
    $roleNames = method_exists($u, 'getRoleNames')
        ? $u->getRoleNames()->map(fn ($role) => strtolower((string) $role))->values()->all()
        : [];
    $activeSub = UserSubscription::query()
        ->with('plan:id,name')
        ->where('user_id', $u->id)
        ->where('status', 'active')
        ->where(function ($query) {
            $query->whereNull('starts_at')->orWhere('starts_at', '<=', now()->copy()->addSeconds(5));
        })
        ->where(function ($query) {
            $query->whereNull('ends_at')->orWhere('ends_at', '>', now()->copy()->subSeconds(5));
        })
        ->latest('ends_at')
        ->latest('id')
        ->first();
    $planName = strtolower((string) ($activeSub?->plan?->name ?? ''));
    $isVip = in_array('vip', $roleNames, true)
        || in_array('premium', $roleNames, true)
        || str_contains($planName, 'vip')
        || str_contains($planName, 'premium')
        || str_contains($planName, 'elite')
        || str_contains($planName, 'platinum')
        || str_contains($planName, 'gold');

    return [
        'id' => $u->id,
        'name' => $u->name,
        'blocked' => (bool) $u->is_blocked,
        'avatar_url' => $u->avatar_url,
        'level' => $u->level?->level !== null ? (int) $u->level->level : null,
        'is_vip' => $isVip,
        'roles' => method_exists($u, 'getRoleNames') ? $u->getRoleNames()->values()->all() : [],
        'game_access' => app(\App\Services\GameAccessService::class)->userAccessMap($u),
        'blocked_user_ids' => app(\App\Services\UserBlockService::class)->blockedUserIds($u),
    ];
});
Route::middleware('throttle:240,1')->get('/ws/app-config', function (Request $request, AppSettingsService $settings) {
    $expected = trim((string) config('services.websocket.internal_key', ''));
    $provided = trim((string) $request->header('X-WS-Internal-Key', ''));

    if ($expected !== '') {
        abort_unless(hash_equals($expected, $provided), 403);
    }

    return response()->json([
        'ok' => true,
        'data' => $settings->websocketServerPayload(),
    ]);
});
Route::middleware('auth:sanctum')->post('/ws/rooms/join-check', [WsModerationController::class, 'joinCheck']);
Route::middleware('auth:sanctum')->post('/ws/rooms/chat-check', [WsModerationController::class, 'chatCheck']);
Route::middleware('throttle:240,1')->get('/ws/moderation/snapshot', [WsModerationController::class, 'snapshot']);
Route::middleware('throttle:240,1')->post('/ws/moderation/persist-chat-action', [WsModerationController::class, 'persistChatAction']);
Route::middleware('throttle:240,1')->get('/ws/games/teen-patti/snapshot', [TeenPattiController::class, 'internalSnapshot']);
Route::middleware('throttle:240,1')->get('/ws/games/greedy/snapshot', [GreedyGameController::class, 'internalSnapshot']);
Route::middleware('throttle:240,1')->get('/ws/games/seven-up-down/snapshot', [SevenUpDownController::class, 'internalSnapshot']);

Route::post('/internal/shared-games/{game}/{operation}', \App\Http\Controllers\Api\SharedGameEngineController::class)
    ->whereIn('operation', ['status', 'bet', 'ack', 'refund']);
