import '../l10n/l10n.dart';

// Plain data classes mirroring daemon JSON.

int _i(Object? v) => switch (v) {
  int n => n,
  num n when n.isFinite => n.toInt(),
  String s => int.tryParse(s) ?? 0,
  _ => 0,
};
double _d(Object? v) {
  final n = v is num ? v.toDouble() : v is String ? double.tryParse(v) : null;
  return n != null && n.isFinite ? n : 0;
}

Iterable<Object?> _items(Object? v) => v is List<Object?> ? v : const [];
Iterable<Map<String, Object?>> _records(Object? v) =>
    _items(v).whereType<Map<String, Object?>>();
Map<String, Object?> _fields(Object? v) =>
    v is Map<String, Object?> ? v : const {};

String _s(Object? v) => v?.toString() ?? '';
bool _b(Object? v) => v == true || v == 1 || v == '1';

/// An installed source plugin, as `GET /api/sources` lists it.
class SourcePlugin {
  SourcePlugin(this.j);
  final Map<String, Object?> j;
  String get id => _s(j['id']);
  String get title => _s(j['title']);
  String get summary => _s(j['summary']);

  /// A Material Symbols name or an image data URL.
  String get icon => _s(j['icon']);
  String get version => _s(j['version']);
  bool get enabled => _b(j['enabled']);

  /// False when the plugin has no executable for this device.
  bool get available => _b(j['available']);
  List<String> get hosts => _items(j['hosts']).whereType<String>().toList();
  List<Source> get sources => _records(j['sources']).map(Source.new).toList();
}

/// One source of a plugin and its sign-in state.
class Source {
  Source(this.j);
  final Map<String, Object?> j;
  Map<String, Object?> get _auth => _fields(j['auth']);

  /// `<plugin>/<source>`.
  String get id => _s(j['id']);
  String get plugin => _s(j['plugin']);
  String get title => _s(j['title']);

  /// The provider process: stopped, starting, ready or error.
  String get process => _s(j['process']);
  String get error => _s(j['error']);

  /// signed_out, signed_in, needs_input or expired.
  String get state => _s(_auth['state']);
  bool get signedIn => state == 'signed_in';
  bool get expired => state == 'expired';
  String get account =>
      _s(_fields(_auth['account'])['display']);
  SignInChallenge? get challenge => switch (_auth['challenge']) {
    final Map<String, Object?> c => SignInChallenge(c),
    _ => null,
  };
  List<String> get capabilities => _items(j['capabilities']).whereType<String>().toList();
  bool get hasLms => capabilities.contains('lms');
  List<SignInField> get fields => _records(j['fields']).map(SignInField.new).toList();
}

/// One input of a source's sign-in form.
class SignInField {
  SignInField(this.j);
  final Map<String, Object?> j;
  String get key => _s(j['key']);
  String get title => _s(j['title']);

  /// text, password or otp.
  String get kind => _s(j['kind']);

  /// False: the value is passed to the source once and never stored.
  bool get remember => j['remember'] != false;
}

/// An extra sign-in step, such as a captcha image.
class SignInChallenge {
  SignInChallenge(this.j);
  final Map<String, Object?> j;
  String get id => _s(j['id']);

  /// image, text or qr.
  String get kind => _s(j['kind']);
  String get prompt => _s(j['prompt']);

  /// A data: URL for image and qr challenges.
  String get image => _s(j['image']);
}

class Course {
  Course(this.j);
  String get spaceId => _s(j["spaceId"]);
  final Map<String, Object?> j;
  bool get isLocal => id.startsWith('local-');
  String get id => _s(j['id']);

  /// The source id (`<plugin>/<source>`); empty for local courses and for
  /// courses indexed before sources were recorded.
  String get source => _s(j['source']);

  /// False when the course's source plugin is gone: it stays readable.
  bool get refreshable => _b(j['refreshable']);

  /// The course on its platform.
  String get url => _s(j['url']);
  String get rawTitle => _s(j['title']);
  String get alias => _s(j['alias']);
  String get title => alias.isNotEmpty ? alias : rawTitle;
  String get teacher => _s(j['teacher']);
  String get college => _s(j['college']);
  String get term => _s(j['term']);
  int get lectureTotal => _i(j['lecture_total']);
  double get progress => _d(j['progress']);
  bool get pinned => _b(j['pinned']);
  bool get hidden => _b(j['hidden']);
  String get color => _s(j['color']);
  String get lastSubId => _s(j['last_sub_id']);
  String get lastLearnAt => _s(j['last_learn_at']);
  int get localLectures => _i(j['local_lectures']);
  List<String> get teachers => _records(j['teachers'])
      .map((t) => _s(t['realname']))
      .where((s) => s.isNotEmpty)
      .toList();

  /// "20261" → "2026 秋", "20252" → "2026 春"
  String get termLabel {
    if (isLocal) return l10n.localCourse;
    if (term.length != 5) return term;
    final y = int.tryParse(term.substring(0, 4)) ?? 0;
    return term.endsWith('1') ? l10n.termAutumn(y) : l10n.termSpring(y + 1);
  }
}

class Lecture {
  Lecture(this.j);
  String get canvasId => _s(j["canvasId"]);
  String get spaceId => _s(j["spaceId"]);
  final Map<String, Object?> j;
  String get id => _s(j['id']);
  String get courseId => _s(j['course_id']);
  String get title => _s(j['title']);
  String get date => _s(j['date']);
  int get beginAt => _i(j['begin_at']);
  int get endAt => _i(j['end_at']);
  String get lecturer => _s(j['lecturer']);
  String get room => _s(j['room']);
  bool get hasPlayback => _b(j['has_playback']);
  bool get hasStudyMaterial => hasPlayback || has('video') || segments>0 || has('transcript') || (courseId.startsWith('local-') && recordingLink(_s(j['url']),0)!=null);
  int get durationS => _i(j['duration_s']);
  String get thumb => _s(j['thumb']);
  String get dir => _s(j['dir']);
  List<String> get assets => _items(j['assets']).whereType<String>().toList();
  int get positionMs => _i(j['position_ms']);
  int get segments => _i(j['segments']);
  bool has(String kind) => assets.contains(kind);
  DateTime? get begin =>
      beginAt > 0 ? DateTime.fromMillisecondsSinceEpoch(beginAt * 1000) : null;
  bool get upcoming =>
      beginAt > 0 && DateTime.now().millisecondsSinceEpoch < beginAt * 1000;

  /// Title without a leading date that the platform repeats in titles.
  String get shortTitle {
    final t = title.startsWith(date)
        ? title.substring(date.length).trim()
        : title;
    return t.isEmpty ? title : t;
  }
}

class Job {
  Job(this.j);
  final Map<String, Object?> j;
  String get id => _s(j['id']);
  String get courseId => _s(j['course_id']);
  String get lectureId => _s(j['lecture_id']);
  String get kind => _s(j['kind']);
  String get title => _s(j['title']);
  String get state => _s(j['state']);
  int get doneBytes => _i(j['done_bytes']);
  int get totalBytes => _i(j['total_bytes']);
  double get progress => _d(j['progress']).clamp(0, 1);
  String get error => _s(j['error']);
  int get speed => _i(j['speed']);
  int get conns => _i(j['conns']);
  String get stage => _s(j['stage']);
  int get updatedAt => _i(j['updated_at']);
  bool get active => state == 'running' || state == 'queued';

  /// When a queued job retries by itself after a network failure.
  DateTime? get retryAt => _i(j['retry_at']) > 0
      ? DateTime.fromMillisecondsSinceEpoch(_i(j['retry_at']) * 1000)
      : null;
}

class Slide {
  Slide(this.j);
  final Map<String, Object?> j;
  int get idx => _i(j['idx']);
  int get tSec => _i(j['t_sec']);
  bool get isKey => _b(j['is_key']);
  String get remoteUrl => _s(j['remote_url']);
  String get abs => _s(j['abs']);
  String get path => _s(j['path']);
}

class Segment {
  Segment(this.j);
  final Map<String, Object?> j;
  int get idx => _i(j['idx']);
  int get startMs => _i(j['start_ms']);
  int get endMs => _i(j['end_ms']);
  String get text => _s(j['text']);
}

class Note {
  Note(this.j);
  final Map<String, Object?> j;
  String get id => _s(j['id']);
  String get title => _s(j['title']);
  String get body => _s(j['body']);
  String get courseId => _s(j['course_id']);
  String get lectureId => _s(j['lecture_id']);
  String get source => _s(j['source']);
  String get path => _s(j['path']);
  int get updatedAt => _i(j['updated_at']);
}

class Bookmark {
  Bookmark(this.j);
  final Map<String, Object?> j;
  int get id => _i(j['id']);
  int get tMs => _i(j['t_ms']);
  String get label => _s(j['label']);
}

class Hit {
  Hit(this.j);
  final Map<String, Object?> j;
  String get kind => _s(j['kind']);
  String get courseId => _s(j['course_id']);
  String get courseTitle => _s(j['course_title']);
  String get lectureId => _s(j['lecture_id']);
  String get lecture => _s(j['lecture']);
  String get noteId => _s(j['note_id']);
  int get startMs => _i(j['start_ms']);
  String get snippet => _s(j['snippet']);
}

class PlaybackStream {
  PlaybackStream(this.j);
  final Map<String, Object?> j;
  String get label => _s(j['label']);
  String get url => _s(j['url']);
  String get thumb => _s(j['thumb']);
}

/// Preserve source parameters and fragments when opening a cited moment.
Uri? recordingLink(String address, int ms) {
  final uri = Uri.tryParse(address);
  if (uri == null || !const {'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty || uri.userInfo.isNotEmpty ||
      address.startsWith('@', address.indexOf('://') + 3)) {
    return null;
  }
  final public = MediaRef.publicLink(uri);
  if (public != null) return public.at(ms);
  final seconds = ms < 0 ? 0 : ms ~/ 1000;
  bool timePart(String part) => part.split('=').first == 't';
  final query = uri.hasQuery ? uri.query.split('&') : <String>[];
  final fragment = uri.fragment.isEmpty ? <String>[] : uri.fragment.split('&');
  // Retain an existing query-based player convention and all unrelated encoded fields.
  // New temporal references use a media fragment.
  if (query.any(timePart)) {
    final at = query.indexWhere(timePart);
    query.removeWhere(timePart);
    query.insert(at, 't=$seconds');
    fragment.removeWhere(timePart);
    final link = uri.replace(query: query.join('&'));
    return fragment.isEmpty ? link.removeFragment() : link.replace(fragment: fragment.join('&'));
  }
  fragment.removeWhere(timePart);
  fragment.add('t=$seconds');
  return uri.replace(fragment: fragment.join('&'));
}

/// An addressable medium, independent of a user's current session or file.
class MediaRef {
  const MediaRef(this.kind,this.id,{this.provider='',this.part=0,this.sha256='',this.sample='',this.size=0});
  final String kind,id,provider,sha256,sample;
  final int part,size;
  static MediaRef? read(Object? raw){
    if(raw is! Map || raw['id'] is! String || raw['kind'] is! String)return null;
    return MediaRef(raw['kind'],raw['id'],provider:_s(raw['provider']),part:_i(raw['part']),
      sha256:_s(raw['sha256']),sample:_s(raw['sample_sha256_v1']),size:_i(raw['size']));
  }
  Map<String, Object?> json()=>{'kind':kind,'id':id,if(provider!='')'provider':provider,
    if(part!=0)'part':part,if(sha256!='')'sha256':sha256,if(sample!='')'sample_sha256_v1':sample,if(size>0)'size':size};

  static MediaRef? publicLink(Uri? uri){
    if(uri==null || uri.userInfo.isNotEmpty || !['http','https'].contains(uri.scheme))return null;
    final parts=uri.pathSegments;
    if(const {'www.bilibili.com','bilibili.com','m.bilibili.com'}.contains(uri.host) && parts.length>=2&&parts.first=='video'&&RegExp(r'^BV[a-zA-Z0-9]{10}$').hasMatch(parts[1])){
      return MediaRef('public',parts[1],provider:'bilibili',part:(_i(uri.queryParameters['p'])).clamp(1,10000));
    }
    if(!const {'www.youtube.com','m.youtube.com','youtube.com','youtu.be'}.contains(uri.host))return null;
    final video=uri.host=='youtu.be'?parts.firstOrNull:parts.firstOrNull=='watch'?uri.queryParameters['v']:
      parts.length>1&&const {'shorts','embed','live'}.contains(parts.first)?parts[1]:null;
    if(video==null||!RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(video))return null;
    return MediaRef('public',video,provider:'youtube');
  }

  Uri? at(int ms){
    if(kind!='public')return null;
    final seconds=ms<0?0:ms~/1000;
    return switch(provider){
      'bilibili'=>Uri.https('www.bilibili.com','/video/$id',{'p':'${part.clamp(1,10000)}','t':'$seconds'}),
      'youtube'=>Uri.https('www.youtube.com','/watch',{'v':id,'t':'${seconds}s'}),
      _=>null,
    };
  }
}

class LectureMedia {
  LectureMedia(this.j);
  final Map<String, Object?> j;
  List<PlaybackStream> get streams => _records(j['streams'])
      .map(PlaybackStream.new)
      .toList();
  int get duration => _i(j['duration']);
  Map<String, String> get headers => _fields(j['headers']).map(
    (k, v) => MapEntry(k.toString(), v.toString()),
  );
  String get localPath => _s(j['local_path']);
  bool get allowDrag => j['allow_drag'] != false;
  bool get transcriptOnly => _b(j['transcript_only']);
  Uri? sourceAt(int ms) => recordingLink(_s(j['source_url']),ms);

  /// Streams are daemon paths: they need headers that stay in daemon.
  bool get relayed => _b(j['relayed']);
  List<Map<String, Object?>> get courseware =>
      _records(j['courseware']).toList();
}

/// A dated item on the schedule (homework, exam, activity, deadline, task).
class ScheduleItem {
  ScheduleItem(this.j);
  final Map<String, Object?> j;
  String get id => _s(j['id']);
  String get kind => _s(j['kind']);
  String get title => _s(j['title']);
  String get detail => _s(j['detail']);
  String get localNote => _s(j['local_note']);
  String get dueDate => _s(j['due_date']);
  String get dueTime => _s(j['due_time']);
  String get courseId => _s(j['course_id']);
  String get courseTitle => _s(j['course_title']);
  String get lectureId => _s(j['lecture_id']);
  String get lecture => _s(j['lecture']);
  int get tMs => j['t_ms'] == null ? -1 : _i(j['t_ms']);
  String get quote => _s(j['quote']);
  String get source => _s(j['source']);
  bool get done => _b(j['done']);

  /// A learning-platform assignment: read-only except done, opened on the platform.
  bool get isLms => source == 'lms';
  String get url => _s(j['url']);
  DateTime get day => DateTime.tryParse(dueDate) ?? DateTime(1970);
  bool get overdue {
    final n = DateTime.now();
    return !done && day.isBefore(DateTime(n.year, n.month, n.day));
  }
}

/// One chapter of a lecture outline.
class Chapter {
  Chapter(this.j);
  final Map<String, Object?> j;
  int get idx => _i(j['idx']);
  int get startMs => _i(j['start_ms']);
  int get endMs => _i(j['end_ms']);
  String get title => _s(j['title']);
}

/// An uploaded courseware file and its MinerU parse state.
class CoursewareFile {
  CoursewareFile(this.j);
  final Map<String, Object?> j;
  String get path => _s(j['path']);
  String get name => _s(j['name']);
  int get bytes => _i(j['bytes']);
  Map<String, Object?> get _p => _fields(j['parse']);
  String get parseState => _s(_p['state']);
  int get pages => _i(_p['pages']);
  String get mdPath => _s(_p['md']);
  String get parseError => _s(_p['error']);
  bool get parsed => parseState == 'done';
  String get ext =>
      name.contains('.') ? name.split('.').last.toLowerCase() : '';
}
