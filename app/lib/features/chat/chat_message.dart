/// One rendered piece of an assistant turn.
class ChatBlock {
  ChatBlock.text([this.text = '']) : kind = 'text';
  ChatBlock.thinking([this.text = '']) : kind = 'thinking';
  ChatBlock.tool({required this.id, required this.name, this.args}) : kind = 'tool', text = '';

  final String kind; // text | thinking | tool
  String text;
  String id = '';
  String name = '';
  Object? args;
  bool running = false;
  bool error = false;
  String result = '';
  Map<String, dynamic>? details;
  int ms = 0;

  List<Map<String, Object?>> get actions {
    final Object? items = details?['actions'];
    return items is List<Object?> ? items.whereType<Map<String, Object?>>().toList() : [];
  }

  Map<String, Object?>? _entry(String key) {
    final Object? value = details?[key];
    return value is Map<String, Object?> ? value : null;
  }

  /// An app operation the bot ran (`details.app`): open, player, prefs or done.
  Map<String, Object?>? get appOp => _entry('app');

  /// A change waiting on a card (`details.proposal`), with its current state.
  Map<String, Object?>? get proposal => _entry('proposal');
}

class ChatMessage {
  ChatMessage.user(this.text) : role = 'user';
  ChatMessage.assistant() : role = 'assistant', text = '';

  final String role;
  final String text;
  String? turnId, runId;
  List<Map> files = [];
  final List<ChatBlock> blocks = [];
  bool streaming = false;
  String? error;
  String? status;
  String? model;
  Map<String, dynamic>? usage;

  ChatBlock? get lastBlock => blocks.isEmpty ? null : blocks.last;
}
