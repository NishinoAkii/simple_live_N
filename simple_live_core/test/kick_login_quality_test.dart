// Kick 观看不按登录给清晰度：网页播放器只在前端把游客限制在 1080p 以下
// （GuestHdTrial、abr_auto_hd_disabled），游客拿到的 IVS 主播放列表里就有源画。
// 这里证明：登录令牌不随频道接口、主播放列表和交给播放器的地址发出去，
// 没登录和登录时清晰度列表一样（含 1080p60 源画）。不联网：频道接口用假的
// KickHttp，主播放列表由本机 127.0.0.1 提供。
//   dart test test/kick_login_quality_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

const _token = "test-session-token";

String _master(String base) =>
    '''#EXTM3U
#EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="chunked",NAME="1080p60",AUTOSELECT=YES,DEFAULT=YES
#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080,CODECS="avc1.64002A,mp4a.40.2",VIDEO="chunked",FRAME-RATE=60.000
$base/chunked.m3u8
#EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="720p60",NAME="720p60",AUTOSELECT=YES,DEFAULT=YES
#EXT-X-STREAM-INF:BANDWIDTH=3422999,RESOLUTION=1280x720,CODECS="avc1.4D401F,mp4a.40.2",VIDEO="720p60",FRAME-RATE=60.000
$base/720p60.m3u8
#EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="480p30",NAME="480p",AUTOSELECT=YES,DEFAULT=YES
#EXT-X-STREAM-INF:BANDWIDTH=1427999,RESOLUTION=852x480,CODECS="avc1.4D401F,mp4a.40.2",VIDEO="480p30",FRAME-RATE=30.000
$base/480p30.m3u8
''';

void main() {
  late HttpServer server;
  late String base;
  var masterHeaders = <Map<String, String>>[];
  var kickCalls = <(Uri, Map<String, String>)>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = "http://127.0.0.1:${server.port}";
    server.listen((req) async {
      var headers = <String, String>{};
      req.headers.forEach((k, v) => headers[k] = v.join(","));
      masterHeaders.add(headers);
      req.response.headers.contentType = ContentType(
        "application",
        "vnd.apple.mpegurl",
      );
      req.response.write(_master(base));
      await req.response.close();
    });
  });

  tearDownAll(() async {
    KickHttp.request = null;
    await server.close(force: true);
  });

  setUp(() {
    masterHeaders.clear();
    kickCalls.clear();
    KickHttp.request = (method, url, headers, body) async {
      kickCalls.add((url, headers));
      return KickHttpResponse(
        200,
        json.encode({
          "slug": "someone",
          "id": 1,
          "user_id": 2,
          "user": {"username": "someone"},
          "chatroom": {"id": 3},
          "livestream": {"id": 4, "is_live": true, "viewer_count": 5},
          "playback_url": "$base/master.m3u8?token=public-ivs-token",
        }),
      );
    };
  });

  Future<(List<LivePlayQuality>, LivePlayUrl)> watch(KickSite site) async {
    var detail = await site.getRoomDetail(roomId: "someone");
    var qualities = await site.getPlayQualites(detail: detail);
    var url = await site.getPlayUrls(detail: detail, quality: qualities.first);
    return (qualities, url);
  }

  void expectNoLogin(LivePlayUrl url) {
    for (var (uri, headers) in kickCalls) {
      expect(uri.host, "kick.com");
      var text = headers.toString().toLowerCase();
      expect(text, isNot(contains("authorization")));
      expect(text, isNot(contains("cookie")));
      expect(text, isNot(contains(_token)));
    }
    expect(masterHeaders, isNotEmpty);
    for (var h in masterHeaders) {
      expect(h.containsKey("authorization"), isFalse);
      expect(h.containsKey("cookie"), isFalse);
      expect(h.toString(), isNot(contains(_token)));
    }
    expect(url.headers.toString(), isNot(contains(_token)));
    for (var u in url.urls) {
      expect(u, isNot(contains(_token)));
    }
  }

  test("没登录：游客拿到全部清晰度，含 1080p60 源画", () async {
    var (qualities, url) = await watch(KickSite());
    expect(qualities.map((e) => e.data), ["chunked", "720p60", "480p30"]);
    expect(qualities.first.quality, contains("1080p60"));
    expect(url.urls, ["$base/chunked.m3u8"]);
    expect(url.servedQuality, isNull);
    expectNoLogin(url);
  });

  test("登录后：清晰度相同，令牌不发给频道接口、IVS 和播放器", () async {
    var site = KickSite()
      ..token = _token
      ..userName = "viewer";
    var (qualities, url) = await watch(site);
    expect(qualities.map((e) => e.data), ["chunked", "720p60", "480p30"]);
    expect(url.urls, ["$base/chunked.m3u8"]);
    expectNoLogin(url);
    // 播放地址只发给 Kick 和本机的 IVS 替身，没有别的主机
    expect(
      kickCalls.map((e) => e.$1.host).toSet(),
      {"kick.com"},
    );
  });

  // 取流本来就不带登录：关了“播放时使用登录账号”，什么都不变
  group("播放时使用登录账号关闭", () {
    tearDown(() => PlayLogin.enabled = true);

    test("请求、清晰度、地址和开着时相同", () async {
      var site = KickSite()
        ..token = _token
        ..userName = "viewer";
      var (onQualities, onUrl) = await watch(site);
      var onCalls = [for (var (u, h) in kickCalls) "$u $h"];
      var onMaster = [for (var h in masterHeaders) h.toString()];
      kickCalls.clear();
      masterHeaders.clear();

      PlayLogin.enabled = false;
      var (qualities, url) = await watch(site);
      expect(
        qualities.map((e) => (e.quality, e.data)),
        onQualities.map((e) => (e.quality, e.data)),
      );
      expect(url.urls, onUrl.urls);
      expect(url.headers, onUrl.headers);
      expect(url.servedQuality, isNull);
      expect([for (var (u, h) in kickCalls) "$u $h"], onCalls);
      expect([for (var h in masterHeaders) h.toString()], onMaster);
      expectNoLogin(url);
    });
  });
}
