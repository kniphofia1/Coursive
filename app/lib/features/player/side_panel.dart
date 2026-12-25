import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import 'lecture_player.dart';
import 'outline_tab.dart';
import '../plugins/plugin_views.dart';
import '../../l10n/l10n.dart';

import 'player_materials.dart';
import 'player_notes.dart';
import 'player_transcript.dart';

/// Outline / transcript / materials / notes (and the assistant) beside or
/// below the video.
class PlayerSidePanel extends StatefulWidget {
  const PlayerSidePanel({
    super.key,
    required this.ctl,
    this.onAsk,
    this.assistant,
    this.noteEditorKey,
  });
  final LecturePlayer ctl;
  final Key? noteEditorKey;

  /// Embedded assistant shown as the last tab.
  final Widget? assistant;

  /// Hands a prompt to the assistant.
  final ValueChanged<String>? onAsk;

  @override
  State<PlayerSidePanel> createState() => _PlayerSidePanelState();
}

class _PlayerSidePanelState extends State<PlayerSidePanel>
    with SingleTickerProviderStateMixin {
  static const _names = [
    'outline',
    'transcript',
    'materials',
    'notes',
    'assistant',
  ];
  late final _tabs = TabController(
    length: widget.assistant == null ? 4 : 5,
    vsync: this,
  );

  @override
  void initState() {
    super.initState();
    widget.ctl.panelTab.addListener(_onRequest);
    // A tab asked for while the panel was hidden (collapsed, fullscreen).
    if (widget.ctl.panelTab.value != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => mounted ? _onRequest() : null,
      );
    }
  }

  void _onRequest() {
    if (widget.ctl.panelTab.value == null) return;
    final i = _names.indexOf(widget.ctl.panelTab.value ?? '');
    if (i >= 0 && i < _tabs.length) _tabs.animateTo(i);
    widget.ctl.panelTab.value = null;
  }

  void _ask(String text) {
    if (widget.assistant != null) _tabs.animateTo(4);
    widget.onAsk?.call(text);
  }

  @override
  void dispose() {
    widget.ctl.panelTab.removeListener(_onRequest);
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctl = widget.ctl;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    String count(String label, int n) => n == 0 ? label : '$label $n';
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.sm,
              Space.xs,
              Space.xs,
              Space.xs,
            ),
            child: Row(
              children: [
                Expanded(
                  child: TabBar(
                    controller: _tabs,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    dividerColor: Colors.transparent,
                    indicatorSize: TabBarIndicatorSize.tab,
                    indicator: BoxDecoration(
                      color: cs.secondaryContainer,
                      borderRadius: BorderRadius.circular(Corners.full),
                    ),
                    indicatorPadding: const EdgeInsets.symmetric(vertical: 6),
                    labelColor: cs.onSecondaryContainer,
                    unselectedLabelColor: cs.onSurfaceVariant,
                    labelStyle: tt.labelLarge,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                    splashBorderRadius: BorderRadius.circular(Corners.full),
                    overlayColor: WidgetStateProperty.resolveWith(
                      (s) => s.contains(WidgetState.hovered)
                          ? cs.onSurface.withValues(alpha: 0.06)
                          : null,
                    ),
                    tabs: [
                      Tab(
                        text: count(l10n.commonOutline, ctl.chapters.length),
                        height: 44,
                      ),
                      Tab(text: l10n.commonTranscript, height: 44),
                      Tab(
                        text: count(
                          l10n.panelMaterials,
                          ctl.slides.length + ctl.courseware.length,
                        ),
                        height: 44,
                      ),
                      Tab(
                        text: count(
                          l10n.commonNotes,
                          ctl.notes.length + ctl.bookmarks.length,
                        ),
                        height: 44,
                      ),
                      if (widget.assistant != null)
                        Tab(text: l10n.commonAssistant, height: 44),
                    ],
                  ),
                ),
                PluginMenuButton(
                  surface: 'lecture.menu',
                  context_: {
                    'lecture_id': ctl.lectureId,
                    if ((ctl.lecture?.courseId ?? '').isNotEmpty)
                      'course_id': ctl.lecture!.courseId,
                    't': ctl.position.value.inSeconds,
                  },
                ),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                OutlineTab(ctl: ctl),
                PlayerTranscriptTab(
                  ctl: ctl,
                  onAsk: widget.onAsk == null ? null : _ask,
                ),
                PlayerMaterialsTab(ctl: ctl),
                PlayerNotesTab(
                  ctl: ctl,
                  noteEditorKey: widget.noteEditorKey,
                  onAsk: widget.onAsk == null ? null : _ask,
                ),
                ?widget.assistant,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- materials

/// Platform slides and user-uploaded courseware under one tab.
