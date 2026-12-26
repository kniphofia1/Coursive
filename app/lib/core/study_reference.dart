import 'locator.dart';
export 'locator.dart';

/// A study destination addressed by a `coursive://` or `coursive-app://` URI.
sealed class CoursiveRef {
  const CoursiveRef();

  static CoursiveRef? parse(String url) {
    final uri = Uri.tryParse(url);
    return uri == null ? null : fromUri(uri);
  }

  static CoursiveRef? fromUri(Uri uri) {
    if (uri.scheme != 'coursive' && uri.scheme != 'coursive-app') return null;
    final query = uri.queryParameters;
    final verified = query['v'] == '1';
    final seconds = int.tryParse(query['t'] ?? '');
    final host = uri.host;
    if (seconds != null &&
        (host == 'seek' ||
            (host == 'lecture' && uri.pathSegments.isNotEmpty))) {
      final end = int.tryParse(query['end'] ?? '');
      return TimeRef(
        host == 'seek' ? '' : uri.pathSegments.first,
        seconds,
        quote: verified ? query['q'] : null,
        startMs: int.tryParse(query['start_ms'] ?? ''),
        endMs: int.tryParse(query['end_ms'] ?? '') ??
            (end == null ? null : end * 1000),
      );
    }
    final seg = uri.pathSegments;
    if (const {'card','term','quiz'}.contains(host)) {
      if (uri.userInfo.isNotEmpty || uri.hasPort || seg.length!=(host=='term'?2:1) ||
          seg.any((s)=>s.isEmpty||s.length>100||s.contains(RegExp(r'[/\\\x00-\x1f]'))||s=='.'||s=='..')) {
        return null;
      }
      if(host=='quiz'){
        final item=int.tryParse(query['q']??'0');
        if(item==null||item<0||item>=10000||(uri.queryParametersAll['q']?.length??0)>1) return null;
      }
      return LibraryRef(uri);
    }
    if(host=='discussion'&&seg.length==3&&seg.every((s)=>s.isNotEmpty&&s.length<=1024&&!s.contains('/')))return LibraryRef(uri);
    if (host == 'slide' && seg.length >= 2) {
      final idx = int.tryParse(seg[1]);
      return idx == null
          ? null
          : SlideRef(
              seg[0],
              idx,
              snapshotOnly: verified,
              imageRevision: query['image_rev'],
            );
    }
    if (host == 'courseware' && seg.isNotEmpty) {
      return CoursewareRef(
        seg[0],
        query['file'] ?? '',
        query['q'] ?? '',
        verified: verified,
        page: int.tryParse(query['page'] ?? ''),
        indexRevision: query['index_rev'],
      );
    }
    if (host == 'lecture' && seg.isNotEmpty) return LectureRef(seg[0]);
    if (host == 'note' && seg.length == 1) return NoteRef(seg[0]);
    if ((host == 'canvas' || host == 'notebook') &&
        seg.length == 2 &&
        seg.every(
          (id) => id.isNotEmpty && id.length <= 1024 && !id.contains(RegExp(r'[\x00-\x1f]')),
        )) {
      Locator? point;
      if (query.containsKey('kind')) {
        final data=<String,dynamic>{'card':seg[1],'canvas_id':seg[0],'kind':query['kind'],
          if(query['q']!=null)'quote':query['q'],
          for(final name in ['page','start','end','item_index','from_ms','to_ms'])
            if(query.containsKey(name))name:int.tryParse(query[name]!)??-1,
          if(query['rect'] case final r?)'region':r.split(',').map((v)=>double.tryParse(v)??-1).toList(),
          if(query.containsKey('stroke'))'stroke_ids':uri.queryParametersAll['stroke'],
        };
        point=Locator.read(data);
        if(point==null)return null;
      }
      return CanvasRef(
        seg[0],
        seg[1],
        locator:point,notebook: host == 'notebook',
        ink: query['ink'] == '1',
        page: int.tryParse(query['page'] ?? ''),
        seconds: seconds,
      );
    }
    if (host == 'material' && seg.length == 1 && query['file']?.isNotEmpty == true &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(query['sha256'] ?? '')) {
      return FileRef(query['file']!, citation: {
        'canvas': seg.first, 'file': query['file']!, 'sha256': query['sha256']!,
        if (query['page'] != null) 'page': query['page']!,
        if (query['lecture_id'] != null) 'lecture_id': query['lecture_id']!,
        if (query['start'] != null) 'start': query['start']!,
        if (query['end'] != null) 'end': query['end']!,
      });
    }
    if ((host=='space'||host=='material'||host=='canvas') && seg.length==1 && seg.first.isNotEmpty) {
      return LibraryRef(uri);
    }
    if (host == 'file' && seg.isNotEmpty) return FileRef(seg.join('/'));
    return null;
  }
}

class LibraryRef extends CoursiveRef {
  const LibraryRef(this.uri);
  final Uri uri;
}

class TimeRef extends CoursiveRef {
  const TimeRef(
    this.lectureId,
    this.seconds, {
    this.quote,
    this.startMs,
    this.endMs,
  });
  final String? quote;
  final int? startMs, endMs;
  final String lectureId; // empty: the lecture in context
  final int seconds;
}

class SlideRef extends CoursiveRef {
  const SlideRef(
    this.lectureId,
    this.idx, {
    this.snapshotOnly = false,
    this.imageRevision,
  });
  final bool snapshotOnly;
  final String? imageRevision;
  final String lectureId;
  final int idx;
}

class CoursewareRef extends CoursiveRef {
  const CoursewareRef(
    this.lectureId,
    this.file,
    this.query, {
    this.verified = false,
    this.page,
    this.indexRevision,
  });
  final int? page;
  final String? indexRevision;
  final bool verified;
  final String lectureId, file, query;
}

/// A lecture without a time: opens the player where the user left off.
class LectureRef extends CoursiveRef {
  const LectureRef(this.lectureId);
  final String lectureId;
}

class NoteRef extends CoursiveRef {
  const NoteRef(this.noteId);
  final String noteId;
}

class CanvasRef extends CoursiveRef {
  const CanvasRef(
    this.canvasId,
    this.cardId, {
    this.locator,
    this.notebook = false,
    this.ink = false,
    this.page,
    this.seconds,
  });
  final String canvasId, cardId;
  final bool notebook, ink;
  final Locator? locator;
  factory CanvasRef.at(String canvas,Locator p)=>CanvasRef(
    p.canvasId.isEmpty?canvas:p.canvasId,p.card,locator:p,ink:p.kind=='ink',
    page:p.page>0?p.page:null,seconds:p.kind=='media'?p.fromMs~/1000:null);
  Map<String,dynamic> get _coordinates {
    final p=locator;
    if(p==null||p.kind=='card') return const {};
    final data=p.json();
    return {'kind':p.kind,if(p.quote.isNotEmpty)'q':p.quote,
      if(data['region'] case final List box)'rect':box.join(','),
      if(p.strokeIds.isNotEmpty)'stroke':p.strokeIds,
      for(final key in ['start','end','item_index','from_ms','to_ms','page'])
        if(data[key]!=null)key:data[key].toString()};
  }
  final int? page, seconds;
  String get targetId => ink ? 'ink/$cardId' : cardId;
  Uri get link => _uri('coursive');
  Uri get external => link;
  Uri _uri(String scheme) => Uri(
    scheme: scheme,
    host: notebook ? 'notebook' : 'canvas',
    pathSegments: [canvasId, cardId],
    queryParameters: !ink && page == null && seconds == null && _coordinates.isEmpty ? null : {
      ..._coordinates,
      if (ink) 'ink': '1', if (page != null) 'page': '$page', if (seconds != null) 't': '$seconds',
    },
  );
}

/// A file in the course library, by its library-relative path.
class FileRef extends CoursiveRef {
  const FileRef(this.path, {this.citation});
  final Map<String,String>? citation;
  final String path;
}
