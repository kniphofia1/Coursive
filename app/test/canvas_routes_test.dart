import 'dart:convert';
import 'dart:io';

import 'package:coursive/core/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Flutter canvas requests match the shared HTTP contract', () async {
    final fixture = jsonDecode(
      await File('../daemon/internal/server/testdata/canvas-routes.json').readAsString(),
    ) as Map;
    final seen = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      seen.add('${request.method} ${request.uri}');
      await request.drain<void>();
      request.response.headers.contentType = ContentType.json;
      request.response.write('{}');
      await request.response.close();
    });
    final client = Api('http://127.0.0.1:${server.port}', 'fixture');
    await client.studyCanvas('lec:week/2');
    await client.saveStudyCanvas('lec:week/2', {});
    await client.studyContext('nb:board', {});
    await client.studyPDFPage('lec:week/2', 'pages.pdf', 2);
    await client.cancelStudyMedia('lec:week/2', 'job');
    await client.searchStudySources('lec:week/2', 'exam');
    expect(seen, fixture['clientSamples']);
  });
}
