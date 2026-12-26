import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../l10n/l10n.dart';

class HandwritingFontManager extends ChangeNotifier {
  HandwritingFontManager({
    this.directory = getApplicationSupportDirectory,
    this.download = _fetch,
    this.register = _register,
  });
  static final instance = HandwritingFontManager();
  static const digests = {
    'lxgw': '2d73eea94ad808999d90c0000c239a84a33b09d4bc6ab6c5b8bbf1eda8a7fc8b',
    'caveat': '0bdb6b660482d31531b3945849fba5916b3ef8695da7024a9e6b9ee3c4157988',
    'excalifont': 'dbf2ef84d5a40147d14224ee9b7a696a80cf71678b1b26f54aae651597355ed3',
  };
  static String name(String id) => switch (id) {
    'lxgw' => l10n.inkBeautyCjk,
    'excalifont' => 'Excalifont',
    _ => 'Caveat',
  };
  final Future<Directory> Function() directory;
  final Future<void> Function(File) download;
  final Future<void> Function(String, ByteData) register;
  final ready = <String>{}, failed = <String>{};
  final _pending = <String, Future<bool>>{};
  bool busy(String id) => _pending.containsKey(id);
  String? family(String id) => ready.contains(id) ? 'CoursiveInk-$id' : null;
  static Future<void> _register(String family, ByteData data) async {
    final loader = FontLoader(family)..addFont(Future.value(data));
    await loader.load();
  }

  static Future<void> _fetch(File file) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client.getUrl(
        Uri.https('github.com', '/lxgw/LxgwWenKai/releases/download/v1.530/LXGWWenKai-Regular.ttf'),
      );
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) throw const HttpException('font');
      var total = 0;
      await response
          .timeout(const Duration(seconds: 30))
          .map((data) {
            total += data.length;
            if (total > 32 << 20) throw const FormatException('font size');
            return data;
          })
          .pipe(file.openWrite());
    } finally {
      client.close(force: true);
    }
  }

  Future<File> _cache() async => File('${(await directory()).path}/handwriting/lxgw-1.530.ttf');
  static Future<ByteData> _verified(String path) async {
    final bytes = await Isolate.run(() async {
      final file = File(path);
      if (await file.length() > 32 << 20) throw const FormatException();
      final data = await file.readAsBytes();
      if (sha256.convert(data).toString() != digests['lxgw']) throw const FormatException('digest');
      return data;
    });
    return ByteData.sublistView(bytes);
  }

  Future<ByteData> _wenkai(bool remote) async {
    final file = await _cache();
    if (await file.exists()) {
      try {
        return await _verified(file.path);
      } on FormatException {
        await file.delete();
      }
    }
    if (!remote) throw const FileSystemException();
    await file.parent.create(recursive: true);
    final part = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.part');
    try {
      await download(part);
      final bytes = await _verified(part.path);
      await part.rename(file.path);
      return bytes;
    } finally {
      if (await part.exists()) await part.delete();
    }
  }

  Future<bool> ensure(String id, {bool remote = true}) {
    if (!digests.containsKey(id)) return Future.value(false);
    if (ready.contains(id)) return Future.value(true);
    final job = _pending[id];
    if (job != null) return job;
    final next = _load(id, remote).whenComplete(() {
      _pending.remove(id);
      notifyListeners();
    });
    _pending[id] = next;
    scheduleMicrotask(notifyListeners);
    return next;
  }

  Future<bool> _load(String id, bool remote) async {
    try {
      final data = id == 'lxgw' ? await _wenkai(remote) : await rootBundle.load('assets/handwriting/$id.ttf');
      if (id != 'lxgw' && sha256.convert(Uint8List.sublistView(data)).toString() != digests[id]) {
        throw const FormatException();
      }
      await register('CoursiveInk-$id', data);
      ready.add(id);
      failed.remove(id);
      return true;
    } on Object {
      if (remote) failed.add(id);
      return false;
    }
  }

  Future<void> clear() async {
    if (busy('lxgw')) return;
    final file = await _cache();
    if (await file.exists()) await file.delete();
    ready.remove('lxgw');
    failed.remove('lxgw');
    notifyListeners();
  }
}

class HandwritingSettings extends StatefulWidget {
  const HandwritingSettings({super.key});
  @override
  State<HandwritingSettings> createState() => _FontSettingsState();
}

class _FontSettingsState extends State<HandwritingSettings> {
  final fonts = HandwritingFontManager.instance;
  @override
  void initState() {
    super.initState();
    for (final id in HandwritingFontManager.digests.keys) {
      unawaited(fonts.ensure(id, remote: false));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: fonts,
    builder: (_, _) => Column(
      children: [
        for (final id in HandwritingFontManager.digests.keys)
          ListTile(
            title: Text(HandwritingFontManager.name(id)),
            subtitle: Text(
              fonts.failed.contains(id) ? l10n.inkBeautyFallback : '笔记 · swtch  PCB  fork()  μs',
              style: TextStyle(fontSize: 18, fontFamily: fonts.family(id)),
            ),
            onTap: () async {
              final license = await rootBundle.loadString('assets/handwriting/$id.txt');
              if (context.mounted) showLicensePageForFont(context, id, license);
            },
            trailing: fonts.busy(id)
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : id != 'lxgw'
                ? const Text('OFL 1.1')
                : IconButton(
                    tooltip: fonts.ready.contains(id) ? l10n.inkBeautyCache : l10n.inkBeautyDownload,
                    icon: Icon(fonts.ready.contains(id) ? Icons.delete_outline : Icons.download_outlined),
                    onPressed: () async {
                      if (fonts.ready.contains(id)) {
                        await fonts.clear();
                      } else {
                        await fonts.ensure(id);
                      }
                    },
                  ),
          ),
      ],
    ),
  );
  void showLicensePageForFont(BuildContext context, String id, String text) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(HandwritingFontManager.name(id)),
        content: SingleChildScrollView(child: SelectableText(text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
  }
}
