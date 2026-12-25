import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/widgets/md_reader.dart';
import 'package:coursive/widgets/ui_fabric/fabric_parser.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';

void main() {
  final cases = jsonDecode(
    File('../docs/specs/fixtures/ui-fabric/cases.json').readAsStringSync(),
  ) as List;
  for (final c in cases) {
    test('golden ${c['name']}', () {
      expect([
        for (final b in fabricBlocks(c['markdown']))
          {
            'kind': b.kind,
            'closed': b.closed,
            'fallback': b.fallback,
            'fields': [
              for (final f in b.fields) [f.$1, f.$2],
            ],
          },
      ], c['blocks']);
    });
  }
  test('outer example stays opaque across headings and shorter fences', () {
    const text =
        '````dart\n```ui:steps\n# hidden\n```\n````\n# visible\n```ui:check\n';
    final doc = MdDoc(text);
    expect(doc.headings.single.title, 'visible');
    expect(doc.fabricPrefix, [0, 0]);
    expect(
      fabricBlocks('```ui:steps\n${'item\n' * 64}').single.fallback,
      isFalse,
    );
    expect(
      fabricBlocks('```ui:steps\n${'item\n' * 64}x').single.fallback,
      isTrue,
    );
  });
  test('formula fields accept an indented multiline tex scalar', () {
    final block = fabricBlocks(
      r'''```ui:formula
tex: |
  \frac{1}{2}mv^2
  + \pi
expr: 2x+1
```''',
    ).single;
    expect(block.value('tex'), r'''\frac{1}{2}mv^2
+ \pi''');
    expect(block.value('expr'), '2x+1');
  });
  test('section order cannot reset budget or change raw offsets', () {
    final text = List.generate(
      6,
      (i) => '# 🌍 $i\n```ui:steps\n$i\n```\n',
    ).join();
    final doc = MdDoc(text);
    for (final i in [5, 0, 4, 2]) {
      final b = fabricBlocks(
        doc.sections[i],
        preceding: doc.fabricPrefix[i],
      ).single;
      expect(b.fallback, i >= 4);
      expect(
        text.substring(doc.starts[i] + b.start, doc.starts[i] + b.end),
        b.source,
      );
    }
  });
  test('details stop exactly at closing tag and ignore headings and literal code inside', () {
    const text =
        '<details><summary>H</summary>\n## Inside\n~~~~txt\n</details>\n~~~~\nbody</details> Outside\n# Visible';
    final b = fabricBlocks(text, tier0: true).single;
    expect(text.substring(b.end), ' Outside\n# Visible');
    expect(b.items.single, contains('~~~~txt\n</details>\n~~~~\nbody'));
    expect(MdDoc(text).headings.map((h) => h.title), ['Visible']);
  });

  test('thousands of unfinished disclosure starts stay ordinary text', () {
    final md = '<details><summary></summary>\n' * 8000;
    expect(fabricBlocks(md, tier0: true), isEmpty);
  });
  test(
    'repeated identical blocks keep separate picks through stream completion',
    () {
      const md = '~~~ui:check\nq: 1\na: *Y | N\n~~~';
      final store = UiFabricSessionStore();
      final first = fabricBlocks(md).single;
      final next = fabricBlocks('$md\n${md.substring(0, md.length - 3)}').last;
      store.bind('a', next);
      store.write('a', first.hash, 'a0', '0');
      store.write('a', next.hash, 'a0', '1');
      final end = fabricBlocks('$md\n$md').last;
      store.bind('a', end);
      expect(store.snapshot('a', first.hash)['a0'], '0');
      expect(store.snapshot('a', end.hash)['a0'], '1');
      expect(
        fabricBlocks(
          '- [ ] a\n- [ ] a',
          tier0: true,
        ).map((b) => b.hash).toSet(),
        hasLength(2),
      );
    },
  );
  test('lazy sections retain the document occurrence for identical blocks', () {
    const block = '~~~ui:check\nq: ready?\na: *Y | N\n~~~';
    const md = '# First\n$block\n# Second\n$block';
    final doc = MdDoc(md);
    final second = fabricBlocks(
      doc.sections[1],
      preceding: doc.fabricPrefix[1],
      repeats: doc.fabricRepeats[1],
    ).single;
    expect(second.hash, fabricBlocks(md).last.hash);
    expect(second.hash, isNot(fabricBlocks(md).first.hash));
  });
  test('same stream inherits state through close, unrelated turns do not', () {
    final store = UiFabricSessionStore();
    const base = '```ui:steps\n1. done\n';
    final b = fabricBlocks(base).single;
    store.bind('a', b);
    store.write('a', b.hash, 'step', '1');
    final next = fabricBlocks('${base}2. two\n```').single;
    store.bind('a', next);
    expect(store.snapshot('a', next.hash)['step'], '1');
    expect(store.snapshot('b', next.hash), isEmpty);
  });
  test('repeated blocks keep separate state, the first keeps its hash', () {
    const steps = '```ui:steps\n1. same\n```\n';
    final blocks = fabricBlocks(
      '$steps$steps- [ ] read\n- [ ] read',
      tier0: true,
    ).toList();
    expect(blocks.map((b) => b.hash).toSet(), hasLength(4));
    expect(blocks.first.hash, fabricBlocks(steps).single.hash);
    final store = UiFabricSessionStore();
    for (final b in blocks.take(2)) {
      store.bind('a', b);
    }
    store.write('a', blocks[1].hash, 'steps', '1');
    expect(store.snapshot('a', blocks.first.hash), isEmpty);
    // A second copy still streaming cannot take the first copy's state.
    store.write('a', blocks.first.hash, 'steps', '1');
    final live = fabricBlocks('$steps```ui:steps\n1. same\n').toList();
    store.bind('a', live.last);
    store.bind('a', blocks[1]);
    expect(store.snapshot('a', blocks.first.hash), {'steps': '1'});
  });
}
