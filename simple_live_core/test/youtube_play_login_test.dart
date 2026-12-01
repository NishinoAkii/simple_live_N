import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/youtube_innertube.dart';
import 'package:test/test.dart';

/// 假的 HTTP：记录每个请求，按“主机 + 路径”返回编好的结果，不访问网络
class FakeYouTubeAdapter implements HttpClientAdapter {
  final requests = <({RequestOptions options, String body})>[];

  /// 主机 + 路径 → (HTTP 状态码, 响应体)
  final routes = <String, (int, String)>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var bytes = requestStream == null
        ? <int>[]
        : await requestStream.expand((e) => e).toList();
    requests.add((options: options, body: utf8.decode(bytes)));
    var route = routes["${options.uri.host}${options.uri.path}"];
    if (route == null) {
      return ResponseBody.fromString("not found", 404);
    }
    return ResponseBody.fromString(
      route.$2,
      route.$1,
      headers: {
        Headers.contentTypeHeader: [
          route.$2.startsWith("#EXTM3U")
              ? "application/vnd.apple.mpegurl"
              : Headers.jsonContentType,
        ],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const String _videoId = "AbCdEfGhIjK";
const String _manifest =
    "https://manifest.googlevideo.com/api/manifest/hls_variant/id/test/file/index.m3u8";

const String _master = '''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=5552610,CODECS="mp4a.40.2,avc1.4D402A",RESOLUTION=1920x1080,FRAME-RATE=60
https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/301/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2922155,CODECS="mp4a.40.2,avc1.4D4020",RESOLUTION=1280x720,FRAME-RATE=60
https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/300/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=269034,CODECS="mp4a.40.5,avc1.4D400C",RESOLUTION=256x144,FRAME-RATE=30
https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/91/index.m3u8
''';

/// 测试用的假登录：这些片段一旦出现在请求或日志里就是泄露
const String _fakeCookie =
    "SAPISID=fake-sapisid-value; __Secure-3PAPISID=fake-3p-value; SID=fake-sid";
const String _fakeToken = "fake-access-token";
const String _fakeSecret = "fake-client-secret";
const List<String> _secrets = [
  "fake-sapisid-value",
  "fake-3p-value",
  "fake-sid",
  _fakeToken,
  "fake-refresh-token",
  _fakeSecret,
  "SAPISIDHASH",
  "Bearer",
];

YouTubeCredentials _loggedIn() => YouTubeCredentials(
  oauthConfig: const YouTubeOAuthConfig(
    clientId: "fake-client-id",
    clientSecret: _fakeSecret,
  ),
  oauthToken: YouTubeOAuthToken(
    accessToken: _fakeToken,
    refreshToken: "fake-refresh-token",
    // 已过期：如果播放路径会续期，就会去请求谷歌授权服务器
    expiresAt: DateTime.fromMillisecondsSinceEpoch(0),
  ),
  cookie: _fakeCookie,
);

LiveRoomDetail _detail() => LiveRoomDetail(
  roomId: "UCaaaaaaaaaaaaaaaaaaaaaa",
  title: "Test live stream",
  cover: "",
  userName: "Test Channel",
  userAvatar: "",
  online: 0,
  status: true,
  url: "https://www.youtube.com/watch?v=$_videoId",
  data: _videoId,
  danmakuData: YouTubeDanmakuArgs(
    videoId: _videoId,
    channelId: "UCaaaaaaaaaaaaaaaaaaaaaa",
  ),
);

String _playerOk() => jsonEncode({
  "playabilityStatus": {"status": "OK"},
  "streamingData": {"hlsManifestUrl": _manifest},
  "videoDetails": {
    "videoId": _videoId,
    "channelId": "UCaaaaaaaaaaaaaaaaaaaaaa",
    "isLive": true,
  },
});

void main() {
  late FakeYouTubeAdapter fake;
  late HttpClientAdapter original;
  late List<String> logs;
  late int credentialedRequests;

  setUp(() {
    fake = FakeYouTubeAdapter()
      ..routes["www.youtube.com/youtubei/v1/visitor_id"] = (
        200,
        jsonEncode({
          "responseContext": {"visitorData": "CgtGQUtFVklTSVRPUg%3D%3D"},
        }),
      )
      ..routes["www.youtube.com/youtubei/v1/player"] = (200, _playerOk())
      ..routes["manifest.googlevideo.com/api/manifest/hls_variant/id/test/file/index.m3u8"] =
          (200, _master);
    original = HttpClient.instance.dio.httpClientAdapter;
    HttpClient.instance.dio.httpClientAdapter = fake;
    // 带凭据的请求（Cookie、OAuth）都走 YouTubeHttp：播放路径一次也不应该用到
    credentialedRequests = 0;
    YouTubeHttp.transport = (method, url, headers, body) async {
      credentialedRequests++;
      return YouTubeHttpResponse(500, "");
    };
    logs = [];
    CoreLog.onPrintLog = (_, message) => logs.add(message);
  });

  tearDown(() {
    HttpClient.instance.dio.httpClientAdapter = original;
    YouTubeHttp.transport = null;
    CoreLog.onPrintLog = null;
  });

  /// 所有请求：主机、路径、Cookie 与 Authorization 头
  List<String> shape() => [
    for (var r in fake.requests)
      "${r.options.uri.host}${r.options.uri.path} "
          "cookie=${r.options.headers["Cookie"]} "
          "auth=${r.options.headers["Authorization"]}",
  ];

  void expectNoLogin() {
    for (var r in fake.requests) {
      var text = [
        r.options.uri.toString(),
        r.options.headers.toString(),
        r.body,
      ].join("\n");
      for (var secret in _secrets) {
        expect(text, isNot(contains(secret)), reason: r.options.uri.path);
      }
      expect(
        r.options.uri.host,
        anyOf("www.youtube.com", "manifest.googlevideo.com"),
      );
      expect(r.options.headers.containsKey("Authorization"), isFalse);
      if (r.options.uri.host == "www.youtube.com") {
        // 只有欧洲同意页用的 Cookie
        expect(r.options.headers["Cookie"], YouTubeInnertube.kConsentCookie);
      } else {
        expect(r.options.headers.containsKey("Cookie"), isFalse);
      }
    }
    for (var line in logs) {
      for (var secret in _secrets) {
        expect(line, isNot(contains(secret)));
      }
    }
    expect(credentialedRequests, 0);
  }

  test('guest: quality list from the ANDROID_VR HLS master', () async {
    var site = YouTubeSite();
    var qualities = await site.getPlayQualites(detail: _detail());
    expect(qualities.map((e) => e.quality), ['1080p60', '720p60', '144p']);
    var player = fake.requests.firstWhere(
      (r) => r.options.uri.path == "/youtubei/v1/player",
    );
    var body = jsonDecode(player.body);
    expect(body["context"]["client"]["clientName"], "ANDROID_VR");
    expect(body["videoId"], _videoId);
    expectNoLogin();
  });

  test('logged in: playback requests are the same as a guest\'s and carry '
      'no cookie or token', () async {
    var guest = YouTubeSite();
    var guestQualities = await guest.getPlayQualites(detail: _detail());
    var guestShape = shape();
    fake.requests.clear();

    var site = YouTubeSite()..credentials = _loggedIn();
    var qualities = await site.getPlayQualites(detail: _detail());
    expect(
      qualities.map((e) => (e.quality, e.data)),
      guestQualities.map((e) => (e.quality, e.data)),
    );
    expect(shape(), guestShape);
    expectNoLogin();
  });

  test('logged in: the player address and its headers carry no login; '
      'the log says what was asked and served', () async {
    var site = YouTubeSite()..credentials = _loggedIn();
    var detail = _detail();
    var qualities = await site.getPlayQualites(detail: detail);
    var play = await site.getPlayUrls(detail: detail, quality: qualities[1]);
    expect(play.urls, hasLength(1));
    expect(
      play.urls.single,
      anyOf(
        startsWith("http://127.0.0.1:"),
        startsWith("https://manifest.googlevideo.com/"),
      ),
    );
    expect(play.headers!.keys.toList(), ["user-agent"]);
    expect(play.headers!["user-agent"], YouTubeInnertube.kVrUserAgent);
    expect(play.servedQuality, isNull);
    for (var secret in _secrets) {
      expect(play.urls.single, isNot(contains(secret)));
    }
    expect(
      logs.where((e) => e.startsWith("YouTube 取流：")),
      contains(allOf(contains("请求 720p60"), contains("给的是 720p60"),
          contains("已登录，播放不带登录"))),
    );
    expectNoLogin();
  });

  test('guest log does not mention a login', () async {
    var site = YouTubeSite();
    var detail = _detail();
    var qualities = await site.getPlayQualites(detail: detail);
    await site.getPlayUrls(detail: detail, quality: qualities.first);
    var line = logs.firstWhere((e) => e.startsWith("YouTube 取流："));
    expect(line, contains("给的是 1080p60"));
    expect(line, isNot(contains("登录")));
  });

  test('members-only answer without video details: YouTube\'s reason is '
      'shown, not "not live", and still no login is sent', () async {
    const reason = "Join this channel to get access to members-only content.";
    fake.routes["www.youtube.com/youtubei/v1/player"] = (
      200,
      jsonEncode({
        "playabilityStatus": {"status": "LOGIN_REQUIRED", "reason": reason},
      }),
    );
    var site = YouTubeSite()..credentials = _loggedIn();
    // 登录了的用户另外被告知播放不用登录（不然会以为登录失效）
    await expectLater(
      site.getPlayQualites(detail: _detail()),
      throwsA(
        isA<CoreError>().having(
          (e) => e.message,
          "message",
          allOf(contains(reason), contains("YouTube 始终按游客播放")),
        ),
      ),
    );
    // 没登录时只有 YouTube 的原因
    await expectLater(
      YouTubeSite().getPlayQualites(detail: _detail()),
      throwsA(
        isA<CoreError>().having(
          (e) => e.message,
          "message",
          allOf(contains(reason), isNot(contains("登录账号"))),
        ),
      ),
    );
    // 下面再看登录了的一次发了什么
    fake.requests.clear();
    await expectLater(
      site.getPlayQualites(detail: _detail()),
      throwsA(isA<CoreError>()),
    );
    // ANDROID_VR 遇到 LOGIN_REQUIRED 换访客标识重试一次，两次都是游客
    expect(
      fake.requests.where((r) => r.options.uri.path == "/youtubei/v1/player"),
      hasLength(2),
    );
    expect(
      logs,
      contains(allOf(contains("LOGIN_REQUIRED"), contains("已登录，播放不带登录"))),
    );
    expectNoLogin();
  });

  // 播放本来就不带登录：关了“播放时使用登录账号”，请求、清晰度、地址都不变，
  // 只有日志写开关关闭
  group('play login switch off', () {
    tearDown(() => PlayLogin.enabled = true);

    test('same requests, qualities and address as with the switch on',
        () async {
      var detail = _detail();
      var on = YouTubeSite()..credentials = _loggedIn();
      var onQualities = await on.getPlayQualites(detail: detail);
      var onPlay = await on.getPlayUrls(
        detail: detail,
        quality: onQualities[1],
      );
      var onShape = shape();
      fake.requests.clear();

      PlayLogin.enabled = false;
      var off = YouTubeSite()..credentials = _loggedIn();
      var offQualities = await off.getPlayQualites(detail: detail);
      var offPlay = await off.getPlayUrls(
        detail: detail,
        quality: offQualities[1],
      );
      expect(
        offQualities.map((e) => (e.quality, e.data)),
        onQualities.map((e) => (e.quality, e.data)),
      );
      expect(shape(), onShape);
      expect(offPlay.headers, onPlay.headers);
      expect(offPlay.servedQuality, isNull);
      expect(offPlay.servedNote, isNull);
      // 同一个视频、同一路码流：本机中转的地址也一样
      expect(offPlay.urls, onPlay.urls);
      expectNoLogin();
      var line = logs.lastWhere((e) => e.startsWith("YouTube 取流："));
      expect(line, contains("开关关闭"));
      expect(line, isNot(contains("播放不带登录")));
    });

    test('a gated answer: the same error, the log says the switch is off',
        () async {
      fake.routes["www.youtube.com/youtubei/v1/player"] = (
        200,
        jsonEncode({
          "playabilityStatus": {"status": "LOGIN_REQUIRED", "reason": "x"},
        }),
      );
      PlayLogin.enabled = false;
      var site = YouTubeSite()..credentials = _loggedIn();
      await expectLater(
        site.getPlayQualites(detail: _detail()),
        throwsA(
          isA<CoreError>().having((e) => e.message, "message", contains("x")),
        ),
      );
      expect(
        logs,
        contains(allOf(contains("LOGIN_REQUIRED"), contains("开关关闭"))),
      );
      expectNoLogin();
    });
  });

  test('an ended live (no address, not live, no gate) still says not live',
      () async {
    fake.routes["www.youtube.com/youtubei/v1/player"] = (
      200,
      jsonEncode({
        "playabilityStatus": {"status": "OK"},
        "videoDetails": {"videoId": _videoId, "isLive": false},
      }),
    );
    await expectLater(
      YouTubeSite().getPlayQualites(detail: _detail()),
      throwsA(
        isA<CoreError>().having((e) => e.message, "message", "主播现在没在直播"),
      ),
    );
  });
}
