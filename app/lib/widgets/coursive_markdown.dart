import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:val_latex_flutter/val_latex_flutter.dart';

import '../core/app_state.dart';
import '../core/daemon_service.dart';
import '../core/open_path.dart';
import '../core/study_reference.dart';
import '../core/markdown_time.dart';
export '../core/markdown_time.dart' show coursiveMarkdownBodyStart, prepareMarkdown;
import '../theme/tokens.dart';
import 'states.dart';
import 'ui_fabric/fabric_context.dart';
import 'ui_fabric/fabric_parser.dart';
import 'ui_fabric/fabric_registry.dart';
import 'timestamp_links.dart';
import '../l10n/l10n.dart';

const _evidenceScheme = 'coursive-evidence:';
const _highlightUrl = 'coursive-highlight:mark';

const _imageExts = {'.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp'};

/// Fragment IDs for headings in document order, including repeated headings.
class MarkdownHeadingIds {
  static final _punctuation = RegExp(r'[^\p{L}\p{M}\p{N}_\s-]', unicode: true);
  static final _whitespace = RegExp(r'\s');
  final _used = <String>{};

  String add(String title) {
    final base = title.trim().toLowerCase()
        .replaceAll(_punctuation, '')
        .replaceAll(_whitespace, '-');
    var id = base;
    for (var suffix = 1; !_used.add(id); suffix++) {
      id = '$base-$suffix';
    }
    return id;
  }
}

class _HeadingTarget extends StatelessWidget {
  const _HeadingTarget({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(header: true, child: child);
}

String? _headingText(RenderObject? object) {
  if (object is RenderParagraph) {
    return object.text.toPlainText(
      includeSemanticsLabels: false,
      includePlaceholders: false,
    );
  }
  String? text;
  object?.visitChildren((child) => text ??= _headingText(child));
  return text;
}

Widget _anchoredHeading(
  BuildContext context,
  int level,
  Widget content,
  HeadingStyle style,
) {
  final theme = GptMarkdownTheme.of(context);
  if (level == 1 && (style.showDivider ?? theme.autoAddDividerLineAfterH1)) {
    // Preserve the heading divider's selectable newline and space.
    content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        content,
        Text.rich(
          TextSpan(children: [
            const TextSpan(text: '\n ', style: TextStyle(fontSize: 0, height: 0)),
            WidgetSpan(
              child: Padding(
                padding: style.dividerPadding ?? theme.hrLinePadding,
                child: SizedBox(
                  width: MediaQuery.sizeOf(context).width,
                  height: style.dividerThickness ?? theme.hrLineThickness,
                  child: ColoredBox(color: style.dividerColor ?? theme.hrLineColor),
                ),
              ),
            ),
          ]),
          textScaler: TextScaler.noScaling,
        ),
      ],
    );
  }
  return _HeadingTarget(
    child: Padding(padding: style.padding ?? EdgeInsets.zero, child: content),
  );
}

bool _revealHeading(BuildContext document, String fragment) {
  if (fragment.isEmpty) {
    final scroll = Scrollable.maybeOf(document, axis: Axis.vertical);
    if (scroll == null) return false;
    scroll.position.jumpTo(scroll.position.minScrollExtent);
    return true;
  }
  final ids = MarkdownHeadingIds();
  Element? target;
  void find(Element element) {
    if (target != null) return;
    if (element.widget is _HeadingTarget) {
      final title = _headingText(element.findRenderObject());
      if (title != null && ids.add(title) == fragment) target = element;
      return;
    }
    element.visitChildElements(find);
  }
  document.visitChildElements(find);
  final heading = target;
  if (heading == null) return false;
  final scroll = Scrollable.maybeOf(heading, axis: Axis.vertical);
  final box = heading.findRenderObject();
  if (scroll != null && box != null) {
    scroll.position.ensureVisible(box, alignment: .02);
  }
  return true;
}

String? _decodeFragment(String url) {
  try {
    return Uri.decodeComponent(Uri.parse(url).fragment).toLowerCase();
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
}

final _fragmentLink = RegExp(r'\]\(\s*<?#|\]:[ \t]*<?#');

/// Opens a library file: images in the viewer, anything else with the
/// system's default app.
Future<void> openLibraryFile(BuildContext context, String path) async {
  final rel = p.posix.normalize(path);
  if (rel.startsWith('..') || p.posix.isAbsolute(rel)) {
    showToast(context, l10n.linkNotInLibrary, kind: ToastKind.warning);
    return;
  }
  if (_imageExts.contains(p.posix.extension(rel).toLowerCase())) {
    await showImageViewer(context, context.read<AppState>().api.fileUrl(rel));
    return;
  }
  final root = context.read<DaemonService>().libraryRoot;
  final ok = root.isNotEmpty && await openPath(p.join(root, rel));
  if (!ok && context.mounted) showToast(context, l10n.linkCannotOpenFile(p.posix.basename(rel)), kind: ToastKind.error);
}

/// Opens a link that is not a `coursive://` reference: web and mail links in
/// the system's handler; anything else says why nothing happens.
Future<void> openPlainLink(BuildContext context, String url) async {
  final u = Uri.tryParse(url.trim());
  final ok = u != null && const {'http', 'https', 'mailto'}.contains(u.scheme) && await launchUrl(u, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) showToast(context, l10n.linkCannotOpen, kind: ToastKind.error);
}

/// The app's Markdown renderer for chat, notes and parsed courseware: LaTeX
/// (inline at text size, display formulas scrolling sideways when wide),
/// tappable timestamps and references, and images from the course library.
class CoursiveMarkdown extends StatelessWidget {
  const CoursiveMarkdown(
    this.data, {
    super.key,
    this.style,
    this.lectureId = '',
    this.baseDir = '',
    this.onRef,
    this.onEditRef,
    this.onFragment,
    this.onImage,
    this.allowRemoteImages = true,
    this.isStreaming = false,
    this.animation = GptMarkdownAnimation.none,
    this.codeBuilder,
    this.fabric,
    this.fabricPrefix = 0,
    this.fabricRepeats = const {},
    this.evidenceBuilder,
    this.verifiedLinks = const {},
    this.linkDecorationStyle,
    this.compactHeadings = false,
    this.documentBuilder,
  });

  final String data;
  final UiFabricContext? fabric;
  final int fabricPrefix;
  final Map<int,int> fabricRepeats;
  final TextStyle? style;

  /// Lecture that bare `[mm:ss]` timestamps refer to (empty: the one in context).
  final String lectureId;

  /// Library-relative folder that relative image paths resolve against
  /// (a note's folder, or a parsed courseware folder).
  final String baseDir;
  final ValueChanged<CoursiveRef>? onRef;
  final void Function(int start, String raw, String label, String url, VoidCallback open, Offset anchor)? onEditRef;

  /// Handles links within a document whose sections render separately.
  final bool Function(String target)? onFragment;

  /// Tap on an image; defaults to a zoomable viewer.
  final void Function(String url)? onImage;
  final bool allowRemoteImages;
  final bool isStreaming;
  final GptMarkdownAnimation animation;
  final CodeBlockBuilder? codeBuilder;
  final TextDecorationStyle? linkDecorationStyle;
  final bool compactHeadings;
  final Widget Function(BuildContext, GptMarkdown)? documentBuilder;

  /// Renders a `coursive-evidence:<id>` link (a host-issued citation) inline.
  final Widget Function(String id, String label)? evidenceBuilder;

  /// Host-verified destinations in a grounded answer, including table links.
  final Map<String, VoidCallback> verifiedLinks;

  @override
  Widget build(BuildContext context) {
    final host = fabric;
    if (host == null) return _render(context, data);
    final children = <Widget>[];
    var at = 0;
    void prose(int end) {
      final text = data.substring(at, end);
      if (text.trim().isNotEmpty) children.add(_render(context, text, offset: at));
    }
    for (final block in fabricBlocks(data, preceding: fabricPrefix, repeats:fabricRepeats, tier0: true, streaming: isStreaming)) {
      prose(block.start);
      final selection = SelectionContainer.maybeOf(context);
      // Component chrome sizes its own text from the surrounding prose.
      children.add(DefaultTextStyle.merge(key: host.blockKey?.call(block) ?? ValueKey((block.start, block.kind)), style: style, child: FabricRegistry(host, block, (field, {style, selectable = true}) {
        final text = Builder(builder: (fieldContext) => _render(
          fieldContext, field, inline: !block.tier0, component: true, override: style,
          originalOffset: (at) => block.fieldOffset(field, at),
        ));
        // The component itself leaves the selection. Fields rendered in source
        // order rejoin it, so passage offsets still align around the block.
        return selectable && selection != null ? SelectionRegistrarScope(registrar: selection, child: text) : text;
      })));
      at = block.end;
    }
    if (children.isEmpty) return _render(context, data);
    prose(data.length);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }

  Widget _render(BuildContext context, String raw, {int offset = 0, bool inline = false,
      bool component = false, TextStyle? override, int Function(int)? originalOffset}) {
    final data = fabric?.prepareEvidence?.call(raw) ?? raw;
    final cs = Theme.of(context).colorScheme;
    final scope = context.dependOnInheritedWidgetOfExactType<MarkdownTimeScope>();
    final sources=<String,MarkdownTime>{};
    final times = <String, ({TimeRef ref, String id, int until, VoidCallback open})>{};
    String? bind(MarkdownTime stamp) {
      if (scope == null) return null;
      stamp = (offset: originalOffset?.call(stamp.offset) ?? (stamp.offset + offset), raw: stamp.raw, label: stamp.label, ref: stamp.ref);
      if (stamp.ref.quote != null) return null;
      final binding = scope.bind(stamp);
      final uri = '${lectureTimeUri(binding.id, stamp.ref.seconds, stamp.ref.endMs)}#stamp-${stamp.offset}';
      sources[uri]=stamp;
      times[uri] = (ref: stamp.ref, id: binding.id, until: binding.until, open: binding.open);
      return uri;
    }
    final markdown = prepareMarkdown(data, lectureId: lectureId, onTime: scope == null ? null : bind);
    final occurrences=<String,int>{};
    Widget chip(String label,String url,VoidCallback open,Widget child){
      if(onEditRef==null)return child;
      final stamp=sources[url];
      final code=stamp?.raw??'[$label]($url)';
      final start=stamp?.offset??raw.indexOf(code,occurrences[code]??0);
      if(start<0)return child;
      if(stamp==null)occurrences[code]=start+code.length;
      final absolute=stamp!=null?start:originalOffset?.call(start)??offset+start;
      final original=RegExp(r'\]\((.*)\)$').firstMatch(code)?[1]??url.split('#stamp-').first;
      return Builder(builder: (chipContext) {
        void edit() {
          final box = chipContext.findRenderObject() as RenderBox;
          final anchor = box.localToGlobal(Offset(0, box.size.height)) + const Offset(0, Space.xs);
          onEditRef!(absolute, code, label, original, open, anchor);
        }
        return GestureDetector(
          onLongPress: edit,
          onSecondaryTap: edit,
          child: child,
        );
      });
    }
    final md = GptMarkdown(
      markdown,
      style: component ? (style ?? const TextStyle()).merge(DefaultTextStyle.of(context).style).merge(override) : style,
      useDollarSignsForLatex: true,
      isStreaming: isStreaming && !inline,
      animation: animation,
      codeBuilder: codeBuilder,
      styleSheet: GptMarkdownStyleSheet(
        latex: LatexStyle(scrollBlockHorizontally: true, padding: const EdgeInsets.symmetric(vertical: Space.xs)),
        heading: compactHeadings
            ? const HeadingStyle(padding: EdgeInsets.only(top: 6, bottom: 2))
            : null,
      ),
      headingBuilder: onFragment == null && _fragmentLink.hasMatch(data)
          ? _anchoredHeading
          : null,
      inlineLatexBuilder: (d) => d.asWidgetSpan(
        Math.tex(
          d.tex,
          textStyle: d.style.copyWith(fontSize: (d.style.fontSize ?? 14) * 1.1, color: d.style.color ?? cs.onSurface),
          parseOptions: const ParseOptions(strict: Strict.ignore, streaming: true),
          onError: (_, _) => Text(d.source, style: d.style.copyWith(fontFamily: 'monospace', color: cs.error)),
        ),
      ),
      onLinkTap: (url, _) {
        if (url == _highlightUrl) return;
        final timestamp = times[url];
        if (timestamp != null) { timestamp.open(); return; }
        final follow = verifiedLinks[url];
        if (follow != null) {
          follow();
          return;
        }
        if (url.startsWith(_evidenceScheme)) return;
        if (url.startsWith('#')) {
          final fragment = _decodeFragment(url);
          if (fragment == null ||
              !(onFragment?.call(fragment) ?? _revealHeading(context, fragment))) {
            showToast(context, l10n.linkHeadingNotFound, kind: ToastKind.warning);
          }
          return;
        }
        final ref = CoursiveRef.parse(url);
        ref != null && onRef != null ? onRef!(ref) : openPlainLink(context, url);
      },
      inlineLinkBuilder: (d) {
        if (d.url == _highlightUrl) {
          final highlight = d.style.copyWith(
            color: cs.onSurface,
            decoration: TextDecoration.none,
            backgroundColor: const Color(0xffffcb22).withValues(
              alpha: cs.brightness == Brightness.dark ? .22 : .32,
            ),
          );
          return d.defaultSpan(
            style: highlight,
            children: [TextSpan(text: d.label, style: highlight)],
          );
        }
        if (evidenceBuilder != null && d.url.startsWith(_evidenceScheme)) {
          return WidgetSpan(alignment: PlaceholderAlignment.middle, child: evidenceBuilder!(d.url.substring(_evidenceScheme.length), d.label));
        }
        final stamp = times[d.url];
        if (stamp != null) {
          return WidgetSpan(alignment: PlaceholderAlignment.middle, child:chip(d.label,d.url,stamp.open,TimestampChip(
            label: d.label, onTap: stamp.open, clock: scope!.clock,
            external: stamp.id.isNotEmpty && lectureId.isNotEmpty && stamp.id != lectureId,
            activeAt: (p) => p.lectureId == stamp.id && p.seconds >= stamp.ref.seconds && p.seconds < stamp.until,
          )));
        }
        final ref = CoursiveRef.parse(d.url);
        if (ref is TimeRef && fabric?.onSeek != null && ref.lectureId.isEmpty) {
          return WidgetSpan(alignment: PlaceholderAlignment.middle, child:chip(d.label,d.url,()=>fabric!.onSeek!(ref.seconds),TimestampChip(
            label: d.label, onTap: () => fabric!.onSeek!(ref.seconds))));
        }
        if (ref == null || onRef == null) {
          return d.defaultSpan(
            style: linkDecorationStyle == null
                ? null
                : d.style.copyWith(decorationStyle: linkDecorationStyle),
          );
        }
        return WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: chip(d.label,d.url,()=>onRef!(ref),switch (ref) {
            TimeRef(:final lectureId) => TimestampChip(label: d.label, external: lectureId.isNotEmpty && lectureId != this.lectureId, onTap: () => onRef!(ref)),
            SlideRef() => RefChip(icon: Icons.slideshow_outlined, label: d.label, onTap: () => onRef!(ref)),
            CoursewareRef() => RefChip(icon: Icons.description_outlined, label: d.label, onTap: () => onRef!(ref)),
            LectureRef() => RefChip(icon: Icons.ondemand_video_rounded, label: d.label, onTap: () => onRef!(ref)),
            NoteRef() => RefChip(icon: Icons.description_outlined, label: d.label, onTap: () => onRef!(ref)),
            CanvasRef() => RefChip(icon: Icons.dashboard_outlined, label: d.label, onTap: () => onRef!(ref)),
            LibraryRef() || FileRef() => RefChip(icon: Icons.attach_file_rounded, label: d.label, onTap: () => onRef!(ref)),
          }),
        );
      },
      imageBuilder: (context, url, w, h) {
        if (!allowRemoteImages) {
          final uri = Uri.tryParse(url.trim());
          if (uri == null || uri.hasAuthority || uri.hasScheme || url.contains(r'\')) {
            return const Icon(Icons.hide_image_outlined, size: 18);
          }
        }
        return _MdImage(url: resolveImageUrl(context, url, baseDir), width: w, height: h, onTap: onImage);
      },
    );
    if (documentBuilder != null && !component && raw == this.data) return documentBuilder!(context, md);
    if (!compactHeadings) return md;
    final theme = Theme.of(context);
    final tt = theme.textTheme;
    return Theme(
      data: theme.copyWith(
        textTheme: tt.copyWith(
          headlineLarge: tt.headlineLarge?.copyWith(fontSize: 18, fontWeight: FontWeight.w700, height: 1.35),
          headlineMedium: tt.headlineMedium?.copyWith(fontSize: 16.5, fontWeight: FontWeight.w700, height: 1.35),
          headlineSmall: tt.headlineSmall?.copyWith(fontSize: 15.5, fontWeight: FontWeight.w600, height: 1.35),
          titleLarge: tt.titleLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, height: 1.35),
          titleMedium: tt.titleMedium?.copyWith(fontSize: 14.5, fontWeight: FontWeight.w600, height: 1.35),
        ),
      ),
      child: md,
    );
  }
}

/// Turns an image reference from Markdown into a fetchable URL.
String resolveImageUrl(BuildContext context, String url, String baseDir) {
  final api = context.read<AppState>().api;
  final ref = CoursiveRef.parse(url);
  if(ref is LibraryRef && ref.uri.host=='material')return api.materialUrl(ref.uri.pathSegments.single);
  if (ref is SlideRef) return slideImageUrl(api.baseUrl, api.token, ref.lectureId, ref.idx);
  if (url.startsWith('coursive://file/')) return api.fileUrl(Uri.decodeFull(url.substring('coursive://file/'.length)));
  if (url.startsWith('http://') || url.startsWith('https://') || url.startsWith('data:')) return url;
  final rel = p.posix.normalize(p.posix.join(baseDir, Uri.decodeFull(url)));
  return api.fileUrl(rel);
}

String slideImageUrl(String base, String token, String lectureId, int idx) => '$base/api/lectures/$lectureId/slides/$idx/image?token=$token';

class _MdImage extends StatelessWidget {
  const _MdImage({required this.url, this.width, this.height, this.onTap});
  final String url;
  final double? width, height;
  final void Function(String url)? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: height ?? 420, maxWidth: width ?? double.infinity),
        child: MouseRegion(
          cursor: SystemMouseCursors.zoomIn,
          child: GestureDetector(
            onTap: () => onTap != null ? onTap!(url) : showImageViewer(context, url),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Corners.md),
              child: Image.network(
                url,
                fit: BoxFit.contain,
                frameBuilder: (_, child, frame, sync) => AnimatedOpacity(opacity: frame == null && !sync ? 0 : 1, duration: Motion.durationOf(context, Motion.medium1), child: child),
                errorBuilder: (_, _, _) => Container(
                  padding: const EdgeInsets.all(Space.md),
                  color: cs.surfaceContainerHighest,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.broken_image_outlined, size: 18, color: cs.onSurfaceVariant),
                    const SizedBox(width: Space.sm),
                    Text(l10n.markdownImageUnavailable, style: TextStyle(color: cs.onSurfaceVariant)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-window, zoomable image.
Future<void> showImageViewer(BuildContext context, String url) => showDialog(
      context: context,
      useRootNavigator: true,
      barrierColor: Colors.black87,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Colors.transparent,
        child: Stack(children: [
          Positioned.fill(child: InteractiveViewer(maxScale: 6, child: Center(child: Image.network(url, fit: BoxFit.contain)))),
          Positioned(
            top: Space.lg,
            right: Space.lg,
            child: IconButton.filledTonal(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
          ),
        ]),
      ),
    );

/// Compact tonal chip for a slide or courseware reference.
class RefChip extends StatefulWidget {
  const RefChip({super.key, required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  State<RefChip> createState() => _RefChipState();
}

class _RefChipState extends State<RefChip> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final base = DefaultTextStyle.of(context).style;
    final size = base.fontSize ?? theme.textTheme.bodyMedium!.fontSize!;
    final shape = RoundedSuperellipseBorder(
      borderRadius: Corners.all(Corners.sm),
      side: BorderSide(color: _focused ? cs.primary : Colors.transparent, width: 1.5),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.xxs),
      child: Tooltip(
        message: widget.label,
        triggerMode: TooltipTriggerMode.manual,
        child: Material(
          color: cs.tertiaryContainer,
          shape: shape,
          child: InkWell(
            mouseCursor: SystemMouseCursors.click,
            customBorder: shape,
            onFocusChange: (focused) => setState(() => _focused = focused),
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Space.xs, Space.xxs, Space.sm, Space.xxs),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(widget.icon, size: size, color: cs.onTertiaryContainer),
                const SizedBox(width: Space.xs),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: base.copyWith(
                      color: cs.onTertiaryContainer,
                      fontSize: size * .88,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
