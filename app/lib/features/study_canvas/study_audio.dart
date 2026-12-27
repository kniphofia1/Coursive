import 'dart:typed_data';

import '../../core/api.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as file_path;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'study_document.dart';

String recordingTitle(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${l10n.drawerRecordLabel} ${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}-${two(time.minute)}.m4a';
}

String takeKey(String workspace, String cardId) =>
    sha256.convert(utf8.encode('$workspace/$cardId')).toString();

mixin CanvasAudio on MediaBase {
  Future<File> _localTake(String cardId) async {
    final root = await getApplicationSupportDirectory();
    final dir = Directory(file_path.join(root.path, 'recordings'));
    await dir.create(recursive: true);
    final key = takeKey(widget.apiWorkspace, cardId);
    return File(file_path.join(dir.path, '$key.m4a'));
  }

  @override
  Future<void> closeMicrophone(AudioRecorder recorder) async {
    try {
      await recorder.stop();
    } finally {
      await recorder.dispose();
    }
  }

  @override
  Future<void> startRecording() async {
    final d = document;
    if (d == null || recordingTransition || microphone != null || !d.editable(d.activeLayer)) {
      return;
    }
    if (!d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    update(() => recordingTransition = true);
    final recorder = AudioRecorder();
    var owned = false;
    try {
      if (!await recorder.hasPermission()) {
        if (mounted) {
          toast(l10n.studyRecordPermission, kind: ToastKind.warning);
        }
        return;
      }
      if (!mounted || document != d || !d.editable(d.activeLayer)) return;
      final id = studyId(), file = await _localTake(id);
      if (!mounted || document != d) return;
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, numChannels: 1), path: file.path);
      if (!mounted || document != d || !d.editable(d.activeLayer)) return;
      if (!d.canAddObjects()) {
        toast(l10n.studyCardLimit, kind: ToastKind.warning);
        return;
      }
      final now = DateTime.now();
      final card = StudyCard(
        id: id,
        type: 'text',
        layer: d.activeLayer,
        title: recordingTitle(now),
        generation: 'audio-recording',
        rect: Rect.fromCenter(
          center: canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero)),
          width: 380,
          height: 112,
        ),
      );
      d.checkpoint();
      d.cards.add(card);
      microphone = recorder;
      owned = true;
      recordingCard = id;
      recordingStarted = now;
      d.changed();
      await canvasScope.mount.flush(commitEditor: false);
    } catch (e) {
      if (mounted) toast(errorText(e, fallback: l10n.drawerRecordingFailure), kind: ToastKind.error);
    } finally {
      if (!owned) await closeMicrophone(recorder);
      if (mounted) update(() => recordingTransition = false);
    }
  }

  @override
  Future<void> finishRecording() async {
    final recorder = microphone, id = recordingCard, d = document;
    if (recorder == null || id == null || recordingTransition) return;
    update(() {
      recordingTransition = true;
      microphone = null;
      recordingCard = null;
    });
    try {
      await closeMicrophone(recorder);
      if (!mounted || d == null || document != d) return;
      final card = d.cards.where((c) => c.id == id).firstOrNull;
      if (card != null) await _publishTake(d, card);
    } catch (e) {
      if (mounted) toast(errorText(e, fallback: l10n.drawerRecordingFailure), kind: ToastKind.error);
    } finally {
      if (mounted) update(() => recordingTransition = false);
    }
  }

  Future<void> _publishTake(StudyDocument d, StudyCard card) async {
    final file = await _localTake(card.id);
    if (!mounted || document != d) return;
    if (!await file.exists()) {
      if (mounted) toast(l10n.studyRecordMissing, kind: ToastKind.warning);
      return;
    }
    if (!mounted || document != d) return;
    await canvasScope.transfer.fillImport(
      d,
      card,
      StudyImportFile(card.title, file.length, file.openRead),
      null,
      false,
    );
    if (!mounted || document != d) return;
    final saved = d.cards.where((c) => c.id == card.id && c.type == 'video').firstOrNull;
    if (saved != null && await canvasScope.mount.flush(commitEditor: false)) await file.delete();
  }

  @override
  Widget recordingBody(StudyCard card) {
    if (canvasScope.transfer.importProgress.containsKey(card.id)) {
      return canvasScope.transfer.importBody(card);
    }
    final active = recordingCard == card.id;
    final start = recordingStarted;
    return Center(
      child: TextButton.icon(
        icon: Icon(active ? Icons.stop_circle_outlined : Icons.mic_outlined),
        onPressed: recordingTransition
            ? null
            : () => active ? finishRecording() : _publishTake(document!, card),
        label: active && start != null
            ? StreamBuilder<int>(
                stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
                builder: (context, snapshot) {
                  final elapsed = DateTime.now().difference(start);
                  final seconds = elapsed.inSeconds.remainder(60).toString().padLeft(2, '0');
                  return Text('${l10n.studyRecordStop}  ${elapsed.inMinutes}:$seconds');
                },
              )
            : Text(l10n.studyRecordRecover),
      ),
    );
  }
}

/// A short push-to-talk take stays in memory. Only a separate, one-shot tap
/// can authorize retrying that exact take without an installed local model.
class DrawerVoice extends StatefulWidget {
  const DrawerVoice({
    super.key,
    required this.api,
    required this.append,
    required this.warn,
    required this.enabled,
  });
  final Api api;
  final ValueChanged<String> append, warn;
  final bool enabled;
  @override
  State<DrawerVoice> createState() => _DrawerVoiceState();
}

class _DrawerVoiceState extends State<DrawerVoice> with WidgetsBindingObserver {
  AudioRecorder? _recorder;
  final _pcm = BytesBuilder();
  StreamSubscription<Uint8List>? _stream;
  Timer? _limit;
  bool _pressed = false, _waiting = false;
  String? _retry;
  int? _pointer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _retry = null;
      unawaited(_release(cancel: true));
    }
  }

  Future<void> _start(int pointer) async {
    if (!widget.enabled || _pressed || _waiting || _recorder != null) return;
    _pointer = pointer;
    _pcm.clear();
    setState(() {
      _pressed = true;
      _retry = null;
    });
    final mic = AudioRecorder();
    _recorder = mic;
    try {
      if (!await mic.hasPermission()) {
        if (mounted) widget.warn(l10n.studyRecordPermission);
        return;
      }
      if (!mounted || !_pressed) return;
      final audio = await mic.startStream(
        const RecordConfig(encoder: AudioEncoder.pcm16bits, numChannels: 1, sampleRate: 16000),
      );
      if (!mounted || !_pressed) {
        await mic.cancel();
        return;
      }
      _stream = audio.listen((bytes) {
        if (_pcm.length + bytes.length <= 1920000) _pcm.add(bytes);
      }, onError: (Object error) => unawaited(_release(cancel: true)));
      _limit = Timer(const Duration(seconds: 60), _release);
    } catch (e) {
      if (mounted) widget.warn(errorText(e, fallback: l10n.drawerVoiceFailure));
    } finally {
      if (_stream == null && _recorder == mic) {
        _recorder = null;
        await mic.dispose();
        if (mounted) setState(() => _pressed = false);
      }
    }
  }

  Future<void> _release({bool cancel = false}) async {
    final mic = _recorder, stream = _stream;
    _limit?.cancel();
    _pointer = null;
    _pressed = false;
    if (mounted) setState(() {});
    if (mic == null || stream == null) return;
    _recorder = null;
    _stream = null;
    _waiting = true;
    try {
      await mic.stop();
      if (!cancel && mounted && _pcm.length >= 3200) await _transcribe(base64Encode(_pcm.takeBytes()));
    } catch (e) {
      if (mounted) widget.warn(errorText(e, fallback: l10n.drawerVoiceFailure));
    } finally {
      await stream.cancel();
      await mic.dispose();
      _pcm.clear();
      if (mounted) setState(() => _waiting = false);
    }
  }

  Future<void> _transcribe(String audio, {bool cloud = false}) async {
    if (!mounted) return;
    setState(() {
      _waiting = true;
      _retry = null;
    });
    try {
      final result = await widget.api.post('/api/asr/transcribe', {
        'pcm': audio,
        'allow_cloud': cloud,
      }, const Duration(minutes: 2));
      if (mounted) widget.append(result['text'] as String);
    } catch (e) {
      if (!mounted) return;
      if (!cloud && e is ApiError && e.status == 412) {
        setState(() => _retry = audio);
        widget.warn(l10n.drawerCloudOnce);
      } else {
        widget.warn(errorText(e, fallback: l10n.drawerVoiceFailure));
      }
    } finally {
      if (mounted) setState(() => _waiting = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pressed = false;
    _limit?.cancel();
    final mic = _recorder;
    if (mic != null && _stream != null) {
      _recorder = null;
      unawaited(_stream!.cancel());
      unawaited(mic.cancel().whenComplete(mic.dispose));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final retry = _retry;
    if (retry != null) {
      return PopupMenuButton<bool>(
        tooltip: l10n.drawerCloudOnce,
        icon: const Icon(Icons.cloud_upload_outlined, size: 18),
        onSelected: (allowed) {
          if (allowed) {
            unawaited(_transcribe(retry, cloud: true));
          } else {
            setState(() => _retry = null);
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: true, child: Text(l10n.drawerCloudOnce)),
          PopupMenuItem(value: false, child: Text(l10n.commonCancel)),
        ],
      );
    }
    return Tooltip(
      message: l10n.drawerPTT,
      triggerMode: TooltipTriggerMode.manual,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _start(e.pointer),
        onPointerUp: (e) {
          if (e.pointer == _pointer) unawaited(_release());
        },
        onPointerCancel: (e) {
          if (e.pointer == _pointer) unawaited(_release(cancel: true));
        },
        child: SizedBox.square(
          dimension: 36,
          child: Icon(
            _waiting
                ? Icons.hourglass_top
                : _pressed
                ? Icons.mic
                : Icons.mic_none,
            color: !widget.enabled ? Theme.of(context).disabledColor : _pressed ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant,
            size: 18,
          ),
        ),
      ),
    );
  }
}
