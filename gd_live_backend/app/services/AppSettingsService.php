<?php

namespace App\Services;

use App\Models\AppSetting;
use App\Models\User;
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\Schema;

class AppSettingsService
{
    // Match the current iOS binary. Change only with a reviewed iOS game release.
    private const IOS_GAMES_IN_APP = false;

    private const SETTINGS_CACHE_KEY = 'app_settings:all:v1';

    private const PUBLIC_APP_CONFIG_CACHE_KEY = 'app_config:public:v5';

    public const APP_DEFINITIONS = [
        'app_features.maintenance_mode_enabled' => [
            'label' => 'Maintenance Mode',
            'type' => 'boolean',
            'group' => 'general',
            'default' => false,
            'hint' => 'Blocks non-admin web and API traffic with a maintenance response.',
        ],
        'app_features.force_app_upgrade_enabled' => [
            'label' => 'Force App Upgrade',
            'type' => 'boolean',
            'group' => 'general',
            'default' => false,
            'hint' => 'Signals clients that a mandatory upgrade flow should be enforced.',
        ],
        'app_features.demo_login_enabled' => [
            'label' => 'Demo Account Login',
            'type' => 'boolean',
            'group' => 'general',
            'default' => false,
            'hint' => 'Allows the configured review account to sign in from the hidden triple-tap logo flow.',
        ],
        'app_features.demo_login_email' => [
            'label' => 'Demo Account Email',
            'type' => 'string',
            'input_type' => 'email',
            'group' => 'general',
            'default' => '',
            'hint' => 'Must match an existing user. This email is never included in the public app settings payload.',
        ],
        'app_features.android_min_version_code' => [
            'label' => 'Android Min Version Code',
            'type' => 'integer',
            'group' => 'general',
            'default' => 1,
            'min' => 1,
            'hint' => 'Minimum Android build number allowed when force upgrade is enabled.',
        ],
        'app_features.android_min_version_name' => [
            'label' => 'Android Min Version Name',
            'type' => 'string',
            'group' => 'general',
            'default' => '1.0.0',
            'hint' => 'Human-readable Android version label shown in admin and app payloads.',
        ],
        'app_features.android_update_message' => [
            'label' => 'Android Update Message',
            'type' => 'string',
            'group' => 'general',
            'default' => 'Please update GD Live to continue using the app.',
            'hint' => 'Blocking message shown to Android users during a mandatory upgrade.',
        ],
        'app_features.ios_min_version_code' => [
            'label' => 'iOS Min Build Number',
            'type' => 'integer',
            'group' => 'general',
            'default' => 1,
            'min' => 1,
            'hint' => 'Minimum iOS CFBundleVersion allowed when force upgrade is enabled.',
        ],
        'app_features.ios_min_version_name' => [
            'label' => 'iOS Min Version Name',
            'type' => 'string',
            'group' => 'general',
            'default' => '1.0.0',
            'hint' => 'Human-readable iOS version label shown in admin and app payloads.',
        ],
        'app_features.ios_update_message' => [
            'label' => 'iOS Update Message',
            'type' => 'string',
            'group' => 'general',
            'default' => 'Please update GD Live from the App Store to continue.',
            'hint' => 'Blocking message shown to iOS users during a mandatory upgrade.',
        ],
        'app_features.platform.android.video_rooms_enabled' => [
            'label' => 'Video Rooms',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.pk_battles_enabled' => [
            'label' => 'PK Battles',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.gifts_enabled' => [
            'label' => 'Gifts',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.subscriptions_enabled' => [
            'label' => 'Subscriptions',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.entry_effects_enabled' => [
            'label' => 'Entry Effects',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.wallet_recharge_enabled' => [
            'label' => 'Wallet Recharge',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.host_calling_enabled' => [
            'label' => 'Host Calling',
            'type' => 'boolean',
            'group' => 'android',
            'default' => true,
        ],
        'app_features.platform.android.teen_patti_enabled' => [
            'label' => 'Teen Patti',
            'type' => 'boolean',
            'group' => 'android',
            'default' => false,
        ],
        'app_features.platform.android.greedy_enabled' => [
            'label' => 'Greedy',
            'type' => 'boolean',
            'group' => 'android',
            'default' => false,
        ],
        'app_features.platform.android.fortune_wheel_enabled' => [
            'label' => 'Fortune Wheel',
            'type' => 'boolean',
            'group' => 'android',
            'default' => false,
        ],
        'app_features.platform.android.seven_up_down_enabled' => [
            'label' => 'Lucky 7',
            'type' => 'boolean',
            'group' => 'android',
            'default' => false,
        ],
        'app_features.platform.android.video_room_games_enabled' => [
            'label' => 'Video Room Games Strip',
            'type' => 'boolean',
            'group' => 'android',
            'default' => false,
        ],
        'app_features.platform.ios.video_rooms_enabled' => [
            'label' => 'Video Rooms',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
        ],
        'app_features.platform.ios.pk_battles_enabled' => [
            'label' => 'PK Battles',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
        ],
        'app_features.platform.ios.gifts_enabled' => [
            'label' => 'Gifts',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
        ],
        'app_features.platform.ios.subscriptions_enabled' => [
            'label' => 'Subscriptions',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
        ],
        'app_features.platform.ios.entry_effects_enabled' => [
            'label' => 'Entry Effects',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
        ],
        'app_features.platform.ios.wallet_recharge_enabled' => [
            'label' => 'Wallet Recharge',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
            'hint' => 'Enables Razorpay wallet recharge in the iOS app.',
        ],
        'app_features.platform.ios.host_calling_enabled' => [
            'label' => 'Host Calling',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => true,
        ],
        'app_features.platform.ios.teen_patti_enabled' => [
            'label' => 'Teen Patti',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => false,
            'hint' => 'Unavailable in the current iOS app binary. This switch alone cannot enable it.',
        ],
        'app_features.platform.ios.greedy_enabled' => [
            'label' => 'Greedy',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => false,
            'hint' => 'Unavailable in the current iOS app binary. This switch alone cannot enable it.',
        ],
        'app_features.platform.ios.fortune_wheel_enabled' => [
            'label' => 'Fortune Wheel',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => false,
            'hint' => 'Unavailable in the current iOS app binary. This switch alone cannot enable it.',
        ],
        'app_features.platform.ios.seven_up_down_enabled' => [
            'label' => 'Lucky 7',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => false,
            'hint' => 'Unavailable in the current iOS app binary. This switch alone cannot enable it.',
        ],
        'app_features.platform.ios.video_room_games_enabled' => [
            'label' => 'Video Room Games Strip',
            'type' => 'boolean',
            'group' => 'ios',
            'default' => false,
            'hint' => 'Unavailable in the current iOS app binary. This switch alone cannot enable it.',
        ],
    ];

    public const CALL_DEFINITIONS = [
        'calls.video_coin_rate_per_minute' => [
            'label' => 'Video Call Rate / min',
            'type' => 'integer',
            'min' => 1,
            'hint' => 'Global default used when a host-specific video rate is empty.',
        ],
        'calls.minimum_balance_to_start_call' => [
            'label' => 'Minimum Balance To Start Call',
            'type' => 'integer',
            'min' => 0,
            'hint' => 'Effective minimum is max(minimum balance, selected call rate).',
        ],
        'calls.minimum_billable_minutes' => [
            'label' => 'Minimum Billable Minutes',
            'type' => 'integer',
            'min' => 1,
            'hint' => 'Billing rounds up duration, then applies this minimum.',
        ],
        'calls.ringing_timeout_seconds' => [
            'label' => 'Ringing Timeout Seconds',
            'type' => 'integer',
            'min' => 5,
            'hint' => 'Pending/ringing calls beyond this limit are marked missed.',
        ],
    ];

    public const LIVE_ROOM_DEFINITIONS = [
        'live_rooms.video.max_participants' => [
            'label' => 'Video Max Participants',
            'type' => 'integer',
            'min' => 2,
            'max' => 500,
            'hint' => 'Default participant cap applied when a video room is created without an explicit override.',
        ],
        'live_rooms.video.max_speakers' => [
            'label' => 'Video Max Speakers',
            'type' => 'integer',
            'min' => 1,
            'max' => 100,
            'hint' => 'Default speaker cap for video rooms. Must stay lower than video max participants.',
        ],
        'live_rooms.speaker_requests.video_auto_approve' => [
            'label' => 'Automatically Approve Video Speaker Requests',
            'type' => 'boolean',
            'default' => false,
            'hint' => 'When enabled, eligible video-room viewers become speakers immediately. When disabled, the video-room host must approve each request.',
        ],
        'live_rooms.pk.default_duration_seconds' => [
            'label' => 'PK Battle Duration Seconds',
            'type' => 'integer',
            'min' => 60,
            'max' => 900,
            'default' => 300,
            'hint' => 'Admin-controlled PK battle timer. 300 seconds equals 5 minutes.',
        ],
    ];

    public const GAME_DEFINITIONS = [
        'games.teen_patti.enabled' => [
            'label' => 'Enable Teen Patti Engine',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Server-side master switch. Disables rounds, betting, and settlement when off.',
        ],
        'games.teen_patti.visible_in_video_room_strip' => [
            'label' => 'Show In Video Room Strip',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => true,
            'hint' => 'Controls whether the Games entry appears in the video room action strip.',
        ],
        'games.teen_patti.fake_bets_enabled' => [
            'label' => 'Enable Fake Bets Display',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Adds virtual pot volume for player-facing game screens only. These bets are not stored or settled.',
        ],
        'games.teen_patti.min_bet' => [
            'label' => 'Minimum Bet',
            'type' => 'integer',
            'group' => 'limits',
            'default' => 10,
            'min' => 1,
            'hint' => 'Lowest allowed coin amount per bet.',
        ],
        'games.teen_patti.max_bet' => [
            'label' => 'Maximum Bet',
            'type' => 'integer',
            'group' => 'limits',
            'default' => 5000,
            'min' => 1,
            'hint' => 'Highest allowed coin amount per bet.',
        ],
        'games.teen_patti.round_duration_seconds' => [
            'label' => 'Round Duration Seconds',
            'type' => 'integer',
            'group' => 'timing',
            'default' => 30,
            'min' => 10,
            'hint' => 'Base round duration used by the realtime game loop.',
        ],
        'games.teen_patti.betting_lock_seconds' => [
            'label' => 'Bet Lock Seconds',
            'type' => 'integer',
            'group' => 'timing',
            'default' => 5,
            'min' => 2,
            'hint' => 'How many seconds before reveal betting is locked.',
        ],
        'games.teen_patti.result_display_seconds' => [
            'label' => 'Result Display Seconds',
            'type' => 'integer',
            'group' => 'timing',
            'default' => 6,
            'min' => 3,
            'hint' => 'How long result state remains before the next round begins.',
        ],
        'games.teen_patti.payout_multiplier' => [
            'label' => 'Payout Multiplier',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 3,
            'min' => 2,
            'hint' => 'Winning bets are credited with bet amount multiplied by this value.',
        ],
        'games.teen_patti.winning_strategy_mode' => [
            'label' => 'Winning Strategy',
            'type' => 'string',
            'group' => 'economy',
            'default' => 'treasury_affordable',
            'options' => ['random', 'minimum_bet', 'highest_bet', 'probability', 'treasury_affordable'],
            'hint' => 'Server-side winner selection strategy for round settlement.',
        ],
        'games.greedy.enabled' => [
            'label' => 'Enable Greedy Engine',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Server-side master switch. Disables Greedy rounds, betting, and settlement when off.',
        ],
        'games.greedy.visible_in_video_room_strip' => [
            'label' => 'Show Greedy In Video Room Strip',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => true,
            'hint' => 'Controls whether Greedy appears in the video room games sheet.',
        ],
        'games.greedy.fake_bets_enabled' => [
            'label' => 'Enable Greedy Fake Bets Display',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Adds virtual Greedy pot volume for player-facing screens only. These bets are not stored or settled.',
        ],
        'games.greedy.min_bet' => [
            'label' => 'Greedy Minimum Bet',
            'type' => 'integer',
            'group' => 'limits',
            'default' => 10,
            'min' => 1,
            'hint' => 'Lowest allowed coin amount per Greedy bet.',
        ],
        'games.greedy.max_bet' => [
            'label' => 'Greedy Maximum Bet',
            'type' => 'integer',
            'group' => 'limits',
            'default' => 5000,
            'min' => 1,
            'hint' => 'Highest allowed coin amount per Greedy bet.',
        ],
        'games.greedy.round_duration_seconds' => [
            'label' => 'Greedy Round Duration Seconds',
            'type' => 'integer',
            'group' => 'timing',
            'default' => 30,
            'min' => 10,
            'hint' => 'Base Greedy round duration used by the realtime game loop.',
        ],
        'games.greedy.betting_lock_seconds' => [
            'label' => 'Greedy Bet Lock Seconds',
            'type' => 'integer',
            'group' => 'timing',
            'default' => 5,
            'min' => 2,
            'hint' => 'How many seconds before the wheel result betting is locked.',
        ],
        'games.greedy.result_display_seconds' => [
            'label' => 'Greedy Result Display Seconds',
            'type' => 'integer',
            'group' => 'timing',
            'default' => 6,
            'min' => 3,
            'hint' => 'How long Greedy result state remains before the next round begins.',
        ],
        'games.greedy.winning_strategy_mode' => [
            'label' => 'Greedy Winning Strategy',
            'type' => 'string',
            'group' => 'economy',
            'default' => 'probability',
            'options' => ['random', 'minimum_bet', 'highest_bet', 'probability', 'treasury_affordable'],
            'hint' => 'Server-side winner selection strategy for Greedy round settlement.',
        ],
        'games.greedy.multiplier_a' => [
            'label' => 'Pot A Multiplier',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 2,
            'min' => 2,
            'hint' => 'Payout multiplier for pot A.',
        ],
        'games.greedy.multiplier_b' => [
            'label' => 'Pot B Multiplier',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 3,
            'min' => 2,
            'hint' => 'Payout multiplier for pot B.',
        ],
        'games.greedy.multiplier_c' => [
            'label' => 'Pot C Multiplier',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 5,
            'min' => 2,
            'hint' => 'Payout multiplier for pot C.',
        ],
        'games.greedy.multiplier_d' => [
            'label' => 'Pot D Multiplier',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 10,
            'min' => 2,
            'hint' => 'Payout multiplier for pot D.',
        ],
        'games.greedy.sectors_a' => [
            'label' => 'Pot A Sectors',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 22,
            'min' => 1,
            'hint' => 'How many weighted wheel sectors map to pot A.',
        ],
        'games.greedy.sectors_b' => [
            'label' => 'Pot B Sectors',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 14,
            'min' => 1,
            'hint' => 'How many weighted wheel sectors map to pot B.',
        ],
        'games.greedy.sectors_c' => [
            'label' => 'Pot C Sectors',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 8,
            'min' => 1,
            'hint' => 'How many weighted wheel sectors map to pot C.',
        ],
        'games.greedy.sectors_d' => [
            'label' => 'Pot D Sectors',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 4,
            'min' => 1,
            'hint' => 'How many weighted wheel sectors map to pot D.',
        ],
        'games.seven_up_down.enabled' => [
            'label' => 'Enable Lucky 7 Engine',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Server-side master switch for rounds, betting, dice results, and settlement.',
        ],
        'games.seven_up_down.visible_in_video_room_strip' => [
            'label' => 'Show In Video Room Strip',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => true,
        ],
        'games.seven_up_down.fake_bets_enabled' => [
            'label' => 'Enable Fake Bets Display',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Adds display-only volume; fake bets are never stored or settled.',
        ],
        'games.seven_up_down.min_bet' => [
            'label' => 'Minimum Bet', 'type' => 'integer', 'group' => 'limits', 'default' => 10, 'min' => 1,
        ],
        'games.seven_up_down.max_bet' => [
            'label' => 'Maximum Bet', 'type' => 'integer', 'group' => 'limits', 'default' => 5000, 'min' => 1,
        ],
        'games.seven_up_down.round_duration_seconds' => [
            'label' => 'Round Duration Seconds', 'type' => 'integer', 'group' => 'timing', 'default' => 30, 'min' => 10,
        ],
        'games.seven_up_down.betting_lock_seconds' => [
            'label' => 'Dice Roll / Bet Lock Seconds', 'type' => 'integer', 'group' => 'timing', 'default' => 5, 'min' => 2,
        ],
        'games.seven_up_down.result_display_seconds' => [
            'label' => 'Result Display Seconds', 'type' => 'integer', 'group' => 'timing', 'default' => 6, 'min' => 3,
        ],
        'games.seven_up_down.winning_strategy_mode' => [
            'label' => 'Winning Strategy',
            'type' => 'string',
            'group' => 'economy',
            'default' => 'probability',
            'options' => ['random', 'minimum_bet', 'highest_bet', 'probability', 'treasury_affordable'],
        ],
        'games.seven_up_down.multiplier_down' => [
            'label' => '7 Down Multiplier', 'type' => 'integer', 'group' => 'economy', 'default' => 3, 'min' => 2,
        ],
        'games.seven_up_down.multiplier_seven' => [
            'label' => 'Exact 7 Multiplier', 'type' => 'integer', 'group' => 'economy', 'default' => 4, 'min' => 2,
        ],
        'games.seven_up_down.multiplier_up' => [
            'label' => '7 Up Multiplier', 'type' => 'integer', 'group' => 'economy', 'default' => 3, 'min' => 2,
        ],
        'games.seven_up_down.weight_down' => [
            'label' => 'Probability Mode: 7 Down Weight',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 15,
            'min' => 1,
            'hint' => 'Used only by the probability strategy. Treasury Affordable follows the Teen Patti affordability flow.',
        ],
        'games.seven_up_down.weight_seven' => [
            'label' => 'Probability Mode: Exact 7 Weight',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 6,
            'min' => 1,
            'hint' => 'Used only by the probability strategy. Treasury Affordable follows the Teen Patti affordability flow.',
        ],
        'games.seven_up_down.weight_up' => [
            'label' => 'Probability Mode: 7 Up Weight',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 15,
            'min' => 1,
            'hint' => 'Used only by the probability strategy. Treasury Affordable follows the Teen Patti affordability flow.',
        ],
        'games.fortune_wheel.enabled' => [
            'label' => 'Enable Fortune Wheel',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => false,
            'hint' => 'Server-side master switch for Fortune Wheel snapshot and spin APIs.',
        ],
        'games.fortune_wheel.visible_in_video_room_strip' => [
            'label' => 'Show In Video Room Strip',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => true,
            'hint' => 'Controls whether Fortune Wheel appears in the games surface.',
        ],
        'games.fortune_wheel.free_spins_per_day' => [
            'label' => 'Free Spins Per Day',
            'type' => 'integer',
            'group' => 'limits',
            'default' => 1,
            'min' => 0,
            'max' => 10,
            'hint' => 'Number of free spins each user gets per configured day.',
        ],
        'games.fortune_wheel.paid_spin_cost_coins' => [
            'label' => 'Paid Spin Cost',
            'type' => 'integer',
            'group' => 'economy',
            'default' => 50,
            'min' => 0,
            'hint' => 'Coin cost after free daily spins are used.',
        ],
        'games.fortune_wheel.paid_spins_enabled' => [
            'label' => 'Enable Paid Spins',
            'type' => 'boolean',
            'group' => 'availability',
            'default' => true,
            'hint' => 'When disabled, users cannot spin after free spins are consumed.',
        ],
        'games.fortune_wheel.timezone' => [
            'label' => 'Daily Reset Timezone',
            'type' => 'string',
            'group' => 'timing',
            'default' => 'Asia/Kolkata',
            'options' => ['Asia/Kolkata', 'UTC'],
            'hint' => 'Timezone used to decide the daily free-spin date.',
        ],
    ];

    public function loadCallSettingsIntoConfig(): void
    {
        $this->loadDefinitionsIntoConfig(self::CALL_DEFINITIONS);
    }

    public function loadAppSettingsIntoConfig(): void
    {
        $this->loadDefinitionsIntoConfig(self::APP_DEFINITIONS);
    }

    public function loadLiveRoomSettingsIntoConfig(): void
    {
        $this->loadDefinitionsIntoConfig(self::LIVE_ROOM_DEFINITIONS);
    }

    public function loadGameSettingsIntoConfig(): void
    {
        $this->loadDefinitionsIntoConfig(self::GAME_DEFINITIONS);
    }

    public function callSettings(): array
    {
        $values = [];
        foreach (self::CALL_DEFINITIONS as $key => $definition) {
            $values[$key] = config($key);
        }

        return $values;
    }

    public function updateCallSettings(array $validated): void
    {
        $this->updateSettings($validated, self::CALL_DEFINITIONS, 'calls');
    }

    public function liveRoomSettings(): array
    {
        $values = [];
        foreach (self::LIVE_ROOM_DEFINITIONS as $key => $definition) {
            $values[$key] = config($key);
        }

        return $values;
    }

    public function updateLiveRoomSettings(array $validated): void
    {
        $this->updateSettings($validated, self::LIVE_ROOM_DEFINITIONS, 'live_rooms');
    }

    public function gameSettings(): array
    {
        $values = [];
        foreach (self::GAME_DEFINITIONS as $key => $definition) {
            $values[$key] = config($key, $definition['default'] ?? null);
        }

        return $values;
    }

    public function updateGameSettings(array $validated): void
    {
        $this->updateSettings($validated, self::GAME_DEFINITIONS, 'games');
    }

    public function appSettings(): array
    {
        $values = [];
        foreach (self::APP_DEFINITIONS as $key => $definition) {
            $values[$key] = config($key, $definition['default'] ?? null);
        }

        return $values;
    }

    public function updateAppSettings(array $validated): void
    {
        $this->updateSettings($validated, self::APP_DEFINITIONS, 'app_features');
    }

    public function publicAppPayload(
        ?User $user = null,
        ?int $appVersionCode = null,
        ?string $platform = null,
    ): array {
        $base = Cache::rememberForever(self::PUBLIC_APP_CONFIG_CACHE_KEY, function (): array {
            return [
                'maintenance_mode_enabled' => (bool) config('app_features.maintenance_mode_enabled', false),
                'force_app_upgrade_enabled' => (bool) config('app_features.force_app_upgrade_enabled', false),
                'demo_login_enabled' => (bool) config('app_features.demo_login_enabled', false),
                'android_min_version_code' => $this->minimumAndroidVersionCode(),
                'android_min_version_name' => $this->minimumAndroidVersionName(),
                'android_update_message' => $this->androidUpdateMessage(),
                'ios_min_version_code' => $this->minimumIosVersionCode(),
                'ios_min_version_name' => $this->minimumIosVersionName(),
                'ios_update_message' => $this->iosUpdateMessage(),
            ];
        });

        $selectedPlatform = $this->normalizeClientPlatform($platform);
        $selected = $this->platformPayload($selectedPlatform, $user);

        return array_merge($base, [
            'platform' => $selectedPlatform,
            'minimum_version_code' => $selected['minimum_version_code'],
            'minimum_version_name' => $selected['minimum_version_name'],
            'update_message' => $selected['update_message'],
            'features' => $selected['features'],
            'platforms' => [
                'android' => $this->platformPayload('android', $user),
                'ios' => $this->platformPayload('ios', $user),
            ],
        ]);
    }

    public function androidFeatureFlags(?User $user = null): array
    {
        return $this->platformFeatureFlags('android', $user);
    }

    public function platformFeatureFlags(string $platform, ?User $user = null): array
    {
        $games = app(GameAccessService::class);
        return $this->platformFeatureFlagsForAccess(
            $platform,
            $games->userAccessMap($user),
        );
    }

    public function websocketServerPayload(): array
    {
        $payload = $this->publicAppPayload();
        $games = app(GameAccessService::class);
        $globalAccess = array_fill_keys($games->supportedGames(), true);

        foreach (['android', 'ios'] as $platform) {
            $payload['platforms'][$platform]['features'] =
                $this->platformFeatureFlagsForAccess($platform, $globalAccess);
        }
        $payload['features'] = $payload['platforms']['android']['features'];

        return $payload;
    }

    private function platformFeatureFlagsForAccess(string $platform, array $access): array
    {
        $platform = $this->normalizeClientPlatform($platform);
        $prefix = "app_features.platform.{$platform}";
        $gamesInApp = $platform !== 'ios' || self::IOS_GAMES_IN_APP;
        $teenPattiEnabled = $gamesInApp && (bool) config("{$prefix}.teen_patti_enabled", false)
            && (bool) ($access[GameAccessService::GAME_TEEN_PATTI] ?? false);
        $greedyEnabled = $gamesInApp && (bool) config("{$prefix}.greedy_enabled", false)
            && (bool) ($access[GameAccessService::GAME_GREEDY] ?? false);
        $fortuneWheelEnabled = $gamesInApp && (bool) config("{$prefix}.fortune_wheel_enabled", false)
            && (bool) config('games.fortune_wheel.enabled', false)
            && (bool) config('games.fortune_wheel.visible_in_video_room_strip', true)
            && (bool) ($access[GameAccessService::GAME_FORTUNE_WHEEL] ?? false);
        $sevenUpDownEnabled = $gamesInApp && (bool) config("{$prefix}.seven_up_down_enabled", false)
            && (bool) config('games.seven_up_down.enabled', false)
            && (bool) config('games.seven_up_down.visible_in_video_room_strip', true)
            && (bool) ($access[GameAccessService::GAME_SEVEN_UP_DOWN] ?? false);
        $videoRoomGamesEnabled = $gamesInApp && (bool) config("{$prefix}.video_room_games_enabled", false)
            && ($teenPattiEnabled || $greedyEnabled || $fortuneWheelEnabled || $sevenUpDownEnabled);

        return [
            'video_rooms_enabled' => (bool) config("{$prefix}.video_rooms_enabled", true),
            'pk_battles_enabled' => (bool) config("{$prefix}.pk_battles_enabled", true),
            'gifts_enabled' => (bool) config("{$prefix}.gifts_enabled", true),
            'subscriptions_enabled' => (bool) config("{$prefix}.subscriptions_enabled", true),
            'entry_effects_enabled' => (bool) config("{$prefix}.entry_effects_enabled", true),
            'wallet_recharge_enabled' => (bool) config(
                "{$prefix}.wallet_recharge_enabled",
                true,
            ),
            'host_calling_enabled' => (bool) config("{$prefix}.host_calling_enabled", true),
            'teen_patti_enabled' => $teenPattiEnabled,
            'greedy_enabled' => $greedyEnabled,
            'fortune_wheel_enabled' => $fortuneWheelEnabled,
            'seven_up_down_enabled' => $sevenUpDownEnabled,
            'video_room_games_enabled' => $videoRoomGamesEnabled,
        ];
    }

    public function platformPayload(string $platform, ?User $user = null): array
    {
        $platform = $this->normalizeClientPlatform($platform);

        return [
            'minimum_version_code' => $this->minimumVersionCode($platform),
            'minimum_version_name' => $this->minimumVersionName($platform),
            'update_message' => $this->updateMessage($platform),
            'features' => $this->platformFeatureFlags($platform, $user),
        ];
    }

    public function normalizeClientPlatform(?string $platform): string
    {
        return strtolower(trim((string) $platform)) === 'ios' ? 'ios' : 'android';
    }

    public function isSupportedClientPlatform(?string $platform): bool
    {
        return in_array(strtolower(trim((string) $platform)), ['android', 'ios'], true);
    }

    public function featureEnabled(string $featureKey, ?string $platform): bool
    {
        $platform = $this->normalizeClientPlatform($platform);

        if ($platform === 'ios' && ! self::IOS_GAMES_IN_APP && in_array($featureKey, [
            'teen_patti_enabled',
            'greedy_enabled',
            'fortune_wheel_enabled',
            'seven_up_down_enabled',
            'video_room_games_enabled',
        ], true)) {
            return false;
        }

        return (bool) config("app_features.platform.{$platform}.{$featureKey}", true);
    }

    public function minimumVersionCode(string $platform): int
    {
        return $this->normalizeClientPlatform($platform) === 'ios'
            ? $this->minimumIosVersionCode()
            : $this->minimumAndroidVersionCode();
    }

    public function minimumVersionName(string $platform): string
    {
        return $this->normalizeClientPlatform($platform) === 'ios'
            ? $this->minimumIosVersionName()
            : $this->minimumAndroidVersionName();
    }

    public function updateMessage(string $platform): string
    {
        return $this->normalizeClientPlatform($platform) === 'ios'
            ? $this->iosUpdateMessage()
            : $this->androidUpdateMessage();
    }

    public function minimumAndroidVersionCode(): int
    {
        return max(1, (int) config('app_features.android_min_version_code', env('ANDROID_MIN_VERSION_CODE', 1)));
    }

    public function minimumAndroidVersionName(): string
    {
        return (string) config('app_features.android_min_version_name', env('ANDROID_MIN_VERSION_NAME', '1.0.0'));
    }

    public function androidUpdateMessage(): string
    {
        return (string) config('app_features.android_update_message', env('ANDROID_UPDATE_MESSAGE', 'Please update GD Live to continue using the app.'));
    }

    public function minimumIosVersionCode(): int
    {
        return max(1, (int) config('app_features.ios_min_version_code', env('IOS_MIN_VERSION_CODE', 1)));
    }

    public function minimumIosVersionName(): string
    {
        return (string) config('app_features.ios_min_version_name', env('IOS_MIN_VERSION_NAME', '1.0.0'));
    }

    public function iosUpdateMessage(): string
    {
        return (string) config(
            'app_features.ios_update_message',
            env('IOS_UPDATE_MESSAGE', 'Please update GD Live from the App Store to continue.'),
        );
    }

    private function castValue(mixed $value, string $type): mixed
    {
        return match ($type) {
            'boolean' => filter_var($value, FILTER_VALIDATE_BOOL, FILTER_NULL_ON_FAILURE) ?? false,
            'float' => (float) $value,
            'csv_integer_list' => $this->normalizeIntegerListString($value),
            'string' => trim((string) $value),
            default => (int) $value,
        };
    }

    private function normalizeSettingsPayload(array $validated, string $prefix): array
    {
        $normalized = [];
        $this->flattenSettingsPayload($validated, $prefix, $normalized);

        return $normalized;
    }

    private function flattenSettingsPayload(array $values, string $path, array &$normalized): void
    {
        foreach ($values as $key => $value) {
            $fullPath = str_starts_with($key, "{$path}.") ? $key : "{$path}.{$key}";
            if (is_array($value)) {
                $this->flattenSettingsPayload($value, $fullPath, $normalized);

                continue;
            }

            $normalized[$fullPath] = $value;
        }
    }

    private function loadDefinitionsIntoConfig(array $definitions): void
    {
        if (! Schema::hasTable('app_settings')) {
            return;
        }

        $stored = Cache::rememberForever(self::SETTINGS_CACHE_KEY, function () {
            return AppSetting::query()->pluck('value', 'key')->all();
        });

        foreach ($definitions as $key => $definition) {
            if (! array_key_exists($key, $stored)) {
                if (array_key_exists('default', $definition)) {
                    config([$key => $definition['default']]);
                }

                continue;
            }

            config([$key => $this->castValue($stored[$key], $definition['type'])]);
        }
    }

    private function updateSettings(array $validated, array $definitions, string $prefix): void
    {
        $normalized = $this->normalizeSettingsPayload($validated, $prefix);

        foreach ($definitions as $key => $definition) {
            if (! array_key_exists($key, $normalized)) {
                continue;
            }

            $raw = $normalized[$key];
            AppSetting::query()->updateOrCreate(
                ['key' => $key],
                ['value' => (string) $raw]
            );

            config([$key => $this->castValue($raw, $definition['type'])]);
        }

        Cache::forget(self::SETTINGS_CACHE_KEY);
        Cache::forget(self::PUBLIC_APP_CONFIG_CACHE_KEY);
    }

    private function normalizeIntegerListString(mixed $value): string
    {
        return implode(',', $this->parseIntegerListConfig($value, []));
    }

    private function parseIntegerListConfig(mixed $value, array $fallback): array
    {
        $parts = preg_split('/\s*,\s*/', trim((string) $value)) ?: [];
        $numbers = collect($parts)
            ->map(fn ($part) => (int) $part)
            ->filter(fn (int $number) => $number > 0)
            ->unique()
            ->sort()
            ->values()
            ->all();

        return empty($numbers) ? $fallback : $numbers;
    }
}
