// YouTube 本机中转换地址时，所选的一路没有了、改放最接近的一路：经
// YouTubeSite.relayServed 告诉 App 实际播放的是哪一档；那一路回来时再说一次。
//
// 全部离线：InnerTube 和主播放列表由假的 HttpClient 适配器回答，码流播放列表
// 和分段由本机 127.0.0.1 的测试服务器提供。
//   dart test test/youtube_relay_served_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:test/test.dart';

class _FakeAdapter implements HttpClientAdapter {
  /// 主机 + 路径 → 响应体
  final routes = <String, String>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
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

void main() {
  late io.HttpServer server;
  late String base;
  late _FakeAdapter fake;
  late HttpClientAdapter original;

  /// 下一次请求这些码流播放列表时回 403（地址过期），之后照常
  var failOnce = <String>{};

  setUpAll(() async {
    server = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
    base = "http://127.0.0.1:${server.port}";
    server.listen((req) async {
      var path = req.uri.path;
      if (failOnce.remove(path)) {
        req.response.statusCode = 403;
      } else if (path.endsWith(".m3u8")) {
        var name = path.split("/").last.split(".").first;
        req.response.write(
          "#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:100\n"
          "#EXTINF:5.0,\n$base/s/$name/sq/100/a.ts\n"
          "#EXTINF:5.0,\n$base/s/$name/sq/101/a.ts\n",
        );
      } else {
        req.response.add([0x47, 0, 0, 0]);
      }
      await req.response.close();
    });
  });

  tearDownAll(() => server.close(force: true));

  String master({bool with1080 = true}) =>
      "#EXTM3U\n"
      "${with1080 ? "#EXT-X-STREAM-INF:BANDWIDTH=5552610,"
                "CODECS=\"mp4a.40.2,avc1.4D402A\",RESOLUTION=1920x1080,"
                "FRAME-RATE=60\n$base/v/1080.m3u8\n" : ""}"
      "#EXT-X-STREAM-INF:BANDWIDTH=2922155,CODECS=\"mp4a.40.2,avc1.4D4020\","
      "RESOLUTION=1280x720,FRAME-RATE=60\n$base/v/720.m3u8\n";

  setUp(() {
    failOnce.clear();
    fake = _FakeAdapter()
      ..routes["www.youtube.com/youtubei/v1/visitor_id"] = jsonEncode({
        "responseContext": {"visitorData": "CgtGQUtFVklTSVRPUg%3D%3D"},
      })
      ..routes["www.youtube.com/youtubei/v1/player"] = jsonEncode({
        "playabilityStatus": {"status": "OK"},
        "streamingData": {
          "hlsManifestUrl": "https://manifest.googlevideo.com$_manifestPath",
        },
        "videoDetails": {"videoId": _videoId, "isLive": true},
      })
      ..routes["manifest.googlevideo.com$_manifestPath"] = master();
    original = HttpClient.instance.dio.httpClientAdapter;
    HttpClient.instance.dio.httpClientAdapter = fake;
  });

  tearDown(() {
    HttpClient.instance.dio.httpClientAdapter = original;
  });

  /// 播放器来读一次中转的播放列表
  Future<int> playerReads(String relay) async {
    var client = io.HttpClient();
    try {
      var request = await client.getUrl(Uri.parse(relay));
      var response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    } finally {
      client.close(force: true);
    }
  }

  test('the chosen variant vanishes and comes back: both reported', () async {
    var site = YouTubeSite();
    var events = <YouTubeRelayServed>[];
    var sub = YouTubeSite.relayServed.listen(events.add);
    addTearDown(sub.cancel);

    var qualities = await site.getPlayQualites(detail: _detail());
    expect(qualities.map((e) => e.quality), ['1080p60', '720p60']);
    var play = await site.getPlayUrls(
      detail: _detail(),
      quality: qualities.first,
    );
    var relay = play.urls.single;
    expect(relay, startsWith("http://127.0.0.1:"));
    expect(play.servedQuality, isNull);

    // 播放中主播把分辨率降到 720p：旧地址 403，中转换地址，只剩 720p60
    fake.routes["manifest.googlevideo.com$_manifestPath"] = master(
      with1080: false,
    );
    failOnce.add("/v/1080.m3u8");
    expect(await playerReads(relay), 200);
    await pumpEventQueue();
    expect(events, hasLength(1));
    expect(events.single.url, relay);
    expect(events.single.asked, '1080p60');
    expect(events.single.servedQuality, '720p60');
    expect(events.single.servedNote, '所选清晰度现已不可用，已改为最接近的一档');

    // 再换一次地址、还是 720p60：不再重复说
    failOnce.add("/v/720.m3u8");
    expect(await playerReads(relay), 200);
    await pumpEventQueue();
    expect(events, hasLength(1));

    // 1080p 回来了：中转放回所选的一路，说一声“又是所选那一档”
    fake.routes["manifest.googlevideo.com$_manifestPath"] = master();
    failOnce.add("/v/720.m3u8");
    expect(await playerReads(relay), 200);
    await pumpEventQueue();
    expect(events, hasLength(2));
    expect(events.last.url, relay);
    expect(events.last.servedQuality, isNull);
    expect(events.last.servedNote, isNull);
  });

  test('address renewed, same variant: nothing reported', () async {
    var site = YouTubeSite();
    var events = <YouTubeRelayServed>[];
    var sub = YouTubeSite.relayServed.listen(events.add);
    addTearDown(sub.cancel);

    var qualities = await site.getPlayQualites(detail: _detail());
    var play = await site.getPlayUrls(
      detail: _detail(),
      quality: qualities.last,
    );
    failOnce.add("/v/720.m3u8");
    expect(await playerReads(play.urls.single), 200);
    await pumpEventQueue();
    expect(events, isEmpty);
  });
}
