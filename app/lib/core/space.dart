import 'api.dart';

class Space {
  final bool personal;
  Space(Map json)
    : personal = json['personal'] == true, id = json['spaceId'] as String,
      courseId = json['courseId'] as String?,
      title = json['title'] as String,
      state = json['state'] as String,
      roots = List<String>.from(json['materialRoots'] ?? const []),
      timelines = List<Map>.from(json['timelineMaterials'] ?? const []),
      canvases = List<String>.from(json['canvases'] ?? const []),
      conversations = List<String>.from(json['conversations'] ?? const []),
      linkedCanvases = List<String>.from(json['linkedCanvases'] ?? const []),
      capabilities = List<String>.from(json['capabilities'] ?? const []);
  final String id, title, state;
  final String? courseId;
  final List<String> roots,
      canvases,
      conversations,
      linkedCanvases,
      capabilities;
  final List<Map> timelines;
}

extension SpaceApi on Api {
  Future<String> spaceIdFor([String? courseId]) async {
    final catalog = await spaces();
    return catalog.singleWhere((s) => courseId == null ? s.personal : s.courseId == courseId).id;
  }

  Future<List<Space>> spaces() async =>
      (await get('/api/spaces') as List).cast<Map>().map(Space.new).toList();

  Future<Space> changeSpace(
    String id,
    String action, {
    String? canvasId,
    String? path,
    bool confirm = false,
  }) async {
    final result = await post('/api/spaces/${Uri.encodeComponent(id)}', {
      'action': action,
      'canvasId': ?canvasId,
      'path': ?path,
      'confirm': confirm,
    }) as List;
    return Space(result.single as Map);
  }
}
