import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/l10n.dart';
import 'api.dart';

typedef ChatTurn = Map<String, dynamic>;

/// Active messages are sent to the runner. Inactive descendants remain local
/// to this conversation and are never appended to the model prompt.
class ConversationStore {
  final inactive = <ChatTurn>[];
  final order = <String>[];
  List<ChatTurn> path = [];
  String? activeLeafId;

  void restore(Map data) {
    path = (data['path'] as List? ?? []).whereType<Map>().map(ChatTurn.from).toList();
    activeLeafId = data['activeLeafId'] as String?;
    inactive
      ..clear()
      ..addAll((data['inactiveTurns'] as List? ?? []).whereType<Map>().map(ChatTurn.from));
    order
      ..clear()
      ..addAll(List<String>.from(data['turnOrder'] ?? const []));
  }

  // The daemon caps both the stored nodes and their order, including forks.
  bool canAppend(List turns, [int count = 1]) =>
      max(order.length, turns.length + inactive.length) + count <= 300;

  void startThread(List turns) {
    turns.clear();
    restore(const {});
  }

  void index(List turns) {
    final ids = {
      for (final turn in [...turns, ...inactive]) turn['id'],
    };
    order.removeWhere((id) => !ids.contains(id));
    String? parent;
    for (final turn in turns) {
      final id = turn['id'] as String;
      if (parent != null) {
        turn['parentId'] = parent;
      } else {
        turn.remove('parentId');
      }
      if (!order.contains(id)) order.add(id);
      parent = id;
    }
    activeLeafId = parent;
  }

  Map<String, dynamic> snapshot(List turns) {
    index(turns);
    return {
      'turns': turns,
      'inactiveTurns': List.of(inactive),
      'activeLeafId': ?activeLeafId,
      'turnOrder': List.of(order),
    };
  }

  void fork(List turns, int at) {
    index(turns);
    inactive.addAll(turns.skip(at).map((t) => ChatTurn.from(t as Map)));
    turns.removeRange(at, turns.length);
    index(turns);
  }

  List<String> versions(List turns, Map turn) {
    final ids = <String>{
      for (final t in [...turns, ...inactive])
        if (t['parentId'] == turn['parentId']) t['id'] as String,
    };
    return order.where(ids.contains).toList();
  }

  void select(List turns, Map turn, String id) {
    if (!versions(turns, turn).contains(id)) return;
    fork(turns, turns.indexOf(turn));
    String? next = id;
    while (next != null) {
      final i = inactive.indexWhere((t) => t['id'] == next);
      if (i < 0) break;
      turns.add(inactive.removeAt(i));
      next = inactive.where((t) => t['parentId'] == next).lastOrNull?['id'] as String?;
    }
    index(turns);
  }
}

class ChatCoreController {
  final store = ConversationStore();
  final files = <Map>[];
  int pendingFiles = 0;
  Future<void> _writing = Future.value();
  String? fileThread;
  Future<void> bindFiles(Api api, String thread) async {
    if (thread == fileThread) return;
    fileThread = thread;
    files.clear();
    pendingFiles = 0;
    await _writing;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('chat.files.$thread') != true) return;
    final saved = await api.get('/api/attachments/draft', {'thread': thread});
    if (fileThread == thread && files.isEmpty && saved is List) {
      files.addAll(saved.whereType<Map>());
    }
  }

  Future<void> persistFiles(Api api, String thread) {
    final snapshot = List.of(files);
    return _writing = _writing.catchError((Object _) {}).then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await api.post('/api/attachments/draft', {'target': thread, 'files': snapshot});
      if (snapshot.isEmpty) {
        await prefs.remove('chat.files.$thread');
      } else {
        await prefs.setBool('chat.files.$thread', true);
      }
    });
  }

  void sentFiles(Api api, String thread) {
    if (files.isEmpty || thread != fileThread) return;
    files.clear();
    persistFiles(api, thread).catchError((Object _) {});
  }

  static String runId() =>
      List.generate(16, (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  bool canSend(TextEditingValue value) => value.text.trim().isNotEmpty && value.composing.isCollapsed;
  Future<String> draft(String thread) async =>
      (await SharedPreferences.getInstance()).getString('chat.draft.$thread') ?? '';
  Future<void> saveDraft(String thread, String value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value.isEmpty) {
      await prefs.remove('chat.draft.$thread');
    } else {
      await prefs.setString('chat.draft.$thread', value);
    }
  }
}

Future<String?> editChatQuestion(BuildContext context, String text) async {
  var value = text;
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(l10n.chatEdit),
      content: TextFormField(initialValue: text, autofocus: true, maxLines: 5, onChanged: (v) => value = v),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(l10n.commonCancel)),
        FilledButton(
          onPressed: () {
            if (value.trim().isNotEmpty) Navigator.pop(c, value.trim());
          },
          child: Text(l10n.commonRegenerate),
        ),
      ],
    ),
  );
}
