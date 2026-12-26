import 'dart:convert';
import 'dart:io';

import 'package:coursive/features/study_canvas/widget_sandbox.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the first iframe layout uses the camera scale before page finish', () {
    String page(double scale, {bool preview = false}) => widgetPage(
      '<button>Step</button>',
      '{}',
      widgetColors(const ColorScheme.dark()),
      initialScale: scale,
      preview: preview,
    );
    for (final scale in [.72, .8, 1.21, 1.5]) {
      expect(page(scale), startsWith('<!doctype html><html style="--view-scale:$scale">'));
    }
    for (final scale in [0.0, -2.0, double.nan, double.infinity]) {
      expect(page(scale), startsWith('<!doctype html><html style="--view-scale:1.0">'));
    }
    expect(page(.72, preview: true), startsWith('<!doctype html><html style="--view-scale:1.0">'));
  });

  test('linked HTML and SVG elements survive sanitization with local-only diagnostics', () {
    final page = widgetPage(
      '<span data-focus="v">v</span><svg><circle data-focus="v" r="5"/></svg>',
      '{}', widgetColors(const ColorScheme.light()),
    );
    expect('data-focus=&quot;v&quot;'.allMatches(page).length, 2);
    expect(page,contains('window.onerror'));
    expect(page,contains('scrollWidth'));
    expect(page,isNot(contains('allow-same-origin')));
  });

  test('offline pages isolate user scripts, state and each activation', () {
    const source = '''<style>p{color:var(--fg)}</style><p id="result">Test</p>
<script>
const before = coursive.getState();
before.n = 8;
const saved = coursive.saveState({ok: coursive.getState().n === 1});
if (saved) coursive.jump('coursive://seek?t=3');
</script>''';
    final theme = widgetColors(const ColorScheme.dark());
    String page() => widgetPage(source, '{"n":1,"value":"</script>"}', theme);
    final html = page();
    expect(html, isNot(page()));
    expect(html, contains("default-src 'none'"));
    expect(html, contains("script-src 'nonce-"));
    expect(
      html,
      contains("script-src 'unsafe-inline'; script-src-attr 'none'"),
    );
    expect(html, contains('sandbox="allow-scripts"'));
    expect(html, isNot(contains('allow-same-origin')));
    expect(html, contains('transform-origin:0 0'));
    expect(html, contains('width:calc(100% / var(--view-scale,1))'));
    expect(html, contains('height:calc(100% / var(--view-scale,1))'));
    expect(html, contains('transform:scale(var(--view-scale,1))'));
    expect(html, isNot(contains('http://')));
    expect(html, isNot(contains('https://')));
    expect(
      theme.keys,
      containsAll([
        '--bg',
        '--card',
        '--card-border',
        '--muted',
        '--primary-fg',
        '--chart-6',
      ]),
    );
    for (final bad in [
      '<script src="https://example.invalid/x"></script>',
      '<script><!--</script>',
      '<script>let s="</script>"</script>',
      '<style>p{content:"</style>"}</style>',
    ]) {
      expect(() => widgetPage(bad, '{}', theme), throwsFormatException);
    }
    final file = Platform.environment['COURSIVE_WIDGET_PROBE'];
    if (file != null) File(file).writeAsStringSync(html);
  });

  test('native vector output keeps local paint and removes active content', () {
    final svg = cleanWidgetSvg(
      '''<svg viewBox="0 0 50 50"><script>private()</script>
      <foreignObject><p>secret</p></foreignObject>
      <image href="https://example.invalid/image" />
      <path d="M0 0L1 1" fill="url(#ink)" onclick="run()" stroke="url(//example.invalid/x)"/>
      <text x="1">a &amp; b</text></svg>''',
    );
    expect(svg, contains('url(#ink)'));
    expect(svg, contains('viewBox'));
    expect(
      svg,
      isNot(
        matches(
          RegExp('script|onclick|example.invalid|private|secret|foreignObject'),
        ),
      ),
    );
    expect(() => cleanWidgetSvg('<!DOCTYPE svg><svg/>'), throwsFormatException);
  });

  test('jump accepts exact local destinations and rejects aliases and extra grants', () {
    for (final uri in [
      'coursive://seek?t=4',
      'coursive://lecture/a?t=0',
      'coursive://card/next',
      'coursive://canvas/c/next?page=2',
    ]) {
      expect(widgetJump(uri), isNotNull, reason: uri);
    }
    for (final uri in [
      'https://example.invalid',
      'coursive-app://card/a',
      'coursive://file/a',
      'coursive://quiz/q',
      'coursive://seek?t=-1',
      'coursive://seek?t=1&t=2',
      'coursive://seek?t=1&start_ms=-1',
      'coursive://card/a%2fb',
      'coursive://user@card/a',
      'coursive://card:88/a',
      'coursive://card/a#x',
      'coursive://canvas/c/a?page=0',
      'coursive://lecture/a/b?t=1',
    ]) {
      expect(widgetJump(uri), isNull, reason: uri);
    }
  });

  test('serialized state is bounded by UTF-8 bytes and object depth', () {
    final limit = jsonEncode({'a': '界' * 5458 + 'xx'});
    expect(utf8.encode(limit), hasLength(16384));
    expect(validWidgetState(limit), isTrue);
    for (final state in [
      '[]',
      'null',
      '{',
      '$limit ',
      '{"a":1e999}',
      '{"x":${'[' * 40}0${']' * 40}}',
    ]) {
      expect(validWidgetState(state), isFalse);
    }
  });
}
