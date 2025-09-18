import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../app_router.dart';

class LiveListPage extends StatefulWidget {
  const LiveListPage({super.key});

  @override
  State<LiveListPage> createState() => _LiveListPageState();
}

class _LiveListPageState extends State<LiveListPage> {
  Key _streamKey = UniqueKey();
  final _searchCtrl = TextEditingController();
  String _query = '';
  Timer? _debouncer;

  @override
  void dispose() {
    _debouncer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  // Realtime stream; filter client-side for search
  Stream<List<Map<String, dynamic>>> _liveStream() {
    final supa = Supabase.instance.client;

    return supa
        .from('live_sessions')
        .stream(primaryKey: ['id'])
        .eq('status', 'ongoing')
        .order('started_at', ascending: false)
        .limit(50)
        .map((rows) {
      final list = rows.cast<Map<String, dynamic>>();
      final q = _query.trim().toLowerCase();
      if (q.isEmpty) return list;
      return list.where((row) {
        final title = (row['title'] as String?)?.toLowerCase() ?? '';
        final id = (row['id'] as String?)?.toLowerCase() ?? '';
        return title.contains(q) || id.contains(q);
      }).toList();
    });
  }

  String _formatWhen(String? iso) {
    if (iso == null) return '';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  Future<void> _refresh() async {
    setState(() => _streamKey = UniqueKey()); // re-subscribe to stream
    await Future.delayed(const Duration(milliseconds: 250));
  }

  void _onSearchChanged(String v) {
    _debouncer?.cancel();
    _debouncer = Timer(const Duration(milliseconds: 250), () {
      setState(() {
        _query = v;
        _streamKey = UniqueKey(); // new subscription so mapper runs immediately
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Watch Lives'),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment(-0.8, -1),
            end: Alignment(0.8, 1),
            colors: [
              Color(0xFF1E1F2A),
              Color(0xFF101216),
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // Search + refresh row
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: _SearchField(
                        controller: _searchCtrl,
                        onChanged: _onSearchChanged,
                        hint: 'Search by title or ID…',
                        onClear: _query.isEmpty
                            ? null
                            : () {
                          _searchCtrl.clear();
                          _onSearchChanged('');
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    _RoundIconBtn(
                      icon: Icons.refresh,
                      tooltip: 'Refresh',
                      onTap: _refresh,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),

              // List
              Expanded(
                child: StreamBuilder<List<Map<String, dynamic>>>(
                  key: _streamKey,
                  stream: _liveStream(),
                  builder: (context, snap) {
                    if (snap.connectionState == ConnectionState.waiting &&
                        !snap.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snap.hasError) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            'Could not load lives.\n${snap.error}',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium
                                ?.copyWith(color: Colors.white70),
                          ),
                        ),
                      );
                    }

                    final lives = snap.data ?? const [];
                    if (lives.isEmpty) {
                      return RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView(
                          children: [
                            const SizedBox(height: 200),
                            Center(
                              child: Text(
                                _query.isEmpty
                                    ? 'No ongoing lives right now. Pull to refresh.'
                                    : 'No matches for “$_query”. Pull to refresh.',
                                style: theme.textTheme.bodyMedium
                                    ?.copyWith(color: Colors.white70),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        itemCount: lives.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final live = lives[i];
                          final rawTitle =
                              (live['title'] as String?)?.trim() ?? '';
                          final title =
                          rawTitle.isEmpty ? 'Live' : rawTitle;
                          final id = live['id'] as String? ?? '';
                          final when =
                          _formatWhen(live['started_at'] as String?);

                          return _LiveCard(
                            title: title,
                            subtitle: when.isEmpty ? 'ID: $id' : 'ID: $id • $when',
                            onOpen: () {
                              Navigator.pushNamed(
                                context,
                                AppRoute.viewer,
                                arguments:
                                ViewerArgs(liveId: id, title: title),
                              );
                            },
                            onCopy: () async {
                              final link = 'livenix://live/$id';
                              await Clipboard.setData(
                                  ClipboardData(text: link));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Link copied: $link')),
                                );
                              }
                            },
                          );
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ----------------- UI pieces -----------------

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.onChanged,
    required this.hint,
    this.onClear,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final String hint;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(14);
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      style: const TextStyle(color: Colors.white),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Colors.white54),
        prefixIcon: const Icon(Icons.search, color: Colors.white70),
        suffixIcon: onClear == null
            ? null
            : IconButton(
          tooltip: 'Clear',
          icon: const Icon(Icons.close, color: Colors.white70),
          onPressed: onClear,
        ),
        filled: true,
        fillColor: Colors.white.withOpacity(.08),
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: Colors.white.withOpacity(.12)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: Colors.white.withOpacity(.12)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: const BorderSide(color: Colors.white70),
        ),
      ),
    );
  }
}

class _RoundIconBtn extends StatelessWidget {
  const _RoundIconBtn({required this.icon, required this.tooltip, this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 28,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withOpacity(.12)),
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}

class _LiveCard extends StatelessWidget {
  const _LiveCard({
    required this.title,
    required this.subtitle,
    required this.onOpen,
    required this.onCopy,
  });

  final String title;
  final String subtitle;
  final VoidCallback onOpen;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(16);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onOpen,
        borderRadius: radius,
        child: Ink(
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(.06),
            borderRadius: radius,
            border: Border.all(color: Colors.white.withOpacity(.08)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Row(
              children: [
                // left: stylized thumbnail placeholder
                Container(
                  width: 66,
                  height: 44,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    gradient: const LinearGradient(
                      colors: [Color(0xFFFF4D6D), Color(0xFFFF6EA9)],
                    ),
                  ),
                  child: const Center(
                    child: Icon(Icons.live_tv, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 12),

                // middle: title + subtitle
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const _LivePill(),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(color: Colors.white70),
                      ),
                    ],
                  ),
                ),

                const SizedBox(width: 8),

                // right: copy button
                IconButton(
                  tooltip: 'Copy deep link',
                  onPressed: onCopy,
                  icon: const Icon(Icons.share, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LivePill extends StatelessWidget {
  const _LivePill();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.pink,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: Colors.pink.withOpacity(.35),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          'LIVE',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            letterSpacing: .5,
            fontSize: 11,
          ),
        ),
      ),
    );
  }
}
