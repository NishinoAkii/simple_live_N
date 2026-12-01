import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/youtube_adaptive.dart';

/// 一路直播现在的视频、音频地址（都是按分段号请求的自适应格式）
class YouTubeAdaptiveSource {
  final String videoUrl;
  final String audioUrl;
  final bool videoWebm;
  final bool audioWebm;

  /// 每段的时长（秒）
  final int targetDuration;

  YouTubeAdaptiveSource({
    required this.videoUrl,
    required this.audioUrl,
    this.videoWebm = true,
    this.audioWebm = false,
    this.targetDuration = 5,
  });
}

/// YouTube 直播 1080p 以上清晰度（VP9）的本机中转。
///
/// 这几档 YouTube 只按分段给：视频、音频各一路，5 秒一段，`<地址>&sq=<分段号>`，
/// 每个分段是一个完整的文件，时间戳是连续的绝对时间；地址不到一分钟就失效（403）。
/// 播放器要的是两路连续的流，所以这里：
/// - 给播放器两个本机地址 `http://127.0.0.1:端口/yta/<编号>/v` 和 `…/a`，各是一路
///   不结束的流：第一段原样给，后面的去掉文件头接上去（[stripAdaptiveHeader]）；
/// - 从比最新分段稍早的位置开始，后面的分段提前并行下载（单个连接的速度只有码率的一倍左右）；
/// - 地址用满 20 秒换新的，遇到 403 也换（连着被拒绝时越等越久，不连续去问）。
/// 两路的时间戳出自同一个时钟，播放器按时间戳对齐音画；音频从视频开始的那一段开始。
///
/// 播放器断开（关掉直播间、换清晰度、重连）要靠自己看连接：dart:io 的 HttpResponse
/// 不报对方断开，写多少都不出错。所以发完响应头就把连接拿过来（detachSocket），
/// 读的那一边一结束就停。同一路同时只服务最新的一个连接，旧的随即停下。
class YouTubeAdaptiveRelay {
  YouTubeAdaptiveRelay._();

  static final YouTubeAdaptiveRelay instance = YouTubeAdaptiveRelay._();

  /// 地址用了这么久就换新的（测试里调短）
  static Duration refreshEvery = const Duration(seconds: 20);

  /// 到时间该换地址而没换成（网络不通、接口出错）时，隔这么久再试
  static Duration refreshRetry = const Duration(seconds: 5);

  /// 播放器多久没来读就丢掉（关掉直播间、切换清晰度后）
  static const idleTimeout = Duration(minutes: 1);

  /// 同一路同时下载的分段数
  static const int maxParallel = 3;

  /// 从比最新分段早这么多秒的位置开始播
  static const int startBehindSeconds = 12;

  /// 调试用：每个分段、每次换地址回调一行摘要（不含地址）
  static void Function(String message)? debugLog;

  /// 等下一次重试的时间（测试里调短）
  static Duration retryDelay = const Duration(seconds: 1);

  /// 等服务器回答、等下一块数据最多这么久（还没出来的分段服务器会让请求等着，一般几秒）
  static Duration responseTimeout = const Duration(seconds: 30);

  /// 一个分段最多取这么久，还取不到就结束这一路（播放器读到结尾，App 重新取地址）
  static Duration segmentBudget = const Duration(seconds: 90);

  /// 被拒绝（403）后两次换地址至少隔这么久，连着被拒绝时翻倍，最多 [refreshEvery]
  static Duration refusedGap = const Duration(seconds: 2);

  io.HttpServer? _server;
  Future<io.HttpServer>? _starting;
  final Map<String, _AdaptiveStream> _streams = {};
  final io.HttpClient _client = io.HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 15)
    ..maxConnectionsPerHost = 12;
  Timer? _cleanup;
  int _seq = 0;

  /// 为一路直播登记中转，返回给播放器的两个本机地址。
  ///
  /// [key] 相同（同一个视频、同一档）时复用。[resolve] 每次返回新的地址；这一档没有了、
  /// 直播结束了返回 null，中转随即结束这两路流（播放器读到结尾，由 App 重新取地址）；
  /// 说不准的时候（接口出错、回答里没有格式）抛错，中转留着旧地址下次再问。
  /// [initial] 是手头的地址，[initialAt] 是它们取到的时间（比中转手里的新时用它们）
  Future<({String video, String audio})> register({
    required String key,
    required String userAgent,
    required Future<YouTubeAdaptiveSource?> Function() resolve,
    YouTubeAdaptiveSource? initial,
    DateTime? initialAt,
  }) async {
    var server = await _ensureServer();
    var stream = _streams[key];
    if (stream == null) {
      stream = _AdaptiveStream(
        id: (++_seq).toString(),
        userAgent: userAgent,
        resolve: resolve,
        client: _client,
      );
      _streams[key] = stream;
    } else {
      stream.reopen(resolve);
    }
    if (initial != null) {
      var at = initialAt ?? DateTime.now();
      if (stream.source == null || at.isAfter(stream.fetchedAt)) {
        stream.source = initial;
        stream.fetchedAt = at;
      }
    }
    stream.lastRequest = DateTime.now();
    _cleanup ??= Timer.periodic(
      const Duration(seconds: 20),
      (_) => _dropIdle(),
    );
    var base = "http://127.0.0.1:${server.port}/yta/${stream.id}";
    return (video: "$base/v", audio: "$base/a");
  }

  /// 是不是这个中转的地址（合成的播放地址里包着两个本机地址）
  static bool isRelayUrl(String url) =>
      url.contains("http://127.0.0.1:") && url.contains("/yta/");

  /// 现在登记着的路数（测试用）
  int get debugStreams => _streams.length;

  /// 正在给播放器读的连接数、内存里留着的分段数（测试用）
  int get debugReaders =>
      _streams.values.fold(0, (sum, s) => sum + s.activeReaders);
  int get debugCachedSegments =>
      _streams.values.fold(0, (sum, s) => sum + s.cachedSegments);

  Future<io.HttpServer> _ensureServer() {
    var server = _server;
    if (server != null) {
      return Future.value(server);
    }
    return _starting ??= io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0)
        .then((s) {
          _server = s;
          s.listen(_handle, onError: (e) => CoreLog.error(e));
          return s;
        })
        .whenComplete(() => _starting = null);
  }

  void _dropIdle({DateTime? now}) {
    now ??= DateTime.now();
    _streams.removeWhere((_, s) {
      var idle =
          s.activeReaders == 0 && now!.difference(s.lastRequest) > idleTimeout;
      if (idle) {
        s.dispose();
      }
      return idle;
    });
    if (_streams.isEmpty) {
      _cleanup?.cancel();
      _cleanup = null;
    }
  }

  /// 丢掉没人读的各路（测试用，[now] 可以写成以后的时间）
  void debugDropIdle(DateTime now) => _dropIdle(now: now);

  Future<void> _handle(io.HttpRequest request) async {
    var parts = request.uri.pathSegments;
    var stream = parts.length == 3 && parts[0] == "yta"
        ? _streams.values.where((s) => s.id == parts[1]).firstOrNull
        : null;
    var kind = parts.length == 3 ? parts[2] : "";
    try {
      if (stream == null || (kind != "v" && kind != "a")) {
        request.response.statusCode = io.HttpStatus.notFound;
        await request.response.close();
        return;
      }
      await stream.serve(kind, request.response);
    } catch (e) {
      // 播放器关掉了连接
    }
  }
}

class _Track {
  _Track(this.kind);
  final String kind;

  /// 已下载或正在下载的分段
  final cache = <int, Future<Uint8List?>>{};

  /// 每来一个新的连接加一：只服务最新的那个，旧的看到它变了就停
  int generation = 0;

  /// 有连接在读
  bool active = false;

  /// 正在读的连接等的分段号（没有在读时为 -1）
  int reader = -1;

  /// 让正在读的那个连接马上停下（新的连接来了）
  void Function()? stop;

  /// 最新的连接从哪一段开始、什么时候开始的
  int start = -1;
  DateTime startAt = DateTime.fromMillisecondsSinceEpoch(0);
}

class _AdaptiveStream {
  _AdaptiveStream({
    required this.id,
    required this.userAgent,
    required this.resolve,
    required this.client,
  });

  final String id;
  final String userAgent;
  final io.HttpClient client;
  Future<YouTubeAdaptiveSource?> Function() resolve;
  YouTubeAdaptiveSource? source;
  DateTime fetchedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime lastRequest = DateTime.now();

  /// 这一档没有了或直播结束了：不再下载，读的那边读到结尾
  bool ended = false;
  bool disposed = false;

  /// 最新的分段号（每个回答都带着）
  int head = 0;
  DateTime _headAt = DateTime.fromMillisecondsSinceEpoch(0);

  final _tracks = {"v": _Track("v"), "a": _Track("a")};
  Timer? _timer;
  Future<void>? _refreshing;
  DateTime _resolvedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 连着被拒绝（403）了几轮；取到一段就清零
  int _refused = 0;

  int get activeReaders => _tracks.values.where((t) => t.active).length;
  int get cachedSegments =>
      _tracks.values.fold(0, (sum, t) => sum + t.cache.length);

  void _log(String message) =>
      YouTubeAdaptiveRelay.debugLog?.call("yta/$id $message");

  /// 重新登记（重连、切回这一档）：从头来，上一次的结束状态、分段号、起点都不沿用
  void reopen(Future<YouTubeAdaptiveSource?> Function() next) {
    resolve = next;
    ended = false;
    head = 0;
    _headAt = DateTime.fromMillisecondsSinceEpoch(0);
    _refused = 0;
    for (var track in _tracks.values) {
      track.start = -1;
    }
  }

  /// 换新的地址；同时只换一次。[refused]：因为被拒绝（403）来换的，离上一次太近时先等
  Future<void> refresh({bool refused = false}) {
    return _refreshing ??= () async {
      try {
        if (refused) {
          var gap = YouTubeAdaptiveRelay.refusedGap * (1 << _refused.clamp(0, 5));
          if (gap > YouTubeAdaptiveRelay.refreshEvery) {
            gap = YouTubeAdaptiveRelay.refreshEvery;
          }
          _refused++;
          var wait = gap - DateTime.now().difference(_resolvedAt);
          if (wait > Duration.zero) {
            await Future<void>.delayed(wait);
          }
          if (ended || disposed) {
            return;
          }
        }
        _resolvedAt = DateTime.now();
        var fresh = await resolve();
        if (fresh == null) {
          ended = true;
          _log("这一档没有了，结束");
        } else {
          source = fresh;
          fetchedAt = DateTime.now();
          _log("换了地址");
        }
      } catch (e) {
        // 网络不通、接口说不准：留着旧地址，下一次再换
        _log("换地址没成功：${e.runtimeType}");
      } finally {
        _refreshing = null;
      }
    }();
  }

  String _url(_Track track) =>
      track.kind == "v" ? source!.videoUrl : source!.audioUrl;

  bool _webm(_Track track) =>
      track.kind == "v" ? source!.videoWebm : source!.audioWebm;

  /// 给地址加一个参数（地址本来都带参数；不带时用 ?）
  static String _with(String url, String param) =>
      "$url${url.contains("?") ? "&" : "?"}$param";

  /// 发一个请求，等到响应头。超时就把这个请求掐掉（不掐的话连接一直占着，占满以后
  /// 所有请求都发不出去）
  Future<io.HttpClientResponse> _open(String url) async {
    var request = await client
        .getUrl(Uri.parse(url))
        .timeout(YouTubeAdaptiveRelay.responseTimeout);
    request.headers.set(io.HttpHeaders.userAgentHeader, userAgent);
    var closing = request.close();
    try {
      return await closing.timeout(YouTubeAdaptiveRelay.responseTimeout);
    } on TimeoutException {
      request.abort();
      unawaited(
        closing.then<void>((r) => r.listen((_) {}).cancel(), onError: (_) {}),
      );
      rethrow;
    }
  }

  /// 不要这个回答的内容了：断开，不占着连接
  static Future<void> _discard(io.HttpClientResponse response) async {
    try {
      await response.listen((_) {}).cancel();
    } catch (_) {}
  }

  int? _headOf(io.HttpClientResponse response) =>
      int.tryParse(response.headers.value("x-head-seqnum") ?? "");

  void _noteHead(io.HttpClientResponse response) {
    var value = _headOf(response);
    if (value != null && value >= head) {
      head = value;
      _headAt = DateTime.now();
    }
  }

  /// 问一次最新的分段号（要最新的一段音频，只有几十 KB）。问到的是多少就是多少：
  /// 比手头的小（重新推流、分段号从头来）也照它来
  Future<void> _ensureHead() async {
    if (head > 0 && DateTime.now().difference(_headAt).inSeconds < 4) {
      return;
    }
    for (var attempt = 0; attempt < 3 && !ended && !disposed; attempt++) {
      if (source == null) {
        await refresh();
        continue;
      }
      try {
        var response = await _open(_with(source!.audioUrl, "headm=3"));
        var value = _headOf(response);
        await _discard(response);
        if (response.statusCode == io.HttpStatus.ok && value != null) {
          head = value;
          _headAt = DateTime.now();
          return;
        }
        if (response.statusCode == io.HttpStatus.forbidden) {
          await refresh(refused: true);
        } else {
          await Future<void>.delayed(YouTubeAdaptiveRelay.retryDelay);
        }
      } catch (e) {
        _log("问最新分段号没成功：${e.runtimeType}");
      }
    }
  }

  /// 这次从哪一段开始播：比最新一段早 [YouTubeAdaptiveRelay.startBehindSeconds] 秒左右。
  /// 音频跟着视频的起点：播放器先打开视频，要等第一段下完（4K 约 5 秒）再打开音频，
  /// 那时最新的分段号可能已经变了
  Future<int> _startFor(_Track track) async {
    var video = _tracks["v"]!;
    if (track.kind == "a" &&
        video.start >= 0 &&
        DateTime.now().difference(video.startAt) <
            const Duration(seconds: 60)) {
      return video.start;
    }
    await _ensureHead();
    if (head <= 0) {
      // 问不到最新的分段号：没法开始
      return -1;
    }
    var seconds = source?.targetDuration ?? 5;
    var behind = (YouTubeAdaptiveRelay.startBehindSeconds / seconds)
        .ceil()
        .clamp(2, 12);
    return head - behind < 0 ? 0 : head - behind;
  }

  /// 提前下载读的位置后面的几段；还没出来的分段最多等一段
  void _pump() {
    if (ended || disposed || source == null) {
      return;
    }
    for (var track in _tracks.values) {
      if (!track.active || track.reader < 0) {
        continue;
      }
      for (
        var sq = track.reader;
        sq < track.reader + YouTubeAdaptiveRelay.maxParallel;
        sq++
      ) {
        if (sq > head + 1) {
          break;
        }
        track.cache.putIfAbsent(sq, () => _download(track, sq));
      }
    }
  }

  /// 取一段。取不到（结束了、没人读了、超过 [YouTubeAdaptiveRelay.segmentBudget]）返回 null
  Future<Uint8List?> _download(_Track track, int sq) async {
    var began = DateTime.now();
    while (DateTime.now().difference(began) <
        YouTubeAdaptiveRelay.segmentBudget) {
      if (ended || disposed || !track.active) {
        return null;
      }
      if (source == null) {
        await refresh();
        if (source == null) {
          await Future<void>.delayed(YouTubeAdaptiveRelay.retryDelay);
        }
        continue;
      }
      var watch = Stopwatch()..start();
      try {
        var response = await _open(_with(_url(track), "sq=$sq"));
        _noteHead(response);
        if (response.statusCode == io.HttpStatus.ok) {
          var got = int.tryParse(
            response.headers.value("x-sequence-num") ?? "",
          );
          if (got != null && got != sq) {
            // 给的不是要的那一段（那一段还没有）：等一下再要
            await _discard(response);
            await Future<void>.delayed(YouTubeAdaptiveRelay.retryDelay);
            continue;
          }
          var builder = BytesBuilder(copy: false);
          await for (var chunk in response.timeout(
            YouTubeAdaptiveRelay.responseTimeout,
          )) {
            builder.add(chunk);
          }
          var body = builder.takeBytes();
          _refused = 0;
          _log(
            "${track.kind} $sq：${(body.length / 1024).round()} KB，"
            "${watch.elapsedMilliseconds} ms",
          );
          return body;
        }
        await _discard(response);
        if (response.statusCode == io.HttpStatus.forbidden) {
          _log("${track.kind} $sq：403，换地址");
          await refresh(refused: true);
        } else {
          _log("${track.kind} $sq：HTTP ${response.statusCode}");
          await Future<void>.delayed(YouTubeAdaptiveRelay.retryDelay);
        }
      } catch (e) {
        _log("${track.kind} $sq：${e.runtimeType}");
        await Future<void>.delayed(YouTubeAdaptiveRelay.retryDelay);
      }
    }
    return null;
  }

  void _startTimer() {
    _timer ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      // 地址用满 [YouTubeAdaptiveRelay.refreshEvery] 就换（不等它 403）
      if (!ended &&
          DateTime.now().difference(fetchedAt) >=
              YouTubeAdaptiveRelay.refreshEvery &&
          DateTime.now().difference(_resolvedAt) >=
              YouTubeAdaptiveRelay.refreshRetry) {
        unawaited(refresh());
      }
      _pump();
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  /// 给播放器一路不结束的流
  Future<void> serve(String kind, io.HttpResponse response) async {
    var track = _tracks[kind]!;
    // 这一路只服务最新的连接：之前的那个看到 generation 变了就停
    var generation = ++track.generation;
    bool current() => generation == track.generation && !disposed;
    lastRequest = DateTime.now();

    Future<void> refuse() async {
      response.statusCode = io.HttpStatus.badGateway;
      await response.close();
    }

    if (source == null ||
        DateTime.now().difference(fetchedAt) >=
            YouTubeAdaptiveRelay.refreshEvery) {
      await refresh();
    }
    if (ended || source == null || !current()) {
      return refuse();
    }
    var start = await _startFor(track);
    if (start < 0 || ended || !current()) {
      return refuse();
    }
    track
      ..start = start
      ..startAt = DateTime.now()
      ..active = true
      ..reader = start;
    // 把连接拿过来自己写：HttpResponse 不报对方断开。响应没有长度，读到连接关掉为止
    response.headers
      ..set(
        io.HttpHeaders.contentTypeHeader,
        kind == "v"
            ? (source!.videoWebm ? "video/webm" : "video/mp4")
            : (source!.audioWebm ? "audio/webm" : "audio/mp4"),
      )
      ..chunkedTransferEncoding = false;
    response
      ..contentLength = -1
      ..persistentConnection = false;
    io.Socket socket;
    try {
      socket = await response.detachSocket();
    } catch (e) {
      if (current()) {
        track
          ..active = false
          ..reader = -1;
      }
      return;
    }
    var closed = false;
    var gone = Completer<Uint8List?>();
    void left() {
      closed = true;
      if (!gone.isCompleted) {
        gone.complete(null);
      }
    }

    // 播放器不会再发东西：读的这一边结束或出错，就是它断开了
    socket.listen(
      (_) {},
      onDone: left,
      onError: (_) => left(),
      cancelOnError: true,
    );
    // 之前那个连接还在等分段：叫它马上停，不等它自己发现
    track.stop?.call();
    track.stop = left;
    _startTimer();
    try {
      var first = true;
      for (var sq = start; !closed && current() && !ended; sq++) {
        track.reader = sq;
        _pump();
        // 等这一段的时候播放器断开了：不等了（下一段可能还要几秒才有）
        var body = await Future.any([
          track.cache.putIfAbsent(sq, () => _download(track, sq)),
          gone.future,
        ]);
        if (body == null || closed || !current()) {
          break;
        }
        socket.add(
          first ? body : stripAdaptiveHeader(body, webm: _webm(track)),
        );
        await socket.flush();
        track.cache.removeWhere((key, _) => key <= sq);
        lastRequest = DateTime.now();
        first = false;
      }
    } catch (e) {
      // 写不进去：播放器断开了
    } finally {
      if (generation == track.generation) {
        track
          ..active = false
          ..reader = -1
          ..stop = null;
        track.cache.clear();
      }
      lastRequest = DateTime.now();
      if (activeReaders == 0) {
        _stopTimer();
      }
      socket.destroy();
    }
  }

  void dispose() {
    disposed = true;
    _stopTimer();
    for (var track in _tracks.values) {
      track
        ..active = false
        ..reader = -1;
      track.cache.clear();
    }
  }
}
