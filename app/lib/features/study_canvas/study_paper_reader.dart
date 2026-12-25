import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

enum _PaperTool { contents, search, text }

/// Navigation reads the PDF's bookmarks and text only after a reader asks.
class StudyPaperReader extends StatefulWidget {
  const StudyPaperReader({
    super.key,
    required this.body,
    required this.page,
    required this.count,
    required this.navigation,
    required this.read,
    required this.jump,
    this.useSelection,
  });
  final Widget body;
  final int page, count;
  final Future<Map> Function(String query, int first) navigation;
  final Future<String> Function(int page) read;
  final Future<void> Function(int page) jump;
  final Future<void> Function(
    int page,
    TextRange range,
    String quote,
    bool ask,
  )?
  useSelection;
  @override
  State<StudyPaperReader> createState() => _StudyPaperReaderState();
}

class _StudyPaperReaderState extends State<StudyPaperReader> {
  _PaperTool? _tool;
  final _query = TextEditingController();
  final _pageInput = TextEditingController();
  final _entries = <({int page, String title})>[];
  TextRange? _range;
  int _request = 0, _next = 0;
  bool _busy = false;
  String _text = '';
  Object? _error;

  @override
  void didUpdateWidget(StudyPaperReader old) {
    super.didUpdateWidget(old);
    if (_tool == _PaperTool.text && old.page != widget.page) _load(_tool);
  }

  @override
  void dispose() {
    _query.dispose();
    _pageInput.dispose();
    super.dispose();
  }

  Future<void> _load(_PaperTool? tool, {int first = 1}) async {
    final request = ++_request;
    bool current() => mounted && request == _request;
    setState(() {
      _tool = tool;
      if (first == 1) _entries.clear();
      _next = 0;
      _range = null;
      _text = '';
      _error = null;
      _busy = tool != null;
    });
    if (tool == null) return;
    final query = tool == _PaperTool.search ? _query.text.trim() : '';
    try {
      if (tool == _PaperTool.text) {
        final text = await widget.read(widget.page);
        if (current()) setState(() => _text = text);
      } else if (tool == _PaperTool.contents || query.isNotEmpty) {
        final limit = _entries.length + 100;
        var page = first;
        do {
          final response = await widget.navigation(query, page);
          if (!current()) return;
          final following = response['next'] as int? ?? 0;
          final items = (response['items'] as List).whereType<Map>();
          setState(() {
            for (final row in items) {
              final page = row['page'], title = row['title'];
              if (page is int &&
                  page >= 1 &&
                  page <= widget.count &&
                  title is String) {
                _entries.add((page: page, title: title));
              }
            }
            _next = following > page && following <= widget.count
                ? following
                : 0;
          });
          page = _next;
        } while (page != 0 && _entries.length < limit && current());
      }
    } catch (e) {
      if (current()) setState(() => _error = e);
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _jump(int page) async {
    if (page < 1 || page > widget.count) return;
    try {
      await widget.jump(page);
      if (mounted) _load(null);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _use(bool ask) async {
    final range = _range;
    if (range == null || range.isCollapsed || _busy) return;
    final request = _request;
    setState(() => _busy = true);
    try {
      await widget.useSelection!(
        widget.page,
        range,
        range.textInside(_text),
        ask,
      );
      if (mounted && request == _request) _load(null);
    } catch (e) {
      if (mounted && request == _request) setState(() => _error = e);
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  Widget _button(_PaperTool mode, IconData icon, String label) => IconButton(
    tooltip: label,
    isSelected: _tool == mode,
    icon: Icon(icon),
    onPressed: () => _load(_tool == mode ? null : mode),
  );

  @override
  Widget build(BuildContext context) {
    final contents = _tool == _PaperTool.contents;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            _button(_PaperTool.contents, Icons.toc, l10n.outlineContents),
            _button(_PaperTool.search, Icons.search, l10n.studySearchPaper),
            _button(
              _PaperTool.text,
              Icons.text_snippet_outlined,
              l10n.studyPaperText,
            ),
          ],
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  widget.body,
                  if (_tool != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: SizedBox(
                        width: math.min(360, constraints.maxWidth),
                        child: Material(
                          elevation: 4,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: _tool == _PaperTool.text
                                ? Column(
                                    children: [
                                      if (_busy)
                                        const LinearProgressIndicator(),
                                      if (_error != null)
                                        Flexible(
                                          child: SingleChildScrollView(
                                            child: Text('$_error'),
                                          ),
                                        ),
                                      Text(l10n.studyPaperPage(widget.page)),
                                      Expanded(
                                        child: SingleChildScrollView(
                                          child: SelectableText(
                                            _text,
                                            key: ValueKey(
                                              'study-paper-text/${widget.page}',
                                            ),
                                            onSelectionChanged: (s, _) =>
                                                setState(
                                                  () => _range =
                                                      s.isValid &&
                                                          !s.isCollapsed
                                                      ? TextRange(
                                                          start: s.start,
                                                          end: s.end,
                                                        )
                                                      : null,
                                                ),
                                          ),
                                        ),
                                      ),
                                      if (!_busy &&
                                          _error == null &&
                                          _text.isEmpty)
                                        Text(l10n.studyPaperNoText),
                                      if (widget.useSelection != null)
                                        Wrap(
                                          alignment: WrapAlignment.end,
                                          children: [
                                            TextButton(
                                              onPressed: _range == null || _busy
                                                  ? null
                                                  : () => _use(false),
                                              child: Text(l10n.studyExcerpt),
                                            ),
                                            TextButton(
                                              onPressed: _range == null || _busy
                                                  ? null
                                                  : () => _use(true),
                                              child: Text(
                                                l10n.studyHandoutAside,
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  )
                                : CustomScrollView(
                                    key: ValueKey(_tool),
                                    primary: false,
                                    slivers: [
                                      SliverList.list(
                                        children: [
                                          if (contents)
                                            TextField(
                                              controller: _pageInput,
                                              keyboardType:
                                                  TextInputType.number,
                                              decoration: InputDecoration(
                                                labelText: l10n.studyGoToPage,
                                                hintText: '1 – ${widget.count}',
                                                suffixIcon: IconButton(
                                                  icon: const Icon(
                                                    Icons.arrow_forward,
                                                  ),
                                                  tooltip: l10n.studyGoToPage,
                                                  onPressed: () => _jump(
                                                    int.tryParse(
                                                          _pageInput.text,
                                                        ) ??
                                                        0,
                                                  ),
                                                ),
                                              ),
                                              onSubmitted: (s) =>
                                                  _jump(int.tryParse(s) ?? 0),
                                            ),
                                          if (_tool == _PaperTool.search)
                                            TextField(
                                              controller: _query,
                                              maxLength: 200,
                                              decoration: InputDecoration(
                                                labelText:
                                                    l10n.studySearchPaper,
                                                counterText: '',
                                                suffixIcon: IconButton(
                                                  tooltip:
                                                      l10n.studySearchPaper,
                                                  icon: const Icon(
                                                    Icons.search,
                                                  ),
                                                  onPressed: () =>
                                                      _load(_PaperTool.search),
                                                ),
                                              ),
                                              onSubmitted: (_) =>
                                                  _load(_PaperTool.search),
                                            ),
                                          if (_busy)
                                            const LinearProgressIndicator(),
                                          if (_error != null) Text('$_error'),
                                        ],
                                      ),
                                      SliverList.builder(
                                        itemCount: _entries.isEmpty && contents
                                            ? widget.count
                                            : _entries.length,
                                        itemBuilder: (_, i) {
                                          final page = _entries.isEmpty
                                              ? i + 1
                                              : _entries[i].page;
                                          return ListTile(
                                            title: Text(
                                              _entries.isEmpty
                                                  ? l10n.studyPaperPage(page)
                                                  : _entries[i].title,
                                            ),
                                            trailing: _entries.isEmpty
                                                ? null
                                                : Text('$page'),
                                            onTap: () => _jump(page),
                                          );
                                        },
                                      ),
                                      SliverList.list(
                                        children: [
                                          if (_tool == _PaperTool.search &&
                                              !_busy &&
                                              _query.text.isNotEmpty &&
                                              _entries.isEmpty &&
                                              _error == null)
                                            Text(l10n.studyPaperNoMatch),
                                          if (!_busy && _next > 0)
                                            TextButton(
                                              onPressed: () =>
                                                  _load(_tool, first: _next),
                                              child: Text(l10n.commonMore),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
