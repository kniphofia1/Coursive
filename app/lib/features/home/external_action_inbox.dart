import '../../core/api.dart' show errorText;
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../l10n/app_localizations.dart';
import '../library/canvas_navigation.dart';
import '../study_canvas/canvas_toolbar_layout.dart';
import '../../widgets/states.dart';

/// Surfaces pending requests even when the app started without a canvas.
class ExternalActionInbox with WidgetsBindingObserver {
  ExternalActionInbox(
    this.app,
    this.context, {
    this.navigate = openCanvasSummary,
  }) {
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_onRouteActivity);
    _events = app.events.listen((event) {
      final data = event['data'];
      if (event['type'] == 'desk_action') unawaited(refresh());
      if (event['type'] == 'desk_receipt' && data is Map && data['receipt_id'] is String) {
        _offerScheduleUndo(data['receipt_id'] as String, task: true);
      }
      if (event['type'] == 'desk_restore_canvas' && data is Map) {
        final action = data['request_id'];
        final route = _topRoute();
        if (action is String && route?.settings.name == '/desk-action/$action') {
          // Return through the canvas's normal save-on-back handler.
          unawaited(route!.navigator!.maybePop());
        }
      }
    });
    app.addListener(_connectionChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _attachSecondaryAnimation();
      _connectionChanged();
    });
  }

  final Future<void> Function(BuildContext, Map) navigate;
  String? _opening;
  final AppState app;
  final BuildContext context;
  late final StreamSubscription<Map<String, dynamic>> _events;
  bool _closed = false, _connected = false, _loading = false, _again = false;
  String? _shown;
  Map? _activeRequest;
  bool _collapsed = false;
  bool _trusted = false;
  OverlayEntry? _bannerEntry;
  OverlayEntry? _scheduleEntry;
  Route<dynamic>? _lastTopRoute;
  bool _hiddenByPopup = false;
  bool _syncScheduled = false;
  Animation<double>? _secondaryAnimation;
  bool _deciding = false;
  Timer? _undoExpiry;

  String _requestKey(Map r) => '${r['request_id']}/${r['challenge'] ?? ''}';

  void _attachSecondaryAnimation() {
    if (_closed || !context.mounted) return;
    final anim = ModalRoute.of(context)?.secondaryAnimation;
    if (anim != null && !identical(anim, _secondaryAnimation)) {
      _secondaryAnimation?.removeListener(_onRouteActivity);
      _secondaryAnimation = anim;
      anim.addListener(_onRouteActivity);
    }
  }

  OverlayState? _overlay() {
    if (_closed || !context.mounted) return null;
    return Overlay.maybeOf(context, rootOverlay: true) ??
        Overlay.maybeOf(context);
  }

  Route<dynamic>? _topRoute() {
    if (_closed || !context.mounted) return null;
    final nav =
        Navigator.maybeOf(context, rootNavigator: true) ??
        Navigator.maybeOf(context);
    Route<dynamic>? top;
    nav?.popUntil((route) {
      top = route;
      return true;
    });
    return top;
  }

  void _onRouteActivity() {
    if (_closed || !context.mounted) return;
    if (_bannerEntry == null && _scheduleEntry == null) return;
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      _syncOverlayOrder();
    });
  }

  // Track only inserted entries. A receipt can replace one before the first
  // frame, when it already belongs to the overlay but is still unmounted.
  bool _insertEntry(OverlayEntry entry) {
    final overlay = _overlay();
    if (overlay == null) {
      entry.dispose();
      return false;
    }
    final top = _topRoute();
    _lastTopRoute = top;
    final popupBarrier =
        (top is PopupRoute && top.overlayEntries.isNotEmpty)
            ? top.overlayEntries.first
            : null;
    _hiddenByPopup = top is PopupRoute;
    overlay.insert(entry, below: popupBarrier);
    return true;
  }

  void _syncOverlayOrder() {
    if (_closed || !context.mounted) return;
    final overlay = _overlay();
    if (overlay == null) return;
    final top = _topRoute();
    final isPopup = top is PopupRoute;
    if (identical(top, _lastTopRoute) && isPopup == _hiddenByPopup) return;
    _lastTopRoute = top;
    _hiddenByPopup = isPopup;
    final popupBarrier =
        (top is PopupRoute && top.overlayEntries.isNotEmpty)
            ? top.overlayEntries.first
            : null;
    for (final entry in [_bannerEntry, _scheduleEntry]) {
      if (entry == null) continue;
      entry.remove();
      overlay.insert(entry, below: popupBarrier);
    }
  }

  void _clearBanner() {
    _bannerEntry
      ?..remove()
      ..dispose();
    _bannerEntry = null;
    _activeRequest = null;
    _shown = null;
    _collapsed = false;
    _trusted = false;
  }

  void _clearScheduleBanner() {
    _undoExpiry?.cancel();
    _undoExpiry = null;
    _scheduleEntry
      ?..remove()
      ..dispose();
    _scheduleEntry = null;
  }

  void _connectionChanged() {
    if (!app.connected) {
      _connected = false;
      return;
    }
    if (!_connected) {
      _connected = true;
      unawaited(refresh());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    if (_closed || !app.connected || !context.mounted) return;
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    try {
      do {
        _again = false;
        final requests = await app.api.get('/api/desk-actions') as List;
        if (_closed || !context.mounted) return;
        final nav = requests
            .whereType<Map>()
            .where(
              (r) =>
                  r['approved'] == true &&
                  (r['action'] == 'create_canvas' ||
                      r['action'] == 'open_canvas'),
            )
            .firstOrNull;
        if (nav == null) {
          _opening = null;
        } else if (nav['request_id'] != _opening &&
            nav['canvas_id'] is String) {
          _opening = nav['request_id'];
          unawaited(
            navigate(context, {
              'id': nav['canvas_id'],
              'desk_request_id': nav['request_id'],
              'title': (nav['input'] as Map?)?['title'] ?? '',
            }).catchError((Object error) {
              _opening = null;
              _error(error);
            }),
          );
        }
        final reviews = requests
            .whereType<Map>()
            .where((r) => r['approved'] != true)
            .toList();
        if (_shown != null && !reviews.any((r) => _requestKey(r) == _shown)) {
          _clearBanner();
        }
        if (_shown == null && reviews.isNotEmpty) _show(reviews.first);
      } while (_again);
    } catch (error) {
      // Reconnect and the next action event retry the owner-only inbox.
      debugPrint('External action inbox unavailable: ${error.runtimeType}');
    } finally {
      _loading = false;
    }
  }

  void _show(Map request, {bool collapsed = false, bool trusted = false}) {
    _clearBanner();
    _attachSecondaryAnimation();
    final entry = OverlayEntry(builder: _buildActionOverlay);
    if (!_insertEntry(entry)) return;
    _bannerEntry = entry;
    _activeRequest = request;
    _shown = _requestKey(request);
    _collapsed = collapsed;
    _trusted = trusted;
  }

  Widget _buildActionOverlay(BuildContext overlayContext) {
    final request = _activeRequest;
    if (_closed || request == null || _hiddenByPopup || !context.mounted) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tt = theme.textTheme;
    final id = request['request_id'] as String;
    final cloud =
        request['challenge'] is String &&
        const {'provider', 'upload'}.contains(request['phase']);
    final canTrust =
        request['action'] == 'open_canvas' ||
        (request['action'] == 'create_canvas' &&
            request['input']?['open_in_app'] != false);

    void toggle() {
      _collapsed = !_collapsed;
      _bannerEntry?.markNeedsBuild();
    }

    return Positioned(
      top: _belowToolbar(overlayContext),
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Align(
            alignment: Alignment.topCenter,
            child: _collapsed
                ? Material(
                    key: const ValueKey('external-action-pill'),
                    color: cs.surfaceContainerLowest.withValues(alpha: 0.96),
                    elevation: 6,
                    shadowColor: cs.shadow.withValues(alpha: 0.14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                      side: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.65),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.notifications_active_outlined,
                            size: 16,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            l.bridgeSessions,
                            style: tt.labelLarge?.copyWith(color: cs.onSurface),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: toggle,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(l.commonView),
                          ),
                        ],
                      ),
                    ),
                  )
                : ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Material(
                      key: const ValueKey('external-action-card'),
                      color: cs.surfaceContainerLowest.withValues(alpha: 0.97),
                      elevation: 8,
                      shadowColor: cs.shadow.withValues(alpha: 0.15),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: cs.outlineVariant.withValues(alpha: 0.65),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 30,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    color: cs.primaryContainer.withValues(
                                      alpha: 0.75,
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    cloud
                                        ? Icons.cloud_upload_outlined
                                        : Icons.verified_user_outlined,
                                    size: 17,
                                    color: cs.onPrimaryContainer,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ExternalActionDetails(request: request),
                                      if (canTrust &&
                                          request['remember_canvas'] == true)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 4,
                                          ),
                                          child: Text(
                                            l.deskTrustRememberReview,
                                            style: tt.bodySmall?.copyWith(
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            if (canTrust)
                              Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () {
                                    _trusted = !_trusted;
                                    _bannerEntry?.markNeedsBuild();
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.surfaceContainerLow,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: Checkbox(
                                            value: _trusted,
                                            visualDensity:
                                                VisualDensity.compact,
                                            materialTapTargetSize:
                                                MaterialTapTargetSize
                                                    .shrinkWrap,
                                            onChanged: (value) {
                                              _trusted = value == true;
                                              _bannerEntry?.markNeedsBuild();
                                            },
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Tooltip(
                                            message: l.bridgeIdleHelp,
                                            child: Text(
                                              l.bridgeTrustCanvas,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: tt.bodySmall?.copyWith(
                                                color: cs.onSurface,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: Wrap(
                                alignment: WrapAlignment.end,
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  TextButton(
                                    onPressed: toggle,
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    child: Text(l.folderSyncLater),
                                  ),
                                  TextButton(
                                    onPressed: () => _decide(id, 'dismiss'),
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    child: Text(l.commonIgnore),
                                  ),
                                  FilledButton(
                                    onPressed: () => cloud
                                        ? _reviewCloud(request)
                                        : _decide(
                                            id,
                                            'accept',
                                            trust: _trusted,
                                          ),
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 8,
                                      ),
                                    ),
                                    child: Text(
                                      cloud
                                          ? l.bridgeCloudReview
                                          : l.bridgeConfirm,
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
          ),
        ),
      ),
    );
  }

  Future<void> _reviewCloud(Map request) async {
    final l = AppLocalizations.of(context);
    final provider = request['phase'] == 'provider';
    if (_deciding) return;
    _deciding = true;
    bool remember = false;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, update) => AlertDialog(
        title: Text(provider ? l.bridgeCloudProvider : l.bridgeCloudUpload),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(provider ? l.bridgeCloudHelp : l.bridgeUploadHelp),
            const SizedBox(height: 12),
            ExternalActionDetails(request: request),
            if (request['can_remember_cloud'] == true)
              CheckboxListTile(
                title: Text(l.deskRememberCloud),
                subtitle: Text('${request['preparation']?['course_id'] ?? ''}'),
                value: remember,
                onChanged: (v) => update(() => remember = v ?? false),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(provider ? l.bridgeCloudProvider : l.bridgeCloudUpload),
          ),
        ],
      )),
    );
    _deciding = false;
    if (_closed || !context.mounted || _shown != _requestKey(request)) return;
    await _decide(
      request['request_id'],
      yes == true ? 'consent' : 'dismiss',
      remember: remember,
      challenge: yes == true ? request['challenge'] : null,
    );
  }

  Future<void> _decide(
    String id,
    String action, {
    String? challenge,
    bool trust = false,
    bool remember = false,
  }) async {
    if (_deciding) return;
    _deciding = true;
    final shown = _shown;
    try {
      final result = await app.api.post(
        '/api/desk-actions/$id/$action',
        challenge != null
            ? {'challenge': challenge, if (remember) 'remember_course': true}
            : trust
            ? {'trust_canvas': true}
            : null,
      );
      if (_closed || !context.mounted) return;
      if (_shown == shown) _clearBanner();
      if (result case {'receipt': final Map receipt}) {
        if (receipt['undo_id'] case final String id) _offerScheduleUndo(id);
      }
      await refresh();
    } catch (error) {
      _error(error);
      await refresh();
    } finally {
      _deciding = false;
    }
  }

  double _belowToolbar(BuildContext context) => math.max(
    Theme.of(context).appBarTheme.toolbarHeight ?? kToolbarHeight,
    CanvasToolbarLayout.bottom(MediaQuery.sizeOf(context).width),
  );

  void _offerScheduleUndo(String id, {bool task = false}) {
    _clearScheduleBanner();
    late final OverlayEntry entry;

    // A tap can finish on the previous card before its replacement is drawn.
    bool dismissIfCurrent() {
      if (!identical(entry, _scheduleEntry)) return false;
      _clearScheduleBanner();
      return true;
    }

    entry = OverlayEntry(
      builder: (overlayContext) {
        if (_closed || _hiddenByPopup || !context.mounted) {
          return const SizedBox.shrink();
        }
        final l = AppLocalizations.of(context);
        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final tt = theme.textTheme;
        return Positioned(
          top: _belowToolbar(overlayContext),
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Material(
                    key: const ValueKey('external-action-undo-card'),
                    color: cs.surfaceContainerLowest.withValues(alpha: 0.97),
                    elevation: 6,
                    shadowColor: cs.shadow.withValues(alpha: 0.14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.65),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.event_available_outlined,
                            size: 18,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              task ? l.deskTaskFinished : l.bridgeScheduleAdded,
                              style: tt.bodyMedium?.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: dismissIfCurrent,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            child: Text(l.commonClose),
                          ),
                          FilledButton.tonal(
                            onPressed: () async {
                              if (!dismissIfCurrent()) return;
                              try {
                                final result = await app.api.post('/api/desk-actions/$id/undo');
                                if (context.mounted && result is Map) {
                                  final retained = result['retained'];
                                  final skipped = result['unreadable_count'];
                                  final details = [
                                    if (retained is List && retained.isNotEmpty) "${l.deskRetained} · ${retained.join(', ')}",
                                    if (skipped is int && skipped > 0) l.deskUnreadableReceipts(skipped),
                                  ];
                                  if (details.isNotEmpty) {
                                    showToast(context, details.join('\n'), kind: ToastKind.warning);
                                  }
                                }
                              } catch (error) {
                                _error(error);
                              }
                            },
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                            ),
                            child: Text(l.commonUndo),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    if (!_insertEntry(entry)) return;
    _scheduleEntry = entry;
    _undoExpiry = Timer(const Duration(seconds: 6), dismissIfCurrent);
  }

  void _error(Object error) {
    if (_closed || !context.mounted) return;
    showToast(context, errorText(error), kind: ToastKind.error);
  }

  void dispose() {
    _closed = true;
    _secondaryAnimation?.removeListener(_onRouteActivity);
    _secondaryAnimation = null;
    FocusManager.instance.removeListener(_onRouteActivity);
    _clearBanner();
    _clearScheduleBanner();
    app.removeListener(_connectionChanged);
    _events.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}

class ExternalActionDetails extends StatelessWidget {
  const ExternalActionDetails({super.key, required this.request});
  final Map request;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final input = request['input'] as Map;
    final name = request['action'];
    final upload = request['upload_destination'] as String?;
    final host = upload == null
        ? null
        : Uri.tryParse(upload)?.host.toLowerCase();
    final warnUpload =
        host != null && host != 'mineru.net' && !host.endsWith('.mineru.net');
    final label = switch (name) {
      'create_canvas' => l.bridgeCreate,
      'open_canvas' => l.bridgeOpen,
      'request_lecture_download' => l.bridgeDownload,
      'request_lecture_transcribe' => l.bridgeTranscriptOnly,
      'bind_canvas_course' => l.bridgeBindCourse,
      'propose_schedule' => l.bridgeSchedule,
      'request_material_prepare' => switch (input['action']) {
        'asr_full' => l.bridgeLocalFull,
        'asr_clip' => l.bridgeLocalClip,
        _ => l.bridgePrepare,
      },
      _ => '$name',
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 180),
      child: SingleChildScrollView(
        child: Text(
          [
            '${request['caller']} · $label',
            for (final k in [
              'title',
              'course_id',
              'canvas_id',
              'target_subdir',
              'path',
              'due_date',
              'due_time',
              'detail',
              'action',
              'kind',
              'lecture_id',
            ])
              if (input[k] != null && input[k] != '') '${input[k]}',
            if (input['range_ms'] case final List range)
              '${range.join('–')} ms',
            if (input['lecture_ids'] case final List ids) ids.join(' · '),
            if (input['kinds'] case final List kinds) kinds.join(' · '),
            if (request['preparation'] case final Map p) ...[
              '${p['size']} B · SHA-256 ${p['sha256']}',
              if (p['provider'] != null)
                '${p['provider']} · ${p['destination']}',
              ?upload,
              if (warnUpload) l.bridgeDifferentUploadHost,
            ],
            for (final path in input['paths'] as List? ?? []) '$path',
            for (final op in input['ops'] as List? ?? [])
              [
                op['op'],
                op['path'],
                if (op['to'] != null) '→ ${op['to']}',
              ].join(' '),
            if (name == 'create_canvas')
              input['open_in_app'] == false
                  ? l.bridgeCreateOnly
                  : l.bridgeAlsoOpen,
          ].join('\n'),
        ),
      ),
    );
  }
}
