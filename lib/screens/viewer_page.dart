// lib/screens/viewer_page.dart
// Fullscreen viewer with hover controls + last-5 comment overlay

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ViewerPage extends StatefulWidget {
  final String liveId;
  final String title;

  const ViewerPage({super.key, required this.liveId, required this.title});

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  final _msg = TextEditingController();

  Room? _room;
  EventsListener<RoomEvent>? _roomListener;
  VoidCallback? _roomNotifyCb;

  RemoteParticipant? _host;

  // Separate tracks (camera & screen)
  RemoteVideoTrack? _cameraTrack;
  RemoteVideoTrack? _screenTrack;
  String? _cameraTrackSid;
  String? _screenTrackSid;

  String _selectedSource = 'camera'; // 'camera' | 'screen'
  Key _viewKey = UniqueKey();

  bool _audioMuted = false;
  bool _videoPaused = false;

  // last 5 comments buffer for overlay
  final List<String> _lastFive = <String>[];

  // live status stream (for the LIVE badge & auto-exit)
  late final Stream<Map<String, dynamic>?> _status$;
  StreamSubscription<Map<String, dynamic>?>? _statusSub;

  @override
  void initState() {
    super.initState();
    _status$ = _liveStatusStream();
    _watchLiveEnd();
    _connectViewer();
  }

  @override
  void dispose() {
    _statusSub?.cancel();
    _roomListener?.dispose();
    _msg.dispose();
    if (_room != null && _roomNotifyCb != null) {
      try {
        _room!.removeListener(_roomNotifyCb!);
      } catch (_) {}
    }
    _room?.disconnect();
    super.dispose();
  }

  // ---------- LiveKit connect ----------

  Future<void> _connectViewer() async {
    try {
      final resp = await Supabase.instance.client.functions
          .invoke('livekit-token', body: {'role': 'viewer', 'room': widget.liveId});
      final data = (resp.data as Map).cast<String, dynamic>();
      final wsUrl = data['wsUrl'] as String?;
      final token = data['token'] as String?;
      if (wsUrl == null || token == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not get viewer token')),
          );
        }
        return;
      }

      final room = Room(
        roomOptions: const RoomOptions(adaptiveStream: true),
        connectOptions: const ConnectOptions(autoSubscribe: true),
      );

      _roomNotifyCb = () => mounted ? setState(() {}) : null;
      room.addListener(_roomNotifyCb!);

      final l = room.createListener();
      _wireRoomEvents(l);
      _roomListener = l;

      await room.connect(wsUrl, token);
      if (!mounted) {
        await room.disconnect();
        return;
      }
      setState(() => _room = room);

      try {
        await room.startAudio();
        await Hardware.instance.setSpeakerphoneOn(true);
      } catch (_) {}

      if (room.remoteParticipants.isNotEmpty) {
        final p = _chooseHost(room);
        _host ??= p;
        if (p != null) _pickInitialTracks(p);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not join stream: $e')),
        );
      }
    }
  }

  RemoteParticipant? _chooseHost(Room room) {
    return room.remoteParticipants.values.isNotEmpty
        ? room.remoteParticipants.values.first
        : null;
  }

  void _wireRoomEvents(EventsListener<RoomEvent> l) {
    l.on<ParticipantConnectedEvent>((e) {
      _host ??= e.participant;
      _pickInitialTracks(e.participant);
    });

    l.on<ParticipantDisconnectedEvent>((e) {
      if (_host?.sid == e.participant.sid) {
        setState(() {
          _host = null;
          _cameraTrack = null;
          _screenTrack = null;
          _cameraTrackSid = null;
          _screenTrackSid = null;
          _viewKey = UniqueKey();
        });
        final next = _chooseHost(_room!);
        if (next != null) {
          _host = next;
          _pickInitialTracks(next);
        }
      }
    });

    l.on<TrackSubscribedEvent>((e) {
      if (e.participant.sid != _host?.sid) return;
      if (e.track is RemoteVideoTrack) {
        if (e.publication.source == TrackSource.camera) {
          setState(() {
            _cameraTrack = e.track as RemoteVideoTrack;
            _cameraTrackSid = e.publication.sid ?? _cameraTrack!.sid;
            if (_selectedSource == 'camera') _viewKey = UniqueKey();
          });
        } else if (e.publication.source == TrackSource.screenShareVideo) {
          setState(() {
            _screenTrack = e.track as RemoteVideoTrack;
            _screenTrackSid = e.publication.sid ?? _screenTrack!.sid;
            if (_selectedSource == 'screen') _viewKey = UniqueKey();
          });
        }
      }
    });

    l.on<TrackUnsubscribedEvent>((e) {
      if (e.participant.sid != _host?.sid) return;
      if (e.track is RemoteVideoTrack) {
        if (_cameraTrackSid == e.publication.sid || _cameraTrackSid == e.track.sid) {
          setState(() {
            _cameraTrack = null;
            _cameraTrackSid = null;
            if (_selectedSource == 'camera') _viewKey = UniqueKey();
          });
        }
        if (_screenTrackSid == e.publication.sid || _screenTrackSid == e.track.sid) {
          setState(() {
            _screenTrack = null;
            _screenTrackSid = null;
            if (_selectedSource == 'screen') _viewKey = UniqueKey();
          });
        }
      }
    });
  }

  void _pickInitialTracks(RemoteParticipant p) {
    for (final pub in p.videoTrackPublications) {
      final t = pub.track;
      if (t is RemoteVideoTrack) {
        if (pub.source == TrackSource.camera) {
          _cameraTrack = t;
          _cameraTrackSid = pub.sid ?? t.sid;
        } else if (pub.source == TrackSource.screenShareVideo) {
          _screenTrack = t;
          _screenTrackSid = pub.sid ?? t.sid;
        }
      }
    }
    _viewKey = UniqueKey();
    if (mounted) setState(() {});
  }

  // ---------- Supabase streams ----------

  Stream<List<Map<String, dynamic>>> _commentsStream() {
    final supa = Supabase.instance.client;
    return supa
        .from('live_comments')
        .stream(primaryKey: ['id'])
        .eq('live_id', widget.liveId)
        .order('created_at', ascending: true)
        .map((rows) => rows.cast<Map<String, dynamic>>());
  }

  Stream<Map<String, dynamic>?> _liveStatusStream() {
    final supa = Supabase.instance.client;
    return supa
        .from('live_sessions')
        .stream(primaryKey: ['id'])
        .eq('id', widget.liveId)
        .map((rows) => rows.isEmpty ? null : rows.first);
  }

  void _watchLiveEnd() {
    _statusSub = _status$.listen((row) async {
      final status = (row?['status'] as String?) ?? 'ended';
      if (status == 'ended') {
        try {
          await _room?.disconnect();
        } catch (_) {}
        if (!mounted) return;
        if (Navigator.canPop(context)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Live ended')),
          );
          Navigator.pop(context);
        }
      }
    });
  }

  // ---------- helpers ----------

  Future<void> _compatSetSubscribed(RemoteTrackPublication pub, bool sub) async {
    final dyn = pub as dynamic;
    try {
      await dyn.setSubscribed?.call(sub);
      return;
    } catch (_) {}
    try {
      if (sub) {
        await dyn.subscribe?.call();
      } else {
        await dyn.unsubscribe?.call();
      }
    } catch (_) {}
  }

  Future<void> _setAllRemoteAudioSubscribed(bool sub) async {
    final r = _room;
    if (r == null) return;
    for (final p in r.remoteParticipants.values) {
      for (final pub in p.audioTrackPublications) {
        await _compatSetSubscribed(pub, sub);
      }
    }
  }

  Future<void> _setAllRemoteVideoSubscribed(bool sub) async {
    final r = _room;
    if (r == null) return;
    for (final p in r.remoteParticipants.values) {
      for (final pub in p.videoTrackPublications) {
        await _compatSetSubscribed(pub, sub);
      }
    }
  }

  Future<void> _sendComment() async {
    final txt = _msg.text.trim();
    if (txt.isEmpty) return;
    final supa = Supabase.instance.client;
    final uid = supa.auth.currentUser?.id;
    if (uid == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please sign in to chat')),
        );
      }
      return;
    }

    try {
      await supa.from('live_comments').insert({
        'live_id': widget.liveId,
        'user_id': uid,
        'text': txt,
      });
      _msg.clear();
    } on PostgrestException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    final selectedTrack =
    _selectedSource == 'screen' ? _screenTrack : _cameraTrack;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Stack(
          children: [
            // Video fills the screen
            Positioned.fill(
              child: (_room == null)
                  ? const _PreviewPlaceholder(label: 'Connecting…')
                  : (selectedTrack != null
                  ? VideoTrackRenderer(
                selectedTrack,
                key: _viewKey,
                mirrorMode: VideoViewMirrorMode.off,
              )
                  : const _PreviewPlaceholder(label: 'Waiting for host…')),
            ),

            // Top gradient header with LIVE badge & title
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: StreamBuilder<Map<String, dynamic>?>(
                stream: _status$,
                builder: (context, snap) {
                  final status = (snap.data?['status'] as String?) ?? 'ended';
                  final isLive = status == 'ongoing';
                  return Container(
                    padding: const EdgeInsets.fromLTRB(12, 30, 12, 8),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x90000000),
                          Color(0x10000000),
                          Colors.transparent
                        ],
                      ),
                    ),
                    child: Row(
                      children: [
                        _Badge(text: 'LIVE', on: isLive),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            widget.title.isEmpty ? 'Live' : widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Share pill
                        GestureDetector(
                          onTap: () async {
                            final link = 'livenix://live/${widget.liveId}';
                            await Clipboard.setData(ClipboardData(text: link));
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Link copied: $link')),
                              );
                            }
                          },
                          child: const _ChipPill(icon: Icons.share, label: 'Share'),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),

            // Hover control rail (right side)
            Positioned(
              top: 100,
              right: 12,
              child: _HoverRail(
                children: [
                  // Mute / Unmute
                  _HoverBtn(
                    icon: _audioMuted ? Icons.volume_off : Icons.volume_up,
                    tooltip: _audioMuted ? 'Unmute' : 'Mute',
                    onTap: _room == null
                        ? null
                        : () async {
                      _audioMuted = !_audioMuted;
                      await _setAllRemoteAudioSubscribed(!_audioMuted);
                      if (mounted) setState(() {});
                    },
                  ),
                  // Pause / Resume video
                  _HoverBtn(
                    icon: _videoPaused ? Icons.play_arrow : Icons.pause,
                    tooltip: _videoPaused ? 'Resume video' : 'Pause video',
                    onTap: _room == null
                        ? null
                        : () async {
                      _videoPaused = !_videoPaused;
                      await _setAllRemoteVideoSubscribed(!_videoPaused);
                      if (mounted) setState(() {});
                    },
                  ),
                  // Toggle camera/screen when both exist
                  _HoverBtn(
                    icon: Icons.switch_video,
                    tooltip: 'Switch source',
                    onTap: (_cameraTrack != null && _screenTrack != null)
                        ? () {
                      setState(() {
                        _selectedSource =
                        _selectedSource == 'camera' ? 'screen' : 'camera';
                        _viewKey = UniqueKey();
                      });
                    }
                        : null,
                  ),
                ],
              ),
            ),

            // Last-5 comments overlay (bottom-left)
            Positioned(
              left: 8,
              right: 160, // keep clear of input and gestures on the right
              bottom: 90,
              child: _LastFiveOverlay(
                stream: _commentsStream(),
                onNew: (txt) {
                  // keep a small rolling buffer (render handled by widget below)
                  _lastFive.add(txt);
                  while (_lastFive.length > 5) {
                    _lastFive.removeAt(0);
                  }
                },
              ),
            ),

            // Input row (docked at bottom)
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: _InputRow(
                controller: _msg,
                onSend: _sendComment,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------- Small UI widgets (shared look with broadcaster) ----------

class _PreviewPlaceholder extends StatelessWidget {
  const _PreviewPlaceholder({this.label = 'Camera preview'});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: Text(
        label,
        style: const TextStyle(color: Colors.white54),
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
        gradient: LinearGradient(
          colors: on ? [Colors.pink, Colors.orange] : [Colors.grey, Colors.grey],
        ),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          text,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}

class _ChipPill extends StatelessWidget {
  const _ChipPill({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white10,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white24),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: Colors.white),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(color: Colors.white)),
          ],
        ),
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
                .map((w) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: w,
            ))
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
                contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
              padding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            child: const Text('Send'),
          ),
        ],
      ),
    );
  }
}

// Shows the last 5 comments (glassy chips), updates in place
class _LastFiveOverlay extends StatefulWidget {
  const _LastFiveOverlay({required this.stream, required this.onNew});
  final Stream<List<Map<String, dynamic>>> stream;
  final void Function(String text) onNew;

  @override
  State<_LastFiveOverlay> createState() => _LastFiveOverlayState();
}

class _LastFiveOverlayState extends State<_LastFiveOverlay> {
  List<String> _items = const [];

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: widget.stream,
      builder: (context, snap) {
        final comments = snap.data ?? const [];
        if (comments.isNotEmpty) {
          final lastTxt = (comments.last['text'] as String?) ?? '';
          if (lastTxt.isNotEmpty &&
              (_items.isEmpty || _items.last != lastTxt)) {
            // roll buffer
            final next = [..._items, lastTxt];
            while (next.length > 5) next.removeAt(0);
            _items = next;
            widget.onNew(lastTxt);
          }
        }

        if (_items.isEmpty) return const SizedBox.shrink();

        return IgnorePointer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: _items
                .asMap()
                .entries
                .map(
                  (e) => Padding(
                key: ValueKey(e.key),
                padding: const EdgeInsets.only(bottom: 6),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black38,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    child: Text(
                      e.value,
                      style: const TextStyle(
                          color: Colors.white, fontSize: 13),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            )
                .toList()
                .reversed
                .toList(),
          ),
        );
      },
    );
  }
}
