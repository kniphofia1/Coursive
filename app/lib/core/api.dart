import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import 'library_session.dart';
import 'atomic_output.dart';

class ApiError implements Exception {
  ApiError(this.status, this.message, {this.captcha = false});
  final int status;
  final String message;
  final bool captcha;
  @override
  String toString() => message;
}

/// A local failure whose message is already written for the learner.
class UserFacingError implements Exception {
  const UserFacingError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The text to show for a failed request or action. Daemon answers and
/// [UserFacingError] carry their own message, a timeout or lost connection
/// gets its own sentence, and anything else is shown as [fallback]
/// so raw exceptions and local paths stay out of the interface.
String errorText(Object error, {String? fallback}) {
  if (error is FormatException || error is StateError) {
    final message = error is FormatException ? error.message : (error as StateError).message;
    return errorText(ApiError(0, message), fallback: fallback);
  }
  if (error is ApiError) {
    final text = error.message.trim();
    if (text == 'WebDAV 账号或应用密码不正确') return l10n.syncAccountRejected;
    // A response may contain an upstream HTTP body, a local path or an
    // exception. Only short, plain learner-facing messages are suitable.
    if (text.length <= 160 && RegExp(r'[\u3400-\u9fff]').hasMatch(text) &&
        !RegExp(r'[{}\[\]<>\r\n/\\]|\b(?:HTTP|exception|token|authorization|bearer|secret|password|api.key|stack|errno)|密钥|令牌|密码|验证码|凭据|密文|认证头|(?:sk-|ghp_|Bearer\s)|\S+@\S+\b|[a-zA-Z0-9_-]{30,}',caseSensitive:false).hasMatch(text)) {
      return text;
    }
    return switch (error.status) {
      401 => l10n.stateSessionExpired,
      403 => l10n.actionPermission,
      404 => l10n.actionMissing,
      408 || 504 => l10n.commonTimedOut,
      409 => l10n.actionConflict,
      413 => l10n.actionTooLarge,
      429 => l10n.actionRate,
      _ => fallback ?? l10n.commonTryAgain,
    };
  }
  if (error is UserFacingError) return error.message;
  if (error is FileSystemException) return l10n.actionFileAccess;
  if (error is TimeoutException) return l10n.commonTimedOut;
  if (error is http.ClientException || error is SocketException) {
    return l10n.commonConnectionFailed;
  }
  return fallback ?? l10n.commonTryAgain;
}

typedef ApiCall = Future<dynamic> Function(
  String method,
  String path, [
  Object? body,
]);

/// HTTP client for daemon (and the agent host behind /agent).
class Api {
  Api(this.baseUrl, this.token, {this.providerSettingsKey,this.session=const LibrarySession('',0)});
 final LibrarySession session;
 final leases=LibraryLeaseRegistry();
 void close()=>_client.close();
 Future<void> quiesce()=>leases.quiesce(()async{
 while(_readingWrites.isNotEmpty){await Future.wait(_readingWrites.values.toList());}
 });
 Future<Map> upgradeStatus() async=>await get('/api/upgrade/status') as Map;
 Future<Map> preflightLibrary(String source) async=>await post('/api/upgrade/preflight',{'source':source},const Duration(hours:2)) as Map;
 Future<Map> importLibrary(String source) async=>await post('/api/upgrade/start',{'source':source}) as Map;
 Future<void> acknowledgeSwitch(String id, {bool ready=true}) async{await post('/api/upgrade/${Uri.encodeComponent(id)}/quiesced',{'ready':ready});}
 Future<void> cleanupLibraryBackup()async{await post('/api/upgrade/cleanup',{'confirm':true,'libraryId':session.libraryId,'epoch':session.epoch},const Duration(hours:2));}
  final String? providerSettingsKey;
  final String baseUrl;
  final String token;
  late final _client=LibraryClient(session,leases);

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
  };

  Uri uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl$path')
          .replace(queryParameters: query?.isEmpty ?? true ? null : query);

  /// URL usable by media players and image loaders.
  String fileUrl(String rel) =>
      '$baseUrl/files/${rel.split('/').map(Uri.encodeComponent).join('/')}?token=$token';

  /// Local approved material bytes for a recoverable canvas crop. Credentials
  /// remain in the header; bound the stream before decoding an image.
  Future<Uint8List> studyImageBytes(String rel) async {
    final request = http.Request(
      'GET',
      uri('/files/${rel.split('/').map(Uri.encodeComponent).join('/')}'),
    )..headers['Authorization'] = 'Bearer $token';
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      await response.stream.listen(null).cancel();
      throw ApiError(response.statusCode, l10n.studyVisualReadFailed);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      if (bytes.length + chunk.length > 8 * 1024 * 1024) {
        throw FormatException(l10n.studyVisualFileTooLarge);
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  Future<Uint8List> profileAvatarBytes() => _profileImageRequest(null);

  Future<Map> putProfileAvatar(
    Uint8List image,
    Map profile,
    int expected, {
    bool adopt = false,
  }) async {
    final response = await _profileImageRequest(
      image,
      profile: profile,
      expected: expected,
      adopt: adopt,
    );
    return jsonDecode(utf8.decode(response)) as Map;
  }

  Future<Uint8List> _profileImageRequest(
    Uint8List? image, {
    Map? profile,
    int? expected,
    bool adopt = false,
  }) async {
    final request =
        http.Request(
            image == null ? 'GET' : 'PUT',
            uri('/api/profile/avatar', {
              if (expected != null) 'expected_updated_at': '$expected',
              if (adopt) 'adopt': '1',
            }),
          )
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $token';
    if (image != null) {
      request.headers['Content-Type'] = 'application/octet-stream';
      request.headers['X-Coursive-Profile'] = base64Encode(
        utf8.encode(jsonEncode(profile)),
      );
      request.bodyBytes = image;
    }
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw ApiError(response.statusCode, l10n.studyVisualReadFailed);
    }
    final bytes = BytesBuilder(copy: false);
    final limit = image == null ? 4 << 20 : 16 << 10;
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      if (bytes.length + chunk.length > limit) {
        throw FormatException(l10n.studyVisualFileTooLarge);
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  /// One request by method; paths may carry a query string. Widgets take
  /// this as an [ApiCall] so tests can answer without a daemon.
  Future<dynamic> call(String method, String path, [Object? body]) {
    final u = Uri.parse(path);
    return _send(
      method,
      u.path,
      body: method == 'GET' || method == 'DELETE' ? null : body ?? const {},
      query: u.queryParameters,
    );
  }

  // Only detached canvas payloads cross an isolate boundary. Keeping these
  // functions free of client state also keeps sockets and headers out of it.
  Future<String> encodeCanvasText(Map<String, dynamic> document) =>
      Isolate.run(() => jsonEncode(document));

  static Future<List<int>> _canvasBytes(Object document) =>
      Isolate.run(() => JsonUtf8Encoder().convert(document));

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
    bool providerSettings = false,
    Future<void>? abort,
  }) {
 Future<dynamic> send()=>_request(method,path,body:body,query:query,timeout:timeout,providerSettings:providerSettings,abort:abort);
 if(method=='GET'||path.startsWith('/api/upgrade/'))return send();
 return leases.write(send);
 }

  Future<dynamic> _request(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
    bool providerSettings = false,
    Future<void>? abort,
  }) async {
    final req = http.AbortableRequest(
      method,
      uri(path, query),
      abortTrigger: abort,
    )..headers.addAll(_headers);
    if (providerSettings && providerSettingsKey != null) {
      req.headers['X-Coursive-Settings'] = providerSettingsKey!;
      req.followRedirects = false;
    }
    if (body != null) {
      if (method == 'PUT' &&
          path.startsWith('/api/canvases/') &&
          path.endsWith('/document')) {
        req.bodyBytes = await _canvasBytes(body);
      } else {
        req.body = jsonEncode(body);
      }
    }
    final streamed = await _client
        .send(req)
        .timeout(timeout ?? const Duration(seconds: 90));
    final res = await http.Response.fromStream(streamed);
    final text = utf8.decode(res.bodyBytes);
    Object? data;
    try {
      data = text.isEmpty ? null : jsonDecode(text);
    } catch (_) {
      data = text;
    }
    if (res.statusCode >= 400) {
      final msg = data is Map && data['error'] != null
          ? data['error'].toString()
          : 'HTTP ${res.statusCode}';
      throw ApiError(
        res.statusCode,
        msg,
        captcha: data is Map && data['captcha'] == true,
      );
    }
    return data;
  }

  /// Only the native settings form may authorize a model credential or destination.
  Future<dynamic> saveProvider(
    String id,
    Object body, {
    bool keyOnly = false,
  }) => _send(
    'PUT',
    '/agent/providers/${Uri.encodeComponent(id)}${keyOnly ? '/key' : ''}',
    body: body,
    providerSettings: true,
  );
  Future<dynamic> removeProvider(String id) => _send(
    'DELETE',
    '/agent/providers/${Uri.encodeComponent(id)}',
    providerSettings: true,
  );
  Future<dynamic> discoverProvider(Object body) =>
      _send('POST', '/agent/discover', body: body, providerSettings: true);

  Future<dynamic> get(String path, [Map<String, String>? query]) =>
      _send('GET', path, query: query);
  Future<dynamic> importLink(Map data, Future<void> abort) => _send(
    'POST',
    '/api/sources/links',
    body: data,
    abort: abort,
    timeout: const Duration(minutes: 30),
  );

  Future<dynamic> post(String path, [Object? body, Duration? timeout]) =>
      _send('POST', path, body: body ?? const {}, timeout: timeout);
  Future<dynamic> put(String path, Object body) =>
      _send('PUT', path, body: body);
  Future<dynamic> patch(String path, Object body) =>
      _send('PATCH', path, body: body);
  Future<dynamic> delete(String path) => _send('DELETE', path);

  Future<Map> resolveLibraryLink(Uri uri) async =>
    await get('/api/links/resolve', {'uri':uri.toString()}) as Map;
  String materialUrl(String id)=>uri('/api/materials/${Uri.encodeComponent(id)}/file', {'token':token}).toString();
  Future<Map> previewPortal(String id, String link) async =>
      await get('${canvasPath(id)}/reference', {'link': link}) as Map;
  Future<Map> transferSelection(String id, Map<String, dynamic> graph) async =>
      await post('${canvasPath(id)}/transfer', graph, const Duration(minutes: 10)) as Map;
  Future<Map> layoutCanvas(String id, Map<String, dynamic> body) async =>
      await post('${canvasPath(id)}/layout', body) as Map;
  Future<Map> canvasSummary(String id) async => await get(canvasPath(id)) as Map;
  Future<dynamic> canvasDrafts(String id) => get('${canvasPath(id)}/drafts');
  String canvasPath(String id) => '/api/canvases/${Uri.encodeComponent(id)}';
  Future<Map> listCanvasFolder(
    String id, [
    String path = '',
    String query = '',
  ]) async => await get('${canvasPath(id)}/folder', {
    'path': path,
    if (query.isNotEmpty) 'q': query,
  }) as Map;

  Future<Map> createCanvasFolder(String id, String path) async =>
      await post('${canvasPath(id)}/folder', {'path': path}) as Map;

  Future<Map> moveCanvasFile(String id, String path, String to) async =>
      await patch('${canvasPath(id)}/folder', {'path': path, 'to': to}) as Map;

  Future<dynamic> uploadCanvasFile(
    String id,
    String path,
    Stream<List<int>> bytes,
    int length,
  ) => upload('${canvasPath(id)}/folder/file', {'path': path}, bytes, length);

  Future<Map> parseFolderPDF(String id, String path) async => await post(
    '${canvasPath(id)}/folder/parse',
    {'path': path},
    const Duration(minutes: 20),
  ) as Map;

  Future<Map> placeCanvasFile(String id, String path) async =>
      await post('${canvasPath(id)}/folder/place', {'path': path}) as Map;

  Future<Map> placeCourseItems(
    String id,
    String courseId,
    List<String> lectures,
    List<String> files,
  ) async => await post('${canvasPath(id)}/course-items', {
    'course_id': courseId,
    'lecture_ids': lectures,
    'files': files,
  }, const Duration(minutes: 10)) as Map;

  Future<dynamic> listCanvases({String? packId, String? query, int? limit, int? offset}) =>
      get('/api/canvases', {
        'pack_id': ?packId,
        'q': ?query,
        if (limit != null) 'limit': '$limit',
        if (offset != null) 'offset': '$offset',
      });
  Future<dynamic> createCanvas({String? title, List<String>? packIds}) =>
      post('/api/canvases', {'title': ?title, 'pack_ids': ?packIds});
  Future<dynamic> patchCanvas(String id, Map<String, dynamic> changes) =>
      patch(canvasPath(id), changes);
  Future<dynamic> deleteCanvas(String id, {bool onlyEmpty = false}) => _send(
    'DELETE',
    canvasPath(id),
    query: onlyEmpty ? {'only_empty': '1'} : null,
  );
  Future<dynamic> importCanvasBundle(Stream<List<int>> data, int length) =>
      upload('/api/canvases/import-bundle', const {}, data, length);

  /// Copies a card of another canvas into [id]'s files; the caller places
  /// the returned `objects` and `strokes` and saves them.
  Future<dynamic> forkCard(
    String id,
    String sourceCanvasId,
    String sourceCardId,
  ) => post('${canvasPath(id)}/fork-card', {
    'source_canvas_id': sourceCanvasId,
    'source_card_id': sourceCardId,
  });

  Future<Map> materialPassage(
    String id,
    String path, {
    int offset = 0,
    int limit = 2000,
  }) async => await get('${canvasPath(id)}/folder/passage', {
    'path': path,
    'offset': '$offset',
    'limit': '$limit',
  }) as Map;

  Future<Map> verifyMaterialPassage(
    String id,
    String path, {
    required int offset,
    required int end,
    required String fingerprint,
  }) async => await get('${canvasPath(id)}/folder/passage', {
    'path': path,
    'offset': '$offset',
    'limit': '${end - offset}',
    'fingerprint': fingerprint,
  }) as Map;

  /// Card, connection and file inventory, optionally ranked by viewport.
  Future<Map> canvasManifest(
    String id, {
    List<double>? viewport,
    int? maxBytes,
  }) async => await get('${canvasPath(id)}/manifest', {
    if (viewport != null &&
        viewport.length == 4 &&
        viewport.every((n) => n.isFinite))
      for (final (i, key) in ['x', 'y', 'w', 'h'].indexed)
        key: '${viewport[i]}',
    if (maxBytes != null) 'max_bytes': '$maxBytes',
  }) as Map;
  Future<Map> canvasSignal(String id, Map<String, dynamic> event) async =>
      await post('${canvasPath(id)}/signals', {...event, 'canvas_id': id})
          as Map;
  Future<Map> canvasSignalStatus(String id, String receipt) async =>
      await get('${canvasPath(id)}/signals/${Uri.encodeComponent(receipt)}')
          as Map;

  Future<List<String>> canvasSessions(String id) async => List<String>.from(
    (await get('${canvasPath(id)}/sessions'))['sessions'] as List,
  );

  /// Card notes kept with a canvas: summary, mastery and open questions.
  Future<dynamic> canvasMemory(String id) => get('${canvasPath(id)}/memory');
  Future<dynamic> patchCardMemory(
    String id,
    String card,
    Map<String, dynamic> changes,
  ) => patch(
    '${canvasPath(id)}/memory/cards/${Uri.encodeComponent(card)}',
    changes,
  );
  Future<dynamic> unifiedSearch(
    String q, {
    String? canvasId,
    String? packId,
    int limit = 40,
  }) => get('/api/unified-search', {
    if (canvasId == null && packId == null) 'folders': '1',
    'q': q,
    'canvas_id': ?canvasId,
    'pack_id': ?packId,
    'limit': '$limit',
  });

  Future<void> flushSync() async {
    // A disposed canvas can outlive its generation's final save and ACK.
    if (leases.frozen) return;
    try {
      await post('/api/sync/flush');
    } on Exception {
      // A save also schedules a durable daemon-side retry.
    }
  }

  Future<dynamic> syncNow() => post('/api/sync/run');
  Future<dynamic> libraryCatalog({String? courseId}) => get(
    '/api/library/catalog${courseId == null ? '' : '?course_id=${Uri.encodeComponent(courseId)}'}',
  );
  Future<dynamic> createLocalCourse(String title, {String teacher = ''}) =>
      post('/api/local-courses', {'title': title, 'teacher': teacher});
  Future<dynamic> importLocalVideo(
    String course,
    String name,
    Stream<List<int>> data,
    int length,
  ) => upload(
    '/api/courses/${Uri.encodeComponent(course)}/local-videos',
    {'name': name},
    data,
    length,
  );
  Future<dynamic> uploadStudyAttachment(
    String lecture,
    Uint8List bytes,
    Map selection,
  ) async {
    final request =
        http.MultipartRequest('POST', uri('${canvasPath(lecture)}/attachments'))
          ..headers['Authorization'] = 'Bearer $token'
          ..fields['selection'] = jsonEncode(selection)
          ..files.add(
            http.MultipartFile.fromBytes(
              'image',
              bytes,
              filename: 'selection.png',
            ),
          );
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 60));
    final text = await response.stream.bytesToString();
    final result = jsonDecode(text);
    if (response.statusCode >= 400) {
      throw ApiError(response.statusCode, '${result['error']}');
    }
    return result;
  }

  String studyAttachmentUrl(String lecture, String id) => uri(
    '${canvasPath(lecture)}/attachments/${Uri.encodeComponent(id)}/image',
    {'token': token},
  ).toString();
  Future<dynamic> searchStudySources(String lecture, String query) =>
      post('${canvasPath(lecture)}/sources/search', {'query': query});
  Future<dynamic> readStudySource(
    String lecture,
    Map source, {
    int offset = 0,
    int limit = 12000,
  }) => post('${canvasPath(lecture)}/sources/read', {
    'source': source,
    'offset': offset,
    'limit': limit,
  });
  Future<dynamic> resolveStudySource(String lecture, Map source) =>
      post('${canvasPath(lecture)}/sources/resolve', {'source': source});
  // A rapid close and reopen can overlap a PUT and GET for the same source.
  final _readingWrites = <String, Future<void>>{};

  Future<Map?> studyReadingPosition(String board, String material) async {
    final path = '${canvasPath(board)}/reading/$material';
    await _readingWrites[path];
    final response = await get(path);
    return response is Map ? response['bookmark'] as Map? : null;
  }

  Future<void> saveStudyReadingPosition(
    String board,
    String material,
    Map mark,
  ) async {
    final path = '${canvasPath(board)}/reading/$material';
    final pending = _readingWrites[path] ?? Future<void>.value();
    final write = leases.write(()=>pending.then<void>((_) async {
      await put(path, mark);
    }));
    final settled = write.catchError((Object _) {});
    _readingWrites[path] = settled;
    try {
      await write;
    } finally {
      if (identical(_readingWrites[path], settled)) _readingWrites.remove(path);
    }
  }

  Future<dynamic> studyConversation(String lecture, String id) =>
      get('${canvasPath(lecture)}/conversations/${Uri.encodeComponent(id)}');
  Future<dynamic> saveStudyConversation(String lecture, String id, Map data) =>
      put(
        '${canvasPath(lecture)}/conversations/${Uri.encodeComponent(id)}',
        data,
      );
  Future<dynamic> importStudyMaterial(String lecture, String path) =>
      post('${canvasPath(lecture)}/material', {'path': path});
  String studyMediaUrl(String id, String object) => uri(
    '${canvasPath(id)}/media-file/${Uri.encodeComponent(object)}',
    {'token': token},
  ).toString();
  Future<dynamic> prepareStudyMedia(String id, Map query) =>
      post('${canvasPath(id)}/media', query);
  Future<dynamic> studyMediaTask(String id, String task) =>
      get('${canvasPath(id)}/media/${Uri.encodeComponent(task)}');
  Future<dynamic> cancelStudyMedia(String id, String task) =>
      delete('${canvasPath(id)}/media/${Uri.encodeComponent(task)}');
  Future<dynamic> studyPDFPage(String id, String source, int page) => get(
    '${canvasPath(id)}/pdf-page?source=${Uri.encodeComponent(source)}&page=$page',
  );
  Future<dynamic> studyCanvas(String id) =>
      get('${canvasPath(id)}/document');
  Future<dynamic> studyContext(String id, Map<String, dynamic> selection) =>
      post('${canvasPath(id)}/context', selection);
  Future<dynamic> startCanvasRun(Map<String, dynamic> request) =>
      post('/agent/canvas/runs', request);
  Future<dynamic> canvasRun(String id) =>
      get('/agent/canvas/runs/${Uri.encodeComponent(id)}');
  Future<dynamic> cancelCanvasRun(String id) =>
      delete('/agent/canvas/runs/${Uri.encodeComponent(id)}');

  /// Whole-document saves retain version-4 image quarter_turns, sources and page-bound ink.
  Future<dynamic> saveStudyCanvas(String id, Map<String, dynamic> document) =>
      put('${canvasPath(id)}/document', document);
  Future<dynamic> importStudyAsset(
    String id,
    String name,
    Stream<List<int>> data,
    int length,
  ) => upload('${canvasPath(id)}/assets', {'name': name}, data, length);
  Future<dynamic> importStudyCourseware(String id, String path) =>
      post('${canvasPath(id)}/assets?path=${Uri.encodeComponent(path)}');

  Future<dynamic> transcriptReview(String id) =>
      get('/agent/transcript-review/${Uri.encodeComponent(id)}');
  Future<dynamic> startTranscriptReview(String id) =>
      post('/agent/transcript-review/${Uri.encodeComponent(id)}');
  Future<dynamic> cancelTranscriptReview(String id) =>
      delete('/agent/transcript-review/${Uri.encodeComponent(id)}');
  Future<dynamic> dismissTranscriptSuggestion(String id, String suggestionId) =>
      patch('/api/lectures/${Uri.encodeComponent(id)}/transcript-review', {
        'suggestion_id': suggestionId,
      });

  /// Streams a file as the raw request body (courseware upload).
  Future<Uint8List> attachmentBytes(Map ref) async {
    final res = await _client
        .post(
          uri('/api/attachments/file'),
          headers: _headers,
          body: jsonEncode({'ref': ref}),
        )
        .timeout(const Duration(minutes: 1));
    if (res.statusCode != 200) throw ApiError(res.statusCode, l10n.attMissing);
    return res.bodyBytes;
  }

  Future<dynamic> upload(
    String path,
    Map<String, String> query,
    Stream<List<int>> data,
    int length,
  ) async {
    final req = _UploadRequest(uri(path, query), data)
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Content-Type'] = 'application/octet-stream'
      ..contentLength = length < 0 ? null : length;
    final res = await http.Response.fromStream(
      await _client.send(req).timeout(const Duration(minutes: 10)),
    );
    final text = utf8.decode(res.bodyBytes);
    Object? out;
    try {
      out = text.isEmpty ? null : jsonDecode(text);
    } catch (_) {
      out = text;
    }
    if (res.statusCode >= 400) {
      throw ApiError(
        res.statusCode,
        out is Map && out['error'] != null
            ? '${out['error']}'
            : 'HTTP ${res.statusCode}',
      );
    }
    return out;
  }

  static ApiError _responseError(int status, String body) {
    try {
      final Object? data = jsonDecode(body);
      if (data case {'error': final String message}) {
        return ApiError(status, message);
      }
    } on FormatException {
      // Do not expose a raw response body from a non-JSON error page.
    }
    return ApiError(status, 'HTTP $status');
  }

  /// Streams a response into [dest] through a temporary file, reporting the
  /// bytes written so far (backup export).
  Future<int> download(
    String path,
    Map<String, String> query,
    File dest, {
    void Function(int bytes)? onProgress,
  }) async {
    final req = http.Request('GET', uri(path, query))
      ..headers['Authorization'] = 'Bearer $token';
    final res = await _client.send(req).timeout(const Duration(minutes: 2));
    if (res.statusCode >= 400) {
      final text = await res.stream.bytesToString();
      throw _responseError(res.statusCode, text);
    }
    var n = 0;
    await publishFile(dest, (tmp) async {
      final sink = tmp.openWrite();
      try {
        // Let the file sink pause the HTTP stream while storage catches up.
        final updates = Stopwatch()..start();
        await sink.addStream(
          res.stream.map((chunk) {
            n += chunk.length;
            if (updates.elapsedMilliseconds >= 100) {
              onProgress?.call(n);
              updates.reset();
            }
            return chunk;
          }),
        );
        await sink.close();
        onProgress?.call(n);
      } catch (_) {
        await sink.close().catchError((_) {});
        rethrow;
      }
      if (res.contentLength != null && res.headers['content-encoding'] == null && res.contentLength != n) {
       throw const FormatException('Incomplete download');
      }
    });
    return n;
  }

  /// Server-Sent Events as decoded JSON objects. Cancel the subscription to
  /// close the connection.
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) {
    late StreamController<Map<String, dynamic>> ctrl;
    http.Client? client;
    ctrl = StreamController(
      onListen: () async {
        client = http.Client();
        try {
          final req = http.Request(method, uri(path))..headers.addAll(_headers);
          if (method!='GET'){leases.checkWrite();}
 if(session.epoch!=0)req.headers['X-Coursive-Library']=session.key;
 req.headers['Accept'] = 'text/event-stream';
          if (body != null) req.body = jsonEncode(body);
          final res = await client!.send(req);
          if (res.statusCode >= 400) {
            final text = await res.stream.bytesToString();
            ctrl.addError(_responseError(res.statusCode, text));
            await ctrl.close();
            return;
          }
          final fields = <String>[];
          final lines = res.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter());
          await for (final line in lines) {
            if (line.startsWith('data:')) {
              fields.add(line.substring(line.startsWith('data: ') ? 6 : 5));
            } else if (line.isEmpty && fields.isNotEmpty) {
              final data = fields.join('\n');
              fields.clear();
              try {
                final Object? event = jsonDecode(data);
                if (event is Map<String, dynamic>) ctrl.add(event);
              } on FormatException {
                // A broken frame must not hide later events on this stream.
              }
            }
          }
          await ctrl.close();
        } catch (e) {
          if (!ctrl.isClosed) {
            ctrl.addError(e);
            await ctrl.close();
          }
        }
      },
      onCancel: () => client?.close(),
    );
    return ctrl.stream;
  }
}

/// Go encodes empty slices as null; treat that as an empty list.
List jsonList(Object? v) => v is List ? v : const [];

/// Let the HTTP client own the source subscription, including cancellation and
/// errors. Picker byte streams can have a narrower element type at runtime.
class _UploadRequest extends http.BaseRequest {
  _UploadRequest(Uri uri, this.data) : super('POST', uri);

  final Stream<List<int>> data;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(data.cast<List<int>>());
  }
}
