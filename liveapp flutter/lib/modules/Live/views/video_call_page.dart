// Host-only video page (full-screen layout, zero-lag reactions)
// Layout:
//  - TopCenter: Live HUD
//  - TopLeft:   Back
//  - TopRight:  Remote strip (scroll)
//  - LeftCenter:  Reaction RAIL (expandable, vertical, scrollable)
//  - RightCenter: Tool RAIL (Mic/Cam/Flip) with slide-in animations
//  - BottomLeft:  End button
//  - BottomCenter: Lower-third banner (when visible)
// Rendering:
//  - Emoji bursts: pre-baked ui.Image cache; no saveLayer; capped pool

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:livekit_client/livekit_client.dart';

import '../../banners/models/banner_item.dart';
import '../../banners/services/banner_service.dart';
import '../../calls/controllers/call_controller.dart';
import '../../../app/brand/brand.dart';
import '../../../app/games/game_build.dart';
import '../../../app/routes/app_routes.dart';
import '../../../app/widgets/coin_lottie.dart';
import '../../../app/widgets/gd_live_logo.dart';
import '../../../app/widgets/gd_modal_surface.dart';
import '../../../app/widgets/haptics.dart';
import '../../../app/widgets/app_avatar.dart';
import '../../../app/widgets/keep_awake_scope.dart';
import '../../../services/app_settings_service.dart';
import '../../../services/auth_service.dart';
import '../../../services/call_audio_route.dart';
import '../../../services/live_rooms_ws_service.dart';
import '../../../services/livekit_video_quality.dart';
import '../../games/fortune_wheel/widgets/fortune_wheel_panel.dart';
import '../../games/teen_patti/widgets/teen_patti_game_panel.dart';
import '../../profile/widgets/public_profile_card_sheet.dart';
import '../../profile/controllers/user_block_controller.dart';
import '../../wallet/services/wallet_api.dart';
import '../../wallet/widgets/recharge_bottom_sheet.dart';
import '../dev/live_room_dev_fixtures.dart';
import '../models/live_gift_item.dart';
import '../models/live_pk_battle_model.dart';
import '../models/live_room_chat_message.dart';
import '../models/live_room_model.dart';
import '../services/live_service.dart';
import '../widgets/entry_effect_overlay.dart';
import '../widgets/gift_animation_overlay_manager.dart';
import '../widgets/live_room_chat_overlay.dart';
import '../widgets/live_room_gift_sheet.dart';
import '../widgets/pk_battle_overlay.dart';
import '../widgets/room_join_animation_overlay_manager.dart';
import '../widgets/live_status_shell.dart';

class VideoCallPage extends StatefulWidget {
  final LiveRoomModel room; // requires: wsUrl, token, roomId
  final LiveService live;
  final bool initialMicOn;
  final bool initialCamOn;
  final bool viewerOnly;
  final bool devMode;
  const VideoCallPage({
    super.key,
    required this.room,
    required this.live,
    this.initialMicOn = false,
    this.initialCamOn = true,
    this.viewerOnly = false,
    this.devMode = false,
  });

  @override
  State<VideoCallPage> createState() => _VideoCallPageState();
}

class _VideoCallPageState extends State<VideoCallPage>
    with SingleTickerProviderStateMixin {
  Room? _room;
  EventsListener<RoomEvent>? _listener;

  bool _connecting = false;
  String? _error;
  bool _micOn = false;
  bool _camOn = true;
  bool _frontFacing = true;

  bool _camBusy = false, _flipBusy = false;

  DateTime? _liveStart;
  Timer? _hudTimer;
  Timer? _heartbeatTimer;
  Timer? _hostPresenceWatchdog;
  String _timerText = 'LIVE • 00:00';

  bool _localSpeaking = false;
  late final AnimationController _glow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..repeat(reverse: true);

  Timer? _noFrameWatchdog;
  bool _cameraRestartedOnce = false;
  bool _leaveSent = false;
  bool _endSent = false;
  bool _roomSocketJoined = false;
  bool _exiting = false;
  bool _checkingHostRoomLive = false;
  StreamSubscription<Map<String, dynamic>>? _seatEventsSub;
  StreamSubscription<Map<String, dynamic>>? _giftEventsSub;
  StreamSubscription<Map<String, dynamic>>? _roomLifecycleSub;
  StreamSubscription<Map<String, dynamic>>? _pkEventsSub;
  StreamSubscription<Map<String, dynamic>>? _socketConnectionSub;
  StreamSubscription<Map<String, dynamic>>? _chatEventsSub;
  StreamSubscription<Map<String, dynamic>>? _chatErrorsSub;
  StreamSubscription<Map<String, dynamic>>? _moderationEventsSub;
  StreamSubscription<Map<String, dynamic>>? _moderationErrorsSub;
  StreamSubscription<Map<String, dynamic>>? _moderationSystemMessagesSub;
  StreamSubscription<Map<String, dynamic>>? _profileEventsSub;
  StreamSubscription<Map<String, dynamic>>? _joinEventsSub;
  DateTime? _lastSeatEventAt;
  String _currentRole = 'viewer';
  int? _myUserId;
  bool _seatActionBusy = false;
  String? _seatError;
  int? _pendingRequestId;
  String? _requestStatus;
  int? _pendingRequestRequestedById;
  String? _pendingRequestRequestedByName;
  bool _lastSeatRequestWasHostInvite = false;
  bool _incomingSeatRequestDialogOpen = false;
  int? _lastIncomingSeatRequestId;
  List<Map<String, dynamic>> _pendingRequests = const [];
  List<Map<String, dynamic>> _speakers = const [];
  int _speakerCount = 0;
  int _maxSpeakers = 4;
  bool _giftBusy = false;
  String? _giftError;
  List<LiveGiftItem> _availableGifts = const [];
  int? _walletBalanceCoins;
  bool _speakerTransitionBusy = false;
  bool _privateCallBusy = false;
  String? _recentGiftMessage;
  Timer? _recentGiftTimer;
  Room? _opponentRoom;
  EventsListener<RoomEvent>? _opponentListener;
  LivePkBattleModel? _pkBattle;
  LivePkBattleModel? _incomingPkInvite;
  bool _pkBusy = false;
  bool _opponentConnecting = false;
  bool _opponentMediaUnavailable = false;
  String? _pkOverlayTitle;
  String? _pkOverlaySubtitle;
  int _pkOverlayWinnerSide = 0;
  String? _pkOverlayWinnerName;
  String? _pkOverlayWinnerAvatarUrl;
  List<PkWinnerSupporter> _pkOverlayTopSupporters = const <PkWinnerSupporter>[];
  Timer? _pkOverlayTimer;
  Timer? _devPkTransitionTimer;
  Timer? _pkExpiryWatcher;
  bool _pkExpiryActionInFlight = false;
  String? _pkGiftLeadersBattleId;
  Map<String, Map<int, _PkSupporterStanding>> _pkGiftLeadersBySide =
      const <String, Map<int, _PkSupporterStanding>>{
        'left': <int, _PkSupporterStanding>{},
        'right': <int, _PkSupporterStanding>{},
      };
  final RoomJoinAnimationOverlayManager _joinAnimationOverlay =
      RoomJoinAnimationOverlayManager();
  final GiftAnchorRegistry _giftAnchors = GiftAnchorRegistry();
  final GiftAnimationOverlayManager _giftAnimationOverlay =
      GiftAnimationOverlayManager();
  Set<String> _trackedParticipantIds = <String>{};
  bool _joinAnimationsArmed = false;
  final ValueNotifier<List<LiveRoomChatMessage>> _chatMessages =
      ValueNotifier<List<LiveRoomChatMessage>>(const <LiveRoomChatMessage>[]);
  bool _handlingBackNavigation = false;
  bool _gameSurfaceOpen = false;
  bool _audioRouteSyncInFlight = false;
  Worker? _appSettingsWorker;

  final _emojiKey = GlobalKey<_EmojiBurstState>();

  BrandTokens get _tokens => getBrandTokens('midnight');
  @override
  void initState() {
    super.initState();
    _currentRole =
        (widget.room.role ?? (widget.viewerOnly ? 'viewer' : 'host'))
            .toLowerCase();
    _myUserId = Get.find<AuthService>().currentUser?.id;
    Get.find<AppCallController>().bindCurrentLiveRoomContext(
      room: widget.room,
      viewerOnly: widget.viewerOnly,
      devMode: widget.devMode,
    );
    _micOn = widget.initialMicOn;
    _camOn = widget.initialCamOn;
    _appSettingsWorker = ever<AppSettingsPayload?>(
      Get.find<AppSettingsService>().payload,
      (_) {
        if (mounted) {
          setState(() {});
        }
      },
    );
    if (gamesInBinary) unawaited(_refreshRoomGameAvailability());
    _bootstrap();
  }

  Future<void> _refreshRoomGameAvailability() async {
    await Get.find<AppSettingsService>().refresh();
    if (mounted) {
      setState(() {});
    }
  }

  Map<String, dynamic> _buildDevPkBattlePayload({
    required int durationSeconds,
  }) {
    final now = DateTime.now();
    final endsAt = now.add(Duration(seconds: durationSeconds));
    return <String, dynamic>{
      'battle_id': 'dev-pk-${now.millisecondsSinceEpoch}',
      'status': 'active',
      'duration_seconds': durationSeconds,
      'score_a': 12400,
      'score_b': 9800,
      'started_at': now.toIso8601String(),
      'ends_at': endsAt.toIso8601String(),
      'updated_at': now.toIso8601String(),
      'winner_room_id': null,
      'room_a': <String, dynamic>{
        'id': widget.room.roomId,
        'name': 'Team Aman',
      },
      'room_b': <String, dynamic>{
        'id': 'dev-video-pk-room-b',
        'name': 'Team Zoya',
      },
      'host_a': <String, dynamic>{
        'user_id': 501,
        'name': 'Host Aman',
        'is_vip': true,
      },
      'host_b': <String, dynamic>{
        'user_id': 502,
        'name': 'Zoya',
        'is_vip': true,
      },
    };
  }

  void _mockDevEnterPkBattle() {
    final battle = LivePkBattleModel.fromJson(
      _buildDevPkBattlePayload(durationSeconds: 30),
    );
    setState(() {
      _pkBattle = battle;
      _incomingPkInvite = null;
      _opponentConnecting = false;
      _opponentMediaUnavailable = true;
      _pkOverlayTitle = 'PK Battle Started';
      _pkOverlaySubtitle = 'Host stage switched into a 30 second PK preview.';
      _pkOverlayWinnerSide = 0;
      _pkOverlayWinnerName = null;
      _pkOverlayWinnerAvatarUrl = null;
      _pkOverlayTopSupporters = const <PkWinnerSupporter>[];
      _primePkGiftLeadersForBattle(battle);
      _seedDevPkSupporters();
    });
    _appendChatMessage(
      LiveRoomChatMessage.system(
        roomId: widget.room.roomId,
        roomType: widget.room.roomType,
        message: 'PK battle started for 30 seconds.',
      ),
    );
    _clearPkOverlayLater();
  }

  void _mockDevExitPkBattle() {
    setState(() {
      _pkBattle = null;
      _incomingPkInvite = null;
      _opponentConnecting = false;
      _opponentMediaUnavailable = false;
      _pkOverlayTitle = 'PK Battle Ended';
      _pkOverlaySubtitle = 'Returning to the normal host video room preview.';
      _pkOverlayWinnerSide = 0;
      _pkOverlayWinnerName = null;
      _pkOverlayWinnerAvatarUrl = null;
      _pkOverlayTopSupporters = const <PkWinnerSupporter>[];
      _clearPkGiftLeaders();
    });
    _appendChatMessage(
      LiveRoomChatMessage.system(
        roomId: widget.room.roomId,
        roomType: widget.room.roomType,
        message: 'PK battle ended. Back to normal host stage.',
      ),
    );
    _clearPkOverlayLater();
  }

  void _seedDevPkSupporters() {
    _pkGiftLeadersBySide = <String, Map<int, _PkSupporterStanding>>{
      'left': <int, _PkSupporterStanding>{
        901: const _PkSupporterStanding(
          senderId: 901,
          senderName: 'Riya',
          totalCoins: 5400,
          avatarUrl: 'https://i.pravatar.cc/120?img=32',
        ),
        902: const _PkSupporterStanding(
          senderId: 902,
          senderName: 'Kabir',
          totalCoins: 3300,
          avatarUrl: 'https://i.pravatar.cc/120?img=14',
        ),
        903: const _PkSupporterStanding(
          senderId: 903,
          senderName: 'Meera',
          totalCoins: 1800,
          avatarUrl: 'https://i.pravatar.cc/120?img=47',
        ),
      },
      'right': <int, _PkSupporterStanding>{
        904: const _PkSupporterStanding(
          senderId: 904,
          senderName: 'Arjun',
          totalCoins: 6200,
          avatarUrl: 'https://i.pravatar.cc/120?img=12',
        ),
        905: const _PkSupporterStanding(
          senderId: 905,
          senderName: 'Sara',
          totalCoins: 2600,
          avatarUrl: 'https://i.pravatar.cc/120?img=5',
        ),
        906: const _PkSupporterStanding(
          senderId: 906,
          senderName: 'Dev',
          totalCoins: 1200,
          avatarUrl: 'https://i.pravatar.cc/120?img=25',
        ),
      },
    };
  }

  void _mockDevGiftToSide(String side) {
    if (!widget.devMode || !_pkActive) return;
    final left = side == 'left';
    final payload = LiveRoomDevFixtures.mockGiftPayload(
      roomId: widget.room.roomId,
      roomType: 'video',
      receiverId: left ? 501 : 502,
      receiverName: left ? 'Host Aman' : 'Zoya',
      receiverAvatar: null,
      gift: const LiveGiftItem(
        id: 999,
        name: 'PK Burst',
        coins: 500,
        giftUrl: 'https://picsum.photos/seed/pkburst/320/320',
      ),
      quantity: left ? 1 : 2,
      pkSide: side,
    );
    payload['sender_user_id'] = left ? 921 : 922;
    payload['sender_name'] = left ? 'Nova' : 'Aisha';
    payload['sender_avatar'] =
        left
            ? 'https://i.pravatar.cc/120?img=41'
            : 'https://i.pravatar.cc/120?img=9';
    payload['total_coins'] = left ? 500 : 1000;
    payload['coins_per_unit'] = 500;
    _recordPkGiftFromEvent(payload, fallbackSide: side);
    _giftAnimationOverlay.handleSocketGiftEvent(
      payload,
      currentBrandKey: 'midnight',
      receiverFallbackId: left ? 501 : 502,
      currentUserId: _myUserId ?? 90061,
      inferredPkSide: side,
    );
    final battle = _pkBattle;
    if (battle != null) {
      final scoreA = battle.scoreA + (left ? 500 : 0);
      final scoreB = battle.scoreB + (left ? 0 : 1000);
      setState(() {
        _pkBattle = LivePkBattleModel.fromJson({
          'battle_id': battle.battleId,
          'status': battle.status,
          'duration_seconds': battle.durationSeconds,
          'score_a': scoreA,
          'score_b': scoreB,
          'started_at': battle.startedAt?.toIso8601String(),
          'ended_at': battle.endedAt?.toIso8601String(),
          'ends_at': battle.endsAt?.toIso8601String(),
          'winner_room_id': battle.winnerRoomId,
          'end_reason': battle.endReason,
          'room_a': battle.roomA,
          'room_b': battle.roomB,
          'host_a': battle.hostA,
          'host_b': battle.hostB,
          'updated_at': DateTime.now().toIso8601String(),
        });
        _recentGiftMessage =
            '${payload['sender_name']} boosted ${left ? 'left' : 'right'} side';
      });
      _recentGiftTimer?.cancel();
      _recentGiftTimer = Timer(const Duration(seconds: 4), () {
        if (!mounted) return;
        setState(() => _recentGiftMessage = null);
      });
    }
  }

  void _mockDevResolvePk(int winnerSide) {
    if (!widget.devMode || !_pkActive) return;
    final winLeft = winnerSide == 1;
    final winnerHost =
        winLeft
            ? _pkBattle?.ownHostFor(widget.room.roomId)
            : _pkBattle?.opponentHostFor(widget.room.roomId);
    final winnerSupporters = _topPkSupportersFor(winLeft ? 'left' : 'right');
    setState(() {
      _pkOverlayTitle = winLeft ? 'Left Side Won' : 'Right Side Won';
      _pkOverlaySubtitle = 'Mock PK result preview.';
      _pkOverlayWinnerSide = winnerSide;
      _pkOverlayWinnerName = winnerHost?['name']?.toString();
      _pkOverlayWinnerAvatarUrl =
          winnerHost?['avatar_url']?.toString() ??
          winnerHost?['avatar']?.toString();
      _pkOverlayTopSupporters = winnerSupporters
          .map(
            (supporter) => PkWinnerSupporter(
              userId: supporter.senderId,
              name: supporter.senderName,
              coins: supporter.totalCoins,
              avatarUrl: supporter.avatarUrl,
            ),
          )
          .toList(growable: false);
    });
    _clearPkOverlayLater();
  }

  void _clearPkOverlayLater() {
    _pkOverlayTimer?.cancel();
    _pkOverlayTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() {
        _pkOverlayTitle = null;
        _pkOverlaySubtitle = null;
        _pkOverlayWinnerSide = 0;
        _pkOverlayWinnerName = null;
        _pkOverlayWinnerAvatarUrl = null;
        _pkOverlayTopSupporters = const <PkWinnerSupporter>[];
      });
    });
  }

  Future<void> _bootstrap() async {
    if (widget.devMode) {
      setState(() {
        _availableGifts = LiveRoomDevFixtures.mockGiftCatalog();
        _speakerCount =
            widget.room.speakerCount > 0 ? widget.room.speakerCount : 1;
        _maxSpeakers = widget.room.maxSpeakers;
        _connecting = false;
        _error = null;
      });
      if (_pkCapable) {
        await _syncPkState(prefill: widget.room.pkActive);
      }
      _startLiveHud(widget.room.startedAt ?? DateTime.now());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _showSelfJoinAnimation();
      });
      return;
    }
    await _refreshSeatSnapshot();
    await _loadGiftCatalog();
    await _refreshWalletBalance();
    _bindSeatEvents();
    _bindGiftEvents();
    _bindRoomLifecycleEvents();
    _bindSocketConnectionEvents();
    _bindChatEvents();
    _bindModerationEvents();
    if (_pkCapable) {
      _bindPkEvents();
      await _syncPkState(prefill: widget.room.pkActive);
    }
    _connect();
  }

  void _startLiveHud(DateTime startAt) {
    _liveStart = startAt;
    _hudTimer?.cancel();
    _hudTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _liveStart == null) return;
      final diff = DateTime.now().difference(_liveStart!);
      final hh = diff.inHours;
      final mm = diff.inMinutes.remainder(60).toString().padLeft(2, '0');
      final ss = diff.inSeconds.remainder(60).toString().padLeft(2, '0');
      final hPrefix = hh > 0 ? '$hh:' : '';
      setState(() => _timerText = 'LIVE • $hPrefix$mm:$ss');
    });
  }

  @override
  void dispose() {
    _appSettingsWorker?.dispose();
    Get.find<AppCallController>().clearCurrentLiveRoomContext();
    if (!_endSent) {
      _leaveSessionOnce();
    }
    _leaveSocketRoom();
    _hudTimer?.cancel();
    _heartbeatTimer?.cancel();
    _hostPresenceWatchdog?.cancel();
    _noFrameWatchdog?.cancel();
    _recentGiftTimer?.cancel();
    _pkOverlayTimer?.cancel();
    _devPkTransitionTimer?.cancel();
    _pkExpiryWatcher?.cancel();
    _glow.dispose();
    _listener?.dispose();
    _opponentListener?.dispose();
    _seatEventsSub?.cancel();
    _giftEventsSub?.cancel();
    _roomLifecycleSub?.cancel();
    _pkEventsSub?.cancel();
    _socketConnectionSub?.cancel();
    _chatEventsSub?.cancel();
    _chatErrorsSub?.cancel();
    _moderationEventsSub?.cancel();
    _moderationErrorsSub?.cancel();
    _moderationSystemMessagesSub?.cancel();
    _profileEventsSub?.cancel();
    _joinEventsSub?.cancel();
    _chatMessages.dispose();
    _joinAnimationOverlay.dispose();
    _giftAnimationOverlay.dispose();
    _giftAnchors.dispose();
    try {
      _room?.disconnect();
    } catch (_) {}
    try {
      _opponentRoom?.disconnect();
    } catch (_) {}
    _room?.dispose();
    _opponentRoom?.dispose();
    super.dispose();
  }

  Future<void> _leaveSessionOnce() async {
    if (_leaveSent) return;
    _leaveSent = true;
    if (widget.devMode) return;
    try {
      await widget.live.leave(widget.room.roomId);
    } catch (_) {}
  }

  Future<void> _endSessionOnce() async {
    if (_endSent) return;
    _endSent = true;
    if (widget.devMode) return;
    try {
      await widget.live.end(widget.room.roomId);
    } catch (_) {}
  }

  void _joinSocketRoom() {
    if (_roomSocketJoined) return;
    _roomSocketJoined = true;
    try {
      if (Get.isRegistered<RoomsSocketService>()) {
        Get.find<RoomsSocketService>().joinRoom(widget.room.roomId);
      }
    } catch (_) {}
  }

  void _leaveSocketRoom() {
    if (!_roomSocketJoined) return;
    _roomSocketJoined = false;
    try {
      if (Get.isRegistered<RoomsSocketService>()) {
        Get.find<RoomsSocketService>().leaveRoom(widget.room.roomId);
      }
    } catch (_) {}
  }

  Future<void> _applyPreferredAudioRoute() async {
    if (_audioRouteSyncInFlight) return;
    _audioRouteSyncInFlight = true;
    try {
      await CallAudioRoute.preferBluetoothOrSpeaker();
    } catch (_) {
    } finally {
      _audioRouteSyncInFlight = false;
    }
  }

  Future<void> _connect() async {
    final url = widget.room.wsUrl;
    final token = widget.room.token;
    if (url == null || token == null) {
      setState(() => _error = 'Missing ws_url or token');
      return;
    }

    setState(() {
      _connecting = true;
      _error = null;
    });

    try {
      await CallAudioRoute.prepare();
      final room = Room(
        roomOptions: LiveKitVideoQuality.roomOptions,
        connectOptions: const ConnectOptions(autoSubscribe: true),
      );
      final l = room.createListener();
      _listener = l;

      l.on<RoomReconnectingEvent>((_) {
        if (!mounted || _exiting) return;
        _hudTimer?.cancel();
        setState(() {
          _error = 'Reconnecting…';
          _timerText = 'RECONNECTING';
        });
      });
      l.on<RoomReconnectedEvent>((_) async {
        if (!mounted) return;
        setState(() {
          _error = null;
          _timerText = 'CHECKING ROOM';
        });
        if (_isHost) {
          await _checkHostRoomLive();
          if (_exiting) return;
        } else {
          _liveStart ??= DateTime.now();
          _startLiveHud(_liveStart!);
        }
        await _applyPreferredAudioRoute();
        _syncJoinAnimations(room, animate: false);
        _syncHostPresenceWatchdog(room);
        if (_pkCapable) {
          await _syncPkState();
        }
      });
      l.on<RoomDisconnectedEvent>((e) {
        if (!mounted || _exiting) return;
        _hostPresenceWatchdog?.cancel();
        final reason = (e.reason ?? 'unknown').toString();
        if (!_isHost) {
          unawaited(
            _exitBecauseRoomEnded(
              reason == 'client initiated' ? 'host_ended' : 'host_disconnected',
            ),
          );
          return;
        }
        unawaited(_checkHostRoomLive());
        _hudTimer?.cancel();
        setState(() {
          _error = 'Disconnected: $reason';
          _timerText = 'DISCONNECTED';
        });
      });

      l.on<LocalTrackPublishedEvent>((_) async => _attachLocalPreview(room));
      l.on<LocalTrackUnpublishedEvent>((_) async => _detachPreview());
      l.on<ParticipantConnectedEvent>((event) {
        if (!mounted) return;
        _handleParticipantConnected(event.participant, room);
        final userId = _participantUserId(event.participant);
        if (_personalBlocks.isBlocked(userId)) {
          unawaited(_setParticipantMediaEnabled(userId!, false));
        }
        _syncHostPresenceWatchdog(room);
        setState(() {});
        unawaited(_refreshSeatSnapshot());
      });
      l.on<ParticipantDisconnectedEvent>((event) {
        if (!mounted) return;
        _syncJoinAnimations(room, animate: false);
        if (_isHostParticipant(event.participant)) {
          _scheduleHostPresenceWatchdog(room);
        } else {
          _syncHostPresenceWatchdog(room);
        }
        setState(() {});
        unawaited(_refreshSeatSnapshot());
      });
      l.on<TrackSubscribedEvent>((event) {
        if (!mounted) return;
        final userId = _participantUserId(event.participant);
        if (_personalBlocks.isBlocked(userId)) {
          unawaited(event.publication.disable());
        }
        setState(() {});
      });
      l.on<TrackUnsubscribedEvent>((_) {
        if (!mounted) return;
        setState(() {});
      });
      l.on<TrackMutedEvent>((_) {
        if (!mounted) return;
        setState(() {});
      });
      l.on<TrackUnmutedEvent>((_) {
        if (!mounted) return;
        setState(() {});
      });

      l.on<ActiveSpeakersChangedEvent>((_) {
        final lp = room.localParticipant;
        final isSpeaking = lp != null && room.activeSpeakers.contains(lp);
        if (isSpeaking != _localSpeaking)
          setState(() => _localSpeaking = isSpeaking);
      });

      l.on<DataReceivedEvent>((ev) {
        try {
          final sender = ev.participant;
          if (sender != null &&
              _personalBlocks.isBlocked(_participantUserId(sender))) {
            return;
          }
          final msg = String.fromCharCodes(ev.data);
          if (msg.startsWith('rx:')) {
            _emojiKey.currentState?.burst(msg.substring(3));
          }
        } catch (_) {}
      });

      await room.connect(url, token);
      await _applyPreferredAudioRoute();
      _trackedParticipantIds = _currentParticipantIds(room);
      _joinAnimationsArmed = true;
      _joinSocketRoom();

      if (_isViewerOnly) {
        await room.localParticipant?.setCameraEnabled(false);
        await room.localParticipant?.setMicrophoneEnabled(false);
        _camOn = false;
        _micOn = false;
        await _detachPreview();
      } else {
        await room.localParticipant?.setCameraEnabled(
          _camOn,
          cameraCaptureOptions: LiveKitVideoQuality.roomCameraAt(
            CameraPosition.front,
          ),
        );
        await room.localParticipant?.setMicrophoneEnabled(_micOn);
        _frontFacing = true;

        if (_camOn) {
          await _waitForLocalTrack(room, timeoutMs: 750);
          await _attachLocalPreview(room);
        } else {
          await _detachPreview();
        }
      }

      _liveStart = DateTime.now();
      _hudTimer?.cancel();
      if (_isHost) {
        _timerText = 'CHECKING ROOM';
        _heartbeatTimer?.cancel();
        _heartbeatTimer = Timer.periodic(const Duration(seconds: 30), (
          _,
        ) async {
          await _checkHostRoomLive();
        });
      } else {
        _startLiveHud(_liveStart!);
      }

      setState(() {
        _room = room;
        _connecting = false;
      });
      _syncHostPresenceWatchdog(room);
      if (_isHost) {
        await _checkHostRoomLive();
        if (_exiting) return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _showSelfJoinAnimation();
      });

      _noFrameWatchdog?.cancel();
      _noFrameWatchdog = Timer(const Duration(milliseconds: 1200), () async {
        if (!mounted) return;
        if (_camOn &&
            _localCameraTrack(room) == null &&
            !_cameraRestartedOnce) {
          _cameraRestartedOnce = true;
          try {
            await room.localParticipant?.setCameraEnabled(false);
            await Future.delayed(const Duration(milliseconds: 250));
            await room.localParticipant?.setCameraEnabled(
              true,
              cameraCaptureOptions: LiveKitVideoQuality.roomCameraAt(
                CameraPosition.front,
              ),
            );
            await _waitForLocalTrack(room, timeoutMs: 750);
          } catch (_) {}
          await _attachLocalPreview(room);
          setState(() {});
        }
      });
    } catch (e) {
      setState(() {
        _error = e.toString();
        _connecting = false;
      });
    }
  }

  Future<void> _attachLocalPreview(Room room, {bool force = false}) async {
    try {
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = 'Preview bind failed: $e');
    }
  }

  Future<void> _detachPreview() async {
    if (mounted) {
      setState(() {});
    }
  }

  Future<LocalVideoTrack?> _waitForLocalTrack(
    Room room, {
    int timeoutMs = 750,
  }) async {
    final t0 = DateTime.now();
    LocalVideoTrack? t;
    while (DateTime.now().difference(t0).inMilliseconds < timeoutMs) {
      t = _localCameraTrack(room);
      if (t != null) return t;
      await Future.delayed(const Duration(milliseconds: 50));
    }
    return null;
  }

  LocalVideoTrack? _localCameraTrack(Room room) {
    final lp = room.localParticipant;
    if (lp == null) return null;
    for (final pub in lp.trackPublications.values) {
      if (pub.muted) continue;
      if (pub.source == TrackSource.camera ||
          pub.source == TrackSource.unknown) {
        final tr = pub.track;
        if (tr is LocalVideoTrack) return tr;
      }
    }
    return null;
  }

  /* ===================== Controls ===================== */

  Future<void> _toggleMic() async {
    if (!_canPublishMedia) return;
    if (widget.devMode) {
      setState(() => _micOn = !_micOn);
      return;
    }
    final lp = _room?.localParticipant;
    if (lp == null) return;
    final next = !(lp.isMicrophoneEnabled());
    await lp.setMicrophoneEnabled(next);
    if (!mounted) return;
    setState(() => _micOn = next);
  }

  Future<void> _toggleCam() async {
    if (!_canPublishMedia) return;
    if (_camBusy) return;
    if (widget.devMode) {
      setState(() => _camOn = !_camOn);
      return;
    }
    _camBusy = true;
    try {
      final room = _room;
      final lp = room?.localParticipant;
      if (lp == null) return;

      final enabling = !(lp.isCameraEnabled());

      if (!enabling) {
        if (mounted) setState(() => _camOn = false);
        try {
          await lp.setCameraEnabled(false);
          await _detachPreview();
        } catch (_) {
          if (mounted) {
            setState(() => _camOn = lp.isCameraEnabled());
          }
          rethrow;
        }
        return;
      }

      final pos = _frontFacing ? CameraPosition.front : CameraPosition.back;
      await lp.setCameraEnabled(
        true,
        cameraCaptureOptions: LiveKitVideoQuality.roomCameraAt(pos),
      );

      await _waitForLocalTrack(room!, timeoutMs: 750);
      await _attachLocalPreview(room);

      _noFrameWatchdog?.cancel();
      _noFrameWatchdog = Timer(const Duration(milliseconds: 800), () async {
        if (!mounted) return;
        if (_localCameraTrack(room) == null && !_cameraRestartedOnce) {
          _cameraRestartedOnce = true;
          try {
            await lp.setCameraEnabled(false);
            await Future.delayed(const Duration(milliseconds: 200));
            await lp.setCameraEnabled(
              true,
              cameraCaptureOptions: LiveKitVideoQuality.roomCameraAt(pos),
            );
            await _waitForLocalTrack(room, timeoutMs: 700);
          } catch (_) {}
          await _attachLocalPreview(room);
          if (mounted) setState(() {});
        }
      });

      if (mounted) setState(() => _camOn = true);
    } finally {
      _camBusy = false;
    }
  }

  Future<void> _flipCamera() async {
    if (!_canPublishMedia) return;
    if (_flipBusy) return;
    if (widget.devMode) {
      setState(() => _frontFacing = !_frontFacing);
      return;
    }
    _flipBusy = true;
    try {
      final nextFrontFacing = !_frontFacing;
      final room = _room;
      final lp = room?.localParticipant;
      if (lp == null) return;

      if (!lp.isCameraEnabled()) {
        if (mounted) {
          setState(() => _frontFacing = nextFrontFacing);
        }
        return;
      }

      final pos = nextFrontFacing ? CameraPosition.front : CameraPosition.back;
      final track = room != null ? _localCameraTrack(room) : null;

      if (track != null) {
        await track.setCameraPosition(pos);
      } else {
        await lp.setCameraEnabled(
          true,
          cameraCaptureOptions: LiveKitVideoQuality.roomCameraAt(pos),
        );
        if (room != null) {
          await _waitForLocalTrack(room, timeoutMs: 750);
        }
      }

      if (room != null) {
        await _attachLocalPreview(room, force: true);
      }
      if (mounted) {
        setState(() {
          _frontFacing = nextFrontFacing;
          _camOn = true;
        });
      }
    } finally {
      _flipBusy = false;
    }
  }

  Future<void> _sendReaction(String emoji) async {
    final lp = _room?.localParticipant;
    if (lp == null) return;
    _emojiKey.currentState?.burst(emoji);
    try {
      lp.publishData('rx:$emoji'.codeUnits, reliable: false);
    } catch (_) {}
  }

  void _showLiveMessage(
    String title,
    String message, {
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text('$title\n$message'),
        behavior: SnackBarBehavior.floating,
        duration: duration,
      ),
    );
  }

  Future<void> _endSession() async {
    if (_exiting) return;
    final ok = await _showEndLiveDialog();
    if (ok != true) return;

    _exiting = true;
    _giftAnimationOverlay.clear();
    await _endSessionOnce();
    _leaveSocketRoom();
    _popLivePage();
  }

  Future<void> _exitViewerSession() async {
    if (_exiting) return;
    final ok = await _showLeaveRoomDialog(
      leavingSpeakerStage: _currentRole == 'speaker',
    );
    if (ok != true) return;
    _exiting = true;
    _giftAnimationOverlay.clear();
    await _leaveSessionOnce();
    _leaveSocketRoom();
    try {
      await _room?.disconnect();
    } catch (_) {}
    _popLivePage();
  }

  Future<bool> _handleBackNavigation() async {
    if (_gameSurfaceOpen) return false;
    if (_handlingBackNavigation) return false;
    _handlingBackNavigation = true;
    try {
      if (!_isHost) {
        await _exitViewerSession();
        return false;
      }
      await _endSession();
      return false;
    } finally {
      _handlingBackNavigation = false;
    }
  }

  bool get _isHost => _currentRole == 'host';
  bool get _canModerate => _isHost;
  bool get _isViewerOnly => _currentRole == 'viewer';
  bool get _canPublishMedia =>
      _currentRole == 'host' || _currentRole == 'speaker';
  bool get _pkActive => _pkBattle?.isActive == true;
  bool get _pkCapable =>
      widget.room.roomType == 'video' &&
      Get.find<AppSettingsService>().pkBattlesEnabled;

  Set<String> _currentParticipantIds(Room room) {
    return room.remoteParticipants.values
        .map((participant) => participant.identity.trim())
        .where((identity) => identity.isNotEmpty)
        .toSet();
  }

  void _handleParticipantConnected(Participant participant, Room room) {
    final participantId = participant.identity.trim();
    if (participantId.isEmpty) return;

    if (!_joinAnimationsArmed) {
      _trackedParticipantIds = _currentParticipantIds(room)..add(participantId);
      return;
    }

    if (_trackedParticipantIds.contains(participantId)) {
      _trackedParticipantIds = _currentParticipantIds(room)..add(participantId);
      return;
    }

    _trackedParticipantIds = _currentParticipantIds(room)..add(participantId);
    _showJoinAnimationForParticipant(participant);
  }

  void _syncJoinAnimations(Room room, {required bool animate}) {
    final currentIds = _currentParticipantIds(room);
    if (!_joinAnimationsArmed) {
      _trackedParticipantIds = currentIds;
      return;
    }

    final joinedIds =
        animate
            ? currentIds.difference(_trackedParticipantIds).toList()
            : const <String>[];
    _trackedParticipantIds = currentIds;

    if (!animate || joinedIds.isEmpty || !mounted) {
      return;
    }

    for (final participantId in joinedIds) {
      final participant = room.remoteParticipants[participantId];
      if (participant == null) continue;
      _showJoinAnimationForParticipant(participant);
    }
  }

  void _showJoinAnimationForParticipant(Participant participant) {
    if (!mounted) return;
    final request = _joinAnimationRequestForParticipant(participant);
    if (request == null) return;
    _showJoinAnimationRequest(request);
  }

  void _showJoinAnimationFromSocketEvent(Map<String, dynamic> event) {
    final userId =
        event['user_id']?.toString().trim().isNotEmpty == true
            ? event['user_id'].toString().trim()
            : null;
    final name = event['name']?.toString().trim() ?? '';
    if (userId == null || name.isEmpty) return;
    if (_personalBlocks.isBlocked(_safeInt(userId))) return;

    final request = RoomJoinAnimationRequest(
      userId: userId,
      name: name,
      avatarUrl: event['avatar_url']?.toString(),
      isHost: event['is_host'] == true,
      isVip: event['is_vip'] == true,
      level: _safeInt(event['level']),
    );
    _showJoinAnimationRequest(request);
  }

  void _showJoinAnimationRequest(RoomJoinAnimationRequest request) {
    final knownIdentity = _trackedParticipantIds.contains(request.userId);
    final knownUserId = _trackedParticipantIds.contains(
      'user-${request.userId}',
    );
    if (knownIdentity || knownUserId) return;
    _trackedParticipantIds = {
      ..._trackedParticipantIds,
      request.userId,
      'user-${request.userId}',
    };
    _joinAnimationOverlay.show(context, request);
  }

  void _showSelfJoinAnimation() {
    final currentUser = Get.find<AuthService>().currentUser;
    final userId = _myUserId;
    if (currentUser == null || userId == null) return;

    final request = RoomJoinAnimationRequest(
      userId: userId.toString(),
      name:
          currentUser.name.trim().isNotEmpty ? currentUser.name.trim() : 'You',
      avatarUrl:
          currentUser.avatarUrl?.trim().isNotEmpty == true
              ? currentUser.avatarUrl!.trim()
              : null,
      isHost: _isHost,
      isVip: currentUser.roles.any(
        (role) =>
            role.toLowerCase() == 'vip' || role.toLowerCase() == 'premium',
      ),
      level: currentUser.level,
    );
    _joinAnimationOverlay.show(context, request);
  }

  RoomJoinAnimationRequest? _joinAnimationRequestForParticipant(
    Participant participant,
  ) {
    final metadata = _participantMetadata(participant);
    if (_personalBlocks.isBlocked(_participantUserId(participant))) return null;
    final name = _joinParticipantName(participant, metadata);
    if (name.isEmpty) return null;

    return RoomJoinAnimationRequest(
      userId:
          metadata['user_id']?.toString().trim().isNotEmpty == true
              ? metadata['user_id'].toString().trim()
              : participant.identity,
      name: name,
      avatarUrl:
          metadata['avatar_url']?.toString() ?? metadata['avatar']?.toString(),
      isHost:
          metadata['is_host'] == true ||
          (metadata['role']?.toString().toLowerCase() == 'host') ||
          participant.identity.startsWith('host-'),
      isVip: metadata['is_vip'] == true,
      level: _safeInt(metadata['level']),
    );
  }

  Map<String, dynamic> _participantMetadata(Participant participant) {
    final raw = participant.metadata;
    if (raw == null || raw.trim().isEmpty) {
      return const <String, dynamic>{};
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return const <String, dynamic>{};
  }

  bool _isHostParticipant(Participant participant) {
    final metadata = _participantMetadata(participant);

    return participant.identity.startsWith('host-') ||
        metadata['is_host'] == true ||
        metadata['role']?.toString().toLowerCase() == 'host';
  }

  bool _hasConnectedHost(Room room) {
    if (_isHost) return true;

    return room.remoteParticipants.values.any(_isHostParticipant);
  }

  void _syncHostPresenceWatchdog(Room room) {
    if (!_isViewerOnly || _exiting) {
      _hostPresenceWatchdog?.cancel();
      return;
    }

    if (_hasConnectedHost(room)) {
      _hostPresenceWatchdog?.cancel();
      return;
    }

    _scheduleHostPresenceWatchdog(room);
  }

  void _scheduleHostPresenceWatchdog(Room room) {
    if (!_isViewerOnly || _exiting || _hostPresenceWatchdog?.isActive == true) {
      return;
    }

    _hostPresenceWatchdog = Timer(const Duration(seconds: 12), () {
      if (!mounted || _exiting || _room != room || _hasConnectedHost(room)) {
        return;
      }

      unawaited(_exitBecauseRoomEnded('host_disconnected'));
    });
  }

  String _joinParticipantName(
    Participant participant,
    Map<String, dynamic> metadata,
  ) {
    final metadataName = metadata['name']?.toString().trim() ?? '';
    if (metadataName.isNotEmpty) {
      return metadataName;
    }
    final directName = participant.name.trim();
    if (directName.isNotEmpty) {
      return directName;
    }
    final identity = participant.identity.trim();
    if (identity.startsWith('user:')) {
      return 'User ${identity.split(':').last}';
    }
    return identity.isEmpty ? 'Someone' : identity;
  }

  String _participantBrandKey(Participant participant) => kGdLiveBrandKey;

  bool _participantIsVip(Participant participant) {
    final metadata = _participantMetadata(participant);
    return metadata['is_vip'] == true;
  }

  String _pkHostBrandKey(Map<String, dynamic>? host) => kGdLiveBrandKey;

  bool _pkHostIsVip(Map<String, dynamic>? host) {
    return host?['is_vip'] == true;
  }

  int get _viewerCount {
    final room = _room;
    if (room == null) return widget.room.participantCount;
    return room.remoteParticipants.length + 1;
  }

  String get _hostDisplayName {
    final roomHostName = widget.room.hostName?.trim();
    if (roomHostName?.isNotEmpty == true) {
      return roomHostName!;
    }
    final stageName = widget.room.meta?['host_name']?.toString().trim();
    if (stageName?.isNotEmpty == true) {
      return stageName!;
    }
    final fallback =
        widget.room.title?.trim().isNotEmpty == true
            ? widget.room.title!.trim()
            : 'GD Live Host';
    if (_isHost) {
      final currentUser = Get.find<AuthService>().currentUser;
      final hostStageName = currentUser?.hostProfile?.stageName?.trim();
      if (hostStageName?.isNotEmpty == true) {
        return hostStageName!;
      }
      final currentUserName = currentUser?.name.trim();
      if (currentUserName?.isNotEmpty == true) {
        return currentUserName!;
      }
      return fallback;
    }
    final room = _room;
    if (room == null) return fallback;
    for (final participant in room.remoteParticipants.values) {
      if (participant.identity.startsWith('host-')) {
        final metadata = _participantMetadata(participant);
        final metadataStageName = metadata['stage_name']?.toString().trim();
        if (metadataStageName?.isNotEmpty == true) {
          return metadataStageName!;
        }
        final metadataName = metadata['name']?.toString().trim();
        if (metadataName?.isNotEmpty == true) {
          return metadataName!;
        }
        return participant.name.isNotEmpty ? participant.name : fallback;
      }
    }
    return fallback;
  }

  String? get _hostAvatarUrl {
    if (_isHost) {
      final currentUserAvatar =
          Get.find<AuthService>().currentUser?.avatarUrl?.trim();
      if (currentUserAvatar?.isNotEmpty == true) {
        return currentUserAvatar;
      }
    }
    final room = _room;
    if (room != null) {
      for (final participant in room.remoteParticipants.values) {
        if (participant.identity.startsWith('host-')) {
          final metadata = _participantMetadata(participant);
          final metadataAvatar =
              metadata['avatar_url']?.toString().trim().isNotEmpty == true
                  ? metadata['avatar_url'].toString().trim()
                  : metadata['avatar']?.toString().trim();
          if (metadataAvatar?.isNotEmpty == true) {
            return metadataAvatar;
          }
        }
      }
    }
    return null;
  }

  int? get _hostUserId {
    if (_isHost) {
      return Get.find<AuthService>().currentUser?.id;
    }
    if (widget.room.hostUserId != null && widget.room.hostUserId! > 0) {
      return widget.room.hostUserId;
    }
    final metaUserId = _safeInt(widget.room.meta?['host_user_id']);
    if (metaUserId != null && metaUserId > 0) {
      return metaUserId;
    }
    final room = _room;
    if (room != null) {
      for (final participant in room.remoteParticipants.values) {
        if (participant.identity.startsWith('host-')) {
          final participantUserId = _participantUserId(participant);
          if (participantUserId != null && participantUserId > 0) {
            return participantUserId;
          }
        }
      }
    }
    return null;
  }

  String get _hostBrandKey {
    if (_isHost) {
      return 'midnight';
    }
    final room = _room;
    if (room != null) {
      for (final participant in room.remoteParticipants.values) {
        if (participant.identity.startsWith('host-')) {
          return kGdLiveBrandKey;
        }
      }
    }
    return kGdLiveBrandKey;
  }

  bool get _hostIsVip {
    if (_isHost) {
      final roles =
          Get.find<AuthService>().currentUser?.roles ?? const <String>[];
      return roles.any(
        (role) =>
            role.toLowerCase() == 'vip' || role.toLowerCase() == 'premium',
      );
    }
    final room = _room;
    if (room != null) {
      for (final participant in room.remoteParticipants.values) {
        if (participant.identity.startsWith('host-')) {
          return _participantIsVip(participant);
        }
      }
    }
    return false;
  }

  int? get _hostLevel {
    if (_isHost) {
      return Get.find<AuthService>().currentUser?.level;
    }
    final room = _room;
    if (room != null) {
      for (final participant in room.remoteParticipants.values) {
        if (participant.identity.startsWith('host-')) {
          final metadata = _participantMetadata(participant);
          return _safeInt(metadata['level']);
        }
      }
    }
    return null;
  }

  Future<void> _openHostProfileFromPill() async {
    final hostUserId = _hostUserId;
    if (hostUserId == null || hostUserId <= 0) return;
    await _showParticipantProfileCard(
      userId: hostUserId,
      name: _hostDisplayName,
      subtitle: 'Host',
      brandKey: _hostBrandKey,
      isVip: _hostIsVip,
      isHost: true,
      speaking: _canPublishMedia ? _localSpeaking : false,
      level: _hostLevel,
      avatarUrl: _hostAvatarUrl,
    );
  }

  String? get _viewerStatusText {
    switch (_requestStatus) {
      case 'pending':
        if (_pendingRequestRequestedById != null &&
            _pendingRequestRequestedById != _myUserId) {
          final sourceName = _pendingRequestRequestedByName?.trim();
          return sourceName?.isNotEmpty == true
              ? '$sourceName invited you to join this room.'
              : 'Host invited you to join this room.';
        }
        return 'Request pending. Waiting for host approval.';
      case 'accepted':
        return 'You are now live.';
      case 'rejected':
        return _lastSeatRequestWasHostInvite
            ? 'You declined the invite.'
            : 'Host declined your request.';
      case 'removed':
        return 'You were moved back to audience.';
      case 'cancelled':
        return 'Request cancelled.';
      default:
        return null;
    }
  }

  int? _safeInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  Future<void> _showParticipantProfileCard({
    required int userId,
    required String name,
    required String subtitle,
    required String brandKey,
    required bool isVip,
    required bool isHost,
    required bool speaking,
    int? level,
    String? avatarUrl,
  }) {
    return _showParticipantActionsSheet(
      userId: userId,
      name: name,
      subtitle: subtitle,
      brandKey: brandKey,
      isVip: isVip,
      isHost: isHost,
      speaking: speaking,
      level: level,
      avatarUrl: avatarUrl,
    );
  }

  Future<void> _showParticipantActionsSheet({
    required int userId,
    required String name,
    required String subtitle,
    required String brandKey,
    required bool isVip,
    required bool isHost,
    required bool speaking,
    int? level,
    String? avatarUrl,
  }) async {
    final canModerate =
        _isHost && _myUserId != null && userId > 0 && userId != _myUserId;
    var isBlocked = false;
    final personallyBlocked = _personalBlocks.isBlocked(userId);
    if (canModerate) {
      try {
        final rows = await widget.live.fetchHostBlockedUsers();
        isBlocked = rows.any((row) => _safeInt(row['user_id']) == userId);
      } catch (_) {}
    }
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        return _gdModalSheet(
          scrollable: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _gdSheetIntro(
                title: name,
                subtitle: 'Manage participant actions in the GD live room.',
              ),
              const SizedBox(height: 14),
              _gdSheetHero(
                title: name,
                subtitle: subtitle,
                avatarUrl: avatarUrl,
                label: name,
                isVip: isVip,
                level: level,
                accent: _tokens.primaryButtonGradient.first,
                icon:
                    speaking
                        ? Icons.mic_rounded
                        : (isHost
                            ? Icons.ondemand_video_rounded
                            : Icons.person_rounded),
              ),
              const SizedBox(height: 16),
              _videoParticipantActionTile(
                icon: Icons.person_rounded,
                title: 'View profile',
                subtitle: 'Open their GD profile card',
                onTap: () {
                  Navigator.of(context).pop();
                  _openParticipantProfile(
                    userId: userId,
                    name: name,
                    subtitle: subtitle,
                    brandKey: brandKey,
                    isVip: isVip,
                    isHost: isHost,
                    speaking: speaking,
                    level: level,
                    avatarUrl: avatarUrl,
                  );
                },
              ),
              if (userId != _myUserId)
                _videoParticipantActionTile(
                  icon:
                      personallyBlocked
                          ? Icons.lock_open_rounded
                          : Icons.person_off_rounded,
                  title: personallyBlocked ? 'Unblock for me' : 'Block for me',
                  subtitle:
                      personallyBlocked
                          ? 'Restore messages and direct interactions'
                          : 'Block this user permanently',
                  destructive: !personallyBlocked,
                  onTap: () {
                    Navigator.of(context).pop();
                    if (personallyBlocked) {
                      _unblockForMe(userId, name);
                    } else {
                      _blockForMe(userId);
                    }
                  },
                ),
              _videoParticipantActionTile(
                icon: Icons.flag_rounded,
                title: 'Report user',
                subtitle: 'Send a private moderation report',
                onTap:
                    userId == _myUserId
                        ? null
                        : () {
                          Navigator.of(context).pop();
                          _showReportSheet(
                            reportedUserId: userId,
                            reportedName: name,
                          );
                        },
              ),
              if (canModerate && !speaking && !isHost)
                _videoParticipantActionTile(
                  icon: Icons.video_call_rounded,
                  title: 'Invite to join call',
                  subtitle: 'Invite them onto the live stage',
                  onTap: () {
                    Navigator.of(context).pop();
                    _inviteParticipantToJoinCall(userId, name);
                  },
                ),
              if (canModerate)
                _videoParticipantActionTile(
                  icon: Icons.person_remove_rounded,
                  title: 'Kick from room',
                  subtitle: 'Remove this user from the current room only',
                  destructive: true,
                  onTap: () {
                    Navigator.of(context).pop();
                    _kickParticipant(userId, name);
                  },
                ),
              if (canModerate)
                _videoParticipantActionTile(
                  icon:
                      isBlocked ? Icons.lock_open_rounded : Icons.block_rounded,
                  title: isBlocked ? 'Unblock user' : 'Block permanently',
                  subtitle:
                      isBlocked
                          ? 'Allow this user to join your rooms again'
                          : 'Remove and block from all your rooms',
                  destructive: !isBlocked,
                  onTap: () {
                    Navigator.of(context).pop();
                    if (isBlocked) {
                      _unblockParticipant(userId, name);
                    } else {
                      _blockParticipant(userId, name);
                    }
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openParticipantProfile({
    required int userId,
    required String name,
    required String subtitle,
    required String brandKey,
    required bool isVip,
    required bool isHost,
    required bool speaking,
    int? level,
    String? avatarUrl,
  }) {
    return showPublicProfileCardSheet(
      context,
      userId: userId,
      initialName: name,
      initialSubtitle: subtitle,
      initialIsVip: isVip,
      initialIsHost: isHost,
      initialSpeaking: speaking,
      initialLevel: level,
      initialAvatarUrl: avatarUrl,
    ).then((blocked) async {
      if (blocked != true) return;
      await _applyPersonalBlockLocally(userId);
      if (!_isHost && userId == _hostUserId) {
        await _forceExitViewerAfterBlock();
      } else if (mounted) {
        setState(() {});
      }
    });
  }

  UserBlockController get _personalBlocks => Get.find<UserBlockController>();

  Future<void> _blockForMe(int userId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: const Text('Block user?'),
            content: const Text('Do you really want to block this user?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Block'),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _personalBlocks.block(userId);
      await _applyPersonalBlockLocally(userId);
      if (!_isHost && userId == _hostUserId) {
        await _forceExitViewerAfterBlock();
      } else if (mounted) {
        setState(() {});
      }
    } catch (exception) {
      _showLiveMessage(
        'Could not block user',
        exception.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> _unblockForMe(int userId, String name) async {
    try {
      await _personalBlocks.unblock(userId);
      await _setParticipantMediaEnabled(userId, true);
      if (mounted) setState(() {});
      _showLiveMessage('Privacy', '$name was unblocked.');
    } catch (exception) {
      _showLiveMessage(
        'Could not unblock user',
        exception.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> _setParticipantMediaEnabled(int userId, bool enabled) async {
    final room = _room;
    if (room == null) return;
    for (final targetRoom in <Room?>[room, _opponentRoom]) {
      if (targetRoom == null) continue;
      for (final participant in targetRoom.remoteParticipants.values) {
        if (_participantUserId(participant) != userId) continue;
        for (final publication in participant.trackPublications.values) {
          if (enabled) {
            await publication.enable();
          } else {
            await publication.disable();
          }
        }
      }
    }
  }

  int? _participantUserId(Participant participant) {
    final metadataUserId = _safeInt(
      _participantMetadata(participant)['user_id'],
    );
    if (metadataUserId != null && metadataUserId > 0) return metadataUserId;

    final match = RegExp(
      r'^(?:user:|host-)(\d+)',
    ).firstMatch(participant.identity);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  Future<void> _applyPersonalBlockLocally(int userId) async {
    _chatMessages.value = _chatMessages.value
        .where((message) => message.isSystem || message.senderId != userId)
        .toList(growable: false);
    _pkGiftLeadersBySide = <String, Map<int, _PkSupporterStanding>>{
      for (final entry in _pkGiftLeadersBySide.entries)
        entry.key: Map<int, _PkSupporterStanding>.from(entry.value)
          ..remove(userId),
    };
    _recentGiftTimer?.cancel();
    _recentGiftMessage = null;
    _giftAnimationOverlay.clear();
    await _setParticipantMediaEnabled(userId, false);
  }

  Future<void> _forceExitViewerAfterBlock() async {
    if (_exiting) return;
    _exiting = true;
    _giftAnimationOverlay.clear();
    await _leaveSessionOnce();
    _leaveSocketRoom();
    try {
      await _room?.disconnect();
    } catch (_) {}
    _popLivePage();
  }

  Future<void> _openPkSupporterProfile(_PkSupporterStanding supporter) {
    if (supporter.senderId <= 0) return Future<void>.value();
    return _openParticipantProfile(
      userId: supporter.senderId,
      name: supporter.senderName,
      subtitle: 'Top PK supporter',
      brandKey: 'midnight',
      isVip: false,
      isHost: false,
      speaking: false,
      avatarUrl: supporter.avatarUrl,
    );
  }

  Widget _videoParticipantActionTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
    bool destructive = false,
  }) {
    final iconColor =
        destructive ? _tokens.dangerColor : _tokens.primaryButtonGradient.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Ink(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              color: _tokens.chipColor.withOpacity(.72),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: iconColor.withOpacity(.12)),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: iconColor.withOpacity(.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: iconColor.withOpacity(.20)),
                  ),
                  child: Icon(icon, color: iconColor, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: _tokens.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: _tokens.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: _tokens.textSecondary.withOpacity(.72),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildChatTrailingActions() {
    final actions = <Widget>[];
    final showGiftInChatFooter = true;

    if (_isHost) {
      if (gamesInBinary && _showTeenPattiInVideoRoom) {
        actions.add(
          _FooterCircleAction(
            icon: Icons.casino_rounded,
            onTap: _openGamesSheet,
            accent: const Color(0xFFFFD966),
          ),
        );
      }
      actions.add(
        _ExpandableFooterCluster(
          primaryIcon: Icons.tune_rounded,
          primaryAccent: const Color(0xFF5D8BFF),
          primaryBadgeCount:
              _pkCapable && _pkActive ? 0 : _pendingRequests.length,
          actions: [
            _FooterActionItem(
              icon: _micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
              onTap: _toggleMic,
              active: _micOn,
            ),
            _FooterActionItem(
              icon: Icons.cameraswitch_rounded,
              onTap: _flipCamera,
            ),
            _FooterActionItem(
              icon: Icons.groups_rounded,
              onTap: _showHostModerationSheet,
              badgeCount: _pendingRequests.length,
              accent: const Color(0xFF5D8BFF),
            ),
            _FooterActionItem(
              icon:
                  _giftBusy
                      ? Icons.hourglass_top_rounded
                      : Icons.redeem_rounded,
              onTap: _giftBusy ? null : _openGiftSheet,
              accent: const Color(0xFFFF8BC2),
            ),
            if (_pkCapable)
              _FooterActionItem(
                icon:
                    _pkActive
                        ? Icons.stop_circle_outlined
                        : Icons.sports_martial_arts_rounded,
                onTap: _pkActive ? _endPkBattle : _showPkInviteSheet,
                accent: const Color(0xFF7B50C5),
              ),
          ],
        ),
      );
      return actions;
    }

    if (_currentRole == 'speaker') {
      if (showGiftInChatFooter) {
        final giftAction = _FooterCircleAction(
          icon: _giftBusy ? Icons.hourglass_top_rounded : Icons.redeem_rounded,
          onTap: _giftBusy ? null : _openGiftSheet,
          accent: const Color(0xFFFF8BC2),
          busy: _giftBusy,
        );
        actions.add(
          _pkActive
              ? giftAction
              : KeyedSubtree(
                key: _giftAnchors.keyFor(GiftAnchorRegistry.giftButton),
                child: giftAction,
              ),
        );
      }
      actions.add(
        _ExpandableFooterCluster(
          primaryIcon: Icons.tune_rounded,
          primaryAccent: const Color(0xFF57E6B1),
          actions: [
            _FooterActionItem(
              icon: _micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
              onTap: _toggleMic,
              active: _micOn,
            ),
            _FooterActionItem(
              icon:
                  _camOn ? Icons.videocam_rounded : Icons.videocam_off_rounded,
              onTap: _toggleCam,
              active: _camOn,
            ),
            _FooterActionItem(
              icon: Icons.cameraswitch_rounded,
              onTap: _flipCamera,
            ),
            if (gamesInBinary && _showTeenPattiInVideoRoom)
              _FooterActionItem(
                icon: Icons.casino_rounded,
                onTap: _openGamesSheet,
                accent: const Color(0xFFFFD966),
              ),
          ],
        ),
      );
      return actions;
    }

    if (_pkActive && showGiftInChatFooter) {
      actions.add(
        _FooterCircleAction(
          icon: _giftBusy ? Icons.hourglass_top_rounded : Icons.redeem_rounded,
          onTap: _giftBusy ? null : _openGiftSheet,
          accent: const Color(0xFFFF8BC2),
          busy: _giftBusy,
        ),
      );
    }

    return actions;
  }

  List<Widget> _buildChatInputActions() {
    if (_isHost || _currentRole == 'speaker') {
      return const <Widget>[];
    }

    const showGiftInChatFooter = true;
    final pending = _pendingRequestId != null && _requestStatus == 'pending';
    return <Widget>[
      if (gamesInBinary && _showTeenPattiInVideoRoom)
        _ResponsiveChatInputAction(
          icon: Icons.casino_rounded,
          label: 'Games',
          onTap: _openGamesSheet,
          accent: const Color(0xFFFFD966),
          iconOnlyBelowWidth: 0,
        ),
      if (showGiftInChatFooter)
        KeyedSubtree(
          key: _giftAnchors.keyFor(GiftAnchorRegistry.giftButton),
          child: _ResponsiveChatInputAction(
            icon:
                _giftBusy ? Icons.hourglass_top_rounded : Icons.redeem_rounded,
            label: 'Gift',
            onTap: _giftBusy ? null : _openGiftSheet,
            accent: const Color(0xFFFF8BC2),
            busy: _giftBusy,
            iconOnlyBelowWidth: 0,
          ),
        ),
      if (!_pkActive)
        _ResponsiveChatInputAction(
          icon: pending ? Icons.close_rounded : Icons.mic_rounded,
          label: pending ? 'Cancel Stage Request' : 'Join Stage',
          onTap:
              _seatActionBusy
                  ? null
                  : (pending ? _cancelJoinRequest : _requestToJoinAsSpeaker),
          accent: const Color(0xFF5D8BFF),
          busy: _seatActionBusy,
          iconOnlyBelowWidth: 0,
        ),
      if (!_pkActive)
        _ResponsiveChatInputAction(
          icon: Icons.video_call_rounded,
          label: 'Request Video Call',
          onTap: _privateCallBusy ? null : _requestPrivateCallFromRoom,
          accent: const Color(0xFF34D399),
          busy: _privateCallBusy,
          iconOnlyBelowWidth: 0,
        ),
    ];
  }

  bool get _showTeenPattiInVideoRoom {
    if (!gamesInBinary) return false;
    final settings = Get.find<AppSettingsService>();
    return (settings.teenPattiEnabled ||
            settings.greedyEnabled ||
            settings.sevenUpDownEnabled ||
            settings.fortuneWheelEnabled) &&
        settings.videoRoomGamesEnabled;
  }

  Future<void> _openGamesSheet() async {
    if (!gamesInBinary) return;
    if (_gameSurfaceOpen) {
      return;
    }

    await _refreshRoomGameAvailability();
    if (!mounted || !_showTeenPattiInVideoRoom) {
      return;
    }

    setState(() => _gameSurfaceOpen = true);
    try {
      final result = await showModalBottomSheet<LiveRoomGamesSheetResult>(
        context: context,
        useRootNavigator: false,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => const TeenPattiGamesSheet(),
      );
      if (!mounted) return;
      if (result == LiveRoomGamesSheetResult.fortuneWheel) {
        // The sheet route has fully completed here, so the wheel never overlaps
        // its reverse transition or inherits the sheet's disposed context.
        await showFortuneWheelDialog(context, playSounds: false);
      }
    } finally {
      if (mounted) {
        setState(() => _gameSurfaceOpen = false);
      }
    }
  }

  void _appendChatMessage(LiveRoomChatMessage message) {
    final next = List<LiveRoomChatMessage>.from(_chatMessages.value);
    if (next.any((existing) => existing.id == message.id)) {
      return;
    }
    next.add(message);
    if (next.length > 100) {
      next.removeRange(0, next.length - 100);
    }
    _chatMessages.value = next;
  }

  void _applyUserProfileToChatMessages({
    required int userId,
    bool? isVip,
    int? level,
  }) {
    final current = _chatMessages.value;
    var changed = false;
    final next = current
        .map((message) {
          if (message.isSystem || message.senderId != userId) {
            return message;
          }
          final resolvedVip = isVip ?? message.senderIsVip;
          final resolvedLevel = level ?? message.senderLevel;
          if (message.senderIsVip == resolvedVip &&
              message.senderLevel == resolvedLevel) {
            return message;
          }
          changed = true;
          return message.copyWith(
            senderIsVip: resolvedVip,
            senderLevel: resolvedLevel,
          );
        })
        .toList(growable: false);
    if (changed) {
      _chatMessages.value = next;
    }
  }

  void _appendSystemChatMessage(String message) {
    _appendChatMessage(
      LiveRoomChatMessage.system(
        roomId: widget.room.roomId,
        roomType: widget.room.roomType,
        message: message,
      ),
    );
  }

  bool _isSeatInvite(Map<String, dynamic>? row) {
    if (row == null) return false;
    final requestedBy = _safeInt(row['requested_by']);
    final userId = _safeInt(row['user_id']);
    return requestedBy != null && userId != null && requestedBy != userId;
  }

  String _reasonLabel(String reason) {
    if (reason == 'hate_speech') return 'Hate speech';
    return reason.replaceAll('_', ' ').capitalizeFirst ?? reason;
  }

  Widget _gdSheetHandle() {
    return Container(
      width: 42,
      height: 4,
      decoration: BoxDecoration(
        color: _tokens.borderColor.withOpacity(.42),
        borderRadius: BorderRadius.circular(999),
      ),
    );
  }

  Widget _gdModalSheet({
    required Widget child,
    double maxHeightFactor = .88,
    EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(18, 12, 18, 14),
    bool scrollable = false,
    bool expandChild = false,
  }) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: GdModalSurface(
            tokens: _tokens,
            radius: 30,
            maxHeightFactor: maxHeightFactor,
            padding: padding,
            scrollable: scrollable,
            expandChild: expandChild,
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _gdSheetIntro({required String title, required String subtitle}) {
    return Column(
      children: [
        const GdLiveLogo(size: 46, showWordmark: false),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: _tokens.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 22,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: _tokens.textSecondary.withOpacity(.88),
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
        ),
      ],
    );
  }

  Widget _gdSheetBanner({
    required String title,
    required String subtitle,
    required Color accent,
    required IconData icon,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withOpacity(.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withOpacity(.20)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: accent.withOpacity(.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: _tokens.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: _tokens.textSecondary.withOpacity(.9),
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _gdSheetHero({
    required String title,
    required String subtitle,
    required Color accent,
    required IconData icon,
    String? avatarUrl,
    String? label,
    bool isVip = false,
    int? level,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [accent.withOpacity(.10), _tokens.chipColor.withOpacity(.72)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: accent.withOpacity(.18)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [
                      accent.withOpacity(.92),
                      _tokens.primaryButtonGradient.last.withOpacity(.92),
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: accent.withOpacity(.18),
                      blurRadius: 18,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipOval(
                  child:
                      avatarUrl != null && avatarUrl.isNotEmpty
                          ? AppAvatar(
                            avatarUrl: avatarUrl,
                            label: label ?? title,
                            size: 58,
                            backgroundColor: Colors.transparent,
                          )
                          : Icon(icon, color: _tokens.textPrimary, size: 28),
                ),
              ),
              if (isVip || level != null)
                Positioned(
                  bottom: -2,
                  right: -4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(.74),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white.withOpacity(.12)),
                    ),
                    child: Text(
                      isVip ? 'VIP' : 'LV ${level ?? 0}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: _tokens.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: _tokens.textSecondary.withOpacity(.92),
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _gdChoiceChip({
    required String label,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color:
                selected
                    ? accent.withOpacity(.16)
                    : _tokens.chipColor.withOpacity(.78),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color:
                  selected
                      ? accent.withOpacity(.34)
                      : _tokens.borderColor.withOpacity(.22),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? accent : _tokens.textSecondary.withOpacity(.96),
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }

  bool _currentUserLooksVip() {
    final roles =
        Get.find<AuthService>().currentUser?.roles ?? const <String>[];
    return roles.any((role) {
      final normalized = role.toLowerCase();
      return normalized.contains('vip') ||
          normalized.contains('premium') ||
          normalized.contains('gold');
    });
  }

  Future<String?> _sendChatMessage(String message) async {
    final trimmed = message.trim();
    if (trimmed.isEmpty) {
      return 'Message cannot be empty.';
    }
    if (trimmed.length > 250) {
      return 'Message must be 250 characters or less.';
    }
    if (!Get.isRegistered<RoomsSocketService>()) {
      return 'Room chat is unavailable.';
    }
    Get.find<RoomsSocketService>().sendRoomMessage(
      roomId: widget.room.roomId,
      roomType: widget.room.roomType,
      message: trimmed,
    );
    return null;
  }

  Future<bool?> _showEndLiveDialog() {
    return showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withOpacity(.72),
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: GdModalSurface(
            tokens: _tokens,
            maxWidth: 380,
            maxHeightFactor: .72,
            radius: 28,
            showHandle: false,
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 62,
                  height: 62,
                  decoration: BoxDecoration(
                    color: _tokens.dangerColor.withOpacity(.12),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _tokens.dangerColor.withOpacity(.22),
                    ),
                  ),
                  child: Icon(
                    Icons.stop_circle_outlined,
                    color: _tokens.dangerColor,
                    size: 32,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'End Live?',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _tokens.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'This will end the live room for everyone.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _tokens.textSecondary.withOpacity(.9),
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(dialogContext).pop(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _tokens.textPrimary,
                          side: BorderSide(color: _tokens.borderColor),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: _tokens.dangerColor,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text('End Live'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<bool?> _showLeaveRoomDialog({required bool leavingSpeakerStage}) {
    final title = leavingSpeakerStage ? 'Leave Live?' : 'Leave Room?';
    final message =
        leavingSpeakerStage
            ? 'You will leave the speaker stage and return to the previous screen.'
            : 'You will leave this live room.';
    final actionLabel = leavingSpeakerStage ? 'Leave Live' : 'Leave Room';
    final accent = _tokens.primaryButtonGradient.first;

    return showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withOpacity(.72),
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: GdModalSurface(
            tokens: _tokens,
            maxWidth: 380,
            maxHeightFactor: .72,
            radius: 28,
            showHandle: false,
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 62,
                  height: 62,
                  decoration: BoxDecoration(
                    color: accent.withOpacity(.12),
                    shape: BoxShape.circle,
                    border: Border.all(color: accent.withOpacity(.22)),
                  ),
                  child: Icon(Icons.logout_rounded, color: accent, size: 30),
                ),
                const SizedBox(height: 16),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _tokens.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _tokens.textSecondary.withOpacity(.9),
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(dialogContext).pop(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _tokens.textPrimary,
                          side: BorderSide(color: _tokens.borderColor),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(actionLabel),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<bool?> _showActionSheet({
    required String title,
    required String message,
    required String primaryLabel,
    bool destructive = false,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return _gdModalSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _gdSheetIntro(
                title: title,
                subtitle: 'Review this live room action before continuing.',
              ),
              const SizedBox(height: 14),
              _gdSheetBanner(
                title: title,
                subtitle: message,
                accent:
                    destructive
                        ? _tokens.dangerColor
                        : _tokens.primaryButtonGradient.first,
                icon:
                    destructive
                        ? Icons.warning_amber_rounded
                        : Icons.info_outline_rounded,
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _tokens.textPrimary,
                        side: BorderSide(color: _tokens.borderColor),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(context).pop(true),
                      style: FilledButton.styleFrom(
                        backgroundColor:
                            destructive
                                ? _tokens.dangerColor
                                : _tokens.primaryButtonGradient.first,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: Text(primaryLabel),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _inviteParticipantToJoinCall(int userId, String name) async {
    if (!_isHost || userId <= 0 || userId == _myUserId || _seatActionBusy) {
      return;
    }
    setState(() {
      _seatActionBusy = true;
      _seatError = null;
    });
    try {
      await widget.live.inviteSpeaker(widget.room.roomId, userId);
      Haptics.success();
      await _refreshSeatSnapshot();
      _showLiveMessage(
        'Invite sent',
        '$name can now accept or reject the invite.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _seatActionBusy = false);
      }
    }
  }

  Future<void> _kickParticipant(int userId, String name) async {
    final ok = await _showActionSheet(
      title: 'Kick $name?',
      message: 'This removes the user from the current video room only.',
      primaryLabel: 'Kick user',
      destructive: true,
    );
    if (ok != true) return;
    try {
      await widget.live.kickUser(
        roomId: widget.room.roomId,
        roomType: widget.room.roomType,
        userId: userId,
      );
      if (!mounted) return;
      _showLiveMessage('Moderation', '$name was removed from the room.');
    } catch (e) {
      _showLiveMessage(
        'Moderation',
        e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> _blockParticipant(int userId, String name) async {
    final reason = await _showReasonPromptSheet(
      title: 'Block $name permanently',
      description:
          'This removes the user now and blocks them from joining any of your rooms.',
      ctaLabel: 'Block user',
    );
    if (reason == null) return;
    try {
      await widget.live.blockUser(
        userId: userId,
        reason: reason,
        roomId: widget.room.roomId,
        roomType: widget.room.roomType,
      );
      if (!mounted) return;
      _showLiveMessage('Moderation', '$name was blocked.');
    } catch (e) {
      _showLiveMessage(
        'Moderation',
        e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> _unblockParticipant(int userId, String name) async {
    final ok = await _showActionSheet(
      title: 'Unblock $name?',
      message: 'This user will be able to join your rooms again.',
      primaryLabel: 'Unblock user',
    );
    if (ok != true) return;
    try {
      await widget.live.unblockUser(userId: userId);
      if (!mounted) return;
      _showLiveMessage('Moderation', '$name was unblocked.');
    } catch (e) {
      _showLiveMessage(
        'Moderation',
        e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> _showReportSheet({
    required int reportedUserId,
    required String reportedName,
  }) async {
    final reasons = const <String>[
      'abuse',
      'spam',
      'harassment',
      'scam',
      'nudity',
      'hate_speech',
      'other',
    ];
    String selectedReason = reasons.first;
    final descriptionController = TextEditingController();
    final submitted = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return _gdModalSheet(
              maxHeightFactor: .9,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _gdSheetIntro(
                    title: 'Report $reportedName',
                    subtitle:
                        'Private moderation reports stay out of the room chat.',
                  ),
                  const SizedBox(height: 14),
                  _gdSheetBanner(
                    title: 'Report $reportedName',
                    subtitle:
                        'Your report goes to moderation privately and will not be posted in the room.',
                    accent: _tokens.dangerColor,
                    icon: Icons.flag_rounded,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Reason',
                    style: TextStyle(
                      color: _tokens.textPrimary,
                      fontWeight: FontWeight.w900,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final reason in reasons)
                        _gdChoiceChip(
                          label: _reasonLabel(reason),
                          selected: selectedReason == reason,
                          accent:
                              selectedReason == reason
                                  ? _tokens.dangerColor
                                  : _tokens.primaryButtonGradient.first,
                          onTap: () {
                            setModalState(() {
                              selectedReason = reason;
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    decoration: BoxDecoration(
                      color: _tokens.chipColor.withOpacity(.68),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: _tokens.borderColor.withOpacity(.22),
                      ),
                    ),
                    child: TextField(
                      controller: descriptionController,
                      minLines: 3,
                      maxLines: 5,
                      style: TextStyle(
                        color: _tokens.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Details (optional)',
                        hintText: 'Add context for the moderation team',
                        labelStyle: TextStyle(
                          color: _tokens.textSecondary.withOpacity(.92),
                        ),
                        hintStyle: TextStyle(
                          color: _tokens.textSecondary.withOpacity(.68),
                        ),
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(
                          14,
                          14,
                          14,
                          14,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        backgroundColor: _tokens.dangerColor,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      onPressed: () => Navigator.of(context).pop(true),
                      child: const Text('Submit report'),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (submitted != true) {
      descriptionController.dispose();
      return;
    }
    try {
      await widget.live.submitReport(
        reportedUserId: reportedUserId,
        hostUserId:
            _safeInt(widget.room.meta?['host_user_id']) ??
            _safeInt(widget.room.meta?['host_id']),
        roomId: widget.room.roomId,
        roomType: widget.room.roomType,
        reasonType: selectedReason,
        description: descriptionController.text.trim(),
      );
      if (!mounted) return;
      _showLiveMessage('Moderation', 'Report submitted.');
    } catch (e) {
      _showLiveMessage(
        'Moderation',
        e.toString().replaceFirst('Exception: ', ''),
      );
    } finally {
      descriptionController.dispose();
    }
  }

  Future<String?> _showReasonPromptSheet({
    required String title,
    required String description,
    required String ctaLabel,
  }) async {
    final controller = TextEditingController();
    final result = await showModalBottomSheet<String?>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        return _gdModalSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _gdSheetIntro(
                title: title,
                subtitle: 'Add optional context before this moderation action.',
              ),
              const SizedBox(height: 14),
              _gdSheetBanner(
                title: title,
                subtitle: description,
                accent: _tokens.primaryButtonGradient.first,
                icon: Icons.edit_note_rounded,
              ),
              const SizedBox(height: 14),
              Container(
                decoration: BoxDecoration(
                  color: _tokens.chipColor.withOpacity(.68),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: _tokens.borderColor.withOpacity(.22),
                  ),
                ),
                child: TextField(
                  controller: controller,
                  minLines: 2,
                  maxLines: 4,
                  style: TextStyle(
                    color: _tokens.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Reason (optional)',
                    hintText: 'Add context for this moderation action',
                    labelStyle: TextStyle(
                      color: _tokens.textSecondary.withOpacity(.92),
                    ),
                    hintStyle: TextStyle(
                      color: _tokens.textSecondary.withOpacity(.68),
                    ),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed:
                      () => Navigator.of(context).pop(controller.text.trim()),
                  style: FilledButton.styleFrom(
                    backgroundColor: _tokens.primaryButtonGradient.first,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  child: Text(ctaLabel),
                ),
              ),
            ],
          ),
        );
      },
    );
    controller.dispose();
    return result;
  }

  Future<void> _showHostModerationSheet() async {
    Haptics.selection();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        var pendingRequests = List<Map<String, dynamic>>.from(_pendingRequests);
        var speakers = List<Map<String, dynamic>>.from(_speakers);
        var participants = _hostModerationParticipants();
        var speakerCount = _speakerCount;
        var maxSpeakers = _maxSpeakers;
        var busy = _seatActionBusy;

        void syncFromParent(StateSetter setModalState) {
          if (!mounted) return;
          setModalState(() {
            pendingRequests = List<Map<String, dynamic>>.from(_pendingRequests);
            speakers = List<Map<String, dynamic>>.from(_speakers);
            participants = _hostModerationParticipants();
            speakerCount = _speakerCount;
            maxSpeakers = _maxSpeakers;
            busy = _seatActionBusy;
          });
        }

        return StatefulBuilder(
          builder: (context, setModalState) {
            Future<void> handleAccept(int requestId) async {
              setModalState(() => busy = true);
              await _acceptSeatRequest(requestId);
              syncFromParent(setModalState);
            }

            Future<void> handleReject(int requestId) async {
              setModalState(() => busy = true);
              await _rejectSeatRequest(requestId);
              syncFromParent(setModalState);
            }

            Future<void> handleRemoveSpeaker(int userId) async {
              setModalState(() => busy = true);
              await _removeSpeaker(userId);
              syncFromParent(setModalState);
            }

            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: _HostModerationSheet(
                  pendingRequests: pendingRequests,
                  speakers: speakers,
                  participants: participants,
                  speakerCount: speakerCount,
                  maxSpeakers: maxSpeakers,
                  busy: busy,
                  onAccept: handleAccept,
                  onReject: handleReject,
                  onRemoveSpeaker: handleRemoveSpeaker,
                  onOpenParticipant: (participant) {
                    return _showParticipantActionsSheet(
                      userId: participant.userId,
                      name: participant.name,
                      subtitle: participant.subtitle,
                      brandKey: participant.brandKey,
                      isVip: participant.isVip,
                      isHost: participant.isHost,
                      speaking: participant.speaking,
                      level: participant.level,
                      avatarUrl: participant.avatarUrl,
                    );
                  },
                ),
              ),
            );
          },
        );
      },
    );
  }

  List<_HostModerationParticipant> _hostModerationParticipants() {
    final room = _room;
    if (room == null) return const <_HostModerationParticipant>[];

    final seen = <int>{};
    final participants = <_HostModerationParticipant>[];

    for (final participant in room.remoteParticipants.values) {
      final metadata = _participantMetadata(participant);
      final userId = _participantUserId(participant);
      if (userId == null || userId <= 0 || userId == _myUserId) continue;
      if (!seen.add(userId)) continue;

      final isHost =
          participant.identity.startsWith('host-') ||
          metadata['is_host'] == true;
      final isSpeaking = room.activeSpeakers.any(
        (speaker) => speaker.identity == participant.identity,
      );
      participants.add(
        _HostModerationParticipant(
          userId: userId,
          name:
              participant.name.isNotEmpty
                  ? participant.name
                  : participant.identity,
          subtitle: isHost ? 'Host' : 'Participant',
          brandKey: _participantBrandKey(participant),
          isVip: _participantIsVip(participant),
          isHost: isHost,
          speaking: isSpeaking,
          personallyBlocked: _personalBlocks.isBlocked(userId),
          level: _safeInt(metadata['level']),
          avatarUrl:
              metadata['avatar_url']?.toString() ??
              metadata['avatar']?.toString(),
        ),
      );
    }

    participants.sort((a, b) {
      if (a.isHost != b.isHost) return a.isHost ? -1 : 1;
      if (a.speaking != b.speaking) return a.speaking ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return participants;
  }

  Future<void> _showViewerListSheet() async {
    final participants = _hostModerationParticipants();
    final tokens = getBrandTokens('midnight');
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return _gdModalSheet(
          maxHeightFactor: .86,
          expandChild: participants.isNotEmpty,
          child: Column(
            mainAxisSize:
                participants.isEmpty ? MainAxisSize.min : MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _gdSheetIntro(
                title: 'Participants',
                subtitle: 'Browse who is currently visible in this live room.',
              ),
              const SizedBox(height: 14),
              _gdSheetBanner(
                title: 'Participants',
                subtitle:
                    '${participants.length} active participant${participants.length == 1 ? '' : 's'} visible here',
                accent: tokens.primaryButtonGradient.first,
                icon: Icons.groups_rounded,
              ),
              const SizedBox(height: 14),
              if (participants.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'No participants visible yet.',
                    style: TextStyle(
                      color: tokens.textSecondary.withOpacity(.74),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    itemCount: participants.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (_, i) {
                      final participant = participants[i];
                      final isPersonallyBlocked = participant.personallyBlocked;
                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () {
                            Navigator.of(context).pop();
                            _showParticipantProfileCard(
                              userId: participant.userId,
                              name: participant.name,
                              subtitle: participant.subtitle,
                              brandKey: participant.brandKey,
                              isVip: participant.isVip,
                              isHost: participant.isHost,
                              speaking: participant.speaking,
                              level: participant.level,
                              avatarUrl: participant.avatarUrl,
                            );
                          },
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: tokens.chipColor.withOpacity(.78),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: tokens.borderColor.withOpacity(.20),
                              ),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 46,
                                  height: 46,
                                  child: AppAvatar(
                                    avatarUrl: participant.avatarUrl,
                                    label: participant.name,
                                    size: 46,
                                    backgroundColor:
                                        tokens.primaryButtonGradient.first,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        participant.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: tokens.textPrimary,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        participant.userId > 0
                                            ? '${participant.subtitle} • ID: ${participant.userId}'
                                            : participant.subtitle,
                                        style: TextStyle(
                                          color: tokens.textSecondary
                                              .withOpacity(.84),
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (isPersonallyBlocked)
                                  TextButton.icon(
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      _unblockForMe(
                                        participant.userId,
                                        participant.name,
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.lock_open_rounded,
                                      size: 17,
                                    ),
                                    label: const Text('Unblock'),
                                    style: TextButton.styleFrom(
                                      foregroundColor:
                                          tokens.primaryButtonGradient.first,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    color: tokens.textSecondary.withOpacity(
                                      .74,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _bindSeatEvents() {
    if (!Get.isRegistered<RoomsSocketService>()) return;
    _seatEventsSub?.cancel();
    _seatEventsSub = Get.find<RoomsSocketService>().seatEvents.listen((
      event,
    ) async {
      if (!mounted) return;
      if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;
      final eventName = (event['event'] ?? '').toString();
      final userId = _safeInt(event['user_id']);
      final rawUpdatedAt = event['updated_at']?.toString();
      final eventUpdatedAt =
          rawUpdatedAt == null ? null : DateTime.tryParse(rawUpdatedAt);
      if (eventUpdatedAt != null &&
          _lastSeatEventAt != null &&
          eventUpdatedAt.isBefore(_lastSeatEventAt!)) {
        return;
      }
      if (eventUpdatedAt != null) {
        _lastSeatEventAt = eventUpdatedAt;
      }

      if (userId != null && userId == _myUserId) {
        if (eventName == 'seat:request_created') {
          Haptics.selection();
          final requestId = _safeInt(event['request_id']);
          final requestedBy = _safeInt(event['requested_by']);
          final requestedByUser =
              event['requested_by_user'] is Map
                  ? Map<String, dynamic>.from(event['requested_by_user'] as Map)
                  : const <String, dynamic>{};
          final wasHostInvited =
              requestedBy != null &&
              _myUserId != null &&
              requestedBy != _myUserId;
          setState(() {
            _pendingRequestId = requestId;
            _requestStatus = 'pending';
            _pendingRequestRequestedById = requestedBy;
            _pendingRequestRequestedByName =
                requestedByUser['name']?.toString();
            _lastSeatRequestWasHostInvite =
                requestedBy != null && requestedBy != _myUserId;
            _seatError = null;
          });
          if (wasHostInvited && requestId != null) {
            await _showIncomingSeatRequestDialog(event);
          }
        } else if (eventName == 'seat:request_rejected' ||
            eventName == 'seat:request_cancelled') {
          if (eventName == 'seat:request_rejected') {
            Haptics.warning();
          }
          setState(() {
            _pendingRequestId = null;
            _pendingRequestRequestedById = null;
            _pendingRequestRequestedByName = null;
            _requestStatus =
                eventName == 'seat:request_rejected' ? 'rejected' : 'cancelled';
          });
        } else if (eventName == 'seat:request_accepted' ||
            eventName == 'speaker:added') {
          await _activateSpeakerMode();
        } else if (eventName == 'speaker:removed') {
          await _downgradeToViewerMode();
        }
      }

      await _refreshSeatSnapshot();
    });
  }

  void _bindGiftEvents() {
    if (!Get.isRegistered<RoomsSocketService>()) return;
    _giftEventsSub?.cancel();
    _giftEventsSub = Get.find<RoomsSocketService>().giftEvents.listen((event) {
      if (!mounted) return;
      final eventRoomId = (event['room_id'] ?? '').toString();
      final eventRoomType = _normalizeGiftRoomType(event['room_type']);
      final expectedRoomType = _normalizeGiftRoomType(widget.room.roomType);
      final opponentRoomId = (event['opponent_room_id'] ?? '').toString();
      final touchesCurrentRoom =
          eventRoomId == widget.room.roomId ||
          opponentRoomId == widget.room.roomId;
      if (!touchesCurrentRoom) return;
      if (eventRoomType.isNotEmpty && eventRoomType != expectedRoomType) return;
      final senderId = _safeInt(event['sender_user_id']);
      if (_personalBlocks.isBlocked(senderId)) return;
      final senderName = (event['sender_name'] ?? 'Someone').toString();
      final giftName = (event['gift_name'] ?? 'a gift').toString();
      final quantity = _safeInt(event['quantity']) ?? 1;
      final inferredPkSide =
          _pkActive
              ? (_normalizePkGiftSide(event['pk_side'] ?? event['pkSide']) ??
                  _inferPkGiftSideFromRoomEvent(eventRoomId))
              : null;
      _recordPkGiftFromEvent(event, fallbackSide: inferredPkSide);
      _giftAnimationOverlay.handleSocketGiftEvent(
        event,
        currentBrandKey: 'midnight',
        receiverFallbackId:
            _safeInt(widget.room.meta?['host_user_id']) ??
            _safeInt(widget.room.meta?['host_id']),
        currentUserId: _myUserId,
        inferredPkSide: inferredPkSide,
      );
      _recentGiftTimer?.cancel();
      setState(() {
        _recentGiftMessage = '$senderName sent $giftName x$quantity';
      });
      _recentGiftTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) {
          setState(() => _recentGiftMessage = null);
        }
      });
      if (senderId == _myUserId) {
        Haptics.success();
      }
    });
  }

  String? _inferPkGiftSideFromRoomEvent(String eventRoomId) {
    final battle = _pkBattle;
    if (battle == null || !battle.isActive || eventRoomId.isEmpty) return null;
    final ownRoomId = battle.ownRoomFor(widget.room.roomId)?['id']?.toString();
    final opponentRoomId =
        battle.opponentRoomFor(widget.room.roomId)?['id']?.toString();
    if (eventRoomId == ownRoomId) return 'left';
    if (eventRoomId == opponentRoomId) return 'right';
    return null;
  }

  String _normalizeGiftRoomType(dynamic value) {
    final normalized = value?.toString().trim().toLowerCase() ?? '';
    if (normalized == 'video' || normalized == 'video_room') return 'video';
    return 'video';
  }

  void _bindChatEvents() {
    if (!Get.isRegistered<RoomsSocketService>()) return;
    _chatEventsSub?.cancel();
    _chatErrorsSub?.cancel();
    _profileEventsSub?.cancel();
    _joinEventsSub?.cancel();
    final rooms = Get.find<RoomsSocketService>();
    _chatEventsSub = rooms.messageEvents.listen((event) {
      if (!mounted) return;
      if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;
      if (_personalBlocks.isBlocked(
        _safeInt(event['sender_id'] ?? event['sender_user_id']),
      )) {
        return;
      }
      _appendChatMessage(LiveRoomChatMessage.fromSocketJson(event));
    });
    _chatErrorsSub = rooms.messageErrors.listen((event) {
      if (!mounted) return;
      if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;
      final message =
          (event['message'] ?? 'Unable to send message.').toString();
      _showLiveMessage('Chat', message, duration: const Duration(seconds: 2));
    });
    _profileEventsSub = rooms.profileEvents.listen((event) {
      if (!mounted) return;
      if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;
      final userId = _safeInt(event['user_id']);
      if (userId == null) return;
      _applyUserProfileToChatMessages(
        userId: userId,
        isVip: event['is_vip'] == true,
        level: _safeInt(event['level']),
      );
    });
    _joinEventsSub = rooms.joinEvents.listen((event) {
      if (!mounted) return;
      if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;
      _showJoinAnimationFromSocketEvent(event);
    });
  }

  void _bindModerationEvents() {
    if (!Get.isRegistered<RoomsSocketService>()) return;
    final rooms = Get.find<RoomsSocketService>();
    _moderationEventsSub?.cancel();
    _moderationErrorsSub?.cancel();
    _moderationSystemMessagesSub?.cancel();

    _moderationSystemMessagesSub = rooms.moderationSystemMessages.listen((
      event,
    ) {
      if (!mounted) return;
      if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;
      final message = (event['message'] ?? '').toString().trim();
      if (message.isNotEmpty) {
        _appendSystemChatMessage(message);
      }
    });

    _moderationErrorsSub = rooms.moderationErrors.listen((event) async {
      if (!mounted) return;
      final eventRoomId = (event['room_id'] ?? '').toString();
      if (eventRoomId.isNotEmpty && eventRoomId != widget.room.roomId) return;
      final code = (event['code'] ?? '').toString().trim().toUpperCase();
      final message =
          (event['message'] ?? 'Unable to complete moderation action.')
              .toString();
      if (code == 'HOST_BLOCKED') {
        final targetUserId = _safeInt(event['target_user_id']);
        // A host can never be blocked from their own room. Older websocket
        // servers also emitted HOST_BLOCKED for any failed access check without
        // identifying a target, so only a targeted response is authoritative.
        if (!_isHost &&
            targetUserId != null &&
            _myUserId != null &&
            targetUserId == _myUserId) {
          await _handleModerationTargetExit(blocked: true, message: message);
          return;
        }
        if (!_isHost) {
          _showLiveMessage(
            'Moderation',
            'Unable to validate room access right now.',
            duration: const Duration(seconds: 3),
          );
        }
        return;
      }
      _showLiveMessage(
        'Moderation',
        message,
        duration: const Duration(seconds: 3),
      );
    });

    _moderationEventsSub = rooms.moderationEvents.listen((event) async {
      if (!mounted) return;
      final eventRoomId = (event['room_id'] ?? '').toString();
      if (eventRoomId.isNotEmpty && eventRoomId != widget.room.roomId) return;
      final eventRoomType = _normalizeGiftRoomType(event['room_type']);
      final expectedRoomType = _normalizeGiftRoomType(widget.room.roomType);
      if (eventRoomType.isNotEmpty && eventRoomType != expectedRoomType) return;

      final targetUserId =
          _safeInt(event['target_user_id']) ?? _safeInt(event['user_id']);
      final message = (event['message'] ?? '').toString().trim();
      final eventName = (event['event'] ?? '').toString();

      if (targetUserId != null &&
          _myUserId != null &&
          targetUserId == _myUserId &&
          (eventName == 'room:user:kicked' ||
              eventName == 'room:user:blocked')) {
        await _handleModerationTargetExit(
          blocked: eventName == 'room:user:blocked',
          message:
              eventName == 'room:user:blocked'
                  ? 'You were blocked by this host.'
                  : 'You were removed from this room.',
        );
      }
    });
  }

  void _bindRoomLifecycleEvents() {
    if (!Get.isRegistered<RoomsSocketService>()) return;
    _roomLifecycleSub?.cancel();
    _roomLifecycleSub = Get.find<RoomsSocketService>().roomLifecycleEvents
        .listen((event) async {
          if (!mounted || _exiting) return;
          if ((event['room_id'] ?? '').toString() != widget.room.roomId) return;

          final room = event['room'];
          final reason =
              room is Map
                  ? (room['end_reason']?.toString() ??
                      event['event']?.toString() ??
                      'ended')
                  : (event['event']?.toString() ?? 'ended');

          await _exitBecauseRoomEnded(reason);
        });
  }

  void _bindPkEvents() {
    if (!_pkCapable || !Get.isRegistered<RoomsSocketService>()) return;
    _pkEventsSub?.cancel();
    _pkEventsSub = Get.find<RoomsSocketService>().pkEvents.listen((
      event,
    ) async {
      if (!mounted) return;
      final roomA =
          (event['room_a'] is Map)
              ? Map<String, dynamic>.from(event['room_a'] as Map)
              : const <String, dynamic>{};
      final roomB =
          (event['room_b'] is Map)
              ? Map<String, dynamic>.from(event['room_b'] as Map)
              : const <String, dynamic>{};
      final touchesRoom =
          roomA['id']?.toString() == widget.room.roomId ||
          roomB['id']?.toString() == widget.room.roomId;
      if (!touchesRoom) return;

      final eventName = (event['event'] ?? '').toString();
      final model = LivePkBattleModel.fromJson(
        Map<String, dynamic>.from(event),
      );

      final invitedRoomId = roomB['id']?.toString();
      final invitedHost =
          (event['host_b'] is Map)
              ? Map<String, dynamic>.from(event['host_b'] as Map)
              : const <String, dynamic>{};
      final invitedHostUserId = _safeInt(invitedHost['user_id']);

      if (eventName == 'pk:invite_received' &&
          _isHost &&
          _isIncomingPkInviteForThisHost(
            battle: model,
            invitedRoomId: invitedRoomId,
            invitedHostUserId: invitedHostUserId,
          )) {
        setState(() => _incomingPkInvite = model.isPending ? model : null);
      }

      if (const {
        'pk:accepted',
        'pk:started',
        'pk:score_updated',
        'pk:ended',
        'pk:expired',
        'pk:cancelled',
        'pk:rejected',
      }.contains(eventName)) {
        await _syncPkState(prefill: Map<String, dynamic>.from(event));
      }
    });
  }

  void _bindSocketConnectionEvents() {
    if (!Get.isRegistered<RoomsSocketService>()) return;
    _socketConnectionSub?.cancel();
    _socketConnectionSub = Get.find<RoomsSocketService>().connectionEvents
        .listen((event) async {
          final name = (event['event'] ?? '').toString();
          if (name == 'connect' || name == 'reconnect') {
            if (_isHost) await _checkHostRoomLive();
            if (_exiting) return;
            if (_pkCapable) await _syncPkState();
          }
        });
  }

  Future<void> _checkHostRoomLive() async {
    if (!_isHost ||
        !mounted ||
        _exiting ||
        _room == null ||
        _checkingHostRoomLive ||
        widget.devMode)
      return;
    _checkingHostRoomLive = true;
    try {
      await widget.live.heartbeat(widget.room.roomId);
      if (mounted &&
          !_exiting &&
          _error == null &&
          _hudTimer?.isActive != true) {
        _liveStart ??= DateTime.now();
        _startLiveHud(_liveStart!);
      }
    } on DioException catch (error) {
      if (error.response?.statusCode == 409 ||
          error.response?.statusCode == 404) {
        await _exitBecauseRoomEnded('ended');
      }
    } catch (_) {
      // A transient connection failure does not establish that the room ended.
    } finally {
      _checkingHostRoomLive = false;
    }
  }

  Future<void> _exitBecauseRoomEnded(String reason) async {
    if (_exiting) return;
    _exiting = true;
    _giftAnimationOverlay.clear();
    await _leaveSessionOnce();
    _leaveSocketRoom();
    _hudTimer?.cancel();
    _heartbeatTimer?.cancel();
    _hostPresenceWatchdog?.cancel();
    _noFrameWatchdog?.cancel();
    _seatEventsSub?.cancel();
    _giftEventsSub?.cancel();
    _roomLifecycleSub?.cancel();
    _pkEventsSub?.cancel();
    _socketConnectionSub?.cancel();
    await _disconnectOpponentRoom();
    try {
      await _room?.disconnect();
    } catch (_) {}
    if (mounted) {
      if (_handoffToPrivateCallIfNeeded(reason)) {
        return;
      }
      _showLiveMessage(
        'Live Room',
        _roomEndedMessage(reason),
        duration: const Duration(seconds: 3),
      );
      _popLivePage();
    }
  }

  Future<void> _handleModerationTargetExit({
    required bool blocked,
    required String message,
  }) async {
    if (_exiting) return;
    _exiting = true;
    _giftAnimationOverlay.clear();
    await _leaveSessionOnce();
    _leaveSocketRoom();
    _hudTimer?.cancel();
    _heartbeatTimer?.cancel();
    _hostPresenceWatchdog?.cancel();
    _noFrameWatchdog?.cancel();
    await _disconnectOpponentRoom();
    try {
      await _room?.disconnect();
    } catch (_) {}
    if (mounted) {
      _showLiveMessage(
        'Moderation',
        message,
        duration: const Duration(seconds: 3),
      );
      _popLivePage();
    }
  }

  void _popLivePage() {
    if (!mounted) return;
    Navigator.of(
      context,
      rootNavigator: true,
    ).pushNamedAndRemoveUntil(Routes.home, (_) => false);
  }

  bool _handoffToPrivateCallIfNeeded(String reason) {
    if (reason != 'host_joined_private_call') {
      return false;
    }
    if (!Get.isRegistered<AppCallController>()) {
      return false;
    }

    final callController = Get.find<AppCallController>();
    if (!callController.hasActiveCall) {
      return false;
    }

    final state = callController.callState.value;
    final isPrivateCallTransition =
        state == 'connecting' ||
        state == 'connected' ||
        state == 'reconnecting' ||
        callController.callToken.value != null;
    if (!isPrivateCallTransition) {
      return false;
    }

    if (Get.currentRoute != Routes.activeCall) {
      Navigator.of(
        context,
        rootNavigator: true,
      ).pushReplacementNamed(Routes.activeCall);
    }
    return true;
  }

  String _roomEndedMessage(String reason) {
    switch (reason) {
      case 'host_joined_private_call':
        return 'Live room ended because the host joined a private call.';
      case 'host_ended':
        return 'The host ended the live room.';
      case 'host_disconnected':
        return 'The host disconnected. Live room ended.';
      case 'admin_force_end':
        return 'This live room was ended by admin.';
      default:
        return 'This live room has ended.';
    }
  }

  Future<void> _loadGiftCatalog() async {
    if (widget.devMode) {
      if (mounted) {
        setState(() {
          _availableGifts = LiveRoomDevFixtures.mockGiftCatalog();
          _giftError = null;
        });
      }
      return;
    }
    if (!Get.find<AppSettingsService>().giftsEnabled) {
      if (mounted) {
        setState(() {
          _availableGifts = const <LiveGiftItem>[];
          _giftError = 'Gifts are currently unavailable.';
        });
      }
      return;
    }
    try {
      final gifts = await widget.live.listGifts();
      if (!mounted) return;
      setState(() {
        _availableGifts = gifts;
        _giftError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _giftError = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _refreshWalletBalance() async {
    try {
      final balance = (await Get.find<WalletApi>().fetchSummary()).balance;
      if (!mounted) return;
      setState(() => _walletBalanceCoins = balance);
    } catch (_) {}
  }

  Future<void> _refreshSeatSnapshot() async {
    try {
      final snapshot = await widget.live.seatSnapshot(widget.room.roomId);
      final data = Map<String, dynamic>.from(
        snapshot['data'] ?? snapshot['snapshot'] ?? snapshot,
      );
      if (!mounted) return;

      final requests =
          (data['requests'] as List? ?? const [])
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();
      final speakers =
          (data['speakers'] as List? ?? const [])
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();

      final myRequest =
          _myUserId == null
              ? null
              : requests
                  .where((row) => _safeInt(row['user_id']) == _myUserId)
                  .cast<Map<String, dynamic>>()
                  .fold<Map<String, dynamic>?>(null, (latest, row) {
                    final latestId =
                        _safeInt(latest?['request_id'] ?? latest?['id']) ?? -1;
                    final rowId =
                        _safeInt(row['request_id'] ?? row['id']) ?? -1;
                    return rowId > latestId ? row : latest;
                  });
      final myRequestStatus = myRequest?['status']?.toString();
      final myPendingRequestId =
          myRequestStatus == 'pending'
              ? _safeInt(myRequest?['request_id'] ?? myRequest?['id'])
              : null;
      final myPendingRequestedById =
          myRequestStatus == 'pending'
              ? _safeInt(myRequest?['requested_by'])
              : null;
      final myPendingRequestedByUser =
          myRequestStatus == 'pending' && myRequest?['requested_by_user'] is Map
              ? Map<String, dynamic>.from(
                myRequest?['requested_by_user'] as Map,
              )
              : const <String, dynamic>{};
      final amSpeaker =
          _myUserId != null &&
          speakers.any((row) => _safeInt(row['user_id']) == _myUserId);
      final shouldPromoteToSpeaker =
          !_isHost &&
          !_speakerTransitionBusy &&
          amSpeaker &&
          _currentRole != 'speaker';
      final shouldDowngradeToViewer =
          !_isHost &&
          !_speakerTransitionBusy &&
          !amSpeaker &&
          _currentRole == 'speaker';

      setState(() {
        _pendingRequests =
            requests
                .where(
                  (row) =>
                      (row['status'] ?? '') == 'pending' && !_isSeatInvite(row),
                )
                .toList();
        _speakers = speakers;
        _speakerCount =
            _safeInt(data['speaker_count']) ??
            speakers.length + (_isHost ? 1 : 0);
        _maxSpeakers =
            _safeInt(data['max_speakers']) ?? widget.room.maxSpeakers;
        _pendingRequestId = myPendingRequestId;
        _pendingRequestRequestedById = myPendingRequestedById;
        _pendingRequestRequestedByName =
            myPendingRequestedByUser['name']?.toString();
        _requestStatus = myRequestStatus;
        _lastSeatRequestWasHostInvite =
            myPendingRequestedById != null &&
            myPendingRequestedById != _myUserId;
        _seatError = null;
      });
      if (myPendingRequestId != null &&
          !_isHost &&
          _safeInt(myRequest?['requested_by']) != _myUserId) {
        await _showIncomingSeatRequestDialog(myRequest!);
      }
      if (shouldPromoteToSpeaker) {
        await _activateSpeakerMode();
      } else if (shouldDowngradeToViewer) {
        await _downgradeToViewerMode();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _activateSpeakerMode() async {
    if (_speakerTransitionBusy || _currentRole == 'speaker') return;
    _speakerTransitionBusy = true;
    final room = _room;
    if (room == null) {
      if (!mounted) return;
      setState(() {
        _currentRole = 'speaker';
        _requestStatus = 'accepted';
        _pendingRequestId = null;
        _seatError = null;
      });
      _speakerTransitionBusy = false;
      return;
    }
    try {
      await room.localParticipant?.setCameraEnabled(
        true,
        cameraCaptureOptions: LiveKitVideoQuality.roomCameraAt(
          CameraPosition.front,
        ),
      );
      await room.localParticipant?.setMicrophoneEnabled(true);
      await _waitForLocalTrack(room, timeoutMs: 1000);
      await _attachLocalPreview(room);
      await _applyPreferredAudioRoute();
      if (!mounted) return;
      setState(() {
        _currentRole = 'speaker';
        _camOn = true;
        _micOn = true;
        _pendingRequestId = null;
        _pendingRequestRequestedById = null;
        _pendingRequestRequestedByName = null;
        _requestStatus = 'accepted';
        _seatError = null;
      });
      Haptics.success();
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = 'Unable to enable speaker media: $e');
    } finally {
      _speakerTransitionBusy = false;
    }
  }

  Future<void> _downgradeToViewerMode() async {
    if (_speakerTransitionBusy || _currentRole == 'viewer') return;
    _speakerTransitionBusy = true;
    final room = _room;
    if (room == null) {
      if (!mounted) return;
      setState(() {
        _currentRole = 'viewer';
        _camOn = false;
        _micOn = false;
        _pendingRequestId = null;
        _pendingRequestRequestedById = null;
        _pendingRequestRequestedByName = null;
        _requestStatus = 'removed';
      });
      _speakerTransitionBusy = false;
      return;
    }
    try {
      await room.localParticipant?.setCameraEnabled(false);
      await room.localParticipant?.setMicrophoneEnabled(false);
      await _detachPreview();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _currentRole = 'viewer';
      _camOn = false;
      _micOn = false;
      _pendingRequestId = null;
      _pendingRequestRequestedById = null;
      _pendingRequestRequestedByName = null;
      _requestStatus = 'removed';
    });
    _speakerTransitionBusy = false;
  }

  Future<void> _requestToJoinAsSpeaker() async {
    if (_seatActionBusy || _pendingRequestId != null || !_isViewerOnly) return;
    setState(() {
      _seatActionBusy = true;
      _seatError = null;
    });
    try {
      final res = await widget.live.requestSpeaker(widget.room.roomId);
      final snapshot = Map<String, dynamic>.from(res['snapshot'] ?? const {});
      final requests =
          (snapshot['requests'] as List? ?? const [])
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();
      final myRequest = requests
          .where((row) => _safeInt(row['user_id']) == _myUserId)
          .cast<Map<String, dynamic>?>()
          .fold<Map<String, dynamic>?>(null, (latest, row) {
            final latestId =
                _safeInt(latest?['request_id'] ?? latest?['id']) ?? -1;
            final rowId = _safeInt(row?['request_id'] ?? row?['id']) ?? -1;
            return rowId > latestId ? row : latest;
          });
      setState(() {
        _pendingRequestId = _safeInt(
          res['request_id'] ?? myRequest?['request_id'] ?? myRequest?['id'],
        );
        _pendingRequestRequestedById = _myUserId;
        _pendingRequestRequestedByName = null;
        _requestStatus = 'pending';
      });
      Haptics.medium();
      await _refreshSeatSnapshot();
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _seatActionBusy = false);
      }
    }
  }

  Future<void> _showIncomingSeatRequestDialog(
    Map<String, dynamic> request,
  ) async {
    final requestId = _safeInt(request['request_id'] ?? request['id']);
    if (requestId == null || requestId <= 0) return;
    if (_incomingSeatRequestDialogOpen ||
        _lastIncomingSeatRequestId == requestId ||
        !mounted) {
      return;
    }

    final requestedByRaw = request['requested_by_user'];
    final requestedByUser =
        requestedByRaw is Map
            ? Map<String, dynamic>.from(requestedByRaw)
            : const <String, dynamic>{};
    final requestedById = _safeInt(request['requested_by']);
    final inviterName =
        (requestedByUser['name'] ?? request['host_name'] ?? 'Host').toString();
    final inviterAvatarUrl = requestedByUser['avatar_url']?.toString();
    final isHostInvite = requestedById != null && requestedById != _myUserId;
    final title =
        isHostInvite ? 'Host invited you to join' : 'Your request is pending';
    final message =
        isHostInvite
            ? '$inviterName invited you to join the speaker stage.'
            : '$inviterName is reviewing your request to join this room.';

    _incomingSeatRequestDialogOpen = true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        builder: (dialogContext) {
          var busy = false;
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: StatefulBuilder(
                builder: (context, setDialogState) {
                  Future<void> accept() async {
                    if (busy) return;
                    setDialogState(() => busy = true);
                    Navigator.of(dialogContext).pop();
                    await _acceptSeatRequest(requestId);
                  }

                  Future<void> reject() async {
                    if (busy) return;
                    setDialogState(() => busy = true);
                    Navigator.of(dialogContext).pop();
                    await _rejectSeatRequest(requestId);
                  }

                  return Container(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: _tokens.cardGradient,
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(color: _tokens.borderColor),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black26,
                          blurRadius: 24,
                          offset: Offset(0, 12),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(child: _gdSheetHandle()),
                        const SizedBox(height: 14),
                        _gdSheetHero(
                          title: title,
                          subtitle: message,
                          avatarUrl: inviterAvatarUrl,
                          label: inviterName,
                          accent: _tokens.primaryButtonGradient.first,
                          icon:
                              isHostInvite
                                  ? Icons.record_voice_over_rounded
                                  : Icons.hourglass_top_rounded,
                        ),
                        const SizedBox(height: 16),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: _tokens.glassColor.withOpacity(.08),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: _tokens.borderColor.withOpacity(.22),
                            ),
                          ),
                          child: Text(
                            isHostInvite
                                ? 'Accept to move onto the live stage right away, or decline and stay in the audience.'
                                : 'Your request is still with the host. You can close this and wait for their response.',
                            style: TextStyle(
                              color: _tokens.textSecondary.withOpacity(.9),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              height: 1.35,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: busy ? null : reject,
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50),
                                  foregroundColor: _tokens.textPrimary,
                                  side: BorderSide(
                                    color: _tokens.borderColor.withOpacity(.32),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                ),
                                child: Text(
                                  isHostInvite ? 'Decline' : 'Cancel',
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton(
                                onPressed: busy ? null : accept,
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50),
                                  backgroundColor:
                                      _tokens.primaryButtonGradient.first,
                                  foregroundColor: _tokens.textPrimary,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                ),
                                child: Text(
                                  isHostInvite ? 'Join now' : 'Accept',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
        },
      );
    } finally {
      _incomingSeatRequestDialogOpen = false;
      _lastIncomingSeatRequestId = requestId;
    }
  }

  Future<void> _requestPrivateCallFromRoom() async {
    if (_privateCallBusy || !_isViewerOnly) return;
    final roomId = widget.room.roomId.trim();
    if (roomId.isEmpty) {
      _showLiveMessage(
        'Private call unavailable',
        'Missing live room context for this video call request.',
      );
      return;
    }

    setState(() => _privateCallBusy = true);
    try {
      final callController = Get.find<AppCallController>();
      callController.setReturnLiveRoomContext(
        room: widget.room,
        viewerOnly: widget.viewerOnly,
        devMode: widget.devMode,
      );
      await callController.placeCallFromLiveRoom(roomId: roomId, type: 'video');
    } catch (e) {
      if (!mounted) return;
      _showLiveMessage(
        'Private call unavailable',
        e.toString().replaceFirst('Exception: ', ''),
      );
      setState(() => _privateCallBusy = false);
      return;
    }
    if (mounted) {
      setState(() => _privateCallBusy = false);
    }
  }

  Future<void> _cancelJoinRequest() async {
    final requestId = _pendingRequestId;
    if (_seatActionBusy || requestId == null) return;
    setState(() {
      _seatActionBusy = true;
      _seatError = null;
    });
    try {
      await widget.live.cancelSpeakerRequest(widget.room.roomId, requestId);
      setState(() {
        _pendingRequestId = null;
        _pendingRequestRequestedById = null;
        _pendingRequestRequestedByName = null;
        _requestStatus = 'cancelled';
        _lastSeatRequestWasHostInvite = false;
      });
      Haptics.light();
      await _refreshSeatSnapshot();
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _seatActionBusy = false);
      }
    }
  }

  Future<void> _acceptSeatRequest(int requestId) async {
    if (_seatActionBusy) return;
    setState(() {
      _seatActionBusy = true;
      _seatError = null;
    });
    try {
      await widget.live.acceptSpeakerRequest(widget.room.roomId, requestId);
      Haptics.success();
      if (mounted) {
        setState(() {
          _pendingRequestId = null;
          _pendingRequestRequestedById = null;
          _pendingRequestRequestedByName = null;
          _requestStatus = 'accepted';
          _lastSeatRequestWasHostInvite = false;
        });
      }
      await _refreshSeatSnapshot();
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _seatActionBusy = false);
      }
    }
  }

  Future<void> _rejectSeatRequest(int requestId) async {
    if (_seatActionBusy) return;
    setState(() {
      _seatActionBusy = true;
      _seatError = null;
    });
    try {
      await widget.live.rejectSpeakerRequest(widget.room.roomId, requestId);
      Haptics.warning();
      if (mounted) {
        setState(() {
          final wasHostInvite =
              _pendingRequestRequestedById != null &&
              _pendingRequestRequestedById != _myUserId;
          _pendingRequestId = null;
          _pendingRequestRequestedById = null;
          _pendingRequestRequestedByName = null;
          _requestStatus = 'rejected';
          _lastSeatRequestWasHostInvite = wasHostInvite;
        });
      }
      await _refreshSeatSnapshot();
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _seatActionBusy = false);
      }
    }
  }

  Future<void> _removeSpeaker(int userId) async {
    if (_seatActionBusy) return;
    setState(() {
      _seatActionBusy = true;
      _seatError = null;
    });
    try {
      await widget.live.removeSpeaker(widget.room.roomId, userId);
      Haptics.medium();
      await _refreshSeatSnapshot();
    } catch (e) {
      if (!mounted) return;
      setState(() => _seatError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _seatActionBusy = false);
      }
    }
  }

  Future<void> _openGiftSheet() async {
    if (!Get.find<AppSettingsService>().giftsEnabled) {
      if (!mounted) return;
      setState(() => _giftError = 'Gifts are currently unavailable.');
      return;
    }
    if (_giftBusy) return;
    setState(() {
      _giftError = null;
    });

    try {
      if (_availableGifts.isEmpty) {
        await _loadGiftCatalog();
      }
      if (!mounted) return;
      if (_availableGifts.isEmpty) {
        setState(() => _giftError = 'No gifts available right now.');
        return;
      }

      final selection = await LiveRoomGiftSheet.show(
        context,
        gifts: _availableGifts,
        balanceCoins: _walletBalanceCoins,
      );
      if (selection == null) return;

      setState(() => _giftBusy = true);
      _giftAnimationOverlay.showLocalSenderFeedback(
        giftName: selection.gift.name,
        currentBrandKey: 'midnight',
      );
      if (widget.devMode) {
        _mockDevGiftToSide(_pkActive ? 'left' : 'left');
      } else {
        await widget.live.sendRoomGift(
          widget.room.roomId,
          giftId: selection.gift.id,
          quantity: selection.quantity,
        );
      }
      if (mounted) {
        setState(() {
          if (_walletBalanceCoins != null) {
            final spend = selection.gift.coins * selection.quantity;
            final nextBalance = _walletBalanceCoins! - spend;
            _walletBalanceCoins = nextBalance < 0 ? 0 : nextBalance;
          }
        });
      }
      Haptics.success();
      if (!mounted) return;
      setState(() => _giftError = null);
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().replaceFirst('Exception: ', '');
      setState(() => _giftError = message);
      if (isInsufficientCoinsErrorMessage(message)) {
        await showRechargeWalletSheet(
          reasonTitle: 'Not enough coins',
          reasonMessage:
              'You need more coins to send gifts in this room. Recharge your wallet and try again.',
        );
        await _refreshWalletBalance();
      }
    } finally {
      if (mounted) {
        setState(() => _giftBusy = false);
      }
    }
  }

  Future<void> _syncPkState({Map<String, dynamic>? prefill}) async {
    if (!_pkCapable) return;

    LivePkBattleModel? battle;
    if (prefill != null && prefill.isNotEmpty && prefill['battle_id'] != null) {
      battle = LivePkBattleModel.fromJson(prefill);
    } else {
      try {
        battle = await widget.live.activePk(widget.room.roomId);
      } catch (_) {
        battle = null;
      }
    }

    if (!mounted) return;
    if (battle == null || !battle.isActive) {
      final endedBattle = _pkBattle;
      setState(() {
        _pkBattle = null;
        _incomingPkInvite =
            battle != null && _isIncomingPkInviteForThisHost(battle: battle)
                ? battle
                : null;
        _clearPkGiftLeaders();
      });
      _pkExpiryWatcher?.cancel();
      _pkExpiryActionInFlight = false;
      await _disconnectOpponentRoom();
      if (endedBattle != null && battle != null && battle.isTerminal) {
        _showPkResult(battle);
      }
      return;
    }

    setState(() {
      _pkBattle = battle;
      _incomingPkInvite = null;
      _primePkGiftLeadersForBattle(battle);
    });
    _ensurePkExpiryWatcher();
    await _ensureOpponentRoomConnected(forceRefresh: false);
  }

  void _ensurePkExpiryWatcher() {
    _pkExpiryWatcher ??= Timer.periodic(const Duration(seconds: 1), (_) async {
      final battle = _pkBattle;
      if (!mounted || battle == null || !battle.isActive) {
        _pkExpiryWatcher?.cancel();
        _pkExpiryWatcher = null;
        _pkExpiryActionInFlight = false;
        return;
      }
      if (battle.remainingSeconds > 0 || _pkExpiryActionInFlight || _pkBusy) {
        return;
      }
      _pkExpiryActionInFlight = true;
      try {
        if (_isHost) {
          await _endPkBattle();
        } else {
          await _syncPkState();
        }
      } finally {
        _pkExpiryActionInFlight = false;
      }
    });
  }

  void _primePkGiftLeadersForBattle(LivePkBattleModel? battle) {
    final battleId = battle?.battleId;
    if (battleId == null || battleId.isEmpty) {
      _clearPkGiftLeaders();
      return;
    }
    if (_pkGiftLeadersBattleId == battleId) return;
    _pkGiftLeadersBattleId = battleId;
    _pkGiftLeadersBySide = <String, Map<int, _PkSupporterStanding>>{
      'left': <int, _PkSupporterStanding>{},
      'right': <int, _PkSupporterStanding>{},
    };
  }

  void _clearPkGiftLeaders() {
    _pkGiftLeadersBattleId = null;
    _pkGiftLeadersBySide = <String, Map<int, _PkSupporterStanding>>{
      'left': <int, _PkSupporterStanding>{},
      'right': <int, _PkSupporterStanding>{},
    };
  }

  void _recordPkGiftFromEvent(
    Map<String, dynamic> event, {
    String? fallbackSide,
  }) {
    final battle = _pkBattle;
    if (battle == null || !battle.isActive) return;
    _primePkGiftLeadersForBattle(battle);
    final side = _normalizePkGiftSide(
      event['pk_side'] ?? event['pkSide'] ?? fallbackSide,
    );
    if (side == null) return;
    final senderId =
        _safeInt(event['sender_user_id'] ?? event['senderId']) ??
        _safeInt(event['user_id']);
    if (senderId == null) return;
    final senderName =
        (event['sender_name'] ?? event['senderName'] ?? 'Someone')
            .toString()
            .trim();
    final avatarUrl =
        (event['sender_avatar'] ?? event['senderAvatar'])?.toString().trim();
    final quantity = (_safeInt(event['quantity']) ?? 1).clamp(1, 9999);
    final coinsPerUnit =
        _safeInt(event['coins_per_unit'] ?? event['coinsPerUnit']) ?? 0;
    final totalCoins =
        _safeInt(event['totalCoins'] ?? event['total_coins']) ??
        (coinsPerUnit * quantity);
    if (totalCoins <= 0) return;
    final sideMap = Map<int, _PkSupporterStanding>.from(
      _pkGiftLeadersBySide[side] ?? const <int, _PkSupporterStanding>{},
    );
    final current = sideMap[senderId];
    sideMap[senderId] = _PkSupporterStanding(
      senderId: senderId,
      senderName: senderName.isEmpty ? 'Someone' : senderName,
      totalCoins: (current?.totalCoins ?? 0) + totalCoins,
      avatarUrl:
          avatarUrl != null && avatarUrl.isNotEmpty
              ? avatarUrl
              : current?.avatarUrl,
    );
    if (!mounted) return;
    setState(() {
      _pkGiftLeadersBySide = <String, Map<int, _PkSupporterStanding>>{
        ..._pkGiftLeadersBySide,
        side: sideMap,
      };
    });
  }

  String? _normalizePkGiftSide(dynamic raw) {
    final normalized = raw?.toString().trim().toLowerCase() ?? '';
    if (normalized.isEmpty) return null;
    if (normalized == 'left' ||
        normalized == 'own' ||
        normalized == 'self' ||
        normalized == 'a' ||
        normalized == 'team_a') {
      return 'left';
    }
    if (normalized == 'right' ||
        normalized == 'opponent' ||
        normalized == 'other' ||
        normalized == 'b' ||
        normalized == 'team_b') {
      return 'right';
    }
    return null;
  }

  List<_PkSupporterStanding> _topPkSupportersFor(String side) {
    final items =
        (_pkGiftLeadersBySide[side] ?? const <int, _PkSupporterStanding>{})
            .values
            .where(
              (supporter) => !_personalBlocks.isBlocked(supporter.senderId),
            )
            .toList()
          ..sort((a, b) {
            final byCoins = b.totalCoins.compareTo(a.totalCoins);
            if (byCoins != 0) return byCoins;
            return a.senderName.toLowerCase().compareTo(
              b.senderName.toLowerCase(),
            );
          });
    return items.take(3).toList(growable: false);
  }

  void _showPkResult(LivePkBattleModel battle) {
    final myRoomId = widget.room.roomId;
    String title;
    int winnerSide = 0;
    String? winnerName;
    String? winnerAvatarUrl;
    List<PkWinnerSupporter> topSupporters = const <PkWinnerSupporter>[];
    if (battle.winnerRoomId == null) {
      title = 'PK Draw';
    } else if (battle.winnerRoomId == myRoomId) {
      title = 'Your Side Won';
      winnerSide = 1;
      final winnerHost = battle.ownHostFor(widget.room.roomId);
      winnerName = winnerHost?['name']?.toString();
      winnerAvatarUrl =
          winnerHost?['avatar_url']?.toString() ??
          winnerHost?['avatar']?.toString();
      topSupporters = _topPkSupportersFor('left')
          .map(
            (supporter) => PkWinnerSupporter(
              userId: supporter.senderId,
              name: supporter.senderName,
              coins: supporter.totalCoins,
              avatarUrl: supporter.avatarUrl,
            ),
          )
          .toList(growable: false);
    } else {
      title = 'Opponent Won';
      winnerSide = -1;
      final winnerHost = battle.opponentHostFor(widget.room.roomId);
      final winnerHostBlocked = _personalBlocks.isBlocked(
        _safeInt(winnerHost?['user_id']),
      );
      winnerName =
          winnerHostBlocked ? 'Blocked host' : winnerHost?['name']?.toString();
      winnerAvatarUrl =
          winnerHostBlocked
              ? null
              : winnerHost?['avatar_url']?.toString() ??
                  winnerHost?['avatar']?.toString();
      topSupporters = _topPkSupportersFor('right')
          .map(
            (supporter) => PkWinnerSupporter(
              userId: supporter.senderId,
              name: supporter.senderName,
              coins: supporter.totalCoins,
              avatarUrl: supporter.avatarUrl,
            ),
          )
          .toList(growable: false);
    }
    final subtitle =
        battle.endReason == 'timer_expired'
            ? 'Battle finished when the PK timer ended.'
            : 'PK battle ended.';
    _pkOverlayTimer?.cancel();
    setState(() {
      _pkOverlayTitle = title;
      _pkOverlaySubtitle = subtitle;
      _pkOverlayWinnerSide = winnerSide;
      _pkOverlayWinnerName = winnerName;
      _pkOverlayWinnerAvatarUrl = winnerAvatarUrl;
      _pkOverlayTopSupporters = topSupporters;
    });
    _pkOverlayTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        setState(() {
          _pkOverlayTitle = null;
          _pkOverlaySubtitle = null;
          _pkOverlayWinnerSide = 0;
          _pkOverlayWinnerName = null;
          _pkOverlayWinnerAvatarUrl = null;
          _pkOverlayTopSupporters = const <PkWinnerSupporter>[];
        });
      }
    });
  }

  Future<void> _ensureOpponentRoomConnected({
    required bool forceRefresh,
  }) async {
    final battle = _pkBattle;
    if (battle == null || !battle.isActive || _opponentConnecting) return;
    if (widget.devMode) {
      if (mounted) {
        setState(() => _opponentMediaUnavailable = true);
      }
      return;
    }
    if (!forceRefresh && _opponentRoom != null) return;

    _opponentConnecting = true;
    try {
      await _disconnectOpponentRoom();
      final payload = await widget.live.pkMediaToken(
        widget.room.roomId,
        battle.battleId,
      );
      final token = payload['opponent_token']?.toString();
      final roomId = payload['opponent_room_id']?.toString();
      if (token == null || token.isEmpty || roomId == null || roomId.isEmpty) {
        if (mounted) setState(() => _opponentMediaUnavailable = true);
        return;
      }

      final wsUrl = widget.room.wsUrl?.trim();
      if (wsUrl == null || wsUrl.isEmpty) {
        if (mounted) setState(() => _opponentMediaUnavailable = true);
        return;
      }

      final room = Room(
        roomOptions: LiveKitVideoQuality.roomOptions,
        connectOptions: const ConnectOptions(autoSubscribe: true),
      );
      final listener = room.createListener();
      listener.on<ParticipantConnectedEvent>((_) {
        if (mounted) setState(() {});
      });
      listener.on<ParticipantDisconnectedEvent>((_) {
        if (mounted) setState(() {});
      });
      listener.on<TrackSubscribedEvent>((_) {
        if (mounted) {
          setState(() => _opponentMediaUnavailable = false);
        }
      });
      listener.on<TrackUnsubscribedEvent>((_) {
        if (mounted) setState(() {});
      });
      listener.on<RoomDisconnectedEvent>((_) {
        if (mounted && _pkActive) {
          setState(() => _opponentMediaUnavailable = true);
        }
      });

      await room.connect(wsUrl, token);
      await _applyPreferredAudioRoute();
      if (!mounted) {
        await room.disconnect();
        room.dispose();
        listener.dispose();
        return;
      }
      setState(() {
        _opponentRoom = room;
        _opponentListener = listener;
        _opponentMediaUnavailable = room.remoteParticipants.isEmpty;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _opponentMediaUnavailable = true);
      }
    } finally {
      _opponentConnecting = false;
    }
  }

  Future<void> _disconnectOpponentRoom() async {
    _opponentListener?.dispose();
    _opponentListener = null;
    try {
      await _opponentRoom?.disconnect();
    } catch (_) {}
    _opponentRoom?.dispose();
    _opponentRoom = null;
    if (mounted) {
      setState(() => _opponentMediaUnavailable = false);
    }
  }

  Participant? _primaryHostParticipant() {
    if (_isHost) return _room?.localParticipant;
    for (final participant
        in _room?.remoteParticipants.values ?? const <RemoteParticipant>[]) {
      if (participant.identity.startsWith('host-')) return participant;
    }
    return null;
  }

  Participant? _opponentHostParticipant() {
    final battle = _pkBattle;
    final opponentUserId =
        battle?.opponentHostFor(widget.room.roomId)?['user_id'];
    final normalized = _safeInt(opponentUserId);
    if (_personalBlocks.isBlocked(normalized)) return null;
    for (final participant
        in _opponentRoom?.remoteParticipants.values ??
            const <RemoteParticipant>[]) {
      int? userId;
      if (participant.identity.startsWith('host-')) {
        final parts = participant.identity.split('-');
        if (parts.length >= 2) {
          userId = int.tryParse(parts[1]);
        }
      }
      if (normalized != null && userId == normalized) return participant;
      if (participant.identity.startsWith('host-')) return participant;
    }
    return null;
  }

  bool _isOpponentSpeaking() {
    final participant = _opponentHostParticipant();
    if (participant == null) return false;
    final active = _opponentRoom?.activeSpeakers ?? const <Participant>[];
    return active.any((speaker) => speaker.identity == participant.identity);
  }

  Widget _buildPkVideoStage({required double topInset}) {
    final battle = _pkBattle!;
    final ownHost = battle.ownHostFor(widget.room.roomId);
    final rawOpponentHost = battle.opponentHostFor(widget.room.roomId);
    final opponentHostBlocked = _personalBlocks.isBlocked(
      _safeInt(rawOpponentHost?['user_id']),
    );
    final opponentHost = opponentHostBlocked ? null : rawOpponentHost;
    final ownParticipant = _primaryHostParticipant();
    final opponentParticipant = _opponentHostParticipant();
    final opponentTrack =
        opponentParticipant == null
            ? null
            : _firstRemoteVideo(opponentParticipant, excludeScreenshare: true);
    final ownTrack =
        ownParticipant == null || ownParticipant is LocalParticipant
            ? null
            : _firstRemoteVideo(ownParticipant, excludeScreenshare: true);

    return LayoutBuilder(
      builder: (context, constraints) {
        final stageTop = topInset.clamp(0.0, constraints.maxHeight);
        final availableHeight = math.max(0.0, constraints.maxHeight - stageTop);
        final stageHeight = availableHeight * 0.4;
        final railHeight = math.min(52.0, availableHeight * 0.08);
        const railGap = 0.0;
        final leadersTop = stageTop + stageHeight + railHeight + railGap;
        final leadersHeight = availableHeight * 0.1;
        final showPkGiftRow = !_isHost;
        final giftRowTop = stageTop + stageHeight - 64;
        final chatStart = leadersTop + leadersHeight;
        final ownScore = battle.ownScoreFor(widget.room.roomId);
        final opponentScore = battle.opponentScoreFor(widget.room.roomId);
        final totalScore = math.max(1, ownScore + opponentScore);
        final ownFraction = ownScore / totalScore;
        final opponentFraction = opponentScore / totalScore;
        final leadSide =
            ownScore == opponentScore ? 0 : (ownScore > opponentScore ? 1 : -1);
        final pkDangerMode =
            battle.remainingSeconds > 0 && battle.remainingSeconds <= 10;
        return Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0xFF111522),
                      const Color(0xFF0C1019),
                      const Color(0xFF070A11),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: chatStart,
              bottom: 0,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        const Color(0xFF0C1018).withOpacity(.84),
                        const Color(0xFF090C14).withOpacity(.94),
                        const Color(0xFF06080E),
                      ],
                    ),
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(22),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: stageTop,
              height: stageHeight,
              child: PkBattleOverlay(
                battle: battle,
                ownLabel:
                    (ownHost?['name']?.toString().isNotEmpty == true
                        ? ownHost!['name'].toString()
                        : _hostDisplayName),
                opponentLabel:
                    opponentHostBlocked
                        ? 'Blocked host'
                        : opponentHost?['name']?.toString() ?? 'Opponent',
                ownAvatarUrl:
                    ownHost?['avatar_url']?.toString() ??
                    ownHost?['avatar']?.toString(),
                opponentAvatarUrl:
                    opponentHost?['avatar_url']?.toString() ??
                    opponentHost?['avatar']?.toString(),
                ownScore: ownScore,
                opponentScore: opponentScore,
                opponentUnavailable:
                    opponentHostBlocked ||
                    _opponentConnecting ||
                    _opponentMediaUnavailable,
                canEnd: _isHost,
                onEnd: _isHost ? _endPkBattle : null,
                showEmbeddedRail: false,
                ownChild: KeyedSubtree(
                  key: _giftAnchors.keyFor(GiftAnchorRegistry.pkLeft),
                  child: LiveStatusShell(
                    brandKey: _pkHostBrandKey(ownHost),
                    isHost: false,
                    isVip: false,
                    isSpeaking:
                        ownParticipant != null &&
                        (_isHost
                            ? _localSpeaking
                            : _room?.activeSpeakers.any(
                                  (speaker) =>
                                      speaker.identity ==
                                      ownParticipant.identity,
                                ) ??
                                false),
                    isPkWinner: battle.winnerRoomId == widget.room.roomId,
                    borderRadius: 0,
                    child:
                        _isHost
                            ? (ownTrack != null
                                ? VideoTrackRenderer(
                                  ownTrack,
                                  fit: VideoViewFit.cover,
                                )
                                : _PkVideoFallback(
                                  name:
                                      ownHost?['name']?.toString() ??
                                      _hostDisplayName,
                                  subtitle: 'Your camera',
                                  showSubtitle: true,
                                ))
                            : (ownTrack != null
                                ? VideoTrackRenderer(
                                  ownTrack,
                                  fit: VideoViewFit.cover,
                                )
                                : _PkVideoFallback(
                                  name:
                                      ownHost?['name']?.toString() ??
                                      _hostDisplayName,
                                  subtitle: 'Host video unavailable',
                                )),
                  ),
                ),
                opponentChild: KeyedSubtree(
                  key: _giftAnchors.keyFor(GiftAnchorRegistry.pkRight),
                  child: LiveStatusShell(
                    brandKey: _pkHostBrandKey(opponentHost),
                    isHost: false,
                    isVip: false,
                    isSpeaking: _isOpponentSpeaking(),
                    isPkWinner:
                        battle.winnerRoomId != null &&
                        battle.winnerRoomId != widget.room.roomId,
                    borderRadius: 0,
                    child:
                        opponentTrack != null
                            ? VideoTrackRenderer(
                              opponentTrack,
                              fit: VideoViewFit.cover,
                            )
                            : _PkVideoFallback(
                              name:
                                  opponentHostBlocked
                                      ? 'Blocked host'
                                      : opponentHost?['name']?.toString() ??
                                          'Opponent',
                              subtitle:
                                  opponentHostBlocked
                                      ? 'Hidden for you'
                                      : _opponentConnecting
                                      ? 'Connecting…'
                                      : 'Opponent video unavailable',
                            ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: stageTop + stageHeight + railGap,
              height: railHeight,
              child: IgnorePointer(
                child: PkBattleRail(
                  ownScore: ownScore,
                  opponentScore: opponentScore,
                  ownFraction: ownFraction,
                  opponentFraction: opponentFraction,
                  leadSide: leadSide,
                  leadStreak: leadSide == 0 ? 0 : 1,
                  scoreBurstSide: leadSide,
                  scoreBurstValue: 0,
                  dangerMode: pkDangerMode,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: leadersTop,
              height: leadersHeight,
              child: _PkTopSupportersBand(
                ownLabel:
                    (ownHost?['name']?.toString().isNotEmpty == true
                        ? ownHost!['name'].toString()
                        : _hostDisplayName),
                opponentLabel:
                    opponentHostBlocked
                        ? 'Blocked host'
                        : opponentHost?['name']?.toString() ?? 'Opponent',
                ownSupporters: _topPkSupportersFor('left'),
                opponentSupporters: _topPkSupportersFor('right'),
                onSupporterTap: _openPkSupporterProfile,
              ),
            ),
            if (showPkGiftRow)
              Positioned(
                left: 0,
                right: 0,
                top: giftRowTop,
                child: IgnorePointer(
                  ignoring: false,
                  child: KeyedSubtree(
                    key: _giftAnchors.keyFor(GiftAnchorRegistry.giftButton),
                    child: _PkGiftActionRow(
                      busy: _giftBusy,
                      onTap: _giftBusy ? null : _openGiftSheet,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _showPkInviteSheet() async {
    if (!_pkCapable || !_isHost || _pkBusy) return;
    setState(() => _pkBusy = true);
    try {
      final rooms = await widget.live.listLiveRooms();
      if (!mounted) return;
      final candidates =
          rooms
              .where(
                (room) =>
                    room.id != widget.room.roomId &&
                    room.status == 'live' &&
                    room.roomType == 'video',
              )
              .toList();
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (context) {
          return _gdModalSheet(
            maxHeightFactor: .86,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _gdSheetIntro(
                  title: 'Start PK Battle',
                  subtitle:
                      candidates.isEmpty
                          ? 'No active host rooms are available right now.'
                          : 'Invite another live host into a PK battle.',
                ),
                const SizedBox(height: 14),
                _gdSheetBanner(
                  title: 'PK Matchmaking',
                  subtitle:
                      candidates.isEmpty
                          ? 'Check back in a moment for more live hosts.'
                          : 'Pick a live room to send a PK challenge.',
                  accent: _tokens.primaryButtonGradient.first,
                  icon: Icons.sports_martial_arts_rounded,
                ),
                const SizedBox(height: 14),
                if (candidates.isEmpty)
                  Center(
                    child: Text(
                      'No active host rooms available right now.',
                      style: TextStyle(
                        color: _tokens.textSecondary.withOpacity(.82),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: candidates.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, i) {
                        final room = candidates[i];
                        final hostName =
                            room.hostName?.trim().isNotEmpty == true
                                ? room.hostName!.trim()
                                : 'Host';
                        final avatarUrl =
                            room.thumbnail?.trim().isNotEmpty == true
                                ? room.thumbnail!.trim()
                                : null;
                        final roomTitle =
                            room.title.trim().isNotEmpty
                                ? room.title.trim()
                                : room.id;
                        return InkWell(
                          onTap: () async {
                            Navigator.of(context).pop();
                            await _invitePk(room.id);
                          },
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: _tokens.chipColor.withOpacity(.78),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: _tokens.borderColor.withOpacity(.18),
                              ),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 46,
                                  height: 46,
                                  child: AppAvatar(
                                    avatarUrl: avatarUrl,
                                    label: hostName,
                                    size: 46,
                                    backgroundColor:
                                        _tokens.primaryButtonGradient.first,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        hostName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: _tokens.textPrimary,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${room.roomType.toUpperCase()} • $roomTitle • ${room.participantCount} in room',
                                        style: TextStyle(
                                          color: _tokens.textSecondary
                                              .withOpacity(.82),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.sports_martial_arts_rounded,
                                  color: _tokens.primaryButtonGradient.first,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      );
    } catch (e) {
      if (mounted) {
        setState(
          () => _seatError = e.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pkBusy = false);
      }
    }
  }

  Future<void> _invitePk(String targetRoomId) async {
    try {
      final battle = await widget.live.invitePk(
        widget.room.roomId,
        targetRoomId: targetRoomId,
      );
      if (!mounted) return;
      setState(() => _incomingPkInvite = null);
      _showLiveMessage(
        'PK Invite',
        'PK invite sent successfully.',
        duration: const Duration(seconds: 2),
      );
    } catch (e) {
      if (mounted) {
        setState(
          () => _seatError = e.toString().replaceFirst('Exception: ', ''),
        );
      }
    }
  }

  bool _isIncomingPkInviteForThisHost({
    required LivePkBattleModel battle,
    String? invitedRoomId,
    int? invitedHostUserId,
  }) {
    if (!_isHost || !battle.isPending) return false;
    final targetRoomId = invitedRoomId ?? battle.roomB?['id']?.toString();
    if (targetRoomId != widget.room.roomId) return false;
    final targetHostUserId =
        invitedHostUserId ?? _safeInt(battle.hostB?['user_id']);
    if (targetHostUserId != null && _myUserId != null) {
      return targetHostUserId == _myUserId;
    }
    return true;
  }

  Future<void> _respondToIncomingPk(bool accept) async {
    final battle = _incomingPkInvite;
    if (battle == null || _pkBusy) return;
    setState(() => _pkBusy = true);
    try {
      if (accept) {
        await widget.live.acceptPk(widget.room.roomId, battle.battleId);
      } else {
        await widget.live.rejectPk(widget.room.roomId, battle.battleId);
      }
      await _syncPkState();
    } catch (e) {
      if (mounted) {
        setState(
          () => _seatError = e.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pkBusy = false);
      }
    }
  }

  Future<void> _endPkBattle() async {
    final battle = _pkBattle;
    if (battle == null || _pkBusy) return;
    setState(() => _pkBusy = true);
    try {
      await widget.live.endPk(widget.room.roomId, battle.battleId);
      await _syncPkState();
    } catch (e) {
      if (mounted) {
        setState(
          () => _seatError = e.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pkBusy = false);
      }
    }
  }

  /* ===================== Remote helpers ===================== */

  VideoTrack? _firstRemoteVideo(
    Participant p, {
    bool excludeScreenshare = true,
  }) {
    for (final pub in p.trackPublications.values) {
      if (pub.muted) continue;
      final t = pub.track;
      if (t is VideoTrack) {
        if (excludeScreenshare && pub.source == TrackSource.screenShareVideo) {
          continue;
        }
        return t;
      }
    }
    return null;
  }

  List<_StageTileData> _stageTiles() {
    final tiles = <_StageTileData>[];
    final room = _room;
    if (room == null) return tiles;

    if (_canPublishMedia) {
      final localParticipant = room.localParticipant;
      final localTrack = _localCameraTrack(room);
      final localVideoVisible =
          _camOn &&
          localParticipant?.isCameraEnabled() == true &&
          localTrack != null;
      final currentUser = Get.find<AuthService>().currentUser;
      final trimmedCurrentUserName = currentUser?.name.trim() ?? '';
      final localDisplayName =
          _isHost
              ? _hostDisplayName
              : trimmedCurrentUserName.isNotEmpty
              ? trimmedCurrentUserName
              : (_isHost ? _hostDisplayName : 'You');
      final localBrandKey =
          localParticipant != null
              ? _participantBrandKey(localParticipant)
              : 'midnight';
      tiles.add(
        _StageTileData(
          tileKey:
              _isHost
                  ? _giftAnchors.keyFor(GiftAnchorRegistry.videoHostTile)
                  : null,
          label: _isHost ? 'Host' : 'You',
          subtitle: _isHost ? 'Host' : 'Participant',
          isLocal: true,
          brandKey: localBrandKey,
          isHost: _isHost,
          isVip:
              localParticipant != null
                  ? _participantIsVip(localParticipant)
                  : false,
          isSpeaking: _localSpeaking,
          userId: _myUserId ?? currentUser?.id,
          avatarUrl: currentUser?.avatarUrl,
          level: currentUser?.level,
          personallyBlocked: false,
          onProfileTap:
              (_myUserId ?? currentUser?.id) == null
                  ? null
                  : () => _showParticipantProfileCard(
                    userId: _myUserId ?? currentUser!.id,
                    name: localDisplayName,
                    subtitle: _isHost ? 'Host' : 'Participant',
                    brandKey: localBrandKey,
                    isVip:
                        localParticipant != null
                            ? _participantIsVip(localParticipant)
                            : false,
                    isHost: _isHost,
                    speaking: _localSpeaking,
                    level: currentUser?.level,
                    avatarUrl: currentUser?.avatarUrl,
                  ),
          child:
              localVideoVisible
                  ? VideoTrackRenderer(localTrack!, fit: VideoViewFit.cover)
                  : _PkVideoFallback(
                    name: localDisplayName,
                    subtitle: _camOn ? 'Camera starting…' : 'Camera off',
                    avatarUrl: currentUser?.avatarUrl,
                    showSubtitle: true,
                  ),
        ),
      );
    }

    for (final participant in room.remoteParticipants.values) {
      final metadata = _participantMetadata(participant);
      final userId = _safeInt(metadata['user_id']);
      final personallyBlocked = _personalBlocks.isBlocked(userId);
      final track =
          personallyBlocked
              ? null
              : _firstRemoteVideo(participant, excludeScreenshare: true);
      final role = metadata['role']?.toString().toLowerCase().trim() ?? '';
      final isHost =
          participant.identity.startsWith('host-') ||
          metadata['is_host'] == true;
      final name =
          isHost
              ? _hostDisplayName
              : (participant.name.isNotEmpty
                  ? participant.name
                  : participant.identity);
      final isVip = _participantIsVip(participant);
      final isSpeaking = room.activeSpeakers.any(
        (speaker) => speaker.identity == participant.identity,
      );
      final isSpeaker = role == 'speaker';
      final isSeatSpeaker =
          userId != null &&
          _speakers.any((row) => _safeInt(row['user_id']) == userId);
      if (!isHost && !isSpeaker && !isSeatSpeaker && !isSpeaking) {
        continue;
      }
      final brandKey = _participantBrandKey(participant);
      final avatarUrl =
          metadata['avatar_url']?.toString() ?? metadata['avatar']?.toString();
      final level = _safeInt(metadata['level']);
      tiles.add(
        _StageTileData(
          tileKey:
              isHost
                  ? _giftAnchors.keyFor(GiftAnchorRegistry.videoHostTile)
                  : null,
          label: name,
          subtitle:
              personallyBlocked
                  ? 'Blocked for you'
                  : (isHost ? 'Host' : 'Speaker'),
          isLocal: false,
          brandKey: brandKey,
          isHost: isHost,
          isVip: isVip,
          isSpeaking: isSpeaking,
          userId: userId,
          avatarUrl: avatarUrl,
          level: level,
          personallyBlocked: personallyBlocked,
          onUnblockTap:
              personallyBlocked && userId != null
                  ? () => _unblockForMe(userId, name)
                  : null,
          onProfileTap:
              userId == null
                  ? null
                  : () => _showParticipantProfileCard(
                    userId: userId,
                    name: name,
                    subtitle: isHost ? 'Host' : 'Guest',
                    brandKey: brandKey,
                    isVip: isVip,
                    isHost: isHost,
                    speaking: isSpeaking,
                    level: level,
                    avatarUrl: avatarUrl,
                  ),
          child:
              track != null
                  ? VideoTrackRenderer(track, fit: VideoViewFit.cover)
                  : _PkVideoFallback(
                    name: name,
                    subtitle:
                        personallyBlocked ? 'Blocked for you' : 'Camera off',
                    avatarUrl: avatarUrl,
                    showSubtitle: true,
                  ),
        ),
      );
    }

    return tiles;
  }

  List<_StageTileData> _devStageTiles() {
    final rawTiles =
        widget.room.meta?['dev_video_tiles'] as List<dynamic>? ??
        const <dynamic>[];
    if (rawTiles.isEmpty) return const <_StageTileData>[];

    return rawTiles
        .whereType<Map>()
        .map((entry) {
          final data = Map<String, dynamic>.from(entry);
          final brandKey = normalizeBrandVariant(
            data['brand_key']?.toString() ?? 'midnight',
          );
          final label = data['label']?.toString() ?? 'Guest';
          return _StageTileData(
            label: label,
            subtitle:
                data['is_host'] == true
                    ? 'Host'
                    : (data['subtitle']?.toString() ?? 'Guest'),
            isLocal: data['is_local'] == true,
            brandKey: brandKey,
            isHost: data['is_host'] == true,
            isVip: data['is_vip'] == true,
            isSpeaking: data['is_speaking'] == true,
            userId: _safeInt(data['user_id']),
            avatarUrl:
                data['avatar_url']?.toString() ?? data['avatar']?.toString(),
            level: _safeInt(data['level']),
            personallyBlocked: false,
            onProfileTap:
                _safeInt(data['user_id']) == null
                    ? null
                    : () => _showParticipantProfileCard(
                      userId: _safeInt(data['user_id'])!,
                      name: label,
                      subtitle:
                          data['is_host'] == true
                              ? 'Host'
                              : (data['subtitle']?.toString() ?? 'Guest'),
                      brandKey: brandKey,
                      isVip: data['is_vip'] == true,
                      isHost: data['is_host'] == true,
                      speaking: data['is_speaking'] == true,
                      level: _safeInt(data['level']),
                      avatarUrl:
                          data['avatar_url']?.toString() ??
                          data['avatar']?.toString(),
                    ),
            child: _DevVideoTilePlaceholder(label: label, brandKey: brandKey),
          );
        })
        .toList(growable: false);
  }

  /* ===================== UI ===================== */

  @override
  Widget build(BuildContext context) {
    final title = widget.room.title ?? 'GD Live';
    final media = MediaQuery.of(context);
    final pad = media.padding;
    final isCompactDevice = media.size.width < 360 || media.size.height < 760;
    final isNarrowScreen = media.size.width < 360;
    final stageTiles =
        widget.devMode && _room == null ? _devStageTiles() : _stageTiles();
    final inlineError =
        _seatError ?? _giftError ?? _pkOverlaySubtitle ?? _error;
    final hasTopTicker =
        _recentGiftMessage != null ||
        (_viewerStatusText != null && !_canModerate);
    final topRowHeight = isCompactDevice ? 42.0 : 46.0;
    final topRowGap = isCompactDevice ? 2.0 : 4.0;
    final topTickerHeight =
        hasTopTicker ? (isCompactDevice ? 38.0 : 42.0) : 0.0;
    final topTickerGap = hasTopTicker ? (isCompactDevice ? 8.0 : 10.0) : 0.0;
    final pkStageTopInset =
        pad.top + topRowGap + topRowHeight + topTickerGap + topTickerHeight;
    final pkAvailableHeight = math.max(
      0.0,
      media.size.height - pkStageTopInset,
    );
    final pkStageHeight = pkAvailableHeight * 0.4;
    final pkRailHeight = math.min(52.0, pkAvailableHeight * 0.08);
    final pkLeadersHeight = pkAvailableHeight * 0.1;
    final pkChatTopOffset =
        pkStageTopInset + pkStageHeight + pkRailHeight + pkLeadersHeight;

    return KeepAwakeScope(
      child: Obx(
        () => PopScope(
          canPop: false,
          onPopInvoked: (didPop) {
            if (didPop || _handlingBackNavigation) return;
            unawaited(_handleBackNavigation());
          },
          child: Scaffold(
            backgroundColor: _tokens.backgroundGradient.first,
            body: Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          _tokens.backgroundGradient.first,
                          _tokens.cardGradient.first,
                          _tokens.backgroundGradient.last,
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: -40,
                  right: -30,
                  child: Container(
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _tokens.primaryButtonGradient.first.withOpacity(
                        .12,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: -34,
                  bottom: 84,
                  child: Container(
                    width: 150,
                    height: 150,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _tokens.glowColor.withOpacity(.10),
                    ),
                  ),
                ),
                Positioned.fill(
                  child:
                      (_error != null && !_connecting)
                          ? Center(
                            child: Text(
                              _error!,
                              style: const TextStyle(color: Colors.white),
                            ),
                          )
                          : (_connecting)
                          ? const Center(
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                          : KeyedSubtree(
                            key: _giftAnchors.keyFor(
                              GiftAnchorRegistry.stageCenter,
                            ),
                            child:
                                _pkCapable && _pkActive
                                    ? _buildPkVideoStage(
                                      topInset: pkStageTopInset,
                                    )
                                    : _DynamicStageGrid(tiles: stageTiles),
                          ),
                ),
                Positioned.fill(
                  child: _AnimatedVeil(
                    glow: _glow,
                    speaking: _canPublishMedia ? _localSpeaking : false,
                  ),
                ),
                SafeArea(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      isCompactDevice ? 10 : 14,
                      isCompactDevice ? 2 : 4,
                      isCompactDevice ? 10 : 14,
                      0,
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth:
                                      _pkCapable && _pkActive
                                          ? (isCompactDevice ? 240 : 300)
                                          : double.infinity,
                                ),
                                child: _LiveRoomInfoPill(
                                  hostName: _hostDisplayName,
                                  hostAvatarUrl: _hostAvatarUrl,
                                  liveLabel: _timerText,
                                  participantCount: _viewerCount,
                                  onHostTap: _openHostProfileFromPill,
                                  onViewerTap: _showViewerListSheet,
                                ),
                              ),
                            ),
                            SizedBox(width: isNarrowScreen ? 5 : 8),
                            _TopRightExitPill(
                              label:
                                  _isHost
                                      ? (isNarrowScreen ? 'End' : 'End Live')
                                      : 'Leave',
                              accent: _isHost ? Colors.redAccent : null,
                              onTap: () async {
                                if (_isHost) {
                                  await _endSession();
                                  return;
                                }
                                await _exitViewerSession();
                              },
                            ),
                          ],
                        ),
                        if (_recentGiftMessage != null) ...[
                          SizedBox(height: isCompactDevice ? 8 : 10),
                          _FloatingTickerBanner(
                            icon: Icons.redeem_rounded,
                            message: _recentGiftMessage!,
                            onDismiss:
                                () => setState(() => _recentGiftMessage = null),
                          ),
                        ] else if (_viewerStatusText != null &&
                            !_canModerate) ...[
                          SizedBox(height: isCompactDevice ? 8 : 10),
                          _FloatingTickerBanner(
                            icon:
                                _requestStatus == 'pending'
                                    ? Icons.hourglass_top_rounded
                                    : (_requestStatus == 'accepted'
                                        ? Icons.videocam_rounded
                                        : Icons.info_outline_rounded),
                            message: _viewerStatusText!,
                            accent:
                                _requestStatus == 'rejected' ||
                                        _requestStatus == 'removed'
                                    ? Colors.orangeAccent
                                    : const Color(0xFF7B50C5),
                            onDismiss:
                                () => setState(() => _requestStatus = null),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (inlineError != null && inlineError.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 82 + pad.bottom,
                    child: _InlineErrorBanner(message: inlineError),
                  ),
                Positioned.fill(
                  child: Obx(() {
                    final viewerBrandKey = 'midnight';
                    return LiveRoomChatOverlay(
                      key: ValueKey('video-room-chat-$viewerBrandKey'),
                      messagesListenable: _chatMessages,
                      viewerBrandKey: viewerBrandKey,
                      roomId: widget.room.roomId,
                      roomType: widget.room.roomType,
                      maxWidth: _isHost ? 360 : media.size.width,
                      topOffset: _pkCapable && _pkActive ? pkChatTopOffset : 0,
                      bottomOffset:
                          (_pkCapable && _pkActive
                              ? (isCompactDevice ? 8 : 14)
                              : (isCompactDevice ? 10 : 18)) +
                          pad.bottom,
                      maxHeightFactor:
                          _pkCapable && _pkActive
                              ? (isCompactDevice ? 0.38 : 0.54)
                              : (isCompactDevice ? 0.28 : 0.4),
                      showEmptyPrompt: false,
                      stickMessagesToBottom: true,
                      compactBubbles: _pkCapable && _pkActive,
                      inputActions: const <Widget>[],
                      footerActions: _buildChatInputActions(),
                      trailingActions: _buildChatTrailingActions(),
                      showSendButton: false,
                      onSend: _sendChatMessage,
                      onMessageSenderTap: (message) {
                        if (message.isSystem || message.senderId <= 0) return;
                        _showParticipantProfileCard(
                          userId: message.senderId,
                          name: message.senderName,
                          subtitle:
                              message.senderIsHost
                                  ? 'Host'
                                  : (message.senderIsVip
                                      ? 'VIP Participant'
                                      : 'Participant'),
                          brandKey: kGdLiveBrandKey,
                          isVip: message.senderIsVip,
                          isHost: message.senderIsHost,
                          speaking: false,
                          level: message.senderLevel,
                          avatarUrl: message.senderAvatar,
                        );
                      },
                    );
                  }),
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: RepaintBoundary(child: _EmojiBurst(key: _emojiKey)),
                  ),
                ),
                Positioned.fill(
                  child: EntryEffectOverlay(
                    roomId: widget.room.roomId,
                    initialEffect: widget.room.entryEffect,
                    events:
                        Get.isRegistered<RoomsSocketService>()
                            ? Get.find<RoomsSocketService>().entryEffectEvents
                            : null,
                  ),
                ),
                Positioned.fill(
                  child: GiftAnimationLayer(
                    manager: _giftAnimationOverlay,
                    anchors: _giftAnchors,
                    currentBrandKey: 'midnight',
                    receiverAnchorName: GiftAnchorRegistry.videoHostTile,
                    stageCenterAnchorName: GiftAnchorRegistry.stageCenter,
                    pkLeftAnchorName:
                        _pkCapable && _pkActive
                            ? GiftAnchorRegistry.pkLeft
                            : null,
                    pkRightAnchorName:
                        _pkCapable && _pkActive
                            ? GiftAnchorRegistry.pkRight
                            : null,
                  ),
                ),
                if (_pkCapable && _incomingPkInvite != null)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 116 + pad.bottom,
                    child: _PkInvitePrompt(
                      battle: _incomingPkInvite!,
                      busy: _pkBusy,
                      onAccept: () => _respondToIncomingPk(true),
                      onReject: () => _respondToIncomingPk(false),
                    ),
                  ),
                if (_pkCapable &&
                    _pkOverlayTitle != null &&
                    _pkOverlaySubtitle != null)
                  PkWinnerOverlay(
                    title: _pkOverlayTitle!,
                    subtitle: _pkOverlaySubtitle!,
                    winnerSide: _pkOverlayWinnerSide,
                    winnerName: _pkOverlayWinnerName,
                    winnerAvatarUrl: _pkOverlayWinnerAvatarUrl,
                    topSupporters: _pkOverlayTopSupporters,
                    onSupporterTap: (supporter) {
                      _openPkSupporterProfile(
                        _PkSupporterStanding(
                          senderId: supporter.userId,
                          senderName: supporter.name,
                          totalCoins: supporter.coins,
                          avatarUrl: supporter.avatarUrl,
                        ),
                      );
                    },
                  ),
                if (widget.devMode)
                  Positioned(
                    right: 16,
                    bottom: 132 + pad.bottom,
                    child: _DevPkControlPad(
                      pkActive: _pkActive,
                      onStart: _mockDevEnterPkBattle,
                      onReset: _mockDevExitPkBattle,
                      onLeftGift: () => _mockDevGiftToSide('left'),
                      onRightGift: () => _mockDevGiftToSide('right'),
                      onLeftWin: () => _mockDevResolvePk(1),
                      onRightWin: () => _mockDevResolvePk(-1),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StageTileData {
  final Key? tileKey;
  final String label;
  final String subtitle;
  final bool isLocal;
  final String brandKey;
  final bool isHost;
  final bool isVip;
  final bool isSpeaking;
  final int? userId;
  final String? avatarUrl;
  final int? level;
  final bool personallyBlocked;
  final VoidCallback? onUnblockTap;
  final VoidCallback? onProfileTap;
  final Widget child;

  const _StageTileData({
    this.tileKey,
    required this.label,
    required this.subtitle,
    required this.isLocal,
    required this.brandKey,
    required this.isHost,
    required this.isVip,
    required this.isSpeaking,
    this.userId,
    this.avatarUrl,
    this.level,
    this.personallyBlocked = false,
    this.onUnblockTap,
    this.onProfileTap,
    required this.child,
  });
}

class _HostModerationParticipant {
  final int userId;
  final String name;
  final String subtitle;
  final String brandKey;
  final bool isVip;
  final bool isHost;
  final bool speaking;
  final bool personallyBlocked;
  final int? level;
  final String? avatarUrl;
  const _HostModerationParticipant({
    required this.userId,
    required this.name,
    required this.subtitle,
    required this.brandKey,
    required this.isVip,
    required this.isHost,
    required this.speaking,
    this.personallyBlocked = false,
    this.level,
    this.avatarUrl,
  });
}

class _DevVideoTilePlaceholder extends StatelessWidget {
  const _DevVideoTilePlaceholder({required this.label, required this.brandKey});

  final String label;
  final String brandKey;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens(brandKey);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tokens.backgroundGradient.first,
            tokens.cardGradient.first,
            tokens.backgroundGradient.last,
          ],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 18,
            right: 18,
            child: Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: tokens.glowColor.withOpacity(.16),
              ),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 34,
                  backgroundColor: tokens.primaryButtonGradient.first,
                  child: Text(
                    label.isNotEmpty
                        ? label.characters.first.toUpperCase()
                        : '?',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 24,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  label,
                  style: TextStyle(
                    color: tokens.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Dev preview tile',
                  style: TextStyle(
                    color: tokens.textSecondary.withOpacity(.92),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PkVideoFallback extends StatelessWidget {
  const _PkVideoFallback({
    required this.name,
    required this.subtitle,
    this.avatarUrl,
    this.showSubtitle = false,
  });

  final String name;
  final String subtitle;
  final String? avatarUrl;
  final bool showSubtitle;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF121722), Color(0xFF0D121B)],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 28,
                backgroundColor: tokens.primaryButtonGradient.first,
                backgroundImage:
                    avatarUrl?.trim().isNotEmpty == true
                        ? NetworkImage(avatarUrl!.trim())
                        : null,
                child:
                    avatarUrl?.trim().isNotEmpty == true
                        ? null
                        : Text(
                          name.isNotEmpty
                              ? name.characters.first.toUpperCase()
                              : '?',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 20,
                          ),
                        ),
              ),
              if (showSubtitle) ...[
                const SizedBox(height: 8),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withOpacity(.72),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoParticipantProfileFallbackSheet extends StatelessWidget {
  const _VideoParticipantProfileFallbackSheet({
    required this.name,
    required this.subtitle,
    required this.brandKey,
    required this.isVip,
    required this.isHost,
    required this.speaking,
    this.userId,
    this.level,
    this.avatarUrl,
  });

  final String name;
  final String subtitle;
  final String brandKey;
  final bool isVip;
  final bool isHost;
  final bool speaking;
  final int? userId;
  final int? level;
  final String? avatarUrl;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final frameTokens = getBrandTokens(brandKey);
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.only(top: 28),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Colors.white, Color(0xFFF6FCF8), Color(0xFFEFF9F1)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(34)),
          border: Border.all(color: tokens.borderColor.withOpacity(.22)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 48,
                  height: 5,
                  decoration: BoxDecoration(
                    color: tokens.borderColor.withOpacity(.42),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(
                    color: tokens.borderColor.withOpacity(.22),
                  ),
                ),
                child: Row(
                  children: [
                    LiveStatusShell(
                      brandKey: brandKey,
                      isHost: isHost,
                      isVip: isVip,
                      isSpeaking: speaking,
                      borderRadius: 26,
                      size: 80,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          gradient: LinearGradient(
                            colors: frameTokens.primaryButtonGradient,
                          ),
                        ),
                        child:
                            avatarUrl?.trim().isNotEmpty == true
                                ? ClipRRect(
                                  borderRadius: BorderRadius.circular(26),
                                  child: Image.network(
                                    avatarUrl!.trim(),
                                    fit: BoxFit.cover,
                                  ),
                                )
                                : Center(
                                  child: Text(
                                    name.isNotEmpty
                                        ? name.characters.first.toUpperCase()
                                        : '?',
                                    style: TextStyle(
                                      color: frameTokens.textPrimary,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 28,
                                    ),
                                  ),
                                ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            subtitle,
                            style: TextStyle(
                              color: tokens.textSecondary.withOpacity(.9),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (isHost) _VideoProfileChip(label: 'Host'),
                              if (isVip) _VideoProfileChip(label: 'VIP'),
                              if (speaking)
                                _VideoProfileChip(label: 'Speaking'),
                              if (level != null)
                                _VideoProfileChip(label: 'LV $level'),
                              if (userId != null)
                                _VideoProfileChip(label: 'ID $userId'),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Dev profile preview. This route uses mock room users, so it stays local instead of fetching from the API.',
                style: TextStyle(
                  color: tokens.textSecondary.withOpacity(.86),
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoProfileChip extends StatelessWidget {
  const _VideoProfileChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.chipColor.withOpacity(.88),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: tokens.textPrimary,
          fontSize: 10.8,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _PkInvitePrompt extends StatelessWidget {
  const _PkInvitePrompt({
    required this.battle,
    required this.busy,
    required this.onAccept,
    required this.onReject,
  });

  final LivePkBattleModel battle;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final host = battle.hostA;
    final room = battle.roomA;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: tokens.borderColor.withOpacity(.24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Center(
            child: GdLottie(
              asset: GdLottieAssets.invite,
              width: 84,
              height: 84,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Incoming PK Invite',
            style: TextStyle(
              color: Color(0xFF16351C),
              fontWeight: FontWeight.w900,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '${host?['name'] ?? 'A host'} invited your room${room?['title'] != null ? ' from ${room!['title']}' : ''}.',
            style: TextStyle(
              color: tokens.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: busy ? null : onReject,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.textPrimary,
                    side: BorderSide(color: tokens.borderColor),
                  ),
                  child: const Text('Reject'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: busy ? null : onAccept,
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.primaryButtonGradient.first,
                    foregroundColor: Colors.white,
                  ),
                  child: Text(busy ? 'Working...' : 'Accept'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CircleGlassButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final int badgeCount;

  const _CircleGlassButton({
    required this.icon,
    required this.onTap,
    this.badgeCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(20),
            child: Ink(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: tokens.glassColor.withOpacity(.16),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: tokens.borderColor.withOpacity(.32)),
              ),
              child: Icon(icon, color: Colors.white),
            ),
          ),
        ),
        if (badgeCount > 0)
          Positioned(
            right: -2,
            top: -2,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.redAccent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$badgeCount',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FooterCircleAction extends StatelessWidget {
  const _FooterCircleAction({
    required this.icon,
    required this.onTap,
    this.badgeCount = 0,
    this.active = false,
    this.busy = false,
    this.disabled = false,
    this.accent,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final int badgeCount;
  final bool active;
  final bool busy;
  final bool disabled;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final tint =
        accent ??
        (active ? tokens.primaryButtonGradient.first : const Color(0xFF183047));
    final canTap = onTap != null && !disabled && !busy;
    final surface =
        Color.lerp(
          const Color(0xFF0B1B2B),
          tint,
          active || accent != null ? .28 : .10,
        )!;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: canTap ? onTap : null,
            borderRadius: BorderRadius.circular(18),
            child: Ink(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: tint.withOpacity(.88), width: 1.2),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x70000000),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Center(
                child:
                    busy
                        ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              Colors.white,
                            ),
                          ),
                        )
                        : Opacity(
                          opacity: disabled ? .42 : 1,
                          child: Icon(icon, size: 20, color: Colors.white),
                        ),
              ),
            ),
          ),
        ),
        if (badgeCount > 0)
          Positioned(
            right: -3,
            top: -3,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.redAccent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$badgeCount',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FooterPillAction extends StatelessWidget {
  const _FooterPillAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.busy = false,
    this.accent,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool busy;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final tint = accent ?? tokens.primaryButtonGradient.first;
    final enabled = onTap != null && !busy;

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilledButton.icon(
        onPressed: enabled ? onTap : null,
        style: FilledButton.styleFrom(
          backgroundColor: tint.withOpacity(.18),
          foregroundColor: tokens.textPrimary,
          disabledBackgroundColor: tint.withOpacity(.10),
          disabledForegroundColor: tokens.textSecondary.withOpacity(.72),
          side: BorderSide(color: tint.withOpacity(.34)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 12.5,
          ),
        ),
        icon:
            busy
                ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      tokens.textPrimary,
                    ),
                  ),
                )
                : Icon(icon, size: 16),
        label: Text(label),
      ),
    );
  }
}

class _ResponsiveChatInputAction extends StatelessWidget {
  const _ResponsiveChatInputAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.compactLabel,
    this.busy = false,
    this.accent,
    this.iconOnlyBelowWidth = 0,
  });

  final IconData icon;
  final String label;
  final String? compactLabel;
  final VoidCallback? onTap;
  final bool busy;
  final Color? accent;
  final double iconOnlyBelowWidth;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final screenWidth = MediaQuery.of(context).size.width;
    final iconOnly =
        iconOnlyBelowWidth > 0 && screenWidth <= iconOnlyBelowWidth;
    final resolvedLabel = label;
    final tint = accent ?? tokens.primaryButtonGradient.first;
    final enabled = onTap != null && !busy;
    final controlSize = iconOnly ? 40.0 : 46.0;

    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Tooltip(
        message: label,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(999),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            opacity: enabled ? 1 : .46,
            child: Container(
              width: iconOnly ? controlSize : null,
              height: iconOnly ? controlSize : null,
              padding:
                  iconOnly
                      ? EdgeInsets.zero
                      : EdgeInsets.symmetric(
                        horizontal: screenWidth < 390 ? 9 : 10,
                        vertical: screenWidth < 390 ? 7 : 8,
                      ),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    const Color(0xFF0B1B2B),
                    Color.lerp(const Color(0xFF1F3550), tint, .30)!,
                  ],
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Color.lerp(Colors.white, tint, .45)!,
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF050A12).withOpacity(.72),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child:
                  iconOnly
                      ? Center(
                        child:
                            busy
                                ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      tokens.textPrimary,
                                    ),
                                  ),
                                )
                                : Icon(
                                  icon,
                                  size: 18,
                                  color: Colors.white.withOpacity(.94),
                                ),
                      )
                      : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (busy)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  tokens.textPrimary,
                                ),
                              ),
                            )
                          else
                            Icon(
                              icon,
                              size: 15,
                              color: Colors.white.withOpacity(.92),
                            ),
                          const SizedBox(width: 6),
                          Text(
                            resolvedLabel,
                            style: TextStyle(
                              color: Colors.white.withOpacity(.96),
                              fontSize: 11.6,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FooterActionItem {
  const _FooterActionItem({
    required this.icon,
    required this.onTap,
    this.badgeCount = 0,
    this.active = false,
    this.busy = false,
    this.accent,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final int badgeCount;
  final bool active;
  final bool busy;
  final Color? accent;
}

class _ExpandableFooterCluster extends StatefulWidget {
  const _ExpandableFooterCluster({
    required this.primaryIcon,
    required this.actions,
    this.primaryAccent,
    this.primaryBusy = false,
    this.primaryBadgeCount = 0,
  });

  final IconData primaryIcon;
  final List<_FooterActionItem> actions;
  final Color? primaryAccent;
  final bool primaryBusy;
  final int primaryBadgeCount;

  @override
  State<_ExpandableFooterCluster> createState() =>
      _ExpandableFooterClusterState();
}

class _ExpandableFooterClusterState extends State<_ExpandableFooterCluster> {
  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _entry;
  bool _expanded = false;

  void _toggle() {
    if (_expanded) {
      _close();
      return;
    }
    _open();
  }

  void _open() {
    if (!mounted || _entry != null) return;
    final overlay = Overlay.of(context, rootOverlay: true);
    _entry = OverlayEntry(
      builder: (context) {
        final tokens = getBrandTokens('midnight');
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _close,
              ),
            ),
            CompositedTransformFollower(
              link: _layerLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.topRight,
              followerAnchor: Alignment.bottomRight,
              offset: const Offset(0, -6),
              child: Material(
                color: Colors.transparent,
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.92, end: 1),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  builder: (context, value, child) {
                    return Opacity(
                      opacity: value.clamp(0, 1),
                      child: Transform.scale(
                        scale: value,
                        alignment: Alignment.bottomRight,
                        child: child,
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF081725),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white.withOpacity(.72)),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x80000000),
                          blurRadius: 16,
                          offset: Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < widget.actions.length; i++) ...[
                          _FooterCircleAction(
                            icon: widget.actions[i].icon,
                            onTap: () {
                              _close();
                              widget.actions[i].onTap?.call();
                            },
                            badgeCount: widget.actions[i].badgeCount,
                            active: widget.actions[i].active,
                            busy: widget.actions[i].busy,
                            accent: widget.actions[i].accent,
                          ),
                          if (i != widget.actions.length - 1)
                            const SizedBox(height: 6),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    overlay.insert(_entry!);
    if (!mounted) return;
    setState(() => _expanded = true);
  }

  void _close() {
    _entry?.remove();
    _entry = null;
    if (!mounted) return;
    setState(() => _expanded = false);
  }

  @override
  void dispose() {
    _entry?.remove();
    _entry = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _layerLink,
      child: _FooterCircleAction(
        icon: _expanded ? Icons.close_rounded : widget.primaryIcon,
        onTap: _toggle,
        accent: widget.primaryAccent,
        busy: widget.primaryBusy,
        active: _expanded,
        badgeCount: _expanded ? 0 : widget.primaryBadgeCount,
      ),
    );
  }
}

class _PkGiftActionRow extends StatelessWidget {
  const _PkGiftActionRow({required this.busy, required this.onTap});

  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: .97, end: 1),
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeInOut,
      builder: (context, value, child) {
        return Transform.scale(scale: value, child: child);
      },
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: Ink(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xEE121622),
                  Color(0xF020172A),
                  Color(0xE90E111A),
                ],
              ),
              border: Border.all(color: Colors.white.withOpacity(.10)),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFFF8BC2).withOpacity(.16),
                  blurRadius: 16,
                  spreadRadius: 1,
                ),
                BoxShadow(
                  color: Colors.black.withOpacity(.28),
                  blurRadius: 20,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const LinearGradient(
                      colors: [Color(0xFFFF73B8), Color(0xFFFFB15A)],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFFFF8BC2).withOpacity(.34),
                        blurRadius: 14,
                      ),
                    ],
                  ),
                  child: Center(
                    child:
                        busy
                            ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  tokens.textPrimary,
                                ),
                              ),
                            )
                            : Icon(
                              Icons.card_giftcard_rounded,
                              color: tokens.textPrimary,
                              size: 20,
                            ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Send Battle Gifts',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withOpacity(.94),
                          fontWeight: FontWeight.w900,
                          fontSize: 12.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Push your side to the top',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withOpacity(.64),
                          fontWeight: FontWeight.w700,
                          fontSize: 10.2,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 1,
                  height: 28,
                  margin: const EdgeInsets.symmetric(horizontal: 10),
                  color: Colors.white.withOpacity(.10),
                ),
                Text(
                  busy ? 'Sending…' : 'Tap to gift',
                  style: TextStyle(
                    color: Colors.white.withOpacity(.72),
                    fontWeight: FontWeight.w700,
                    fontSize: 10.4,
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: Colors.white.withOpacity(.82),
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PkSupporterStanding {
  const _PkSupporterStanding({
    required this.senderId,
    required this.senderName,
    required this.totalCoins,
    this.avatarUrl,
  });

  final int senderId;
  final String senderName;
  final int totalCoins;
  final String? avatarUrl;
}

class _PkTopSupportersBand extends StatelessWidget {
  const _PkTopSupportersBand({
    required this.ownLabel,
    required this.opponentLabel,
    required this.ownSupporters,
    required this.opponentSupporters,
    required this.onSupporterTap,
  });

  final String ownLabel;
  final String opponentLabel;
  final List<_PkSupporterStanding> ownSupporters;
  final List<_PkSupporterStanding> opponentSupporters;
  final ValueChanged<_PkSupporterStanding> onSupporterTap;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF0A0D14),
        border: Border(
          top: BorderSide(color: Colors.white.withOpacity(.05)),
          bottom: BorderSide(color: Colors.white.withOpacity(.05)),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.zero,
        child: Row(
          children: [
            Expanded(
              child: _PkSupportersLane(
                title: ownLabel,
                accent: const [Color(0xFFFF5C8A), Color(0xFFFFA63D)],
                supporters: ownSupporters,
                emptyLabel: 'No gifts yet',
                textColor: tokens.textPrimary,
                onSupporterTap: onSupporterTap,
              ),
            ),
            Container(
              width: 14,
              alignment: Alignment.center,
              child: Container(
                width: 1,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: Colors.white.withOpacity(.08),
                ),
              ),
            ),
            Expanded(
              child: _PkSupportersLane(
                title: opponentLabel,
                accent: const [Color(0xFF5AB3FF), Color(0xFF8A63E8)],
                supporters: opponentSupporters,
                emptyLabel: 'No gifts yet',
                textColor: tokens.textPrimary,
                onSupporterTap: onSupporterTap,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PkSupportersLane extends StatelessWidget {
  const _PkSupportersLane({
    required this.title,
    required this.accent,
    required this.supporters,
    required this.emptyLabel,
    required this.textColor,
    required this.onSupporterTap,
  });

  final String title;
  final List<Color> accent;
  final List<_PkSupporterStanding> supporters;
  final String emptyLabel;
  final Color textColor;
  final ValueChanged<_PkSupporterStanding> onSupporterTap;

  @override
  Widget build(BuildContext context) {
    final rankSupporters = List<_PkSupporterStanding?>.generate(
      3,
      (index) => index < supporters.length ? supporters[index] : null,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: textColor.withOpacity(.90),
                  fontWeight: FontWeight.w900,
                  fontSize: 10.8,
                  letterSpacing: .2,
                ),
              ),
            ),
            Text(
              '3',
              style: TextStyle(
                color: textColor.withOpacity(.34),
                fontWeight: FontWeight.w800,
                fontSize: 8.6,
                letterSpacing: .7,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 38,
          child: Row(
            children: [
              for (var i = 0; i < rankSupporters.length; i++) ...[
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 320),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: animation.drive(
                            Tween<Offset>(
                              begin: const Offset(0, .18),
                              end: Offset.zero,
                            ),
                          ),
                          child: child,
                        ),
                      );
                    },
                    child: _PkSupporterCard(
                      key: ValueKey(
                        'pk-card-$title-${i + 1}-${rankSupporters[i]?.senderId ?? 'empty'}-${rankSupporters[i]?.totalCoins ?? 0}',
                      ),
                      rank: i + 1,
                      supporter: rankSupporters[i],
                      accent: accent,
                      textColor: textColor,
                      crowned: i == 0 && rankSupporters[i] != null,
                      emptyLabel: i == 0 ? emptyLabel : null,
                      onTap:
                          rankSupporters[i] == null
                              ? null
                              : () => onSupporterTap(rankSupporters[i]!),
                    ),
                  ),
                ),
                if (i != rankSupporters.length - 1) const SizedBox(width: 6),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _PkSupporterCard extends StatelessWidget {
  const _PkSupporterCard({
    super.key,
    required this.rank,
    required this.supporter,
    required this.accent,
    required this.textColor,
    required this.crowned,
    this.emptyLabel,
    this.onTap,
  });

  final int rank;
  final _PkSupporterStanding? supporter;
  final List<Color> accent;
  final Color textColor;
  final bool crowned;
  final String? emptyLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final label = supporter?.senderName ?? (emptyLabel ?? '---');
    final coins = supporter?.totalCoins ?? 0;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color:
                crowned
                    ? Colors.white.withOpacity(.07)
                    : Colors.white.withOpacity(.04),
            border: Border.all(
              color:
                  crowned
                      ? accent.first.withOpacity(.34)
                      : Colors.white.withOpacity(.08),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    _PkSupporterAvatar(
                      supporter: supporter,
                      accent: accent,
                      crowned: crowned,
                      size: 22,
                    ),
                    Positioned(
                      left: -2,
                      bottom: -2,
                      child: Container(
                        width: 12,
                        height: 12,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0xFF0A0D14),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color:
                                crowned
                                    ? accent.first.withOpacity(.60)
                                    : Colors.white.withOpacity(.16),
                            width: .9,
                          ),
                        ),
                        child: Text(
                          '$rank',
                          style: TextStyle(
                            color:
                                crowned
                                    ? accent.first.withOpacity(.96)
                                    : Colors.white.withOpacity(.86),
                            fontWeight: FontWeight.w900,
                            fontSize: 7.2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: textColor.withOpacity(
                            supporter != null ? .88 : .50,
                          ),
                          fontWeight: FontWeight.w800,
                          fontSize: 9.1,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        supporter != null ? _formatCompactPkCoins(coins) : '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color:
                              crowned
                                  ? accent.first.withOpacity(.84)
                                  : textColor.withOpacity(
                                    supporter != null ? .58 : .36,
                                  ),
                          fontWeight: FontWeight.w800,
                          fontSize: 8.1,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PkSupporterAvatar extends StatelessWidget {
  const _PkSupporterAvatar({
    required this.supporter,
    required this.accent,
    required this.crowned,
    this.size = 22,
  });

  final _PkSupporterStanding? supporter;
  final List<Color> accent;
  final bool crowned;
  final double size;

  @override
  Widget build(BuildContext context) {
    final initials =
        supporter?.senderName.trim().isNotEmpty == true
            ? supporter!.senderName.trim().characters.first.toUpperCase()
            : '?';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              colors:
                  supporter == null
                      ? const [Color(0xFF39404C), Color(0xFF232A35)]
                      : accent,
            ),
            border: Border.all(color: Colors.white.withOpacity(.18), width: .8),
          ),
          child: ClipOval(
            child:
                supporter?.avatarUrl != null && supporter!.avatarUrl!.isNotEmpty
                    ? Image.network(
                      supporter!.avatarUrl!,
                      fit: BoxFit.cover,
                      errorBuilder:
                          (_, __, ___) => Center(
                            child: Text(
                              initials,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: size * .42,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                    )
                    : Center(
                      child: Text(
                        initials,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: size * .42,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
          ),
        ),
        if (crowned)
          Positioned(
            top: -7,
            right: -4,
            child: Icon(
              Icons.workspace_premium_rounded,
              size: 14,
              color: const Color(0xFFFFD86B),
              shadows: [
                Shadow(color: Colors.black.withOpacity(.35), blurRadius: 8),
              ],
            ),
          ),
      ],
    );
  }
}

String _formatCompactPkCoins(int value) {
  if (value >= 1000000) {
    final compact = (value / 1000000).toStringAsFixed(
      value >= 10000000 ? 0 : 1,
    );
    return '${compact.replaceAll(RegExp(r'\\.0$'), '')}M';
  }
  if (value >= 1000) {
    final compact = (value / 1000).toStringAsFixed(value >= 10000 ? 0 : 1);
    return '${compact.replaceAll(RegExp(r'\\.0$'), '')}K';
  }
  return '$value';
}

class _TopRightExitPill extends StatelessWidget {
  const _TopRightExitPill({
    required this.label,
    required this.onTap,
    this.accent,
  });

  final String label;
  final VoidCallback onTap;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final tint = accent ?? tokens.chipColor.withOpacity(.92);
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 390;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Ink(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 11 : 12,
            vertical: compact ? 8 : 9,
          ),
          decoration: BoxDecoration(
            color: tint.withOpacity(accent != null ? .18 : .14),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: tint.withOpacity(.34)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: compact ? 11.5 : 12,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ),
    );
  }
}

class _DevPkControlPad extends StatelessWidget {
  const _DevPkControlPad({
    required this.pkActive,
    required this.onStart,
    required this.onReset,
    required this.onLeftGift,
    required this.onRightGift,
    required this.onLeftWin,
    required this.onRightWin,
  });

  final bool pkActive;
  final VoidCallback onStart;
  final VoidCallback onReset;
  final VoidCallback onLeftGift;
  final VoidCallback onRightGift;
  final VoidCallback onLeftWin;
  final VoidCallback onRightWin;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xD90A0D13),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withOpacity(.10)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(.24),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'DEV PK',
              style: TextStyle(
                color: tokens.textPrimary.withOpacity(.92),
                fontWeight: FontWeight.w900,
                fontSize: 11,
                letterSpacing: .7,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.end,
              children: [
                _DevPkMiniButton(
                  label: pkActive ? 'Reset' : 'Start',
                  onTap: pkActive ? onReset : onStart,
                  accent: const Color(0xFF7B50C5),
                ),
                if (pkActive) ...[
                  _DevPkMiniButton(
                    label: 'L Gift',
                    onTap: onLeftGift,
                    accent: const Color(0xFFFF6C8C),
                  ),
                  _DevPkMiniButton(
                    label: 'R Gift',
                    onTap: onRightGift,
                    accent: const Color(0xFF5AB3FF),
                  ),
                  _DevPkMiniButton(
                    label: 'L Win',
                    onTap: onLeftWin,
                    accent: const Color(0xFFFFA63D),
                  ),
                  _DevPkMiniButton(
                    label: 'R Win',
                    onTap: onRightWin,
                    accent: const Color(0xFF8A63E8),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DevPkMiniButton extends StatelessWidget {
  const _DevPkMiniButton({
    required this.label,
    required this.onTap,
    required this.accent,
  });

  final String label;
  final VoidCallback onTap;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: accent.withOpacity(.16),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: accent.withOpacity(.34)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: Colors.white.withOpacity(.94),
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveRoomInfoPill extends StatelessWidget {
  const _LiveRoomInfoPill({
    required this.hostName,
    this.hostAvatarUrl,
    this.hostFrameUrl,
    required this.liveLabel,
    required this.participantCount,
    this.onHostTap,
    this.onViewerTap,
  });

  final String hostName;
  final String? hostAvatarUrl;
  final String? hostFrameUrl;
  final String liveLabel;
  final int participantCount;
  final VoidCallback? onHostTap;
  final VoidCallback? onViewerTap;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 390;
    final narrow = width < 360;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onHostTap,
              borderRadius: BorderRadius.circular(24),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Container(
                    padding: EdgeInsets.fromLTRB(
                      narrow ? 7 : (compact ? 9 : 11),
                      narrow ? 6 : (compact ? 8 : 9),
                      narrow ? 8 : (compact ? 10 : 13),
                      narrow ? 6 : (compact ? 8 : 9),
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Colors.white.withOpacity(.14),
                          tokens.glassColor.withOpacity(.18),
                          Colors.black.withOpacity(.14),
                        ],
                      ),
                      border: Border.all(color: Colors.white.withOpacity(.12)),
                      boxShadow: [
                        BoxShadow(
                          color: tokens.glowColor.withOpacity(.14),
                          blurRadius: 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            _LiveRoomPillAvatar(
                              name: hostName,
                              avatarUrl: hostAvatarUrl,
                              compact: compact,
                              tint: tokens.glowColor,
                            ),
                            Positioned(
                              right: -1,
                              bottom: -1,
                              child: Container(
                                width: compact ? 12 : 13,
                                height: compact ? 12 : 13,
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFF355D),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withOpacity(.9),
                                    width: 1.4,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(
                                        0xFFFF355D,
                                      ).withOpacity(.34),
                                      blurRadius: 8,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(width: narrow ? 6 : (compact ? 9 : 12)),
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!narrow) ...[
                                Text(
                                  hostName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withOpacity(.97),
                                    fontWeight: FontWeight.w900,
                                    fontSize: compact ? 11.6 : 12.3,
                                    letterSpacing: .05,
                                  ),
                                ),
                                SizedBox(height: compact ? 4 : 5),
                              ],
                              _LiveHudSubPill(
                                icon: Icons.schedule_rounded,
                                label: liveLabel,
                                compact: compact,
                                tint: const Color(0xFFFF6B8A),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: narrow ? 4 : (compact ? 6 : 8)),
        _LiveHudMetricPill(
          icon: Icons.visibility_rounded,
          label: '$participantCount',
          compact: compact,
          tint: const Color(0xFFFFC857),
          onTap: onViewerTap,
        ),
      ],
    );
  }
}

class _LiveRoomPillAvatar extends StatelessWidget {
  const _LiveRoomPillAvatar({
    required this.name,
    required this.avatarUrl,
    required this.compact,
    required this.tint,
  });

  final String name;
  final String? avatarUrl;
  final bool compact;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 34.0 : 42.0;
    final initial =
        name.trim().isNotEmpty
            ? name.trim().characters.first.toUpperCase()
            : 'H';
    return SizedBox(
      width: size,
      height: size,
      child: AppAvatar(
        avatarUrl: avatarUrl?.trim(),
        size: size,
        label: initial,
        backgroundColor: Colors.transparent,
        avatarInset: 0.08,
      ),
    );
  }
}

class _LiveRoomPillAvatarFallback extends StatelessWidget {
  const _LiveRoomPillAvatarFallback({
    required this.initial,
    required this.tint,
  });

  final String initial;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tint.withOpacity(.94), tint.withOpacity(.54)],
        ),
      ),
      child: Center(
        child: Text(
          initial,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontSize: 15,
          ),
        ),
      ),
    );
  }
}

class _LiveHudSubPill extends StatelessWidget {
  const _LiveHudSubPill({
    required this.icon,
    required this.label,
    required this.compact,
    required this.tint,
  });

  final IconData icon;
  final String label;
  final bool compact;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 9,
        vertical: compact ? 4 : 4.5,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: Colors.black.withOpacity(.18),
        border: Border.all(color: Colors.white.withOpacity(.08)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 11.5 : 12, color: tint.withOpacity(.96)),
          SizedBox(width: compact ? 4 : 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withOpacity(.90),
                fontSize: compact ? 9.8 : 10.2,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveHudMetricPill extends StatelessWidget {
  const _LiveHudMetricPill({
    required this.icon,
    required this.label,
    required this.compact,
    required this.tint,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final bool compact;
  final Color tint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: compact ? 56 : 78),
          child: Ink(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 7 : 11,
              vertical: compact ? 8 : 9,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Colors.black.withOpacity(.24), tint.withOpacity(.16)],
              ),
              border: Border.all(color: Colors.white.withOpacity(.10)),
              boxShadow: [
                BoxShadow(
                  color: tint.withOpacity(.14),
                  blurRadius: 12,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: compact ? 13 : 14,
                      color: tint.withOpacity(.94),
                    ),
                    SizedBox(width: compact ? 5 : 6),
                    Text(
                      label,
                      style: TextStyle(
                        color: Colors.white.withOpacity(.96),
                        fontSize: compact ? 11.2 : 11.8,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniInfoDivider extends StatelessWidget {
  const _MiniInfoDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(width: 1, height: 12, color: color);
  }
}

class _InlineMetaText extends StatelessWidget {
  const _InlineMetaText({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final compact = MediaQuery.sizeOf(context).width < 390;
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: tokens.textSecondary.withOpacity(.9),
        fontSize: compact ? 10.3 : 10.8,
        fontWeight: FontWeight.w800,
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  final String label;
  const _MetaPill({required this.label});

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.chipColor.withOpacity(.82),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _FloatingTickerBanner extends StatelessWidget {
  final IconData icon;
  final String message;
  final Color accent;
  final VoidCallback? onDismiss;

  const _FloatingTickerBanner({
    super.key,
    required this.icon,
    required this.message,
    this.accent = Colors.pinkAccent,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tokens.cardGradient.first.withOpacity(.95),
            accent.withOpacity(.18),
            tokens.cardGradient.last.withOpacity(.92),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withOpacity(.32)),
        boxShadow: [
          BoxShadow(
            color: accent.withOpacity(.14),
            blurRadius: 18,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                colors: [
                  accent.withOpacity(.92),
                  tokens.primaryButtonGradient.last.withOpacity(.82),
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withOpacity(.22),
                  blurRadius: 12,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Icon(icon, color: Colors.white, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  icon == Icons.redeem_rounded ? 'ROOM GIFT' : 'LIVE UPDATE',
                  style: TextStyle(
                    color: tokens.textSecondary,
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                    letterSpacing: 1.0,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tokens.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onDismiss,
              borderRadius: BorderRadius.circular(999),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.close_rounded,
                  color: tokens.textSecondary.withOpacity(.84),
                  size: 18,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DynamicStageGrid extends StatelessWidget {
  final List<_StageTileData> tiles;

  const _DynamicStageGrid({required this.tiles});

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) {
      return const Center(
        child: Text(
          'Waiting for live video…',
          style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700),
        ),
      );
    }

    if (tiles.length == 1) {
      return _StageTile(tile: tiles.first);
    }

    if (tiles.length == 2) {
      final ordered = List<_StageTileData>.from(tiles)..sort((a, b) {
        if (a.isHost == b.isHost) return 0;
        return a.isHost ? -1 : 1;
      });
      return Column(
        children: [
          Expanded(child: _StageTile(tile: ordered[0])),
          Expanded(child: _StageTile(tile: ordered[1])),
        ],
      );
    }

    final rows = _buildRows(tiles);
    return Column(
      children: [
        for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) ...[
          Expanded(
            child: Row(
              children: [
                for (
                  var tileIndex = 0;
                  tileIndex < rows[rowIndex].length;
                  tileIndex++
                ) ...[
                  Expanded(child: _StageTile(tile: rows[rowIndex][tileIndex])),
                  if (tileIndex != rows[rowIndex].length - 1)
                    const SizedBox.shrink(),
                ],
              ],
            ),
          ),
          if (rowIndex != rows.length - 1) const SizedBox.shrink(),
        ],
      ],
    );
  }

  List<List<_StageTileData>> _buildRows(List<_StageTileData> items) {
    if (items.length == 3) {
      return <List<_StageTileData>>[
        items.take(2).toList(growable: false),
        <_StageTileData>[items[2]],
      ];
    }

    final rows = <List<_StageTileData>>[];
    var index = 0;
    while (index < items.length) {
      final remaining = items.length - index;
      if (remaining == 1) {
        rows.add(<_StageTileData>[items[index]]);
        index += 1;
      } else {
        rows.add(items.sublist(index, index + 2));
        index += 2;
      }
    }
    return rows;
  }
}

class _StageTile extends StatelessWidget {
  final _StageTileData tile;
  final bool featured;

  const _StageTile({required this.tile, this.featured = false});

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens(tile.brandKey);
    return KeyedSubtree(
      key: tile.tileKey,
      child: LiveStatusShell(
        brandKey: tile.brandKey,
        isHost: tile.isHost,
        isVip: tile.isVip,
        isSpeaking: tile.isSpeaking,
        borderRadius: 0,
        child: Stack(
          fit: StackFit.expand,
          children: [
            tile.child,
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(.08),
                    Colors.transparent,
                    Colors.black.withOpacity(.60),
                  ],
                ),
              ),
            ),
            if (!tile.isHost)
              Positioned(
                left: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.glassColor.withOpacity(.22),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: tokens.borderColor.withOpacity(.34),
                    ),
                  ),
                  child: Text(
                    tile.isLocal ? 'You' : tile.label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            if (tile.personallyBlocked && tile.onUnblockTap != null)
              Positioned(
                right: 10,
                top: 10,
                child: TextButton.icon(
                  onPressed: tile.onUnblockTap,
                  icon: const Icon(Icons.lock_open_rounded, size: 15),
                  label: const Text('Unblock'),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: tokens.primaryButtonGradient.first
                        .withOpacity(.88),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HostModerationPanel extends StatelessWidget {
  final List<Map<String, dynamic>> pendingRequests;
  final List<Map<String, dynamic>> speakers;
  final List<_HostModerationParticipant> participants;
  final int speakerCount;
  final int maxSpeakers;
  final bool busy;
  final Future<void> Function(int requestId) onAccept;
  final Future<void> Function(int requestId) onReject;
  final Future<void> Function(int userId) onRemoveSpeaker;
  final Future<void> Function(_HostModerationParticipant participant)
  onOpenParticipant;

  const _HostModerationPanel({
    required this.pendingRequests,
    required this.speakers,
    required this.participants,
    required this.speakerCount,
    required this.maxSpeakers,
    required this.busy,
    required this.onAccept,
    required this.onReject,
    required this.onRemoveSpeaker,
    required this.onOpenParticipant,
  });

  @override
  Widget build(BuildContext context) {
    return _GlassPad(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Room Controls',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'On camera: $speakerCount / $maxSpeakers',
                style: const TextStyle(
                  color: Colors.white70,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              if (pendingRequests.isEmpty)
                const Text(
                  'No pending requests',
                  style: TextStyle(color: Colors.white54),
                )
              else
                ...pendingRequests.take(4).map((row) {
                  final requestId =
                      int.tryParse('${row['request_id'] ?? row['id'] ?? ''}') ??
                      0;
                  final requestUserId =
                      int.tryParse(
                        '${(row['user'] as Map?)?['id'] ?? (row['user'] as Map?)?['user_id'] ?? ''}',
                      ) ??
                      0;
                  final name =
                      ((row['user'] as Map?)?['name'] ?? 'Viewer').toString();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(.06),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withOpacity(.08),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (requestUserId > 0) ...[
                            const SizedBox(height: 4),
                            Text(
                              'ID: $requestUserId',
                              style: const TextStyle(
                                color: Colors.white60,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton(
                                  onPressed:
                                      busy || requestId == 0
                                          ? null
                                          : () => onAccept(requestId),
                                  child: const Text('Accept'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: OutlinedButton(
                                  onPressed:
                                      busy || requestId == 0
                                          ? null
                                          : () => onReject(requestId),
                                  child: const Text('Reject'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              const SizedBox(height: 12),
              Text(
                'Current speakers',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              if (speakers.isEmpty)
                const Text(
                  'Only the host is on camera.',
                  style: TextStyle(color: Colors.white54),
                )
              else
                ...speakers.map((row) {
                  final userId = int.tryParse('${row['user_id'] ?? ''}') ?? 0;
                  final name = (row['name'] ?? 'Speaker').toString();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed:
                              busy || userId == 0
                                  ? null
                                  : () => onRemoveSpeaker(userId),
                          child: const Text('Remove'),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
      ),
    );
  }
}

class _HostModerationSheet extends StatelessWidget {
  final List<Map<String, dynamic>> pendingRequests;
  final List<Map<String, dynamic>> speakers;
  final List<_HostModerationParticipant> participants;
  final int speakerCount;
  final int maxSpeakers;
  final bool busy;
  final Future<void> Function(int requestId) onAccept;
  final Future<void> Function(int requestId) onReject;
  final Future<void> Function(int userId) onRemoveSpeaker;
  final Future<void> Function(_HostModerationParticipant participant)
  onOpenParticipant;

  const _HostModerationSheet({
    required this.pendingRequests,
    required this.speakers,
    required this.participants,
    required this.speakerCount,
    required this.maxSpeakers,
    required this.busy,
    required this.onAccept,
    required this.onReject,
    required this.onRemoveSpeaker,
    required this.onOpenParticipant,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final fillRatio =
        maxSpeakers <= 0
            ? 0.0
            : (speakerCount / maxSpeakers).clamp(0, 1).toDouble();
    return GdModalSurface(
      tokens: tokens,
      radius: 30,
      maxHeightFactor: .88,
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
      scrollable: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: tokens.chipColor.withOpacity(.60),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: tokens.borderColor.withOpacity(.18),
                  ),
                ),
                child: Text(
                  'MODERATION',
                  style: TextStyle(
                    color: tokens.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .8,
                  ),
                ),
              ),
              const Spacer(),
              if (busy)
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      tokens.textPrimary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Manage requests and current speakers',
            style: TextStyle(
              color: tokens.textSecondary.withOpacity(.92),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.chipColor.withOpacity(.62),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: tokens.borderColor.withOpacity(.18)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Current speakers',
                        style: TextStyle(
                          color: tokens.textPrimary,
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    Text(
                      '$speakerCount / $maxSpeakers',
                      style: TextStyle(
                        color: tokens.textSecondary.withOpacity(.86),
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: fillRatio,
                    minHeight: 6,
                    backgroundColor: tokens.chipColor.withOpacity(.26),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      tokens.primaryButtonGradient.first,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (speakers.isEmpty)
                  Text(
                    'Only the host is on camera.',
                    style: TextStyle(
                      color: tokens.textSecondary.withOpacity(.74),
                    ),
                  )
                else
                  SizedBox(
                    height: 146,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: speakers.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 10),
                      itemBuilder: (context, index) {
                        final row = speakers[index];
                        final userId =
                            int.tryParse('${row['user_id'] ?? ''}') ?? 0;
                        final name = (row['name'] ?? 'Speaker').toString();
                        final frameTokens = getBrandTokens(kGdLiveBrandKey);
                        final isVip = row['is_vip'] == true;
                        return SizedBox(
                          width: 132,
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: tokens.chipColor.withOpacity(.78),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: tokens.borderColor.withOpacity(.16),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    SizedBox(
                                      width: 42,
                                      height: 42,
                                      child: AppAvatar(
                                        avatarUrl:
                                            row['avatar_url']?.toString() ??
                                            row['avatar']?.toString(),
                                        label: name,
                                        size: 42,
                                        backgroundColor:
                                            frameTokens
                                                .primaryButtonGradient
                                                .first,
                                      ),
                                    ),
                                    const Spacer(),
                                    if (isVip)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: frameTokens
                                              .primaryButtonGradient
                                              .first
                                              .withOpacity(.24),
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                        ),
                                        child: const Text(
                                          'VIP',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 9,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: tokens.textPrimary,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (userId > 0) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    'ID: $userId',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: tokens.textSecondary.withOpacity(
                                        .82,
                                      ),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                                const Spacer(),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton(
                                    onPressed:
                                        busy || userId == 0
                                            ? null
                                            : () => onRemoveSpeaker(userId),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: tokens.textPrimary,
                                      side: BorderSide(
                                        color: tokens.dangerColor.withOpacity(
                                          .34,
                                        ),
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 10,
                                      ),
                                    ),
                                    child: const Text('Remove'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Pending requests',
            style: TextStyle(
              color: tokens.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 10),
          if (pendingRequests.isEmpty)
            Text(
              'No pending requests',
              style: TextStyle(color: tokens.textSecondary.withOpacity(.74)),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: ListView.separated(
                shrinkWrap: true,
                primary: false,
                itemCount: pendingRequests.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final row = pendingRequests[index];
                  final requestId =
                      int.tryParse('${row['request_id'] ?? row['id'] ?? ''}') ??
                      0;
                  final user = (row['user'] as Map?) ?? const {};
                  final name = (user['name'] ?? 'Viewer').toString();
                  final level = int.tryParse(
                    '${user['level'] ?? row['level'] ?? ''}',
                  );
                  final isVip = user['is_vip'] == true || row['is_vip'] == true;
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.chipColor.withOpacity(.78),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: tokens.borderColor.withOpacity(.20),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 44,
                          height: 44,
                          child: AppAvatar(
                            avatarUrl: user['avatar_url']?.toString(),
                            label: name,
                            size: 44,
                            backgroundColor: tokens.primaryButtonGradient.first,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      name,
                                      style: TextStyle(
                                        color: tokens.textPrimary,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  if (isVip) _MetaPill(label: 'VIP'),
                                  if (level != null) ...[
                                    const SizedBox(width: 6),
                                    _MetaPill(label: 'LV $level'),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: FilledButton(
                                      onPressed:
                                          busy || requestId == 0
                                              ? null
                                              : () => onAccept(requestId),
                                      style: FilledButton.styleFrom(
                                        backgroundColor:
                                            tokens.primaryButtonGradient.first,
                                        foregroundColor: tokens.textPrimary,
                                      ),
                                      child: const Text('Accept'),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed:
                                          busy || requestId == 0
                                              ? null
                                              : () => onReject(requestId),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: tokens.textPrimary,
                                        side: BorderSide(
                                          color: tokens.borderColor.withOpacity(
                                            .34,
                                          ),
                                        ),
                                      ),
                                      child: const Text('Reject'),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _BottomActionBar extends StatelessWidget {
  final List<Widget> children;

  const _BottomActionBar({required this.children});

  @override
  Widget build(BuildContext context) {
    return _GlassPad(
      child: Row(mainAxisSize: MainAxisSize.max, children: children),
    );
  }
}

class _RoleActionDock extends StatelessWidget {
  final List<_DockAction> children;
  final bool compact;

  const _RoleActionDock({required this.children, required this.compact});

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 10 : 12,
      ),
      decoration: BoxDecoration(
        color: tokens.glassColor.withOpacity(.18),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: tokens.borderColor.withOpacity(.28)),
      ),
      child: Row(
        children:
            children
                .map(
                  (action) => Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: action,
                    ),
                  ),
                )
                .toList(),
      ),
    );
  }
}

class _DockAction extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool busy;
  final bool active;
  final Color? accent;
  final int badgeCount;

  const _DockAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.busy = false,
    this.active = false,
    this.accent,
    this.badgeCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    final tint =
        accent ??
        (active
            ? tokens.primaryButtonGradient.first
            : tokens.chipColor.withOpacity(.82));
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            child: Ink(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                color: tint.withOpacity(accent != null || active ? .22 : .10),
                border: Border.all(color: tint.withOpacity(.34)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  busy
                      ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                      : Icon(icon, color: Colors.white, size: 20),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (badgeCount > 0)
          Positioned(
            right: -2,
            top: -2,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.redAccent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$badgeCount',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool busy;
  final bool compact;
  final VoidCallback? onPressed;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onPressed,
    this.busy = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: compact ? 12 : 14,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      icon:
          busy
              ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
              : Icon(icon),
      label: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: compact ? 13 : 14,
        ),
      ),
    );
  }
}

class _ViewerSpeakerRequestPanel extends StatelessWidget {
  final bool busy;
  final bool pendingRequest;
  final String? seatError;
  final Future<void> Function() onRequest;
  final Future<void> Function() onCancel;

  const _ViewerSpeakerRequestPanel({
    required this.busy,
    required this.pendingRequest,
    required this.seatError,
    required this.onRequest,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return _GlassPad(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FilledButton.icon(
            onPressed: busy ? null : (pendingRequest ? onCancel : onRequest),
            icon: Icon(
              pendingRequest ? Icons.close_rounded : Icons.mic_rounded,
            ),
            label: Text(pendingRequest ? 'Cancel Stage Request' : 'Join Stage'),
          ),
          if (pendingRequest)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Waiting for host approval',
                style: TextStyle(
                  color: Colors.white70,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (seatError != null && seatError!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SizedBox(
                width: 220,
                child: Text(
                  seatError!,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _InlineErrorBanner extends StatelessWidget {
  final String message;

  const _InlineErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.dangerColor.withOpacity(.18),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.dangerColor.withOpacity(.34)),
      ),
      child: Text(
        message,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/* ---------- Small chrome ---------- */

class _FrostedCapsule extends StatelessWidget {
  final Widget child;
  const _FrostedCapsule({required this.child});

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: tokens.glassColor.withOpacity(.18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.borderColor.withOpacity(.34)),
      ),
      child: child,
    );
  }
}

class _GlassPad extends StatelessWidget {
  final Widget child;
  const _GlassPad({required this.child});
  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.borderColor.withOpacity(.22)),
      ),
      child: child,
    );
  }
}

class _LiveDot extends StatefulWidget {
  final Color color;
  final Color glowColor;

  const _LiveDot({
    this.color = Colors.redAccent,
    this.glowColor = Colors.redAccent,
  });

  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = _c.value;
    final s = 1 + 0.25 * (1 - (t - .5) * (t - .5) * 4);
    return Stack(
      alignment: Alignment.center,
      children: [
        Transform.scale(
          scale: s,
          child: Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: widget.glowColor.withOpacity(.6),
              shape: BoxShape.circle,
            ),
          ),
        ),
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
        ),
      ],
    );
  }
}

/* ---------- Speaking glow ---------- */
class _AnimatedVeil extends StatelessWidget {
  final AnimationController glow;
  final bool speaking;
  const _AnimatedVeil({required this.glow, required this.speaking});

  @override
  Widget build(BuildContext context) {
    final tokens = getBrandTokens('midnight');
    return AnimatedBuilder(
      animation: glow,
      builder: (_, __) {
        final pulse = speaking ? (0.25 + glow.value * 0.25) : 0.25;
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                tokens.backgroundGradient.first.withOpacity(.18 + pulse * .14),
                Colors.transparent,
                tokens.backgroundGradient.last.withOpacity(.34),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        );
      },
    );
  }
}

/* ---------- In-room banner ---------- */
class _LiveInRoomBanner extends StatefulWidget {
  const _LiveInRoomBanner();

  @override
  State<_LiveInRoomBanner> createState() => _LiveInRoomBannerState();
}

class _LiveInRoomBannerState extends State<_LiveInRoomBanner> {
  static const _placement = 'live';
  late final PageController _pc = PageController();
  Timer? _ticker;
  int _index = 0;
  bool _loading = true;
  bool _dismissed = false;
  List<BannerItem> _banners = const [];
  final Set<int> _impressed = <int>{};

  @override
  void initState() {
    super.initState();
    _fetch();
    _ticker = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || !_pc.hasClients || _banners.length < 2) return;
      _index = (_index + 1) % _banners.length;
      _pc.animateToPage(
        _index,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _pc.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final items = await Get.find<BannerService>().fetchBanners(
      placement: _placement,
      forceRefresh: true,
    );
    if (!mounted) return;
    final fallback = <BannerItem>[
      const BannerItem(
        id: -501,
        title: 'You are live',
        imageUrl: '',
        actionType: 'none',
        buttonText: 'Your room is visible to viewers now',
      ),
      const BannerItem(
        id: -502,
        title: 'Boost engagement',
        imageUrl: '',
        actionType: 'none',
        buttonText: 'Use reactions and shout-outs to retain audience',
      ),
    ];
    setState(() {
      _banners = items.isEmpty ? fallback : items;
      _loading = false;
      _dismissed = false;
      _index = 0;
      _impressed.clear();
    });
    await _trackImpression(0);
  }

  Future<void> _trackImpression(int index) async {
    if (index < 0 || index >= _banners.length) return;
    final b = _banners[index];
    if (b.id <= 0 || _impressed.contains(b.id)) return;
    _impressed.add(b.id);
    await Get.find<BannerService>().trackImpression(
      bannerId: b.id,
      placement: _placement,
      context: const {'screen': 'live_video', 'slot': 'in_room_bottom'},
    );
  }

  Future<void> _tap(BannerItem b) async {
    if (b.id > 0) {
      await Get.find<BannerService>().trackClick(
        bannerId: b.id,
        placement: _placement,
        context: const {'screen': 'live_video', 'slot': 'in_room_bottom'},
      );
    }
    final type = b.actionType.toLowerCase().trim();
    final value = b.actionValue?.trim();
    if (value == null || value.isEmpty || type == 'none') return;

    try {
      if (type == 'route' || (type == 'deeplink' && value.startsWith('/'))) {
        await Get.toNamed(value);
        return;
      }
      final uri = Uri.tryParse(value);
      if (uri == null) return;
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed) {
      return const SizedBox.shrink();
    }
    if (_loading) {
      return const SizedBox(height: 84);
    }
    return SizedBox(
      height: 84,
      child: Stack(
        children: [
          PageView.builder(
            controller: _pc,
            itemCount: _banners.length,
            onPageChanged: (v) async {
              setState(() => _index = v);
              await _trackImpression(v);
            },
            itemBuilder: (_, i) {
              final b = _banners[i];
              return InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: () => _tap(b),
                child: _card(
                  b.title,
                  b.buttonText,
                  b.hasImage ? b.imageUrl : null,
                  hasAction:
                      (b.actionType.toLowerCase().trim() != 'none') &&
                      (b.actionValue?.trim().isNotEmpty ?? false),
                ),
              );
            },
          ),
          Positioned(
            top: 8,
            right: 8,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => setState(() => _dismissed = true),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(.26),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white.withOpacity(.22)),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
          if (_banners.length > 1)
            Positioned(
              bottom: 5,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  _banners.length,
                  (i) => AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    width: i == _index ? 12 : 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(i == _index ? .92 : .40),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(
    String title,
    String? sub,
    String? imageUrl, {
    required bool hasAction,
  }) {
    final hasImage = imageUrl != null;
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasImage)
            Image.network(
              imageUrl,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          if (hasImage && title.trim().isNotEmpty)
            Positioned(
              top: 10,
              left: 12,
              right: 40,
              child: Text(
                title.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                  shadows: [
                    Shadow(
                      color: Color(0xD9000000),
                      blurRadius: 7,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
          if (!hasImage) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xE2191231),
                    Color(0xE4362058),
                    Color(0xE2502F85),
                  ],
                ),
                border: Border.all(color: Colors.white.withOpacity(.20)),
                borderRadius: BorderRadius.circular(22),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(.14),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.campaign_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 14,
                          ),
                        ),
                        if (sub != null && sub.isNotEmpty)
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontWeight: FontWeight.w700,
                              fontSize: 10.8,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (hasAction)
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(.12),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withOpacity(.24),
                        ),
                      ),
                      child: const Icon(
                        Icons.chevron_right_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/* ---------------- Reaction RAIL (left-center, vertical) ---------------- */

class _ReactionRail extends StatefulWidget {
  const _ReactionRail({
    required this.onTapEmoji,
    this.emojis = const [
      '👏',
      '❤️',
      '🔥',
      '💎',
      '✨',
      '😂',
      '😮',
      '🥳',
      '🙌',
      '💖',
      '🌟',
      '⚡️',
      '🎉',
    ],
  });

  final void Function(String emoji) onTapEmoji;
  final List<String> emojis;

  @override
  State<_ReactionRail> createState() => _ReactionRailState();
}

class _ReactionRailState extends State<_ReactionRail>
    with TickerProviderStateMixin {
  bool _open =
      true; // default open so it's obvious; set false if you want collapsed by default
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );

  @override
  void initState() {
    super.initState();
    if (_open) _c.value = 1; // start opened
  }

  void _toggle() {
    setState(() => _open = !_open);
    if (_open) {
      _c.forward();
    } else {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final quick = widget.emojis.take(2).toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Toggle pill + quick emojis
        _GlassPad(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: _toggle,
                borderRadius: BorderRadius.circular(10),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Icon(Icons.auto_awesome_rounded, color: Colors.white),
                ),
              ),
              const SizedBox(width: 6),
              for (final e in quick)
                InkWell(
                  onTap: () => widget.onTapEmoji(e),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    child: Text(e, style: const TextStyle(fontSize: 18)),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // Vertical expandable list
        SizeTransition(
          sizeFactor: CurvedAnimation(parent: _c, curve: Curves.easeOutCubic),
          axisAlignment: -1.0,
          child: ScaleTransition(
            scale: CurvedAnimation(parent: _c, curve: Curves.easeOutBack),
            child: _GlassPad(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280, minWidth: 64),
                child: ScrollConfiguration(
                  behavior: const _NoGlowScrollBehavior(),
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemBuilder: (_, i) {
                      final e = widget.emojis[i];
                      return _ReactionBtnV(
                        emoji: e,
                        onTap: () => widget.onTapEmoji(e),
                      );
                    },
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemCount: widget.emojis.length,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ReactionBtnV extends StatefulWidget {
  const _ReactionBtnV({required this.emoji, required this.onTap});
  final String emoji;
  final VoidCallback onTap;

  @override
  State<_ReactionBtnV> createState() => _ReactionBtnVState();
}

class _ReactionBtnVState extends State<_ReactionBtnV>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
  );
  late final Animation<double> _scale = Tween(
    begin: 1.0,
    end: 1.18,
  ).animate(CurvedAnimation(parent: _c, curve: Curves.easeOut));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _tap() async {
    await _c.forward();
    await _c.reverse();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _scale,
      child: InkWell(
        onTap: _tap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Center(
            child: Text(widget.emoji, style: const TextStyle(fontSize: 20)),
          ),
        ),
      ),
    );
  }
}

class _NoGlowScrollBehavior extends ScrollBehavior {
  const _NoGlowScrollBehavior();
  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}

/* ---------------- Tool RAIL (right-center) ---------------- */

class _ToolRail extends StatefulWidget {
  const _ToolRail({
    required this.micOn,
    required this.camOn,
    required this.onToggleMic,
    required this.onToggleCam,
    required this.onFlip,
  });

  final bool micOn;
  final bool camOn;
  final VoidCallback onToggleMic;
  final VoidCallback onToggleCam;
  final VoidCallback onFlip;

  @override
  State<_ToolRail> createState() => _ToolRailState();
}

class _ToolRailState extends State<_ToolRail>
    with SingleTickerProviderStateMixin {
  bool _open = true;
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  @override
  void initState() {
    super.initState();
    if (_open) _c.value = 1;
  }

  void _toggle() {
    setState(() => _open = !_open);
    if (_open)
      _c.forward();
    else
      _c.reverse();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final micBg = widget.micOn ? Colors.greenAccent.shade400 : Colors.redAccent;
    final camBg = widget.camOn ? Colors.greenAccent.shade400 : Colors.redAccent;

    Widget entry(Widget child, int idx) {
      final curve = Interval(0.05 * idx, 1.0, curve: Curves.easeOutCubic);
      return SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.4, 0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: _c, curve: curve)),
        child: FadeTransition(
          opacity: CurvedAnimation(parent: _c, curve: curve),
          child: child,
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        entry(
          FloatingActionButton.small(
            heroTag: 'mic',
            backgroundColor: micBg,
            onPressed: widget.onToggleMic,
            child: const Icon(Icons.mic_rounded, color: Colors.black),
          ),
          1,
        ),
        const SizedBox(height: 10),
        entry(
          FloatingActionButton.small(
            heroTag: 'cam',
            backgroundColor: camBg,
            onPressed: widget.onToggleCam,
            child: const Icon(Icons.videocam_rounded, color: Colors.black),
          ),
          2,
        ),
        const SizedBox(height: 10),
        entry(
          FloatingActionButton.small(
            heroTag: 'flip',
            backgroundColor: Colors.white24,
            onPressed: widget.onFlip,
            child: const Icon(Icons.cameraswitch_rounded, color: Colors.white),
          ),
          3,
        ),
        const SizedBox(height: 10),
        _GlassPad(
          child: InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Icon(
                _open ? Icons.close_fullscreen : Icons.open_in_full,
                color: Colors.white70,
                size: 18,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/* ---------------- Optimized emoji burst overlay ---------------- */

class _EmojiBurst extends StatefulWidget {
  const _EmojiBurst({super.key});
  @override
  State<_EmojiBurst> createState() => _EmojiBurstState();
}

class _EmojiBurstState extends State<_EmojiBurst>
    with SingleTickerProviderStateMixin {
  static final Paint _paint = Paint()..filterQuality = FilterQuality.low;
  final Map<String, ui.Image> _imgCache = {};
  static const int _maxBursts = 36;
  final List<_Burst> _bursts = <_Burst>[];

  AnimationController? _tick;

  @override
  void initState() {
    super.initState();
    _tick =
        AnimationController(vsync: this, duration: const Duration(hours: 1))
          ..addListener(() {
            final nowMs = DateTime.now().millisecondsSinceEpoch.toDouble();
            _bursts.removeWhere((b) => nowMs - b.t0Ms > b.lifeMs);
            if (mounted) setState(() {});
          })
          ..forward();
  }

  @override
  void dispose() {
    _tick?.dispose();
    _tick = null;
    super.dispose();
  }

  Future<ui.Image> _imageFor(String emoji) async {
    final cached = _imgCache[emoji];
    if (cached != null) return cached;

    final tp = TextPainter(
      text: TextSpan(text: emoji, style: const TextStyle(fontSize: 30)),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = tp.width.ceil();
    final h = tp.height.ceil();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    tp.paint(canvas, Offset.zero);
    final picture = recorder.endRecording();

    final img = await picture.toImage(w, h);
    _imgCache[emoji] = img;
    return img;
  }

  Future<void> burst(String emoji) async {
    final img = await _imageFor(emoji);
    final now = DateTime.now().millisecondsSinceEpoch.toDouble();
    final rnd = math.Random();

    if (_bursts.length >= _maxBursts) {
      _bursts.removeAt(0);
    }

    final startX = 0.2 + rnd.nextDouble() * 0.6;
    _bursts.add(
      _Burst(img: img, t0Ms: now, xN: startX, seed: rnd.nextDouble()),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_bursts.isEmpty) return const SizedBox.shrink();
    return CustomPaint(
      painter: _BurstPainter(_bursts, _paint),
      size: Size.infinite,
      isComplex: true,
      willChange: true,
    );
  }
}

class _Burst {
  final ui.Image img;
  final double t0Ms;
  final double xN;
  final double seed;
  final double lifeMs = 1400;

  _Burst({
    required this.img,
    required this.t0Ms,
    required this.xN,
    required this.seed,
  });
}

class _BurstPainter extends CustomPainter {
  final List<_Burst> bursts;
  final Paint paintRef;
  _BurstPainter(this.bursts, this.paintRef);

  @override
  void paint(Canvas canvas, Size size) {
    if (bursts.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch.toDouble();
    final h = size.height, w = size.width;
    final p = paintRef;

    for (final b in bursts) {
      final t = ((nowMs - b.t0Ms) / b.lifeMs).clamp(0.0, 1.0);
      final y = h - (h * 0.55 * Curves.easeOut.transform(t));
      final dx = math.sin((t * 7 + b.seed) * math.pi) * 44.0;

      final alpha = ((1.0 - t) * 255).toInt().clamp(0, 255);
      p.color = Color.fromARGB(alpha, 255, 255, 255);

      final imgW = b.img.width.toDouble();
      final imgH = b.img.height.toDouble();
      final x = (b.xN * w) + dx - imgW / 2;

      canvas.drawImageRect(
        b.img,
        Rect.fromLTWH(0, 0, imgW, imgH),
        Rect.fromLTWH(x, y, imgW, imgH),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BurstPainter oldDelegate) => true;
}
