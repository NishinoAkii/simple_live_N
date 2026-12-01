// YouTube 直播 1080p 以上的几档（VP9 的 1440p、2160p）：YouTube 只按分段给，
// 由本机中转接成连续的两路流，合成一个播放地址。
//
// 全部离线：InnerTube 和主播放列表由假的 HttpClient 适配器回答，分段由本机 127.0.0.1 的
// 假服务器按分段号给（带 X-Head-Seqnum、X-Sequence-Num，地址里的令牌过期时回 403）。
//   dart test test/youtube_adaptive_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/hls_master.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/youtube_adaptive.dart';
import 'package:simple_live_core/src/common/youtube_adaptive_relay.dart';
import 'package:test/test.dart';

class _InnerTube implements HttpClientAdapter {
  /// 主机 + 路径 → 响应体
  final routes = <String, String>{};
  int playerCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith("/player")) {
      playerCalls++;
    }
    var body = routes["${options.uri.host}${options.uri.path}"];
    if (body == null) {
      return ResponseBody.fromString("not found", 404);
    }
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [
          body.startsWith("#EXTM3U")
              ? "application/vnd.apple.mpegurl"
              : Headers.jsonContentType,
        ],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 假的分段服务器：`/v?t=<令牌>&sq=<分段号>`、`/a?…`，`&headm=3` 要最新的一段
class _Upstream {
  late io.HttpServer server;

  /// 最新的分段号；比它新的还没有（404）
  int head = 100;

  /// 现在有效的令牌，别的回 403；为空时不看令牌
  String token = "1";

  /// 一律回 403
  bool refuseAll = false;

  /// 收到请求不回答（服务器卡住）
  bool hold = false;
  final _held = <io.HttpResponse>[];
  final requests = <String>[];

  String get base => "http://127.0.0.1:${server.port}";

  /// 一个视频分段：EBML 头、不写长度的 Segment、一个里面正好有 Cluster 标识那四个字节的
  /// 元素（文件头里可能出现）、不写长度的 Cluster（带分段号）
  static Uint8List video(int sq) => Uint8List.fromList([
    0x1A, 0x45, 0xDF, 0xA3, 0x84, 1, 2, 3, 4, //
    0x18, 0x53, 0x80, 0x67, 0xFF, //
    0xEC, 0x84, 0x1F, 0x43, 0xB6, 0x75, //
    0x1F, 0x43, 0xB6, 0x75, 0xFF, sq & 0xFF, 0xAA,
  ]);

  static List<int> _box(String type, [List<int> body = const []]) => [
    0, 0, 0, 8 + body.length, ...ascii.encode(type), ...body, //
  ];

  /// 一个音频分段：ftyp、moov（文件头），emsg、moof（带分段号）
  static Uint8List audio(int sq) => Uint8List.fromList([
    ..._box("ftyp"),
    ..._box("moov", [9, 9]),
    ..._box("emsg"),
    ..._box("moof", [sq & 0xFF]),
  ]);

  /// 视频分段去掉文件头以后（从真正的 Cluster 起）
  static List<int> videoTail(int sq) => video(sq).sublist(20);

  /// 音频分段去掉 ftyp、moov 以后
  static List<int> audioTail(int sq) => audio(sq).sublist(18);

  /// 从 [from] 播到 [to] 的一路视频、音频：第一段完整，后面的去掉文件头
  static List<int> videoStream(int from, int to) => [
    ...video(from),
    for (var sq = from + 1; sq <= to; sq++) ...videoTail(sq),
  ];

  static List<int> audioStream(int from, int to) => [
    ...audio(from),
    for (var sq = from + 1; sq <= to; sq++) ...audioTail(sq),
  ];

  /// 请求过的分段号（某一路）
  List<int> asked(String kind) => [
    for (var r in requests)
      if (r.startsWith("$kind ") && !r.contains(" head "))
        int.parse(r.split(" ")[1]),
  ];

  Future<void> start() async {
    server = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      var q = request.uri.queryParameters;
      var kind = request.uri.path.substring(1);
      requests.add("$kind ${q["sq"] ?? "head"} t${q["t"]}");
      var response = request.response;
      if (hold) {
        _held.add(response);
        return;
      }
      response.headers.set("x-head-seqnum", "$head");
      if (refuseAll || (token.isNotEmpty && q["t"] != token)) {
        response.statusCode = 403;
      } else {
        var sq = q.containsKey("headm") ? head : int.parse(q["sq"]!);
        if (sq > head) {
          response.statusCode = 404;
        } else {
          response.headers.set("x-sequence-num", "$sq");
          response.add(kind == "v" ? video(sq) : audio(sq));
        }
      }
      await response.close();
    });
  }

  Future<void> stop() async {
    for (var response in _held) {
      try {
        response.statusCode = 503;
        unawaited(response.close());
      } catch (_) {}
    }
    await server.close(force: true);
  }
}

/// 读本机中转的一路流，边读边攒
class _Reader {
  final bytes = <int>[];
  int? status;
  bool done = false;
  StreamSubscription<List<int>>? _subscription;
  final _client = io.HttpClient();

  Future<void> open(String url) async {
    var request = await _client.getUrl(Uri.parse(url));
    var response = await request.close();
    status = response.statusCode;
    _subscription = response.listen(
      bytes.addAll,
      onDone: () => done = true,
      onError: (_) => done = true,
    );
  }

  /// 等到攒够 [count] 个字节（或者流结束）
  Future<void> until(int count, {int tries = 400}) async {
    for (var i = 0; i < tries && bytes.length < count && !done; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// 等到流结束
  Future<void> untilDone({int tries = 400}) async {
    for (var i = 0; i < tries && !done; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> close() async {
    await _subscription?.cancel();
    _client.close(force: true);
  }
}

/// 等到 [test] 成立（最多约 [tries] × 10 毫秒）
Future<bool> _eventually(bool Function() test, {int tries = 300}) async {
  for (var i = 0; i < tries; i++) {
    if (test()) {
      return true;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return test();
}

const _videoId = "AbCdEfGhIjK";
const _manifestPath = "/api/manifest/hls_variant/id/test/file/index.m3u8";

LiveRoomDetail _detail() => LiveRoomDetail(
  roomId: "UCaaaaaaaaaaaaaaaaaaaaaa",
  title: "t",
  cover: "",
  userName: "u",
  userAvatar: "",
  online: 0,
  status: true,
  url: "https://www.youtube.com/watch?v=$_videoId",
  data: _videoId,
);

Map<String, Object?> _format(
  int itag,
  String mime, {
  int w = 0,
  int h = 0,
  int fps = 0,
  int bitrate = 0,
  String? url,
}) => {
  "itag": itag,
  "mimeType": mime,
  if (w > 0) "width": w,
  if (h > 0) "height": h,
  if (fps > 0) "fps": fps,
  "bitrate": bitrate,
  "targetDurationSec": 5,
  "url": url ?? "https://example.invalid/$itag?x=1",
};

const _vp9 = 'video/webm; codecs="vp9"';
const _avc = 'video/mp4; codecs="avc1.64002A"';
const _aac = 'audio/mp4; codecs="mp4a.40.2"';

void main() {
  group("格式和清晰度", () {
    var formats = YouTubeAdaptiveFormat.parse({
      "adaptiveFormats": [
        _format(315, _vp9, w: 3840, h: 2160, fps: 60, bitrate: 18016000),
        _format(308, _vp9, w: 2560, h: 1440, fps: 60, bitrate: 9016000),
        _format(303, _vp9, w: 1920, h: 1080, fps: 60, bitrate: 4000000),
        _format(299, _avc, w: 1920, h: 1080, fps: 60, bitrate: 5144200),
        // 没有地址、没有 itag 的不要
        {"itag": 400, "mimeType": 'video/mp4; codecs="av01"', "height": 1440},
        {"mimeType": _vp9, "url": "https://example.invalid/x"},
        _format(139, 'audio/mp4; codecs="mp4a.40.5"', bitrate: 64000),
        _format(140, _aac, bitrate: 144000),
      ],
    });

    test("读出有地址的各路格式", () {
      expect(formats.map((e) => e.itag), [315, 308, 303, 299, 139, 140]);
      var top = formats.first;
      expect(top.isVideo, isTrue);
      expect(top.isWebm, isTrue);
      expect(top.isVp9, isTrue);
      expect(top.name, "2160p60");
      expect(top.id, "itag:315");
      expect(top.targetDuration, 5);
      expect(formats.last.isAudio, isTrue);
      expect(YouTubeAdaptiveFormat.parse(null), isEmpty);
      expect(YouTubeAdaptiveFormat.parse({"hlsManifestUrl": "x"}), isEmpty);
    });

    test("清晰度标识：itag: 开头的是这几档，别的不是", () {
      expect(youtubeAdaptiveItag("itag:315"), 315);
      expect(youtubeAdaptiveItag("1920x1080"), isNull);
      expect(youtubeAdaptiveItag(null), isNull);
      expect(youtubeAdaptiveItag("itag:x"), isNull);
    });

    test("只列比 HLS 最高一档还高的 VP9；同名的留码率高的；从高到低", () {
      expect(youtubeAdaptiveTiers(formats, above: 1080).map((e) => e.name), [
        "2160p60",
        "1440p60",
      ]);
      // HLS 只到 720p 时 1080p60 的 VP9 也列出来；H.264 的不列（HLS 里有）
      expect(youtubeAdaptiveTiers(formats, above: 720).map((e) => e.itag), [
        315,
        308,
        303,
      ]);
      expect(youtubeAdaptiveTiers(formats, above: 2160), isEmpty);
      var twice = [
        ...formats,
        YouTubeAdaptiveFormat(
          itag: 999,
          mimeType: _vp9,
          url: "u",
          width: 3840,
          height: 2160,
          fps: 60,
          bitrate: 20000000,
        ),
      ];
      expect(youtubeAdaptiveTiers(twice, above: 1080).first.itag, 999);
    });

    test("竖屏按短边命名；30 帧不写帧率", () {
      var portrait = YouTubeAdaptiveFormat(
        itag: 1,
        mimeType: _vp9,
        url: "u",
        width: 1440,
        height: 2560,
        fps: 30,
      );
      expect(portrait.name, "1440p");
    });

    test("没有可配的音频：一档都不列", () {
      var videoOnly = formats.where((e) => e.isVideo).toList();
      expect(youtubeAdaptiveTiers(videoOnly, above: 1080), isEmpty);
    });

    test("音频：AAC 里码率最高的；没有 AAC 时用别的", () {
      expect(youtubeAdaptiveAudio(formats)!.itag, 140);
      var opus = YouTubeAdaptiveFormat(
        itag: 251,
        mimeType: 'audio/webm; codecs="opus"',
        url: "u",
        bitrate: 160000,
      );
      expect(youtubeAdaptiveAudio([opus, ...formats])!.itag, 140);
      expect(youtubeAdaptiveAudio([opus])!.itag, 251);
      expect(youtubeAdaptiveAudio(const []), isNull);
    });

    test("清晰度列表：这几档排在 HLS 的几档上面，标成 heavy，sort 从高到低", () {
      var variants = [
        HlsVariant(
          name: "720p60",
          id: "1280x720",
          url: "b",
          bandwidth: 2922155,
          audioOnly: false,
          width: 1280,
          height: 720,
          frameRate: 60,
        ),
        HlsVariant(
          name: "1080p60",
          id: "1920x1080",
          url: "a",
          bandwidth: 5552610,
          audioOnly: false,
          width: 1920,
          height: 1080,
          frameRate: 60,
        ),
      ];
      var list = YouTubeSite.liveQualities(variants, formats);
      expect(list.map((e) => e.quality), [
        "2160p60",
        "1440p60",
        "1080p60",
        "720p60",
      ]);
      expect(list.map((e) => e.heavy), [true, true, false, false]);
      expect(list.map((e) => e.data), [
        "itag:315",
        "itag:308",
        "1920x1080",
        "1280x720",
      ]);
      expect(list.map((e) => e.sort), [4, 3, 2, 1]);
      // 没有更高的几档时和原来一样
      var plain = YouTubeSite.liveQualities(variants, const []);
      expect(plain.map((e) => e.quality), ["1080p60", "720p60"]);
      expect(plain.any((e) => e.heavy), isFalse);
    });
  });

  group("接在前一段后面时去掉文件头", () {
    test("WebM：从第一个 Cluster 起；找不到 Cluster 时不动", () {
      var body = _Upstream.video(7);
      expect(stripAdaptiveHeader(body, webm: true), _Upstream.videoTail(7));
      var noCluster = Uint8List.fromList([0x1A, 0x45, 0xDF, 0xA3, 1, 2, 3]);
      expect(stripAdaptiveHeader(noCluster, webm: true), noCluster);
      // 已经从 Cluster 开始的原样返回
      var tail = Uint8List.fromList(_Upstream.videoTail(7));
      expect(stripAdaptiveHeader(tail, webm: true), tail);
      // 别的元素没写长度：跳不过去，不动（不能猜一个长度往后跳）
      var unknown = Uint8List.fromList([
        0x1A, 0x45, 0xDF, 0xA3, 0x80, //
        0x18, 0x53, 0x80, 0x67, 0xFF, //
        0xEC, 0xFF, ...List.filled(127, 0), //
        0x1F, 0x43, 0xB6, 0x75, 0xFF, 1,
      ]);
      expect(stripAdaptiveHeader(unknown, webm: true), unknown);
    });

    test("分片 MP4：去掉开头的 ftyp、moov，后面的留着；认不出来时不动", () {
      var body = _Upstream.audio(7);
      expect(stripAdaptiveHeader(body, webm: false), _Upstream.audioTail(7));
      var odd = Uint8List.fromList([0, 0, 0, 2, 0x66, 0x74, 0x79, 0x70, 1, 2]);
      expect(stripAdaptiveHeader(odd, webm: false), odd);
      var media = Uint8List.fromList(_Upstream.audioTail(7));
      expect(stripAdaptiveHeader(media, webm: false), media);
    });
  });

  test("两路合成一个地址：各算一条轨道、不按时长截断，地址前写字节长度", () {
    expect(
      youtubeAdaptiveEdl("http://127.0.0.1:1/yta/2/v", "http://127.0.0.1:1/yta/2/a"),
      "edl://!new_stream;!no_clip;!no_chapters;%26%http://127.0.0.1:1/yta/2/v;"
      "!new_stream;!no_clip;!no_chapters;%26%http://127.0.0.1:1/yta/2/a",
    );
    expect(
      YouTubeAdaptiveRelay.isRelayUrl(
        youtubeAdaptiveEdl(
          "http://127.0.0.1:1/yta/2/v",
          "http://127.0.0.1:1/yta/2/a",
        ),
      ),
      isTrue,
    );
    expect(
      YouTubeAdaptiveRelay.isRelayUrl("http://127.0.0.1:1/yt/2/index.m3u8"),
      isFalse,
    );
  });

  group("本机中转", () {
    late _Upstream upstream;
    late Duration retryBefore, refreshBefore, retryRefreshBefore;
    late Duration responseBefore, budgetBefore, refusedBefore;
    var keys = 0;
    final readers = <_Reader>[];

    setUp(() async {
      upstream = _Upstream();
      await upstream.start();
      retryBefore = YouTubeAdaptiveRelay.retryDelay;
      refreshBefore = YouTubeAdaptiveRelay.refreshEvery;
      retryRefreshBefore = YouTubeAdaptiveRelay.refreshRetry;
      responseBefore = YouTubeAdaptiveRelay.responseTimeout;
      budgetBefore = YouTubeAdaptiveRelay.segmentBudget;
      refusedBefore = YouTubeAdaptiveRelay.refusedGap;
      YouTubeAdaptiveRelay.retryDelay = const Duration(milliseconds: 20);
      YouTubeAdaptiveRelay.refusedGap = const Duration(milliseconds: 20);
    });

    tearDown(() async {
      for (var reader in readers) {
        await reader.close();
      }
      readers.clear();
      YouTubeAdaptiveRelay.retryDelay = retryBefore;
      YouTubeAdaptiveRelay.refreshEvery = refreshBefore;
      YouTubeAdaptiveRelay.refreshRetry = retryRefreshBefore;
      YouTubeAdaptiveRelay.responseTimeout = responseBefore;
      YouTubeAdaptiveRelay.segmentBudget = budgetBefore;
      YouTubeAdaptiveRelay.refusedGap = refusedBefore;
      await upstream.stop();
    });

    YouTubeAdaptiveSource source(String token) => YouTubeAdaptiveSource(
      videoUrl: "${upstream.base}/v?t=$token",
      audioUrl: "${upstream.base}/a?t=$token",
    );

    Future<({String video, String audio})> register({
      String? key,
      String initial = "1",
      DateTime? initialAt,
      Future<YouTubeAdaptiveSource?> Function()? resolve,
    }) => YouTubeAdaptiveRelay.instance.register(
      key: key ?? "test/${++keys}",
      userAgent: "test-agent",
      initial: source(initial),
      initialAt: initialAt,
      resolve: resolve ?? () async => source(upstream.token),
    );

    Future<_Reader> open(String url) async {
      var reader = _Reader();
      readers.add(reader);
      await reader.open(url);
      return reader;
    }

    test("从比最新分段早 3 段的地方开始；第一段原样给，后面的去掉文件头接上", () async {
      var relay = await register();
      var video = await open(relay.video);
      var audio = await open(relay.audio);
      // 5 秒一段、往前 12 秒：从 97 开始，到最新的 100
      var videoExpected = _Upstream.videoStream(97, 100);
      var audioExpected = _Upstream.audioStream(97, 100);
      await video.until(videoExpected.length);
      await audio.until(audioExpected.length);
      expect(video.status, 200);
      expect(video.bytes, videoExpected);
      expect(audio.bytes, audioExpected);
      // 还没出来的分段最多等一段，不往后多要
      expect(upstream.asked("v").every((sq) => sq <= 101), isTrue);
      expect(upstream.asked("a").every((sq) => sq <= 101), isTrue);
      // 新的一段出来以后接着给
      upstream.head = 102;
      await video.until(_Upstream.videoStream(97, 102).length);
      expect(video.bytes, _Upstream.videoStream(97, 102));
      expect(video.done, isFalse);
      // 给过的分段不留在内存里：每一路最多留着正在要的几段
      expect(
        YouTubeAdaptiveRelay.instance.debugCachedSegments,
        lessThanOrEqualTo(2 * YouTubeAdaptiveRelay.maxParallel),
      );
    });

    test("地址失效（403）：换新的再取，播放不断", () async {
      var resolves = 0;
      upstream.token = "2";
      // 登记时给的地址已经过期
      var relay = await register(
        initial: "1",
        resolve: () async {
          resolves++;
          return source(upstream.token);
        },
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      expect(video.bytes, _Upstream.videoStream(97, 100));
      expect(resolves, greaterThanOrEqualTo(1));
      expect(upstream.requests.any((e) => e.endsWith("t1")), isTrue);
      // 播到一半地址又过期：换了以后接着给下一段
      upstream.token = "3";
      var before = resolves;
      upstream.head = 101;
      await video.until(_Upstream.videoStream(97, 101).length);
      expect(video.bytes, _Upstream.videoStream(97, 101));
      expect(resolves, greaterThan(before));
      expect(video.done, isFalse);
    });

    test("一直被拒绝：越等越久地换地址，不连续去问；超过时限就结束这一路", () async {
      var resolves = 0;
      YouTubeAdaptiveRelay.segmentBudget = const Duration(milliseconds: 900);
      var relay = await register(
        resolve: () async {
          resolves++;
          return source(upstream.token);
        },
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      // 之后换的地址也都被拒绝
      upstream.refuseAll = true;
      upstream.head = 101;
      var before = resolves;
      await video.untilDone();
      expect(video.done, isTrue);
      // 间隔 20、40、80、160、320 毫秒…：900 毫秒里只问得了几次
      expect(resolves - before, inInclusiveRange(2, 8));
      expect(video.bytes, _Upstream.videoStream(97, 100));
    });

    test("这一档没有了（换地址时返回 null）：马上结束这一路，播放器读到结尾", () async {
      var gone = false;
      var relay = await register(
        resolve: () async => gone ? null : source(upstream.token),
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      expect(video.done, isFalse);
      // 地址失效，再换时这一档已经没有了
      gone = true;
      upstream.token = "x";
      upstream.head = 101;
      var watch = Stopwatch()..start();
      await video.untilDone();
      expect(video.done, isTrue);
      // 不是等到时限才结束（默认 90 秒）
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(video.bytes, _Upstream.videoStream(97, 100));
    });

    test("换地址时出错（接口说不准）：留着旧地址接着播", () async {
      var fail = false;
      YouTubeAdaptiveRelay.refreshEvery = const Duration(milliseconds: 200);
      YouTubeAdaptiveRelay.refreshRetry = const Duration(milliseconds: 100);
      var resolves = 0;
      var relay = await register(
        resolve: () async {
          resolves++;
          if (fail) {
            throw StateError("bot check");
          }
          return source(upstream.token);
        },
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      // 到时间就换地址，没被拒绝也换
      expect(await _eventually(() => resolves >= 2), isTrue);
      fail = true;
      var before = resolves;
      expect(await _eventually(() => resolves >= before + 2), isTrue);
      upstream.head = 101;
      await video.until(_Upstream.videoStream(97, 101).length);
      expect(video.bytes, _Upstream.videoStream(97, 101));
      expect(video.done, isFalse);
    });

    test("一开始就取不到（地址失效、这一档也没有了）：回 502", () async {
      upstream.token = "2";
      var relay = await register(initial: "1", resolve: () async => null);
      var video = await open(relay.video);
      expect(video.status, 502);
    });

    test("手头的地址已经用了半分钟：先换新的再开始", () async {
      upstream.token = "2";
      var relay = await register(
        initial: "1",
        initialAt: DateTime.now().subtract(const Duration(seconds: 30)),
        resolve: () async => source("2"),
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      expect(video.bytes, _Upstream.videoStream(97, 100));
      // 没有拿旧地址去试
      expect(upstream.requests.any((e) => e.endsWith("t1")), isFalse);
    });

    test("重新登记时给的地址比中转手里的旧：用中转手里的", () async {
      upstream.token = "2";
      var key = "test/keep-${++keys}";
      await register(key: key, initial: "2");
      var relay = await register(
        key: key,
        initial: "1",
        initialAt: DateTime.now().subtract(const Duration(seconds: 10)),
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      expect(upstream.requests.any((e) => e.endsWith("t1")), isFalse);
    });

    test("播放器断开：不再下载，过一分钟这一路被丢掉", () async {
      var relay = await register();
      var before = YouTubeAdaptiveRelay.instance.debugReaders;
      var video = await open(relay.video);
      var audio = await open(relay.audio);
      await video.until(_Upstream.videoStream(97, 100).length);
      await audio.until(_Upstream.audioStream(97, 100).length);
      expect(YouTubeAdaptiveRelay.instance.debugReaders, before + 2);
      await video.close();
      await audio.close();
      // 中转自己看连接：对方一断开就停
      expect(
        await _eventually(
          () => YouTubeAdaptiveRelay.instance.debugReaders == before,
        ),
        isTrue,
      );
      // 之后什么都不再要：新出来的分段不要，断开时正在等的那一段（还没出来）也不再去试
      await Future<void>.delayed(const Duration(milliseconds: 150));
      var count = upstream.requests.length;
      upstream.head = 110;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(upstream.requests.length, count);
      var streams = YouTubeAdaptiveRelay.instance.debugStreams;
      YouTubeAdaptiveRelay.instance.debugDropIdle(
        DateTime.now().add(const Duration(minutes: 2)),
      );
      expect(YouTubeAdaptiveRelay.instance.debugStreams, lessThan(streams));
    });

    test("同一路又来一个连接（播放器重连）：只服务新的，旧的那个结束", () async {
      var relay = await register();
      var before = YouTubeAdaptiveRelay.instance.debugReaders;
      var first = await open(relay.video);
      await first.until(_Upstream.videoStream(97, 100).length);
      upstream.head = 103;
      await first.until(_Upstream.videoStream(97, 103).length);
      var second = await open(relay.video);
      // 新的连接从它自己的起点（103 往前 3 段）开始，拿到完整的流
      await second.until(_Upstream.videoStream(100, 103).length);
      expect(second.bytes, _Upstream.videoStream(100, 103));
      await first.untilDone();
      expect(first.done, isTrue);
      expect(second.done, isFalse);
      expect(YouTubeAdaptiveRelay.instance.debugReaders, before + 1);
      // 新的接着往下播
      upstream.head = 104;
      await second.until(_Upstream.videoStream(100, 104).length);
      expect(second.bytes, _Upstream.videoStream(100, 104));
    });

    test("音频跟着视频的起点：播放器过一会儿才打开音频、最新分段号已经变了也一样", () async {
      var relay = await register();
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      // 播放器在视频第一段下完以后打开音频，这时又出来了两段
      upstream.head = 102;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      var audio = await open(relay.audio);
      await audio.until(_Upstream.audioStream(97, 102).length);
      expect(audio.bytes, _Upstream.audioStream(97, 102));
    });

    test("重新登记（重连）：分段号比原来小了也照新的来", () async {
      var key = "test/reopen-${++keys}";
      var relay = await register(key: key);
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      await video.close();
      // 主播重新推流，分段号从头来
      upstream.head = 5;
      relay = await register(key: key);
      var again = await open(relay.video);
      await again.until(_Upstream.videoStream(2, 5).length);
      expect(again.bytes, _Upstream.videoStream(2, 5));
    });

    test("服务器卡住不回答：超时的请求掐掉，恢复以后照常取得到", () async {
      YouTubeAdaptiveRelay.responseTimeout = const Duration(milliseconds: 150);
      var relay = await register();
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      upstream.hold = true;
      upstream.head = 101;
      // 卡住期间超时了十几次（连接池一共 12 个连接）
      var before = upstream.requests.length;
      expect(
        await _eventually(
          () => upstream.requests.length >= before + 16,
          tries: 800,
        ),
        isTrue,
      );
      upstream.hold = false;
      await video.until(_Upstream.videoStream(97, 101).length, tries: 800);
      expect(video.bytes, _Upstream.videoStream(97, 101));
    });

    test("地址不带参数时用 ? 接分段号", () async {
      upstream.token = "";
      var relay = await YouTubeAdaptiveRelay.instance.register(
        key: "test/${++keys}",
        userAgent: "test-agent",
        initial: YouTubeAdaptiveSource(
          videoUrl: "${upstream.base}/v",
          audioUrl: "${upstream.base}/a",
        ),
        resolve: () async => YouTubeAdaptiveSource(
          videoUrl: "${upstream.base}/v",
          audioUrl: "${upstream.base}/a",
        ),
      );
      var video = await open(relay.video);
      await video.until(_Upstream.videoStream(97, 100).length);
      expect(video.bytes, _Upstream.videoStream(97, 100));
    });

    test("没有的路径回 404；没人读的一路过一分钟丢掉，在读的留着", () async {
      var relay = await register();
      var client = io.HttpClient();
      var request = await client.getUrl(
        Uri.parse(relay.video.replaceFirst(RegExp(r"/v$"), "/x")),
      );
      var response = await request.close();
      expect(response.statusCode, 404);
      await response.drain<void>();
      client.close(force: true);

      var busy = await register();
      var reader = await open(busy.audio);
      await reader.until(1);
      var count = YouTubeAdaptiveRelay.instance.debugStreams;
      YouTubeAdaptiveRelay.instance.debugDropIdle(
        DateTime.now().add(const Duration(minutes: 2)),
      );
      // 没人读的都丢了，正在读的那一路还在
      expect(YouTubeAdaptiveRelay.instance.debugStreams, lessThan(count));
      expect(YouTubeAdaptiveRelay.instance.debugStreams, greaterThanOrEqualTo(1));
      upstream.head = 101;
      await reader.until(_Upstream.audioStream(97, 101).length);
      expect(reader.bytes, _Upstream.audioStream(97, 101));
      expect(reader.done, isFalse);
    });
  });

  group("站点：取清晰度和播放地址", () {
    late _Upstream upstream;
    late io.HttpServer hls;
    late _InnerTube fake;
    late HttpClientAdapter original;
    late Duration delayBefore;

    setUp(() async {
      upstream = _Upstream();
      await upstream.start();
      delayBefore = YouTubeAdaptiveRelay.retryDelay;
      YouTubeAdaptiveRelay.retryDelay = const Duration(milliseconds: 20);
      hls = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
      var hlsBase = "http://127.0.0.1:${hls.port}";
      hls.listen((req) async {
        req.response.write(
          "#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:100\n"
          "#EXTINF:5.0,\n$hlsBase/s/sq/100/a.ts\n",
        );
        await req.response.close();
      });
      fake = _InnerTube()
        ..routes["www.youtube.com/youtubei/v1/visitor_id"] = jsonEncode({
          "responseContext": {"visitorData": "CgtGQUtFVklTSVRPUg%3D%3D"},
        })
        ..routes["manifest.googlevideo.com$_manifestPath"] =
            "#EXTM3U\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=5552610,"
            "CODECS=\"mp4a.40.2,avc1.4D402A\",RESOLUTION=1920x1080,"
            "FRAME-RATE=60\n$hlsBase/v/1080.m3u8\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=2922155,"
            "CODECS=\"mp4a.40.2,avc1.4D4020\",RESOLUTION=1280x720,"
            "FRAME-RATE=60\n$hlsBase/v/720.m3u8\n";
      original = HttpClient.instance.dio.httpClientAdapter;
      HttpClient.instance.dio.httpClientAdapter = fake;
    });

    tearDown(() async {
      HttpClient.instance.dio.httpClientAdapter = original;
      YouTubeAdaptiveRelay.retryDelay = delayBefore;
      await upstream.stop();
      await hls.close(force: true);
    });

    void answer({bool withHigh = true}) {
      fake.routes["www.youtube.com/youtubei/v1/player"] = jsonEncode({
        "playabilityStatus": {"status": "OK"},
        "streamingData": {
          "hlsManifestUrl": "https://manifest.googlevideo.com$_manifestPath",
          "adaptiveFormats": [
            if (withHigh)
              _format(
                315,
                _vp9,
                w: 3840,
                h: 2160,
                fps: 60,
                bitrate: 18016000,
                url: "${upstream.base}/v?t=1",
              ),
            _format(
              299,
              _avc,
              w: 1920,
              h: 1080,
              fps: 60,
              bitrate: 5144200,
              url: "${upstream.base}/v?t=1",
            ),
            _format(140, _aac, bitrate: 144000, url: "${upstream.base}/a?t=1"),
          ],
        },
        "videoDetails": {"videoId": _videoId, "isLive": true},
      });
    }

    test("列出 2160p60；选它：地址是合成的本机中转地址，读得到接好的流", () async {
      answer();
      var site = YouTubeSite();
      var qualities = await site.getPlayQualites(detail: _detail());
      expect(qualities.map((e) => e.quality), ["2160p60", "1080p60", "720p60"]);
      expect(qualities.first.heavy, isTrue);
      var play = await site.getPlayUrls(
        detail: _detail(),
        quality: qualities.first,
      );
      expect(play.servedQuality, isNull);
      var url = play.urls.single;
      expect(url, startsWith("edl://!new_stream;!no_clip;!no_chapters;%"));
      expect(YouTubeAdaptiveRelay.isRelayUrl(url), isTrue);
      var local = RegExp(r"http://127\.0\.0\.1:\d+/yta/\d+/[va]")
          .allMatches(url)
          .map((e) => e.group(0)!)
          .toList();
      expect(local, hasLength(2));
      expect(local[0], endsWith("/v"));
      expect(local[1], endsWith("/a"));
      var video = _Reader();
      await video.open(local[0]);
      await video.until(_Upstream.videoStream(97, 100).length);
      expect(video.bytes, _Upstream.videoStream(97, 100));
      await video.close();
    });

    test("换地址时 YouTube 的回答说不准（要求验证）：不当成这一档没有了，接着播", () async {
      answer();
      var before = YouTubeAdaptiveRelay.refreshEvery;
      var retry = YouTubeAdaptiveRelay.refreshRetry;
      YouTubeAdaptiveRelay.refreshEvery = const Duration(milliseconds: 200);
      YouTubeAdaptiveRelay.refreshRetry = const Duration(milliseconds: 100);
      addTearDown(() {
        YouTubeAdaptiveRelay.refreshEvery = before;
        YouTubeAdaptiveRelay.refreshRetry = retry;
      });
      var site = YouTubeSite();
      var qualities = await site.getPlayQualites(detail: _detail());
      var play = await site.getPlayUrls(
        detail: _detail(),
        quality: qualities.first,
      );
      var local = RegExp(r"http://127\.0\.0\.1:\d+/yta/\d+/v")
          .firstMatch(play.urls.single)!
          .group(0)!;
      var video = _Reader();
      await video.open(local);
      await video.until(_Upstream.videoStream(97, 100).length);
      // 之后 player 的回答变成要求验证、没有任何格式
      var calls = fake.playerCalls;
      fake.routes["www.youtube.com/youtubei/v1/player"] = jsonEncode({
        "playabilityStatus": {"status": "LOGIN_REQUIRED", "reason": "bot"},
      });
      expect(await _eventually(() => fake.playerCalls >= calls + 2), isTrue);
      upstream.head = 101;
      await video.until(_Upstream.videoStream(97, 101).length);
      expect(video.bytes, _Upstream.videoStream(97, 101));
      expect(video.done, isFalse);
      // 直播结束了（回答正常、已经不在播）：结束这一路
      fake.routes["www.youtube.com/youtubei/v1/player"] = jsonEncode({
        "playabilityStatus": {"status": "OK"},
        "videoDetails": {"videoId": _videoId, "isLive": false},
      });
      await video.untilDone();
      expect(video.done, isTrue);
      await video.close();
    });

    test("选的这一档后来没有了：改播 HLS 最高的一档，并说明", () async {
      answer();
      var site = YouTubeSite();
      var qualities = await site.getPlayQualites(detail: _detail());
      // 取地址时主播已经不推 4K 了（超过半分钟，重新读）
      answer(withHigh: false);
      var gone = LivePlayQuality(
        quality: qualities.first.quality,
        data: qualities.first.data,
        heavy: true,
      );
      var later = YouTubeSite();
      var play = await later.getPlayUrls(detail: _detail(), quality: gone);
      expect(play.urls.single, contains("/yt/"));
      expect(play.urls.single, endsWith("index.m3u8"));
      expect(play.servedQuality, "1080p60");
      expect(play.servedNote, "所选清晰度现已不可用，已改为最接近的一档");
    });

    test("系统画中画播不了 VP9：给 HLS 最高的一档，说明换成了 H.264", () async {
      answer();
      var site = YouTubeSite();
      var qualities = await site.getPlayQualites(detail: _detail());
      var play = await site.getAvPlayerUrls(
        detail: _detail(),
        quality: qualities.first,
      );
      expect(play, isNotNull);
      expect(play!.urls.single, endsWith("index.m3u8"));
      expect(play.servedQuality, "1080p60");
      expect(play.servedNote, "画中画不支持 VP9 编码，已改用 H.264 编码的一档");
      // HLS 的一档照旧，不加说明
      var normal = await site.getAvPlayerUrls(
        detail: _detail(),
        quality: qualities[1],
      );
      expect(normal!.servedQuality, isNull);
      expect(normal.servedNote, isNull);
    });
  });
}
