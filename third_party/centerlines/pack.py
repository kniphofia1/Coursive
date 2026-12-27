"""Run with Python 3, MakeMeAHanzi and hershey-fonts source directories, and a destination."""
import json
import struct
import sys
from pathlib import Path

han, hershey, output = map(Path, sys.argv[1:])
output.mkdir(parents=True, exist_ok=True)


def write(name, glyphs, notice):
    # NUL-ended notice, count, sorted (code point, absolute byte offset), paths.
    head = notice.encode() + b'\0' + struct.pack('<I', len(glyphs))
    table, paths = bytearray(), bytearray()
    for char, strokes in sorted(glyphs.items()):
        table.extend(struct.pack('<II', ord(char), len(head) + len(glyphs) * 8 + len(paths)))
        paths.append(len(strokes))
        for stroke in strokes:
            paths.append(len(stroke))
            for x, y in stroke:
                paths.extend((x, y))
    (output / name).write_bytes(head + table + paths)
    print(name, len(glyphs), len(head + table + paths))


def quantize(n):
    return max(0, min(255, round(n / 4)))


cjk = {}
for row in (han / 'graphics.txt').read_text().splitlines():
    g = json.loads(row)
    cjk[g['character']] = [[(quantize(x), quantize(900 - y)) for x, y in path]
                            for path in g['medians']]
write('han.bin', cjk, '2026-12-27 Coursive: MakeMeAHanzi graphics converted to 8-bit medians. '
      'Copyright (C) 1999 Arphic Technology Co., Ltd. ARPHIC PUBLIC LICENSE, see ARPHICPL.TXT.')


def simplex(name, start, alphabet):
    rows = (hershey / 'hershey-fonts' / (name + '.jhf')).read_text().splitlines()
    for i, char in enumerate(alphabet, start - 32):
        data = rows[i][10:]
        if data:
            yield char, [[((ord(s[j]) - 82) * 6 + 128, (ord(s[j+1]) - 82) * 6 + 128)
                          for j in range(0, len(s), 2)] for s in data.split(' R')]


symbols = dict(simplex('rowmans', 33, map(chr, range(33, 127))))
for start, letters in [(65, 'ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ'), (97, 'αβγδεζηθικλμνξοπρστυφχψω')]:
    symbols.update(simplex('greeks', start, letters))
for alias, original in zip('∑∏−μ，。；：（）', 'ΣΠ-μ,.;:()'):
    symbols[alias] = symbols[original]
# Additional geometric operators. Each path is a single pen contact.
symbols.update({
    '→': [[(0, 128), (250, 128)], [(194, 72), (250, 128), (194, 184)]],
    '←': [[(250, 128), (0, 128)], [(56, 72), (0, 128), (56, 184)]],
    '×': [[(40, 40), (216, 216)], [(40, 216), (216, 40)]],
    '±': symbols['+'] + [[(60, 224), (196, 224)]],
    '≠': symbols['='] + [[(80, 210), (176, 46)]],
    '≤': symbols['<'] + [[(60, 224), (196, 224)]],
    '≥': symbols['>'] + [[(60, 224), (196, 224)]],
    '·': [[(128, 128), (129, 129)]],
})
write('simplex.bin', symbols, 'Hershey simplex data, see hershey-fonts.notes. Additional operators by Coursive.')
