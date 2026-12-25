import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as path;

import '../../l10n/l10n.dart';
import '../../core/mobile_platform.dart';
import '../../core/ink_erase.dart';

/// A local PDF working copy. The opening revision is rendered throughout this
/// session; ink added since opening is painted as an overlay and persisted once.
class DockPDF {
  DockPDF._(
    this.source,
    this.output,
    this.cache,
    this.helper,
    this.helperTimeout,
  );
  final String source, output, helper;
  final Directory cache;
  final Duration helperTimeout;
  final _renders = <void Function()>{};
  bool _closing = false;
  Future<void>? _closeFuture;
  static int _requestId = 0;

  late List<Size> sizes;
  late String revision;
  late bool canExpand;
  late int baseMargin, margin;
  String get snapshot => path.join(cache.path, 'opening.pdf');
  final List<DockStroke> strokes = DockStrokeList();
  int savedCount = 0, savedMargin = 0;
  List<DockStroke> _saved = [];
  final _hidden = <int, Set<int>>{};
  bool get dirty => !listEquals(_saved, strokes) || margin != savedMargin;

  static Future<DockPDF> open(
    String source,
    String output, {
    String? executable,
    Duration helperTimeout = const Duration(seconds: 45),
  }) async {
    final executableDir = path.dirname(Platform.resolvedExecutable);
    final helper =
        executable ??
        (Platform.isWindows
            ? path.join(executableDir, 'pdf-notes', 'coursive-pdf-notes.exe')
            : path.join(
                path.dirname(executableDir),
                'Resources',
                'pdf-notes',
                'coursive-pdf-notes',
              ));
    final cache = await Directory.systemTemp.createTemp('coursive-pdf-view-');
    final pdf = DockPDF._(source, output, cache, helper, helperTimeout);
    try {
      // A single copy fixes the render revision while asynchronous saves replace
      // the working file. Verify it matches the metadata we opened.
      final state = await pdf.command('info');
      pdf.revision = state['revision'] as String;
      pdf.canExpand = state['canExpand'] == true;
      await File(pdf.revision.isEmpty ? source : output).copy(pdf.snapshot);
      if (pdf.revision.isNotEmpty &&
          (await pdf.command('info'))['revision'] != pdf.revision) {
        throw StateError(l10n.pdfDockChanged);
      }
      pdf.baseMargin = pdf.margin = pdf.savedMargin = state['margin'] as int;
      pdf.sizes = [
        for (final s in state['sizes'] as List)
          Size((s[0] as num).toDouble(), (s[1] as num).toDouble()),
      ];
      for (final mark in state['ink'] as List? ?? []) {
        final page = mark['page'] as int;
        pdf._hidden.putIfAbsent(page, () => {}).add(mark['index'] as int);
        final points = [
          for (final pair in mark['points'])
            Offset((pair[0] as num).toDouble(), (pair[1] as num).toDouble()),
        ];
        if (points.isNotEmpty) {
          pdf.strokes.add(
            DockStroke(
              page,
              points,
              argb: (mark['argb'] as num?)?.toInt() ?? DockStroke.defaultColor,
              width: (mark['width'] as num?)?.toDouble() ?? .003,
              square: mark['square'] == true,
              marker: mark['marker'] == true,
            ),
          );
        }
      }
      pdf._saved = List.of(pdf.strokes);
      pdf.savedCount = pdf.strokes.length;
      return pdf;
    } catch (_) {
      await cache.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> close() => _closeFuture ??= _close();
  Future<void> _close() async {
    _closing = true;
    for (final cancel in _renders.toList()) {
      cancel();
    }
    try {
      // A final flush may already be in flight when the owner leaves.
      await _pendingSave;
      if (dirty) await save();
    } finally {
      await cache.delete(recursive: true);
    }
  }

  Future<T> _bounded<T>(
    bool render,
    Future<T> work,
    void Function() abort,
  ) async {
    final stopped = Completer<T>();
    void cancel() {
      abort();
      if (!stopped.isCompleted) {
        stopped.completeError(StateError('PDF reader closed'));
      }
    }

    if (render) _renders.add(cancel);
    try {
      return await Future.any([work, stopped.future]).timeout(
        helperTimeout,
        onTimeout: () {
          abort();
          throw TimeoutException('PDF operation timed out', helperTimeout);
        },
      );
    } finally {
      _renders.remove(cancel);
    }
  }

  Future<T> _mobile<T>(String op, String input, {int? page, Map? edit}) {
    final id = ++_requestId;
    final work = MobilePlatform.pdfNotes<T>(
      op,
      input,
      output,
      page: page,
      edit: edit,
      requestId: id,
    );
    return _bounded(
      op == 'render' || op == 'navigation',
      work.then((v) => v!),
      () {
        unawaited(MobilePlatform.cancelPDFNotes(id));
      },
    );
  }

  Future<Uint8List> _native(List<String> args, {Map? payload}) async {
    final render = args.first == 'render' || args.first == 'navigation';
    final process = await Process.start(helper, args);
    void abort() {
      process.kill(ProcessSignal.sigkill);
    }

    if (render && _closing) {
      abort();
      throw StateError('PDF reader closed');
    }
    Future<Uint8List> collect() async {
      final buffer = BytesBuilder(copy: false);
      final errors = StringBuffer();
      Future<void> write() async {
        if (payload != null) process.stdin.write(jsonEncode(payload));
        await process.stdin.close();
      }

      final exit = process.exitCode;
      await Future.wait<void>([
        process.stdout.forEach(buffer.add),
        process.stderr.transform(utf8.decoder).forEach(errors.write),
        write(),
        exit.then((_) {}),
      ]);
      if (await exit != 0) throw FormatException(errors.toString());
      return buffer.takeBytes();
    }

    return _bounded(render, collect(), abort);
  }

  Future<Map> command(String op, [Map? payload]) async {
    if (MobilePlatform.mobile) return _mobile<Map>(op, source, edit: payload);
    return jsonDecode(
      utf8.decode(await _native([op, source, output], payload: payload)),
    ) as Map;
  }

  Future<Map> textBoxes(int page) {
    if (_closing || page < 1 || page > sizes.length) {
      throw StateError(l10n.pdfDockChanged);
    }
    return _mobile<Map>('textBoxes', snapshot, page: page);
  }

  Future<Map> navigation(String query, int first) async {
    if (_closing) throw StateError(l10n.pdfDockChanged);
    final request = {'query': query, 'from': first};
    if (MobilePlatform.mobile) {
      return _mobile<Map>('navigation', snapshot, edit: request);
    }
    final bytes = await _native([
      'navigation',
      snapshot,
      output,
    ], payload: request);
    return jsonDecode(utf8.decode(bytes)) as Map;
  }

  final _rendering = <int, Future<Uint8List>>{};
  Future<Uint8List> render(int page) => _rendering.putIfAbsent(
    page,
    () => _renderPage(page).whenComplete(() {
      _rendering.remove(page);
    }),
  );
  Future<Uint8List> _renderPage(int page) async {
    final file = File(path.join(cache.path, '$page.png'));
    if (await file.exists()) return file.readAsBytes();
    if (_closing) throw StateError('PDF reader closed');
    final data = MobilePlatform.mobile
        ? await _mobile<Uint8List>(
            'render',
            snapshot,
            page: page,
            edit: {'hidden': _hidden[page]?.toList() ?? []},
          )
        : await _native([
            'render',
            snapshot,
            snapshot,
            '$page',
            if (_hidden.containsKey(page)) _hidden[page]!.join(','),
          ]);
    if (!_closing && await cache.exists()) await file.writeAsBytes(data);
    return data;
  }

  Future<void>? _pendingSave;
  Future<void> save() =>
      _pendingSave ??= _save().whenComplete(() => _pendingSave = null);
  Future<void> _save() async {
    if (!dirty) return;
    final snapshot = List.of(strokes), extension = margin;
    // Native writers append to the verified working revision. Erasing or
    // replacing any saved stroke requires rebuilding its managed annotations.
    var appendOnly = snapshot.length >= _saved.length;
    for (var i = 0; appendOnly && i < _saved.length; i++) {
      appendOnly = identical(snapshot[i], _saved[i]);
    }
    final start = appendOnly ? _saved.length : 0;
    final update = await command('save', {
      'revision': revision,
      'margin': extension,
      'replaceInk': !appendOnly,
      'strokes': [
        for (var i = start; i < snapshot.length; i++) snapshot[i].json(),
      ],
    });
    revision = update['revision'] as String;
    _saved = snapshot;
    savedCount = snapshot.length;
    savedMargin = extension;
  }
}

extension MarksByPage on List<DockStroke> {
  List<DockStroke> onPage(int page) {
    final marks = this;
    return marks is DockStrokeList
        ? marks.onPage(page)
        : where((mark) => mark.page == page).toList();
  }
}

/// Keep file order for native saves, and group marks once for page painting.
class DockStrokeList extends ListBase<DockStroke> {
  final _all = <DockStroke>[];
  Map<int, List<DockStroke>>? _pages;
  List<DockStroke> onPage(int page) {
    final pages = _pages ??= <int, List<DockStroke>>{};
    if (pages.isEmpty && _all.isNotEmpty) {
      for (final mark in _all) {
        (pages[mark.page] ??= []).add(mark);
      }
    }
    return pages[page] ?? const [];
  }

  @override
  int get length => _all.length;
  @override
  set length(int value) {
    _all.length = value;
    _pages = null;
  }

  @override
  DockStroke operator [](int index) => _all[index];
  @override
  void operator []=(int index, DockStroke value) {
    _all[index] = value;
    _pages = null;
  }

  @override
  void add(DockStroke element) {
    _all.add(element);
    final pages = _pages;
    if (pages != null) (pages[element.page] ??= []).add(element);
  }

  @override
  void addAll(Iterable<DockStroke> iterable) {
    for (final value in iterable) {
      add(value);
    }
  }

  @override
  void insert(int index, DockStroke element) {
    _all.insert(index, element);
    _pages = null;
  }

  @override
  void insertAll(int index, Iterable<DockStroke> iterable) {
    _all.insertAll(index, iterable);
    _pages = null;
  }

  @override
  void replaceRange(int start, int end, Iterable<DockStroke> newContents) {
    _all.replaceRange(start, end, newContents);
    _pages = null;
  }
}

class DockStroke {
  DockStroke(
    this.page,
    this.points, {
    this.argb = defaultColor,
    this.width = .003,
    this.square = false,
    this.marker = false,
  });
  static const defaultColor = 0xff1f3b91;
  final int argb;
  // Fraction of the original paper width, independent of viewport and margin.
  final double width;
  final bool square, marker;
  DockStroke withPoints(List<Offset> fragment) => DockStroke(
    page,
    fragment,
    argb: argb,
    width: width,
    square: square,
    marker: marker,
  );
  final int page;
  final List<Offset> points;
  late final Rect bounds = inkBounds(points);
  Path? _path;
  Size? _pathSize;
  int _builtPoints = 0;
  Path pathFor(Size size, {bool live = false}) {
    // A stroke is append-only. Shape fitting and erasing create new strokes.
    if (_path == null || size != _pathSize || points.length < _builtPoints) {
      _pathSize = size;
      _builtPoints = 0;
      _path = Path();
    }
    final path = _path!;
    if (_builtPoints == 0) {
      final first = points.first;
      path.moveTo(first.dx * size.width, first.dy * size.height);
      path.relativeLineTo(.05, .05);
      _builtPoints = 1;
    }
    for (; _builtPoints < points.length; _builtPoints++) {
      final p = points[_builtPoints];
      path.lineTo(p.dx * size.width, p.dy * size.height);
    }
    return path;
  }

  Map json() => {
    'page': page,
    'argb': argb,
    'width': width,
    'square': square,
    'marker': marker,
    'points': [
      for (final p in points) [p.dx, p.dy],
    ],
  };
}

/// Preview changes locally until pointer-up. A cancelled gesture leaves the
/// document and any concurrent save untouched.
class DockPageErase {
  DockPageErase(Iterable<DockStroke> page) : visible = page.toList();
  List<DockStroke> visible;
  final _original = <DockStroke, DockStroke>{};
  final replacements = <DockStroke, List<DockStroke>>{};

  bool apply(InkEraser eraser) {
    final next = <DockStroke>[];
    var changed = false;
    for (final stroke in visible) {
      if (!eraser.touchesBounds(stroke.bounds)) {
        next.add(stroke);
        continue;
      }
      final fragments = eraser.clip(stroke.points, bounds: stroke.bounds);
      if (fragments.length == 1 && identical(fragments.first, stroke.points)) {
        next.add(stroke);
        continue;
      }
      changed = true;
      final original = _original.remove(stroke) ?? stroke;
      final pieces = [
        for (final points in fragments) stroke.withPoints(points),
      ];
      final group = replacements.putIfAbsent(original, () => [original]);
      final index = group.indexOf(stroke);
      group.replaceRange(index, index + 1, pieces);
      for (final piece in pieces) {
        _original[piece] = original;
      }
      next.addAll(pieces);
    }
    if (changed) visible = next;
    return changed;
  }

  void commit(List<DockStroke> all) {
    if (replacements.isEmpty) return;
    final updated = <DockStroke>[
      for (final stroke in all)
        if (replacements.containsKey(stroke))
          ...replacements[stroke]!
        else
          stroke,
    ];
    all
      ..clear()
      ..addAll(updated);
  }
}

typedef PDFEraseGesture = void Function(
  int page,
  List<Offset> path,
  Size paper,
  double radius,
  String mode,
);
