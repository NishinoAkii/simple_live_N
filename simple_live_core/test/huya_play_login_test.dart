import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_req.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_resp.dart';
import 'package:tars_dart/tars/tup/const.dart';
import 'package:tars_dart/tars/tup/tars_uni_packet.dart';
import 'package:test/test.dart';

// 虎牙取播放地址时带不带登录，以及“播放时使用登录账号”开关（PlayLogin.enabled，
// 改过的测试在 tearDown 里改回 true）。
//
// 全部离线：wup 请求换成假的，只检查发出去的令牌请求（发到哪、tId 里有什么）
// 和拼出来的地址。令牌是照接口格式编的，Cookie 是编的，不是任何人的

/// 一次令牌请求：发到的地址、请求头、请求体、连接和等回复的时限，
/// 以及请求里的 GetCdnTokenExReq
typedef TokenCall = ({
  Uri uri,
  Map<String, dynamic> headers,
  List<int> body,
  Duration? connectTimeout,
  Duration? receiveTimeout,
  GetCdnTokenExReq req,
});

/// 假的 wup 入口：记下 getCdnTokenInfoEx 请求，返回 [token]
class FakeTokenWup implements HttpClientAdapter {
  final List<TokenCall> calls;
  final String token;

  /// 为 true 时当作网络不通
  final bool offline;

  /// 为 true 时一直不回
  final bool hang;

  /// 不为空时请求抛出它
  final Object? error;

  /// 每次请求时先调用
  final void Function()? onFetch;

  FakeTokenWup(
    this.calls, {
    String? token,
    this.offline = false,
    this.hang = false,
    this.error,
    this.onFetch,
  }) : token = token ?? _token;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var bytes = requestStream == null
        ? <int>[]
        : await requestStream.expand((e) => e).toList();
    var request = TarsUniPacket()..decode(Uint8List.fromList(bytes));
    expect(request.funcName, "getCdnTokenInfoEx");
    calls.add((
      uri: options.uri,
      headers: Map.of(options.headers),
      body: bytes,
      connectTimeout: options.connectTimeout,
      receiveTimeout: options.receiveTimeout,
      req: request.get<GetCdnTokenExReq>("tReq", GetCdnTokenExReq()),
    ));
    onFetch?.call();
    if (offline) {
      throw StateError("offline");
    }
    if (error != null) {
      throw error!;
    }
    if (hang) {
      return Completer<ResponseBody>().future;
    }
    var response = TarsUniPacket()
      ..setTarsVersion(Const.PACKET_TYPE_TUP3)
      ..setTarsPacketType(Const.PACKET_TYPE_TARSNORMAL)
      ..servantName = request.servantName
      ..funcName = request.funcName
      ..put("tRsp", GetCdnTokenExResp()..sFlvToken = token);
    return ResponseBody.fromBytes(response.encode(), 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 编的登录 Cookie
const String _cookie = "guid=fake-guid; yyuid=1001; udb_passport=fake-pass; "
    "udb_biztoken=fake-biz; nickname=%E8%A7%82%E4%BC%97";

/// 编的令牌：和接口给的格式一样（fm 是 base64 的签名前缀模板）
final String _token = "wsSecret=0&wsTime=6b0f8e7a&fm="
    "${Uri.encodeComponent(base64.encode(utf8.encode("abc_\$0_\$1_\$2_\$3")))}"
    "&ctype=huya_pc_exe&t=100&fs=bgct";

HuyaLineModel _line(String cdn, String stream) => HuyaLineModel(
  line: "http://$cdn.flv.huya.com/src",
  lineType: HuyaLineType.flv,
  flvAntiCode: "",
  hlsAntiCode: "",
  streamName: stream,
  cdnType: cdn.toUpperCase(),
  presenterUid: 42,
);

LiveRoomDetail _detail() => LiveRoomDetail(
  roomId: "1",
  title: "",
  cover: "",
  userName: "",
  userAvatar: "",
  online: 0,
  status: true,
  url: "",
  data: HuyaUrlDataModel(
    url: "",
    uid: "0",
    lines: [_line("al", "stream-a"), _line("tx", "stream-a")],
    bitRates: [
      HuyaBitRateModel(name: "蓝光8M", bitRate: 0),
      HuyaBitRateModel(name: "超清", bitRate: 2000),
    ],
  ),
);

void main() {
  late List<TokenCall> anonCalls;
  late List<TokenCall> loginCalls;
  late List<String> logs;
  late HuyaSite site;

  /// 把两个 wup 入口换成假的；[loginToken]、[loginOffline]、[loginHang]、
  /// [loginError]、[onLogin] 设定带登录那一路，[anonToken]、[anonOffline]
  /// 设定游客那一路
  void fake({
    String? loginToken,
    bool loginOffline = false,
    bool loginHang = false,
    Object? loginError,
    void Function()? onLogin,
    String? anonToken,
    bool anonOffline = false,
  }) {
    site.tupClient.dio.httpClientAdapter = FakeTokenWup(
      anonCalls,
      token: anonToken,
      offline: anonOffline,
    );
    site.tupLoginClient.dio.httpClientAdapter = FakeTokenWup(
      loginCalls,
      token: loginToken,
      offline: loginOffline,
      hang: loginHang,
      error: loginError,
      onFetch: onLogin,
    );
  }

  setUp(() {
    anonCalls = [];
    loginCalls = [];
    logs = [];
    site = HuyaSite();
    CoreLog.onPrintLog = (Level level, String message) => logs.add(message);
  });

  tearDown(() {
    CoreLog.onPrintLog = null;
    PlayLogin.enabled = true;
  });

  Future<LivePlayUrl> play(int index) async {
    var detail = _detail();
    var qualities = await site.getPlayQualites(detail: detail);
    return site.getPlayUrls(detail: detail, quality: qualities[index]);
  }

  test('没登录：令牌请求和以前一样，只走原来的入口，不带登录信息', () async {
    fake();
    var result = await play(1);
    expect(loginCalls, isEmpty);
    expect(anonCalls, hasLength(2));
    for (var call in anonCalls) {
      expect(call.uri.toString(), "http://wup.huya.com");
      expect(call.req.sStreamName, "stream-a");
      expect(call.req.tId.lUid, 0);
      expect(call.req.tId.sGuid, "");
      expect(call.req.tId.sCookie, "");
      expect(call.req.tId.sHuYaUA, "pc_exe&7060000&official");
    }
    expect(result.urls, hasLength(2));
    for (var url in result.urls) {
      expect(url, startsWith("http://"));
      expect(url, contains("/stream-a.flv?"));
      expect(url, contains("&codec=264&ratio=2000"));
      expect(url, contains("ctype=huya_pc_exe"));
    }
    expect(result.headers, {"user-agent": HuyaSite.HYSDK_UA});
    expect(logs.last, "虎牙取流：请求码率档 2000，游客");
  });

  test('登录了：令牌请求带 uid、设备号和 Cookie，走 https，地址里没有登录信息',
      () async {
    site.cookie = _cookie;
    fake();
    var result = await play(0);
    // 另加的一条游客令牌线路，见“带登录取令牌的保底”
    expect(anonCalls, hasLength(1));
    expect(result.urls, hasLength(3));
    expect(loginCalls, hasLength(2));
    for (var call in loginCalls) {
      expect(call.uri.scheme, "https");
      expect(call.uri.host, "wup.huya.com");
      expect(call.req.tId.lUid, 1001);
      expect(call.req.tId.sGuid, "fake-guid");
      expect(call.req.tId.sCookie, _cookie);
      expect(call.req.tId.sHuYaUA, "pc_exe&7060000&official");
    }
    for (var url in result.urls) {
      // 原画（码率 0）不加 ratio
      expect(url, isNot(contains("ratio=")));
      expect(url, isNot(contains("fake")));
      // 签名里的 uid 仍是主播的，不是登录账号的
      var query = Uri.parse(url).queryParameters;
      expect(query.containsKey("uid"), isFalse);
      expect(query["u"], "${site.rotl64(42)}");
    }
    // 播放器请求流时不带 Cookie
    expect(result.headers, {"user-agent": HuyaSite.HYSDK_UA});
    expect(
      logs.last,
      "虎牙取流：请求码率档 原画，带登录取令牌 2/2 条线路，另加 1 条游客令牌线路",
    );
    for (var line in logs) {
      expect(line, isNot(contains("fake")));
    }
  });

  test('带登录取令牌出错：照游客再取，其余线路不再试登录', () async {
    site.cookie = _cookie;
    fake(loginOffline: true);
    var result = await play(1);
    expect(loginCalls, hasLength(1));
    expect(anonCalls, hasLength(2));
    for (var call in anonCalls) {
      expect(call.uri.toString(), "http://wup.huya.com");
      expect(call.req.tId.lUid, 0);
      expect(call.req.tId.sCookie, "");
    }
    expect(result.urls, hasLength(2));
    expect(logs, contains(startsWith("虎牙：带登录取令牌没成功，照游客再取一次")));
    expect(logs.last, "虎牙取流：请求码率档 2000，带登录取令牌 0/2 条线路");
    for (var line in logs) {
      expect(line, isNot(contains("fake")));
    }
  });

  test('带登录取到的令牌为空：照游客再取', () async {
    site.cookie = _cookie;
    fake(loginToken: "");
    var result = await play(1);
    expect(loginCalls, hasLength(1));
    expect(anonCalls, hasLength(2));
    expect(result.urls.every((e) => e.contains("wsSecret=")), isTrue);
    expect(logs, contains("虎牙：带登录取令牌返回为空，照游客再取一次"));
  });

  test('Cookie 里没有 yyuid 不算登录：照游客取', () async {
    site.cookie = "guid=fake-guid; __yamid_new=x";
    fake();
    await play(1);
    expect(loginCalls, isEmpty);
    expect(anonCalls, hasLength(2));
    expect(anonCalls.first.req.tId.sCookie, "");
  });

  test('画中画的 HLS 地址同样带登录取令牌，地址里没有登录信息', () async {
    site.cookie = _cookie;
    fake();
    var detail = _detail();
    var qualities = await site.getPlayQualites(detail: detail);
    var result = await site.getAvPlayerUrls(
      detail: detail,
      quality: qualities[1],
    );
    expect(loginCalls, hasLength(2));
    // 另加的一条游客令牌线路
    expect(anonCalls, hasLength(1));
    expect(result!.urls, hasLength(3));
    for (var url in result.urls) {
      expect(Uri.parse(url).host, endsWith(".hls.huya.com"));
      expect(url, isNot(contains("fake")));
    }
  });

  test('令牌请求的用户信息', () {
    expect(site.cdnTokenUserId(withLogin: true).lUid, 0);
    site.cookie = _cookie;
    var anon = site.cdnTokenUserId(withLogin: false);
    expect([anon.lUid, anon.sGuid, anon.sCookie], [0, "", ""]);
    var login = site.cdnTokenUserId(withLogin: true);
    expect([login.lUid, login.sGuid, login.sCookie], [
      1001,
      "fake-guid",
      _cookie,
    ]);
    expect(login.sHuYaUA, "pc_exe&7060000&official");
  });

  test('单独取令牌：登录了带登录取，出错照游客取', () async {
    site.cookie = _cookie;
    fake(loginOffline: true);
    expect(await site.getCndTokenInfoEx("stream-a"), _token);
    expect(loginCalls, hasLength(1));
    expect(anonCalls.single.req.tId.sCookie, "");
  });

  test('带登录取令牌一直不回：超时后照游客取，播放不卡住', () async {
    site.cookie = _cookie;
    site.loginTokenTimeout = const Duration(milliseconds: 50);
    fake(loginHang: true);
    var result = await play(1);
    expect(loginCalls, hasLength(1));
    expect(anonCalls, hasLength(2));
    expect(anonCalls.every((e) => e.req.tId.sCookie.isEmpty), isTrue);
    expect(result.urls, hasLength(2));
    expect(
      logs,
      contains("虎牙：带登录取令牌没成功，照游客再取一次（TimeoutException）"),
    );
    expect(logs.last, "虎牙取流：请求码率档 2000，带登录取令牌 0/2 条线路");
  }, timeout: const Timeout(Duration(seconds: 10)));

  group('播放时使用登录账号（PlayLogin.enabled）', () {
    test('关着：登录了也照游客取令牌，请求和没登录时一样', () async {
      fake();
      await play(1);
      var guest = List.of(anonCalls);
      anonCalls.clear();

      site.cookie = _cookie;
      PlayLogin.enabled = false;
      var result = await play(1);
      expect(loginCalls, isEmpty);
      expect(anonCalls, hasLength(guest.length));
      for (var i = 0; i < guest.length; i++) {
        expect(anonCalls[i].uri, guest[i].uri);
        expect(anonCalls[i].headers, guest[i].headers);
        expect(anonCalls[i].body, guest[i].body);
      }
      expect(anonCalls.first.uri.toString(), "http://wup.huya.com");
      expect(anonCalls.first.req.tId.lUid, 0);
      expect(anonCalls.first.req.tId.sCookie, "");
      expect(result.urls, hasLength(2));
      expect(result.headers, {"user-agent": HuyaSite.HYSDK_UA});
      // 游客也能取到列出的全部档，不给说明
      expect(result.servedQuality, isNull);
      expect(result.servedNote, isNull);
      expect(logs.last, "虎牙取流：请求码率档 2000，开关关闭，照游客取令牌");
      for (var line in logs) {
        expect(line, isNot(contains("fake")));
      }
    });

    test('关着：画中画和单独取令牌也照游客取', () async {
      site.cookie = _cookie;
      PlayLogin.enabled = false;
      fake();
      var detail = _detail();
      var qualities = await site.getPlayQualites(detail: detail);
      var pip = await site.getAvPlayerUrls(
        detail: detail,
        quality: qualities[0],
      );
      expect(pip!.urls, hasLength(2));
      expect(await site.getCndTokenInfoEx("stream-a"), _token);
      expect(loginCalls, isEmpty);
      expect(anonCalls, hasLength(3));
      for (var call in anonCalls) {
        expect(call.uri.toString(), "http://wup.huya.com");
        expect(call.req.tId.lUid, 0);
        expect(call.req.tId.sGuid, "");
        expect(call.req.tId.sCookie, "");
      }
      var tid = site.cdnTokenUserId(withLogin: true);
      expect([tid.lUid, tid.sGuid, tid.sCookie], [0, "", ""]);
    });

    test('关着：登录照旧保留，只是取令牌不带', () {
      site.cookie = _cookie;
      PlayLogin.enabled = false;
      expect(site.loginUid, 1001);
      expect(site.cookie, _cookie);
      var tid = site.cdnTokenUserId(withLogin: true);
      expect([tid.lUid, tid.sGuid, tid.sCookie], [0, "", ""]);
      PlayLogin.enabled = true;
      tid = site.cdnTokenUserId(withLogin: true);
      expect([tid.lUid, tid.sGuid, tid.sCookie], [1001, "fake-guid", _cookie]);
    });

    test('登录 Cookie 的读取：uid、设备号、昵称', () {
      expect(huyaCookieUid(_cookie), 1001);
      expect(huyaCookieValue(_cookie, "guid"), "fake-guid");
      expect(huyaCookieName(_cookie), "观众");
      expect(huyaCookieName("yyuid=1; username=newhy_1"), "newhy_1");
      expect(huyaCookieName("yyuid=1; nickname=%E0%A4"), "%E0%A4");
      expect(huyaCookieName("yyuid=1"), "");
      expect(huyaCookieUid("guid=abc; __yamid_new=x"), 0);
      expect(huyaCookieUid("yyuid=abc"), 0);
      expect(huyaCookieUid(""), 0);
    });

    test('关了再开：又带登录取令牌', () async {
      site.cookie = _cookie;
      fake();
      PlayLogin.enabled = false;
      await play(1);
      expect(loginCalls, isEmpty);
      PlayLogin.enabled = true;
      await play(1);
      expect(loginCalls, hasLength(2));
      expect(loginCalls.every((e) => e.req.tId.lUid == 1001), isTrue);
      expect(
        logs.last,
        "虎牙取流：请求码率档 2000，带登录取令牌 2/2 条线路，另加 1 条游客令牌线路",
      );
    });

    test('直播间页面本来就不带登录：开关开着、关着发出的请求一样', () async {
      var page = FakeRoomPage();
      var dio = HttpClient.instance.dio;
      var saved = dio.httpClientAdapter;
      dio.httpClientAdapter = page;
      addTearDown(() => dio.httpClientAdapter = saved);
      var savedLog = CoreLog.requestLogType;
      CoreLog.requestLogType = RequestLogType.all;
      addTearDown(() => CoreLog.requestLogType = savedLog);

      site.cookie = _cookie;
      var on = await site.getRoomDetail(roomId: "1");
      PlayLogin.enabled = false;
      var off = await site.getRoomDetail(roomId: "1");
      expect(page.requests, hasLength(2));
      for (var request in page.requests) {
        expect(request.uri.toString(), "https://m.huya.com/1");
        expect(
          request.headers.keys.map((e) => e.toLowerCase()),
          isNot(contains("cookie")),
        );
      }
      expect(page.requests[1].headers, page.requests[0].headers);
      // 清晰度列表也不分登录
      Future<List<String>> names(LiveRoomDetail detail) async => [
        for (var q in await site.getPlayQualites(detail: detail)) q.quality,
      ];
      expect(await names(on), ["原画", "超清"]);
      expect(await names(off), await names(on));
      for (var line in logs) {
        expect(line, isNot(contains("fake")));
      }
    });

    test('取令牌时关掉开关：日志照实际发出去的请求写', () async {
      site.cookie = _cookie;
      // 第一条线路带登录的请求发出后关掉开关
      fake(onLogin: () => PlayLogin.enabled = false);
      var result = await play(1);
      expect(loginCalls, hasLength(1));
      // 第二条线路照游客取，也不另加游客线路
      expect(anonCalls, hasLength(1));
      expect(anonCalls.single.req.tId.sCookie, "");
      expect(result.urls, hasLength(2));
      expect(logs.last, "虎牙取流：请求码率档 2000，带登录取令牌 1/2 条线路");
    });
  });

  group('带登录取令牌的保底', () {
    /// 游客令牌：wsTime 和带登录的不同，好分出地址用的是哪个
    final guestToken = _token.replaceFirst("6b0f8e7a", "6b0f8e7b");

    String wsTime(String url) => Uri.parse(url).queryParameters["wsTime"]!;

    test('全部线路带登录取到令牌：另加一条游客令牌的线路', () async {
      site.cookie = _cookie;
      fake(anonToken: guestToken);
      var result = await play(1);
      expect(loginCalls, hasLength(2));
      expect(anonCalls, hasLength(1));
      var guest = anonCalls.single;
      expect(guest.uri.toString(), "http://wup.huya.com");
      expect(guest.req.sStreamName, "stream-a");
      expect([guest.req.tId.lUid, guest.req.tId.sGuid, guest.req.tId.sCookie],
          [0, "", ""]);
      expect(result.urls, hasLength(3));
      expect(result.urls.take(2).map(wsTime), ["6b0f8e7a", "6b0f8e7a"]);
      // 另加的是第一条线路，用游客令牌
      expect(result.urls.last, startsWith("http://al.flv.huya.com/src/"));
      expect(result.urls.last, contains("&codec=264&ratio=2000"));
      expect(wsTime(result.urls.last), "6b0f8e7b");
      expect(result.urls.last, isNot(contains("fake")));
      expect(
        logs.last,
        "虎牙取流：请求码率档 2000，带登录取令牌 2/2 条线路，另加 1 条游客令牌线路",
      );
    });

    test('另加的游客令牌取不到：照常返回带登录的线路', () async {
      site.cookie = _cookie;
      fake(anonOffline: true);
      var result = await play(1);
      expect(loginCalls, hasLength(2));
      expect(anonCalls, hasLength(1));
      expect(result.urls, hasLength(2));
      expect(logs.last, "虎牙取流：请求码率档 2000，带登录取令牌 2/2 条线路");
    });

    test('没登录、开关关着、带登录没取到：不另加线路', () async {
      fake();
      expect((await play(1)).urls, hasLength(2));
      site.cookie = _cookie;
      PlayLogin.enabled = false;
      expect((await play(1)).urls, hasLength(2));
      PlayLogin.enabled = true;
      fake(loginOffline: true);
      expect((await play(1)).urls, hasLength(2));
    });

    test('带登录的请求有连接和等回复的时限，游客的请求照旧', () async {
      site.cookie = _cookie;
      site.loginTokenTimeout = const Duration(seconds: 3);
      fake();
      await play(1);
      for (var call in loginCalls) {
        expect(call.connectTimeout, const Duration(seconds: 3));
        expect(call.receiveTimeout, const Duration(seconds: 3));
      }
      expect(anonCalls.single.connectTimeout, const Duration(seconds: 60000));
      expect(anonCalls.single.receiveTimeout, isNull);
    });

    test('带登录取令牌超时：之后一段时间内直接照游客取', () async {
      site.cookie = _cookie;
      site.loginTokenTimeout = const Duration(milliseconds: 50);
      fake(loginHang: true);
      await play(1);
      expect(loginCalls, hasLength(1));
      anonCalls.clear();
      var started = DateTime.now();
      var result = await play(1);
      expect(DateTime.now().difference(started).inMilliseconds, lessThan(50));
      expect(loginCalls, hasLength(1));
      expect(anonCalls, hasLength(2));
      expect(anonCalls.every((e) => e.req.tId.sCookie.isEmpty), isTrue);
      expect(result.urls, hasLength(2));
      expect(
        logs.last,
        "虎牙取流：请求码率档 2000，带登录取令牌暂停（上次连不上），照游客取",
      );
      expect(await site.getCndTokenInfoEx("stream-a"), _token);
      expect(loginCalls, hasLength(1));
    }, timeout: const Timeout(Duration(seconds: 10)));

    test('连不上也暂停；其他错误下次照样先带登录取', () async {
      site.cookie = _cookie;
      fake(loginOffline: true);
      await play(1);
      await play(1);
      expect(loginCalls, hasLength(2));

      fake(
        loginError: DioException.connectionError(
          requestOptions: RequestOptions(),
          reason: "refused",
        ),
      );
      loginCalls.clear();
      await play(1);
      await play(1);
      expect(loginCalls, hasLength(1));
    });

    test('暂停过了：又带登录取', () async {
      site.cookie = _cookie;
      site.loginTokenTimeout = const Duration(milliseconds: 50);
      site.loginTokenPause = Duration.zero;
      fake(loginHang: true);
      await play(1);
      await play(1);
      expect(loginCalls, hasLength(2));
    }, timeout: const Timeout(Duration(seconds: 10)));
  });
}

/// 假的 m.huya.com：返回编好的直播间页面，记下请求
class FakeRoomPage implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      "<html><script>window.HNF_GLOBAL_INIT = ${jsonEncode(_roomInit)}"
      "</script></html>",
      200,
      headers: {
        Headers.contentTypeHeader: ["text/html; charset=utf-8"],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 编的 HNF_GLOBAL_INIT：一条线路，两档清晰度
const Map<String, Object> _roomInit = {
  "roomInfo": {
    "eLiveStatus": 2,
    "tLiveInfo": {
      "sIntroduction": "t",
      "sRoomName": "",
      "sScreenshot": "",
      "lTotalCount": 1,
      "lProfileRoom": 1,
      "lYyid": 0,
      "lUid": 42,
      "lChannelId": 42,
      "lSubChannelId": 42,
      "iGid": 1,
      "iStartTime": 0,
      "tLiveStreamInfo": {
        "vStreamInfo": {
          "value": [
            {
              "sFlvUrl": "http://al.flv.huya.com/src",
              "sFlvAntiCode": "",
              "sHlsAntiCode": "",
              "sStreamName": "stream-a",
              "sCdnType": "AL",
            },
          ],
        },
        "vBitRateInfo": {
          "value": [
            {"sDisplayName": "蓝光20M", "iBitRate": 0},
            {"sDisplayName": "超清", "iBitRate": 2000},
          ],
        },
      },
    },
    "tProfileInfo": {"sNick": "n", "sAvatar180": ""},
  },
  "welcomeText": "",
  "roomProfile": {"liveLineUrl": ""},
};
