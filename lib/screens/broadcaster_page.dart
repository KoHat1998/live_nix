// lib/screens/broadcaster_page.dart
// Fullscreen preview, tidy hover controls, safe End button,
// compact "last 5" comments, editable title.

import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:livekit_client/livekit_client.dart';

import 'package:flutter_background/flutter_background.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:android_intent_plus/android_intent.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Foreground service config for flutter_background ^1.3.0+1
const FlutterBackgroundAndroidConfig _bgCfg = FlutterBackgroundAndroidConfig(
  notificationTitle: 'LiveNix is sharing your screen',
  notificationText: 'Tap to return to LiveNix',
  notificationImportance: AndroidNotificationImportance.high,
  notificationIcon: AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
);

class BroadcasterPage extends StatefulWidget {
  const BroadcasterPage({super.key});
  @override
  State<BroadcasterPage> createState() => _BroadcasterPageState();
}

class _BroadcasterPageState extends State<BroadcasterPage>
    with WidgetsBindingObserver {
  final _title = TextEditingController(text: 'My Live');
  final _chatCtrl = TextEditingController();

  bool _starting = false;
  bool _ending = false;
  String? _liveId;

  Room? _room;
  bool _isConnecting = false;

  bool _camOn = true;
  bool _micOn = true;
  bool _paused = false;

  bool _flipping = false;
  CameraPosition _camPos = CameraPosition.front;

  LocalVideoTrack? _activeCamTrack;
  Key _previewKey = UniqueKey();

  // Screen share state
  bool _ssOn = false;
  bool _startingShare = false;

  // live status ticker (optional placeholder)
  StreamSubscription<Map<String, dynamic>?>? _statusSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadExistingOngoing();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _statusSub?.cancel();
    _chatCtrl.dispose();
    _title.dispose();
    _disconnectLiveKit();
    _endLiveSilently();
    super.dispose();
  }

  // ------------ Supabase helpers ------------

  Future<void> _loadExistingOngoing() async {
    final supa = Supabase.instance.client;
    final uid = supa.auth.currentUser?.id;
    if (uid == null) return;

    try {
      final rows = await supa
          .from('live_sessions')
          .select('id,title')
          .eq('host_user_id', uid)
          .eq('status', 'ongoing')
          .limit(1);

      if (rows is List && rows.isNotEmpty && mounted) {
        setState(() => _liveId = rows.first['id'] as String);
        await _connectAndPublish(_liveId!);
      }
    } catch (_) {}
  }

  Stream<List<Map<String, dynamic>>> _commentsStream(String liveId) {
    final supa = Supabase.instance.client;
    return supa
        .from('live_comments')
        .stream(primaryKey: ['id'])
        .eq('live_id', liveId)
        .order('created_at', ascending: true)
        .map((rows) => rows.cast<Map<String, dynamic>>());
  }

  Stream<Map<String, dynamic>?> _liveStatusStream(String liveId) {
    final supa = Supabase.instance.client;
    return supa
        .from('live_sessions')
        .stream(primaryKey: ['id'])
        .eq('id', liveId)
        .map((rows) => rows.isEmpty ? null : rows.first);
  }

  Future<void> _updateTitleOnServer() async {
    final id = _liveId;
    if (id == null) return;
    try {
      await Supabase.instance.client
          .from('live_sessions')
          .update({'title': _title.text.trim().isEmpty ? 'Live' : _title.text.trim()})
          .eq('id', id);
    } catch (_) {}
  }

  // ------------ LiveKit connect  ------------

  Future<bool> _ensurePermissions() async {
    final statuses = await [Permission.camera, Permission.microphone].request();
    final camOk = statuses[Permission.camera]?.isGranted ?? false;
    final micOk = statuses[Permission.microphone]?.isGranted ?? false;
    if (!camOk || !micOk) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Camera & mic permission required')),
        );
      }
      return false;
    }
    return true;
  }

  Future<void> _connectAndPublish(String roomId) async {
    if (_isConnecting || _room != null) return;
    if (!await _ensurePermissions()) return;

    setState(() => _isConnecting = true);
    try {
      final resp = await Supabase.instance.client.functions
          .invoke('livekit-token', body: {'role': 'host', 'room': roomId});
      final data = (resp.data as Map).cast<String, dynamic>();
      final wsUrl = data['wsUrl'] as String?;
      final token = data['token'] as String?;
      if (wsUrl == null || token == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Token fetch failed')),
          );
        }
        return;
      }

      final room = Room(
        roomOptions: const RoomOptions(adaptiveStream: true, dynacast: true),
        connectOptions: const ConnectOptions(),
      );

      void listener() {
        if (mounted) setState(() {});
      }
      room.addListener(listener);

      await room.connect(wsUrl, token);

      await room.localParticipant?.setMicrophoneEnabled(_micOn);
      await room.localParticipant?.setCameraEnabled(
        _camOn,
        cameraCaptureOptions: CameraCaptureOptions(cameraPosition: _camPos),
      );

      _activeCamTrack = _firstLocalCamTrack();
      _previewKey = UniqueKey();

      if (!mounted) {
        room.removeListener(listener);
        await room.disconnect();
        return;
      }
      setState(() => _room = room);

      // subscribe to live status (currently unused, but keeps parity with previous code)
      _statusSub?.cancel();
      _statusSub = _liveStatusStream(roomId).listen((_) {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Connect failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _isConnecting = false);
    }
  }

  Future<void> _disconnectLiveKit() async {
    if (_ssOn) {
      await _setScreenShareEnabled(false);
    }
    final r = _room;
    _room = null;
    _activeCamTrack = null;
    try {
      r?.removeListener(() {});
      await r?.disconnect();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  // ------------ Start/End DB actions ------------

  Future<void> _startLive() async {
    final supa = Supabase.instance.client;
    final uid = supa.auth.currentUser?.id;
    if (uid == null || _starting) return;

    if (_liveId != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('You are already live.')));
      return;
    }

    setState(() => _starting = true);
    try {
      final row = await supa
          .from('live_sessions')
          .insert({
        'host_user_id': uid,
        'title': _title.text.trim().isEmpty ? 'Live' : _title.text.trim(),
      })
          .select('id,title')
          .single();

      if (!mounted) return;
      setState(() => _liveId = row['id'] as String);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Live started: ${row['title']}')));

      await _connectAndPublish(_liveId!);
    } on PostgrestException catch (e) {
      await _loadExistingOngoing();
      if (_liveId != null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('Resumed your existing live.')));
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Start failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _endLive() async {
    final supa = Supabase.instance.client;
    if (_liveId == null || _ending) return;

    setState(() => _ending = true);
    try {
      await supa
          .from('live_sessions')
          .update({'status': 'ended', 'ended_at': DateTime.now().toIso8601String()})
          .eq('id', _liveId!);

      await _disconnectLiveKit();

      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Live ended')));
      setState(() => _liveId = null);
    } on PostgrestException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _ending = false);
    }
  }

  Future<void> _endLiveSilently() async {
    final id = _liveId;
    if (id == null) return;
    _liveId = null;
    try {
      await Supabase.instance.client
          .from('live_sessions')
          .update({'status': 'ended', 'ended_at': DateTime.now().toIso8601String()})
          .eq('id', id);
    } catch (_) {}
  }

  // ------------ helpers ------------

  LocalVideoTrack? _firstLocalCamTrack() {
    final pubs = _room?.localParticipant?.videoTrackPublications ?? const [];
    for (final pub in pubs) {
      final t = pub.track;
      if (t is LocalVideoTrack && pub.source == TrackSource.camera) return t;
    }
    return null;
  }

  Future<void> _applyMediaState() async {
    final lp = _room?.localParticipant;
    if (lp == null) return;
    try {
      await lp.setMicrophoneEnabled(_micOn);
      await lp.setCameraEnabled(
        _camOn,
        cameraCaptureOptions: CameraCaptureOptions(cameraPosition: _camPos),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Media update failed: $e')));
      }
    }
  }

  Future<void> _promptIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await PackageInfo.fromPlatform();
      final req = AndroidIntent(
        action: 'android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
        data: 'package:${info.packageName}',
      );
      await req.launch();
    } catch (_) {
      const fallback = AndroidIntent(
        action: 'android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS',
      );
      try {
        await fallback.launch();
      } catch (_) {}
    }
  }

  // ------------ Screen share ------------

  Future<void> _setScreenShareEnabled(bool enabled) async {
    final room = _room;
    if (room == null) return;

    if (enabled) {
      if (_startingShare || _ssOn) return;
      _startingShare = true;
      setState(() {});

      try {
        // 1) Ask for MediaProjection permission
        final granted = await webrtc.Helper.requestCapturePermission();
        if (!granted) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Screen capture permission denied')),
            );
          }
          return;
        }

        // 2) Start the Android foreground service
        final inited = await FlutterBackground.initialize(androidConfig: _bgCfg);
        if (!inited) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not init foreground service')),
            );
          }
          return;
        }
        await FlutterBackground.enableBackgroundExecution();

        // 3) Create & publish the screen-share track
        final LocalVideoTrack screenTrack =
        await LocalVideoTrack.createScreenShareTrack(
          const ScreenShareCaptureOptions(
            maxFrameRate: 24,
            captureScreenAudio: false,
          ),
        );

        await room.localParticipant?.publishVideoTrack(screenTrack);

        _ssOn = true;
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('Screen sharing started')));
          setState(() {});
        }

        await _promptIgnoreBatteryOptimizations();
      } catch (e) {
        try {
          await FlutterBackground.disableBackgroundExecution();
        } catch (_) {}
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Screen share error: $e')));
        }
      } finally {
        _startingShare = false;
        if (mounted) setState(() {});
      }
    } else {
      // Unpublish and stop the screen-share track
      try {
        final pubs = room.localParticipant?.videoTrackPublications ?? const [];
        for (final pub in pubs) {
          if (pub.source == TrackSource.screenShareVideo) {
            final dynLocal = room.localParticipant as dynamic;
            try {
              await dynLocal.unpublishTrack?.call(pub.track, stopOnUnpublish: true);
            } catch (_) {
              try {
                await dynLocal.unpublishTrack?.call(pub.track);
              } catch (_) {}
              try {
                await (pub.track as dynamic).stop?.call();
              } catch (_) {}
            }
          }
        }
      } catch (_) {}
      try {
        await FlutterBackground.disableBackgroundExecution();
      } catch (_) {}
      _ssOn = false;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Screen sharing stopped')));
        setState(() {});
      }
    }
  }

  // ------------ Actions ------------

  Future<void> _toggleMic() async {
    if (_room == null) return;
    _micOn = !_micOn;
    await _applyMediaState();
    if (mounted) setState(() {});
  }

  Future<void> _toggleCamera() async {
    if (_room == null) return;
    _camOn = !_camOn;
    await _applyMediaState();
    _activeCamTrack = _camOn ? _firstLocalCamTrack() : null;
    if (_camOn) _previewKey = UniqueKey();
    if (mounted) setState(() {});
  }

  Future<void> _togglePause() async {
    if (_room == null) return;
    _paused = !_paused;
    if (_paused) {
      _micOn = false;
      _camOn = false;
      await _applyMediaState();
      _activeCamTrack = null;
      if (_ssOn) {
        await _setScreenShareEnabled(false);
      }
    } else {
      _micOn = true;
      _camOn = true;
      await _applyMediaState();
      _activeCamTrack = _firstLocalCamTrack();
      _previewKey = UniqueKey();
    }
    if (mounted) setState(() {});
  }

  Future<void> _flipCamera() async {
    final local = _room?.localParticipant;
    if (local == null || _flipping) return;

    if (!_camOn) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Turn camera ON to flip')));
      }
      return;
    }

    _flipping = true;
    final nextPos =
    _camPos == CameraPosition.front ? CameraPosition.back : CameraPosition.front;

    // Detach preview
    _activeCamTrack = null;
    _previewKey = UniqueKey();
    if (mounted) setState(() {});
    await Future.delayed(const Duration(milliseconds: 80));

    // current local cam track
    final LocalVideoTrack? oldTrack = _firstLocalCamTrack();

    // Unpublish/stop current
    try {
      final dynLocal = local as dynamic;
      if (oldTrack != null && dynLocal.unpublishTrack != null) {
        try {
          await dynLocal.unpublishTrack(oldTrack, stopOnUnpublish: true);
        } catch (_) {
          await dynLocal.unpublishTrack(oldTrack);
          try {
            await (oldTrack as dynamic).stop?.call();
          } catch (_) {}
        }
      } else {
        await local.setCameraEnabled(false);
        try {
          await (oldTrack as dynamic).stop?.call();
        } catch (_) {}
      }
    } catch (_) {
      try {
        await local.setCameraEnabled(false);
      } catch (_) {}
    }

    await Future.delayed(const Duration(milliseconds: 80));

    // New track for target lens
    LocalVideoTrack newTrack;
    try {
      newTrack = await LocalVideoTrack.createCameraTrack(
        CameraCaptureOptions(cameraPosition: nextPos),
      );
    } catch (e) {
      _flipping = false;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not open camera: $e')));
      }
      return;
    }

    // Publish; fallback to setCameraEnabled
    bool published = false;
    bool usedFallback = false;
    try {
      await local.publishVideoTrack(newTrack);
      published = true;
    } catch (_) {
      try {
        await local.setCameraEnabled(
          true,
          cameraCaptureOptions: CameraCaptureOptions(cameraPosition: nextPos),
        );
        try {
          await (newTrack as dynamic).stop?.call();
        } catch (_) {}
        published = true;
        usedFallback = true;
      } catch (e) {
        try {
          await (newTrack as dynamic).stop?.call();
        } catch (_) {}
        _flipping = false;
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Flip failed: $e')));
        }
        return;
      }
    }

    if (published) {
      _camPos = nextPos;
      _camOn = true;

      if (usedFallback) {
        await Future.delayed(const Duration(milliseconds: 80));
        _activeCamTrack = _firstLocalCamTrack();
      } else {
        _activeCamTrack = newTrack;
      }

      _previewKey = UniqueKey();
      if (mounted) setState(() {});
    }

    _flipping = false;
  }

  Future<void> _shareLink() async {
    if (_liveId == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Start a live first')));
      return;
    }
    final link = 'livenix://live/$_liveId';
    await Clipboard.setData(ClipboardData(text: link));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Link copied: $link')));
    }
  }

  Future<void> _sendComment() async {
    final txt = _chatCtrl.text.trim();
    if (txt.isEmpty || _liveId == null) return;
    final supa = Supabase.instance.client;
    final uid = supa.auth.currentUser?.id;
    if (uid == null) return;

    try {
      await supa.from('live_comments').insert({
        'live_id': _liveId!,
        'user_id': uid,
        'text': txt,
      });
      _chatCtrl.clear();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Send failed: $e')));
      }
    }
  }

  // ------------ Title edit ------------

  Future<void> _editTitle(BuildContext context) async {
    final newTitle = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final ctrl = TextEditingController(text: _title.text);
        return AlertDialog(
          title: const Text('Edit title'),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => Navigator.pop(ctx, ctrl.text.trim()),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
          ],
        );
      },
    );
    if (newTitle != null) {
      setState(() => _title.text = newTitle);
      await _updateTitleOnServer(); // no-op if not live
    }
  }

  // ------------ UI ------------

  @override
  Widget build(BuildContext context) {
    final liveActive = _liveId != null;
    final trackForPreview = _activeCamTrack ?? _firstLocalCamTrack();

    return WillPopScope(
      onWillPop: _confirmLeaveIfLiveActive,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            children: [
              // Preview (fills screen)
              Positioned.fill(
                child: (liveActive && _room != null && trackForPreview != null && !_paused)
                    ? VideoTrackRenderer(
                  trackForPreview,
                  key: _previewKey,
                  mirrorMode: VideoViewMirrorMode.off,
                )
                    : const _PreviewPlaceholder(),
              ),

              // Top gradient + live badge + title + edit button
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 30, 12, 8),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x90000000), Color(0x10000000), Colors.transparent],
                    ),
                  ),
                  child: Row(
                    children: [
                      _Badge(text: 'LIVE', on: liveActive && !_paused),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onLongPress: () => _editTitle(context),
                          child: Text(
                            _title.text.isEmpty ? 'Untitled Live' : _title.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Edit title',
                        icon: const Icon(Icons.edit, size: 18, color: Colors.white70),
                        onPressed: () => _editTitle(context),
                      ),
                    ],
                  ),
                ),
              ),

              // Hover controls (right side)
              Positioned(
                top: 100,
                right: 12,
                child: _HoverRail(
                  children: [
                    _HoverBtn(
                      icon: _micOn ? Icons.mic : Icons.mic_off,
                      tooltip: _micOn ? 'Mic On' : 'Mic Off',
                      onTap: (liveActive && _room != null) ? _toggleMic : null,
                    ),
                    _HoverBtn(
                      icon: _camOn ? Icons.videocam : Icons.videocam_off,
                      tooltip: _camOn ? 'Camera On' : 'Camera Off',
                      onTap: (liveActive && _room != null) ? _toggleCamera : null,
                    ),
                    _HoverBtn(
                      icon: Icons.cameraswitch,
                      tooltip: 'Flip camera',
                      onTap: (liveActive && _room != null && !_flipping) ? _flipCamera : null,
                    ),
                    _HoverBtn(
                      icon: _paused ? Icons.play_arrow : Icons.pause,
                      tooltip: _paused ? 'Resume Stream' : 'Pause Stream',
                      onTap: (liveActive && _room != null) ? _togglePause : null,
                    ),
                    _HoverBtn(
                      icon: _ssOn ? Icons.stop_screen_share : Icons.screen_share,
                      tooltip: _ssOn ? 'Stop screen share' : 'Share screen',
                      onTap: (liveActive && _room != null && !_startingShare)
                          ? () => _setScreenShareEnabled(!_ssOn)
                          : null,
                    ),
                    _HoverBtn(
                      icon: Icons.share,
                      tooltip: 'Share link',
                      onTap: liveActive ? _shareLink : null,
                    ),
                    _HoverBtn(
                      icon: Icons.settings,
                      tooltip: 'Settings',
                      onTap: _openAdvancedSettings,
                    ),
                  ],
                ),
              ),

              // Last-5 comments overlay (bottom-left)
              if (liveActive)
                Positioned(
                  left: 8,
                  bottom: 16 + 56 + 8, // above input row & End button
                  child: _CommentsOverlay(stream: _commentsStream(_liveId!)),
                ),

              // Input row (docked)
              if (liveActive)
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 8,
                  child: _InputRow(
                    controller: _chatCtrl,
                    onSend: _sendComment,
                  ),
                ),

              // End button – pinned ABOVE the input
              Positioned(
                right: 16,
                bottom: 16 + 56 + 8,
                child: _EndButton(
                  busy: _ending,
                  onPressed: (_ending || !liveActive) ? null : _endLive,
                ),
              ),

              // Start CTA when not live
              if (!liveActive)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 24,
                  child: FilledButton.icon(
                    onPressed: (_starting || _isConnecting) ? null : _startLive,
                    icon: const Icon(Icons.play_arrow),
                    style: FilledButton.styleFrom(padding: const EdgeInsets.all(18)),
                    label: Text(_starting ? 'Starting…' : 'Start Live'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> _confirmLeaveIfLiveActive() async {
    if (_liveId == null) return true;
    final shouldEnd = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('End live?'),
        content: const Text('You’re currently live. End the stream before leaving?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Stay')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('End & Leave'),
          ),
        ],
      ),
    );
    if (shouldEnd == true) {
      await _endLive();
      return true;
    }
    return false;
  }

  void _openAdvancedSettings() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (_) => const _BottomSheetPlaceholder(title: 'Advanced Settings'),
    );
  }
}

// ---------- Stateless UI bits ----------

class _PreviewPlaceholder extends StatelessWidget {
  const _PreviewPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: const Text(
        'Camera preview',
        style: TextStyle(color: Colors.white54),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.on});
  final String text;
  final bool on;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient:
        LinearGradient(colors: on ? [Colors.pink, Colors.orange] : [Colors.grey, Colors.grey]),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
      ),
    );
  }
}

class _HoverRail extends StatelessWidget {
  const _HoverRail({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black38,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white24),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: children
                .map((w) => Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: w))
                .toList(),
          ),
        ),
      ),
    );
  }
}

class _HoverBtn extends StatelessWidget {
  const _HoverBtn({required this.icon, this.onTap, this.tooltip});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final btn = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Ink(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: onTap == null ? Colors.white12 : Colors.white24,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white24),
        ),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

class _EndButton extends StatelessWidget {
  const _EndButton({required this.busy, required this.onPressed});
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.red,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        ),
        onPressed: onPressed,
        icon: const Icon(Icons.logout_rounded, size: 18),
        label: Text(busy ? 'Ending…' : 'End'),
      ),
    );
  }
}

class _BottomSheetPlaceholder extends StatelessWidget {
  const _BottomSheetPlaceholder({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            const Text('This is a demo placeholder. Add your settings here.'),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          ],
        ),
      ),
    );
  }
}

// ---------- Comments overlay + input ----------

class _CommentsOverlay extends StatelessWidget {
  const _CommentsOverlay({required this.stream});
  final Stream<List<Map<String, dynamic>>> stream;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340, maxHeight: 220),
      child: StreamBuilder<List<Map<String, dynamic>>>(
        stream: stream,
        builder: (context, snap) {
          final all = (snap.data ?? const []);
          final last5 = all.length <= 5 ? all : all.sublist(all.length - 5);
          if (last5.isEmpty) {
            return const SizedBox.shrink();
          }
          return DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black38,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white24),
            ),
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              shrinkWrap: true,
              itemCount: last5.length,
              itemBuilder: (context, i) {
                final c = last5[i];
                final text = (c['text'] as String?) ?? '';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    text,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _InputRow extends StatelessWidget {
  const _InputRow({required this.controller, required this.onSend});
  final TextEditingController controller;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 3,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Say something nice…',
                hintStyle: const TextStyle(color: Colors.white70),
                filled: true,
                fillColor: Colors.black45,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: const BorderSide(color: Colors.white24),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: const BorderSide(color: Colors.white24),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: const BorderSide(color: Colors.white54),
                ),
              ),
              onSubmitted: (_) => onSend(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: onSend,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black87,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
            ),
            child: const Text('Send'),
          ),
        ],
      ),
    );
  }
}
