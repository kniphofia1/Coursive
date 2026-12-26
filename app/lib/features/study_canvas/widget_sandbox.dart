import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../../core/study_reference.dart';

bool validWidgetSource(String format, String text) =>
    (format == 'html' || format == 'svg') &&
    text.length <= 256 << 10 &&
    text.trim().isNotEmpty &&
    utf8.encode(text).length <= 256 << 10;

bool validWidgetState(String raw) {
  if (raw.length > 16384 || utf8.encode(raw).length > 16384) return false;
  bool within(Object? v, int level) {
    if (v is num) return v.isFinite;
    if (v is Map) v = v.values;
    return v is! Iterable || level < 32 && v.every((x) => within(x, level + 1));
  }

  try {
    final value = jsonDecode(raw);
    return value is Map && within(value, 0);
  } on FormatException {
    return false;
  }
}

final _destination = RegExp(
  r'^coursive://(?:(?:seek|lecture/[\w:-]{1,100})\?t=[0-9]{1,8}|card/[\w:-]{1,100}|canvas/[\w:-]{1,100}/[\w:-]{1,100}(?:\?page=[1-9][0-9]{0,6})?)$',
);

CoursiveRef? widgetJump(String link) => _destination.hasMatch(link) ? CoursiveRef.parse(link) : null;

Map<String, String> widgetColors(ColorScheme scheme) {
  String color(Color c) => '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';
  final dark = scheme.brightness == Brightness.dark;
  return {
    '--bg': 'transparent',
    '--card': color(scheme.surface),
    '--card-border': color(scheme.outlineVariant),
    '--border': color(scheme.outline),
    '--fg': color(scheme.onSurface),
    '--muted': color(scheme.onSurfaceVariant),
    '--primary': color(scheme.primary),
    '--primary-fg': color(scheme.onPrimary),
    '--secondary': color(scheme.secondary),
    '--accent': color(scheme.tertiary),
    '--success': dark ? '#6cd997' : '#167346',
    '--warning': dark ? '#f5bd66' : '#995700',
    '--error': color(scheme.error),
    '--chart-1': 'var(--primary)',
    '--chart-2': 'var(--accent)',
    '--chart-3': 'var(--success)',
    '--chart-4': 'var(--warning)',
    '--chart-5': 'var(--error)',
    '--chart-6': 'var(--secondary)',
    'color-scheme': dark ? 'dark' : 'light',
  };
}

const _escape = HtmlEscape();
const _vectors = {
  'svg',
  'g',
  'defs',
  'linearGradient',
  'radialGradient',
  'stop',
  'circle',
  'rect',
  'ellipse',
  'line',
  'polyline',
  'polygon',
  'path',
  'text',
  'tspan',
  'title',
  'desc',
};
const _paint = {
  'id',
  'viewBox',
  'width',
  'height',
  'preserveAspectRatio',
  'd',
  'x',
  'y',
  'dx',
  'dy',
  'x1',
  'y1',
  'x2',
  'y2',
  'cx',
  'cy',
  'r',
  'rx',
  'ry',
  'points',
  'transform',
  'opacity',
  'fill',
  'fill-opacity',
  'fill-rule',
  'stroke',
  'stroke-width',
  'stroke-linejoin',
  'stroke-linecap',
  'stroke-opacity',
  'stroke-dasharray',
  'stroke-dashoffset',
  'text-anchor',
  'font-size',
  'font-weight',
  'font-family',
  'offset',
  'stop-color',
  'stop-opacity',
  'gradientUnits',
  'gradientTransform',
  'fx',
  'fy',
  'color',
};
const _elements = {
  'article',
  'main',
  'aside',
  'div',
  'span',
  'section',
  'header',
  'footer',
  'p',
  'small',
  'em',
  'i',
  'b',
  'strong',
  'pre',
  'code',
  'blockquote',
  'br',
  'hr',
  'label',
  'button',
  'input',
  'textarea',
  'select',
  'option',
  'output',
  'canvas',
  'meter',
  'progress',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'ul',
  'ol',
  'li',
  'table',
  'thead',
  'tbody',
  'tr',
  'th',
  'td',
  'details',
  'summary',
  'sub',
  'sup',
  'img',
};
const _attrs = {
  'class',
  'style',
  'title',
  'name',
  'placeholder',
  'type',
  'value',
  'min',
  'max',
  'step',
  'checked',
  'selected',
  'disabled',
  'hidden',
  'readonly',
  'for',
  'role',
  'open',
  'rows',
  'cols',
  'colspan',
  'rowspan',
  'maxlength',
  'tabindex',
  'alt',
};
final _localPaint = RegExp(r'^url\(#[a-zA-Z_][\w.-]{0,127}\)$');
final _safeName = RegExp(r'^(data|aria)-[a-z0-9_-]+$');

// Serialize a new tree, never interpolate an input document into host markup.
// Native vector output deliberately excludes CSS, images, reference chains
// and foreign namespaces. The HTML renderer has its own opaque origin.
String _markup(String source, {String? nonce}) {
  final vector = nonce == null;
  if (source.isEmpty ||
      source.length > 256 << 10 ||
      utf8.encode(source).length > 256 << 10 ||
      source.contains('\x00') ||
      vector && RegExp('<!(doctype|entity)', caseSensitive: false).hasMatch(source) ||
      !vector && source.contains('<!--')) {
    throw const FormatException();
  }
  final tree = html.parse(source);
  final out = StringBuffer();
  var scripts = 0, styles = 0, nodes = 0;
  void write(dom.Node node, int depth) {
    if (depth > 64 || ++nodes > 16000) throw const FormatException();
    if (node is dom.Text) {
      out.write(_escape.convert(node.data));
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName!;
    if (!vector && (tag == 'style' || tag == 'script')) {
      final raw = node.text;
      if (node.attributes.containsKey('src') ||
          RegExp(r'</(?:script|style)|<!--', caseSensitive: false).hasMatch(raw)) {
        throw const FormatException();
      }
      if (tag == 'script') {
        scripts++;
        out.write('<script nonce="$nonce">$raw</script>');
      } else {
        styles++;
        out.write('<style>$raw</style>');
      }
      return;
    }
    if (!_vectors.contains(tag) && (vector || !_elements.contains(tag))) return;
    out.write('<$tag');
    for (final e in node.attributes.entries) {
      final key = e.key.toString(), value = e.value;
      if (!_paint.contains(key) &&
          (vector ||
              !_attrs.contains(key) &&
                  !_safeName.hasMatch(key) &&
                  !(tag == 'img' && key == 'src' && value.startsWith('data:image/')))) {
        continue;
      }
      if (vector &&
          (value.contains('\\') ||
              value.contains('/*') ||
              RegExp('url|:|/', caseSensitive: false).hasMatch(value) && !_localPaint.hasMatch(value))) {
        continue;
      }
      if (!vector &&
          tag == 'input' &&
          key == 'type' &&
          !const {'text', 'number', 'range', 'checkbox', 'radio', 'button', 'color'}.contains(value)) {
        continue;
      }
      out.write(' $key="${_escape.convert(value)}"');
    }
    out.write('>');
    if (!const {'input', 'br', 'hr', 'img'}.contains(tag)) {
      for (final child in node.nodes) {
        write(child, depth + 1);
      }
      out.write('</$tag>');
    }
  }

  if (vector) {
    final root = tree.body?.children.singleOrNull;
    if (root == null || root.localName != 'svg') throw const FormatException();
    write(root, 0);
  } else {
    for (final part in [tree.head!, tree.body!]) {
      for (final node in part.nodes) {
        write(node, 0);
      }
    }
    int ends(String name) => RegExp('</$name', caseSensitive: false).allMatches(source).length;
    if (scripts != ends('script') || styles != ends('style')) {
      throw const FormatException();
    }
  }
  return out.toString();
}

String cleanWidgetSvg(String source) => _markup(source);

String _json(Object value) => jsonEncode(value).replaceAll('<', r'\u003c');

String widgetPage(
  String source,
  String state,
  Map<String, String> theme, {
  String title = "",
  bool preview = false,
  double initialScale = 1,
}) {
  // Android may cache a clipped iframe backing surface if the first scale
  // arrives only after page finish. Size the first paint at the live zoom.
  final scale = !preview && initialScale.isFinite && initialScale > 0 ? initialScale : 1.0;
  final rng = Random.secure();
  final nonce = base64Encode(List.generate(24, (_) => rng.nextInt(256)));
  final body = _markup(source, nonce: nonce);
  final initial = validWidgetState(state) ? state : '{}';
  // Both policies apply. A valid nonce admits inline script, while the
  // second policy blocks script URLs even if running code reuses that nonce.
  final csp =
      '''<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: blob:; font-src data:; style-src 'unsafe-inline'; script-src 'nonce-$nonce'; frame-src 'none'; connect-src 'none'; worker-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'">
<meta http-equiv="Content-Security-Policy" content="script-src 'unsafe-inline'; script-src-attr 'none'">
<meta name="referrer" content="no-referrer"><meta http-equiv="x-dns-prefetch-control" content="off">''';
  final frame =
      '''<!doctype html><html><head><meta charset="utf-8">$csp
<style>
*{box-sizing:border-box;min-width:0}
body{margin:0;padding:clamp(12px,3vw,24px);font:14px/1.6 system-ui;color:var(--fg);background:var(--card);overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
:where(h1,h2,h3,p){margin:.3em 0 .65em}h1{font-size:1.22rem;line-height:1.3}
button,input,textarea,select{font:inherit;accent-color:var(--primary);border:1px solid var(--card-border);border-radius:10px;color:inherit;background:var(--card);padding:.44em .85em;max-width:100%}
button{cursor:pointer;color:var(--primary);background:color-mix(in srgb,var(--primary) 9%,var(--card));font-weight:550;transition:background .14s}
button:hover{background:color-mix(in srgb,var(--primary) 16%,var(--card))}
button[aria-pressed=true],button[aria-selected=true],button.primary{background:var(--primary);color:var(--primary-fg)}
h2,h3{font-weight:650;line-height:1.32;text-wrap:balance}small,figcaption{color:var(--muted)}
figure{margin:1em auto}math{font-size:1.12em}output{font-variant-numeric:tabular-nums;font-weight:600}
:focus-visible{outline:2px solid var(--primary);outline-offset:2px}
[data-focus]{cursor:pointer;transition:background-color .12s,box-shadow .12s}
[data-focus].coursive-focus{background-color:color-mix(in srgb,var(--primary) 15%,transparent);box-shadow:0 0 0 2px var(--primary);border-radius:4px}
svg [data-focus].coursive-focus{filter:drop-shadow(0 0 3px var(--primary));stroke:var(--primary)}
@media(prefers-reduced-motion:reduce){[data-focus]{transition:none}}
:where([role=tablist],.segmented){display:flex;gap:4px;flex-wrap:wrap;padding:4px;border-radius:18px;background:color-mix(in srgb,var(--fg) 5%,transparent)}
:where([role=tablist],.segmented) button{border:0;border-radius:99px}
input[type=range]{cursor:pointer;width:100%;padding:0;border:0}
code,pre,kbd{font: .93em/1.55 ui-monospace,Menlo,Consolas,monospace;white-space:pre-wrap}
canvas,svg,img{max-width:100%}table{width:100%;border-collapse:separate;border-spacing:0;border:1px solid var(--card-border);border-radius:12px;overflow:hidden}
td,th{padding:.48em .7em;text-align:start}th{color:var(--muted);font-weight:550}tr+tr td,thead+tbody tr:first-child td{border-top:1px solid var(--card-border)}
</style>
<script nonce="$nonce">(()=>{
  for (const key of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport','open']) {
    Object.defineProperty(window,key,{value:undefined,configurable:false,writable:false});
  }
  const apply = theme => {
    for(const [k,v] of Object.entries(theme))document.documentElement.style.setProperty(k,v);
    dispatchEvent(new CustomEvent('themechange',{detail:theme}));
  };
  apply(${_json(theme)});
  addEventListener('message', e=>{if(e.source===parent && e.data?.theme)apply(e.data.theme)});
  let state=JSON.parse(${_json(initial)});
  const send = data => parent.postMessage(data,'*');
  let pinned='', last='', failed=false;
  const highlight = key => {
    if (last===key) return;
    last=key;
    document.querySelectorAll('[data-focus]').forEach(el=>{
      el.classList.toggle('coursive-focus',!!key && el.getAttribute('data-focus')===key);
    });
  };
  const keyOf = el => el?.closest?.('[data-focus]')?.getAttribute('data-focus')||'';
  document.addEventListener('pointerover',e=>{if(e.pointerType!=='touch')highlight(keyOf(e.target)||pinned)},true);
  document.addEventListener('pointerout',e=>highlight(keyOf(e.relatedTarget)||pinned),true);
  document.addEventListener('focusin',e=>highlight(keyOf(e.target)||pinned),true);
  document.addEventListener('focusout',()=>highlight(pinned),true);
  document.addEventListener('click',e=>{
    const k=keyOf(e.target);
    pinned=k===pinned?'':k;
    highlight(pinned);
  },true);
  const reportError = () => {
    if (!failed) send({diagnostic:'script'});
    failed=true;
  };
  window.onerror=reportError;
  addEventListener('unhandledrejection',reportError);
  let overflow=false, queued=false;
  const measure = () => {
    if (queued) return;
    queued=true;
    requestAnimationFrame(()=>{
      queued=false;
      const over=document.documentElement.scrollWidth>document.documentElement.clientWidth+2;
      if (over!==overflow) send({diagnostic:over?'overflow':'fit'});
      overflow=over;
      send({height:Math.ceil(document.body.getBoundingClientRect().height)});
    });
  };
  const bounded = (v,n=0) => !v || typeof v!=='object' || n<32 && Object.values(v).every(x=>bounded(x,n+1));
  Object.defineProperty(window,'coursive',{value:Object.freeze({
    getState:()=>JSON.parse(JSON.stringify(state)),
    saveState(patch){
      if (!patch || typeof patch!=='object'||Array.isArray(patch))return false;
      try {
        const raw=JSON.stringify({...state,...patch});
        if (new TextEncoder().encode(raw).length>16384)return false;
        const next=JSON.parse(raw);
        if (!next||typeof next!=='object'||Array.isArray(next)||!bounded(next))return false;
        state=next;
        send({state});
        return true;
      }catch{return false}
    },
    jump(uri){if(typeof uri==='string' && uri.length<=256)send({jump:uri})}
  })});
  addEventListener('DOMContentLoaded',()=>{
    const heading=document.querySelector('body>h1:first-child,body>main:first-child>h1:first-child');
    if(heading && heading.textContent.trim()===${_json(title)})heading.hidden=true;
    new ResizeObserver(measure).observe(document.body);
    new MutationObserver(measure).observe(document.body,{subtree:true,childList:true,attributes:true,characterData:true});
    addEventListener('resize',measure);
    measure();
  });
})();</script></head><body>$body</body></html>''';
  return '''<!doctype html><html style="--view-scale:$scale"><head><meta charset="utf-8">$csp
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body{margin:0;overflow:hidden}
iframe{position:absolute;left:0;top:0;border:0;transform-origin:0 0;
width:calc(100% / var(--view-scale,1));height:calc(100% / var(--view-scale,1));
transform:scale(var(--view-scale,1))}</style></head><body>
<script nonce="$nonce">
addEventListener('message',e=>{
  if(e.source!==document.querySelector('iframe')?.contentWindow)return;
  if(${preview ? 'true' : 'false'}){
    if(Number.isFinite(e.data?.height))document.querySelector('iframe').style.height=Math.min(1800,Math.ceil(e.data.height))+'px';
    return;
  }
  try{const raw=JSON.stringify(e.data);if(raw.length<=16416)window.WidgetBridge.postMessage(raw)}catch{}
});
</script><iframe sandbox="allow-scripts" srcdoc="${_escape.convert(frame)}"></iframe></body></html>''';
}
