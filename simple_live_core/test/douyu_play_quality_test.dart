// 斗鱼取流和清晰度：登录后带登录取流，斗鱼给的不是请求的那一档时说明实际是哪一档。
//
// 全部离线：用 AccountFollowHttp.transport 换成假的回答（照 2026-12-01 截下来的游客回答改写，
// 地址里的参数、密钥都换成了占位符），不访问网络、不用任何真实凭据。

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:test/test.dart';

const _guestArgs = "v=1&did=anonymous&tt=1&sign=a";

/// 一个直播间的四档（和真实的一样：原画是 0，蓝光4M 是 4）
const _rates = [
  {"name": "原画2K60", "rate": 0, "highBit": 1, "bit": 12167, "diamondFan": 0},
  {"name": "蓝光4M", "rate": 4, "highBit": 1, "bit": 4000, "diamondFan": 0},
  {"name": "超清", "rate": 3, "highBit": 0, "bit": 2000, "diamondFan": 0},
  {"name": "高清", "rate": 2, "highBit": 0, "bit": 900, "diamondFan": 0},
];

const _files = {0: "1r.flv", 4: "1r_4000.flv", 3: "1r_2000.flv", 2: "1r_900.flv"};

String _answer(int rate, {List<Object> rates = _rates, String? host}) =>
    jsonEncode({
      "error": 0,
      "msg": "ok",
      "data": {
        "room_id": 1,
        "rtmp_cdn": "ws-h5",
        "rtmp_url": host ?? "https://ws.example/live",
        "rtmp_live": "${_files[rate]}?wsAuth=x&amp;token=y",
        "rateSwitch": 1,
        "rate": rate,
        "cdnsWithName": [
          {"name": "线路5", "cdn": "scdn-h5", "isH265": false},
          {"name": "线路1", "cdn": "ws-h5", "isH265": false},
          {"name": "线路7", "cdn": "hw-h5", "isH265": false},
        ],
        "multirates": rates,
      },
    });

String _md5(String text) => md5.convert(utf8.encode(text)).toString();

typedef _Request = ({
  String method,
  String url,
  Map<String, String> headers,
  Map<String, String> form,
});

/// 假的斗鱼：记下每次请求。游客的最高档是蓝光4M，登录用户的是原画
class _Douyu {
  final requests = <_Request>[];

  /// 斗鱼给登录用户的最高档、给游客的最高档（码率档的顺序：0 最高，然后 4、3、2）
  int loginBest = 0;
  int guestBest = 4;

  /// 带登录的取流请求回这个错误码（null 时正常回答）
  int? loginError;

  /// getEncryption 的密钥：过期时间（秒）、做几遍、最后一遍带不带房间号和时间
  int keyExpireAt = 4102444800;
  int encTime = 1;
  bool special = false;
  bool keyFails = false;

  String Function(_Request request)? reply;

  /// 每个请求到的时候调用（回答之前）
  void Function(_Request request)? onRequest;

  /// 带登录的取流请求要等它才回答
  Completer<void>? loginGate;

  /// 取密钥的请求要等它才回答
  Completer<void>? keyGate;

  static const _order = [0, 4, 3, 2];
  static const playV1 = "https://www.douyu.com/lapi/live/getH5PlayV1/1";
  static const play = "https://www.douyu.com/lapi/live/getH5Play/1";
  static const encryption =
      "https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption";

  Iterable<_Request> get plays =>
      requests.where((e) => e.url == play || e.url == playV1);
  Iterable<_Request> get keys =>
      requests.where((e) => e.url.startsWith(encryption));

  void install() {
    AccountFollowHttp.transport = (channel, method, url, headers, body) async {
      var request = (
        method: method,
        url: url.toString(),
        headers: headers,
        form: Uri.splitQueryString(body ?? ""),
      );
      requests.add(request);
      expect(url.host, "www.douyu.com");
      onRequest?.call(request);
      if (request.url == playV1) {
        await loginGate?.future;
      }
      if (request.url.startsWith(encryption)) {
        await keyGate?.future;
      }
      var custom = reply;
      if (custom != null) {
        return AccountFollowHttpResponse(200, custom(request));
      }
      if (request.url.startsWith(encryption)) {
        expect(method, "GET");
        if (keyFails) {
          return AccountFollowHttpResponse(
            200,
            jsonEncode({"error": 1, "msg": "x", "data": ""}),
          );
        }
        return AccountFollowHttpResponse(
          200,
          jsonEncode({
            "error": 0,
            "data": {
              "key": "KEY",
              "rand_str": "RAND",
              "enc_time": encTime,
              "expire_at": keyExpireAt,
              "is_special": special ? 1 : 0,
              "enc_data": "ENC",
              "cpp": {},
            },
          }),
        );
      }
      expect(method, "POST");
      var login = request.url == playV1;
      // 登录的请求走网页现在的接口，游客走原来的
      expect(headers.containsKey("Cookie"), login);
      if (login && loginError != null) {
        return AccountFollowHttpResponse(
          200,
          jsonEncode({"error": loginError, "msg": "", "data": ""}),
        );
      }
      var asked = int.parse(request.form["rate"]!);
      var best = login ? loginBest : guestBest;
      // 请求的档比允许的高（或者让斗鱼自己挑）：给允许的最高档
      var served = asked < 0 || _order.indexOf(asked) < _order.indexOf(best)
          ? best
          : asked;
      return AccountFollowHttpResponse(200, _answer(served));
    };
  }
}

LiveRoomDetail _room() => LiveRoomDetail(
  roomId: "1",
  title: "t",
  cover: "",
  userName: "u",
  userAvatar: "",
  online: 0,
  status: true,
  url: "https://www.douyu.com/1",
  data: _guestArgs,
);

/// 假的斗鱼手机网页取流接口（系统画中画用），照 2026-12-01 匿名请求的回答：
/// 清晰度只有原画、超清、高清；请求别的档位报错（code 3）；不管请求哪一档，
/// 给的都是超清（_2000.m3u8），rate 却写 0
class _MobileDouyu implements HttpClientAdapter {
  final asked = <int>[];
  bool live = true;

  /// 给的地址的文件名
  String file = "1r_2000.m3u8";

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.method, "POST");
    expect(options.uri.host, "m.douyu.com");
    expect(options.uri.path, "/api/room/ratestream");
    expect(options.uri.queryParameters["rid"], "1");
    // 这条路不带登录
    expect(
      options.headers.keys.map((e) => e.toLowerCase()),
      isNot(contains("cookie")),
    );
    var rate = int.parse(options.uri.queryParameters["rate"]!);
    asked.add(rate);
    Map<String, dynamic> body;
    if (!live) {
      body = {"code": -5, "msg": "房间未开播", "data": null};
    } else if (!const [-1, 0, 1, 2, 3].contains(rate)) {
      body = {"code": 3, "msg": null};
    } else {
      body = {
        "code": 0,
        "data": {
          "url": "http://openhls.example/live/$file?txSecret=s&amp;token=k",
          "rate": 0,
          "settings": [
            {"name": "原画2K60", "rate": 0, "high_bit": 0},
            {"name": "超清", "rate": 3, "high_bit": 0},
            {"name": "高清", "rate": 2, "high_bit": 0},
          ],
        },
      };
    }
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 一份登录 Cookie（acf_jwt_token 的 exp 默认在很久以后）
String _loginCookie({int exp = 4102444800}) {
  var payload = base64Url.encode(utf8.encode(jsonEncode({"exp": exp})));
  return "acf_uid=7; acf_ltkid=8; acf_stk=9; acf_jwt_token=h.$payload.s";
}

void main() {
  late _Douyu douyu;
  late DouyuSite site;
  var now = DateTime.utc(2026, 12, 1, 12);

  setUp(() {
    CoreLog.enableLog = false;
    now = DateTime.utc(2026, 12, 1, 12);
    douyu = _Douyu()..install();
    site = DouyuSite()..playClock = () => now;
  });

  tearDown(() => AccountFollowHttp.transport = null);

  Future<LivePlayUrl> play(int rate, {List<String> cdns = const ["ws-h5"]}) =>
      site.getPlayUrls(
        detail: _room(),
        quality: LivePlayQuality(quality: "x", data: DouyuPlayData(rate, cdns)),
      );

  group("游客", () {
    test("不带 Cookie，用直播间的签名，走原来的接口；给的就是请求的那一档时不用说明", () async {
      var result = await play(3, cdns: ["ws-h5", "hw-h5"]);
      expect(result.urls, [
        "https://ws.example/live/1r_2000.flv?wsAuth=x&token=y",
        "https://ws.example/live/1r_2000.flv?wsAuth=x&token=y",
      ]);
      expect(result.servedQuality, isNull);
      expect(result.servedNote, isNull);
      expect(douyu.requests, hasLength(2));
      for (var request in douyu.requests) {
        expect(request.url, _Douyu.play);
        expect(request.headers.containsKey("Cookie"), isFalse);
        expect(request.headers.containsKey("Origin"), isFalse);
        expect(request.form, {
          "v": "1",
          "did": "anonymous",
          "tt": "1",
          "sign": "a",
          "cdn": request.form["cdn"],
          "rate": "3",
        });
      }
      expect(douyu.requests.map((e) => e.form["cdn"]), ["ws-h5", "hw-h5"]);
    });

    test("请求原画，斗鱼给的是蓝光4M：说明实际是哪一档，登录后可看", () async {
      var result = await play(0);
      expect(result.urls.single, contains("1r_4000.flv"));
      expect(result.servedQuality, "蓝光4M");
      expect(result.servedNote, "斗鱼没有提供所选清晰度，登录后可能可用");
    });

    test("没登录时关着“播放时使用登录账号”：照样提示登录后可看（开关的说明只给登录了的）", () async {
      PlayLogin.enabled = false;
      addTearDown(() => PlayLogin.enabled = true);
      var result = await play(0);
      expect(result.servedQuality, "蓝光4M");
      expect(result.servedNote, "斗鱼没有提供所选清晰度，登录后可能可用");
    });

    test("清晰度没带线路：不指定线路取一次", () async {
      var result = await play(3, cdns: const []);
      expect(result.urls, hasLength(1));
      expect(douyu.requests.single.form["cdn"], "");
    });

    test("没有“蓝光4M”的直播间，游客也拿得到原画：不说明", () async {
      douyu.guestBest = 0;
      var result = await play(0);
      expect(result.urls.single, contains("1r.flv"));
      expect(result.servedQuality, isNull);
    });

    test("清晰度列表：让斗鱼自己挑一档，只用它列出来的清晰度和线路", () async {
      var list = await site.getPlayQualites(detail: _room());
      expect(list.map((e) => e.quality), ["原画2K60", "蓝光4M", "超清", "高清", "仅音频"]);
      expect(douyu.requests.single.url, _Douyu.play);
      expect(douyu.requests.single.form["rate"], "-1");
      expect(douyu.requests.single.form["iar"], "1");
      expect(douyu.requests.single.form["did"], "anonymous");
    });

    test("没登录过（没有续期凭据）：续期的回调十分钟最多问一次，不影响取流", () async {
      var asked = 0;
      site.onCookieExpired = () async {
        asked++;
        return null;
      };
      await play(3);
      await play(3);
      expect(asked, 1);
      expect(douyu.requests.every((e) => e.url == _Douyu.play), isTrue);
    });
  });

  group("登录后", () {
    setUp(() {
      site
        ..cookie = _loginCookie()
        ..deviceId = "device1";
    });

    test("照网页的做法取：先取密钥，签名后带登录 Cookie 请求新接口，拿到原画", () async {
      var result = await play(0);
      expect(result.urls.single, contains("1r.flv"));
      expect(result.servedQuality, isNull);
      expect(douyu.requests.map((e) => e.url), [
        "${_Douyu.encryption}?did=device1",
        _Douyu.playV1,
      ]);
      for (var request in douyu.requests) {
        var cookie = request.headers["Cookie"]!;
        expect(DouyuCookie.read(cookie, "acf_uid"), "7");
        expect(DouyuCookie.read(cookie, "acf_stk"), "9");
        expect(DouyuCookie.read(cookie, "dy_did"), "device1");
        expect(DouyuCookie.read(cookie, "acf_did"), "device1");
        expect(request.headers["Origin"], "https://www.douyu.com");
        expect(request.headers["Referer"], "https://www.douyu.com/1");
      }
      // 签名：rand_str 连着密钥做 enc_time 遍 MD5，最后一遍带上房间号和时间
      var time = now.millisecondsSinceEpoch ~/ 1000;
      expect(douyu.requests.last.form, {
        "enc_data": "ENC",
        "tt": "$time",
        "did": "device1",
        "auth": _md5("${_md5("RANDKEY")}KEY1$time"),
        "cdn": "ws-h5",
        "rate": "0",
        "ver": "Douyu_new",
        "iar": "0",
        "ive": "0",
        "sov": "0",
        "hevc": "0",
        "fa": "0",
      });
    });

    test("签名的遍数、特殊密钥照斗鱼给的来", () {
      var time = now.millisecondsSinceEpoch ~/ 1000;
      DouyuStreamKey key({int encTime = 1, bool special = false}) =>
          DouyuStreamKey(
            key: "K",
            randStr: "R",
            encData: "E",
            encTime: encTime,
            special: special,
            expireAt: 0,
          );
      expect(key().sign("9", "d", now),
          "enc_data=E&tt=$time&did=d&auth=${_md5("${_md5("RK")}K9$time")}");
      expect(key(encTime: 0).sign("9", "d", now), endsWith(_md5("RK9$time")));
      expect(key(encTime: 3).sign("9", "d", now),
          endsWith(_md5("${_md5("${_md5("${_md5("RK")}K")}K")}K9$time")));
      expect(key(special: true).sign("9", "d", now),
          endsWith(_md5("${_md5("RK")}K")));
    });

    test("密钥存着用：几条线路、之后几次都不再取；快过期时、换了登录时重新取", () async {
      douyu.keyExpireAt = now.millisecondsSinceEpoch ~/ 1000 + 600;
      var result = await play(0, cdns: ["ws-h5", "hw-h5"]);
      expect(result.urls, hasLength(2));
      await site.getPlayQualites(detail: _room());
      expect(douyu.keys, hasLength(1));
      expect(douyu.plays.map((e) => e.url).toSet(), {_Douyu.playV1});
      // 还剩不到半分钟：当作过期
      now = now.add(const Duration(seconds: 575));
      douyu.keyExpireAt = now.millisecondsSinceEpoch ~/ 1000 + 600;
      await play(0);
      expect(douyu.keys, hasLength(2));
      await play(0);
      expect(douyu.keys, hasLength(2));
      // 换了登录
      site.cookie = "${_loginCookie()}; acf_new=1";
      await play(0);
      expect(douyu.keys, hasLength(3));
      await play(0);
      expect(douyu.keys, hasLength(3));
      // 只换了设备号：密钥和设备号对应，重新取
      site.deviceId = "device2";
      await play(0);
      expect(douyu.keys, hasLength(4));
      expect(douyu.keys.last.url, "${_Douyu.encryption}?did=device2");
      expect(douyu.plays.last.form["did"], "device2");
    });

    test("Cookie 里自带的设备号和登录绑定的不一样：都用登录绑定的", () async {
      site.cookie = "${_loginCookie()}; acf_did=other; dy_did=other";
      await play(0);
      for (var request in douyu.requests) {
        var cookie = request.headers["Cookie"]!;
        expect(DouyuCookie.read(cookie, "dy_did"), "device1");
        expect(DouyuCookie.read(cookie, "acf_did"), "device1");
      }
      expect(douyu.requests.first.url, endsWith("did=device1"));
      expect(douyu.requests.last.form["did"], "device1");
    });

    test("清晰度列表也带登录取", () async {
      var list = await site.getPlayQualites(detail: _room());
      expect(list.map((e) => e.quality), ["原画2K60", "蓝光4M", "超清", "高清", "仅音频"]);
      expect(douyu.plays.single.url, _Douyu.playV1);
      expect(douyu.plays.single.form["rate"], "-1");
      expect(douyu.plays.single.form["iar"], "0");
    });

    test("登录了斗鱼还是没给：提示重新登录；每条线路都这样时只说明一次，地址都留着", () async {
      douyu.loginBest = 4;
      var result = await play(0, cdns: ["ws-h5", "hw-h5"]);
      expect(result.urls, hasLength(2));
      expect(result.servedQuality, "蓝光4M");
      expect(result.servedNote, "斗鱼没有提供所选清晰度，登录可能已失效，可重新登录后再试");
      expect(douyu.plays.every((e) => e.url == _Douyu.playV1), isTrue);
    });

    test("带登录的请求出错：照游客再取一次照样能播，之后五分钟不再带登录试", () async {
      douyu.loginError = -1;
      var result = await play(3, cdns: ["ws-h5", "hw-h5", "scdn-h5"]);
      expect(result.urls, hasLength(3));
      expect(result.urls.first, contains("1r_2000.flv"));
      // 只有第一条线路带登录试了一次，其余直接照游客取
      expect(douyu.plays.map((e) => e.url), [
        _Douyu.playV1,
        _Douyu.play,
        _Douyu.play,
        _Douyu.play,
      ]);
      expect(douyu.plays.last.form["did"], "anonymous");
      // 这时拿不到高的一档：App 里登录着，提示重新登录
      douyu.requests.clear();
      result = await play(0);
      expect(result.servedQuality, "蓝光4M");
      expect(result.servedNote, "斗鱼没有提供所选清晰度，登录可能已失效，可重新登录后再试");
      expect(douyu.requests.single.url, _Douyu.play);
      // 五分钟以后再带登录试
      douyu.requests.clear();
      douyu.loginError = null;
      now = now.add(DouyuSite.kLoginPlayRetry);
      result = await play(0);
      expect(result.servedQuality, isNull);
      expect(douyu.plays.single.url, _Douyu.playV1);
    });

    test("带登录没成功以后重新登录了：马上再带登录取", () async {
      douyu.loginError = -1;
      await play(3);
      douyu.loginError = null;
      douyu.requests.clear();
      site.cookie = "${_loginCookie()}; acf_new=1";
      var result = await play(0);
      expect(result.servedQuality, isNull);
      expect(douyu.plays.single.url, _Douyu.playV1);
    });

    test("取不到密钥：也照游客取，不影响播放", () async {
      douyu.keyFails = true;
      var result = await play(3);
      expect(result.urls, hasLength(1));
      expect(douyu.plays.single.url, _Douyu.play);
    });

    test("直播间本身的错误（未开播、这个地区看不了）：不再照游客重试，下次照样带登录", () async {
      for (var code in [-5, 126]) {
        douyu.requests.clear();
        douyu.loginError = code;
        await expectLater(
          play(0),
          throwsA(isA<DouyuPlayError>().having((e) => e.code, "code", "$code")),
        );
        expect(douyu.plays.single.url, _Douyu.playV1);
      }
      douyu.loginError = null;
      douyu.requests.clear();
      await play(0);
      expect(douyu.plays.single.url, _Douyu.playV1);
    });

    test("登录 Cookie 过期了：先续期，用新的 Cookie 取流；没过期就不续", () async {
      site.cookie = _loginCookie(exp: 1);
      var renewed = 0;
      site.onCookieExpired = () async {
        renewed++;
        site.cookie = "${_loginCookie()}; acf_new=1";
        return site.cookie;
      };
      await play(0);
      expect(renewed, 1);
      expect(
        DouyuCookie.read(douyu.plays.single.headers["Cookie"]!, "acf_new"),
        "1",
      );
      await play(0);
      expect(renewed, 1);
    });

    test("续出来的 Cookie 还是算过期的（没有 acf_jwt_token）：十分钟最多续一次，照样带登录取", () async {
      site.cookie = "acf_uid=7; acf_auth=1";
      var renewed = 0;
      site.onCookieExpired = () async {
        renewed++;
        return site.cookie;
      };
      await site.getPlayQualites(detail: _room());
      await play(0);
      await play(0);
      expect(renewed, 1);
      expect(douyu.plays.every((e) => e.url == _Douyu.playV1), isTrue);
      now = now.add(DouyuSite.kPlayRenewGap);
      await play(0);
      expect(renewed, 2);
    });

    test("只剩续期凭据（Cookie 是空的）：先续期，续到了就带登录取", () async {
      site.cookie = "";
      var renewed = 0;
      site.onCookieExpired = () async {
        renewed++;
        site.cookie = _loginCookie();
        return site.cookie;
      };
      var result = await play(0);
      expect(renewed, 1);
      expect(result.servedQuality, isNull);
      expect(douyu.plays.single.url, _Douyu.playV1);
    });

    test("两次取流同时来、登录正在续期：一起等这一次续期，都带登录取", () async {
      site.cookie = "";
      var renewed = 0;
      var gate = Completer<void>();
      site.onCookieExpired = () async {
        renewed++;
        await gate.future;
        site.cookie = _loginCookie();
        return site.cookie;
      };
      var first = play(0);
      var second = play(0);
      await Future<void>.delayed(Duration.zero);
      expect(douyu.requests, isEmpty);
      gate.complete();
      var results = await Future.wait([first, second]);
      expect(renewed, 1);
      for (var result in results) {
        expect(result.urls.single, contains("1r.flv"));
        expect(result.servedQuality, isNull);
      }
      expect(douyu.plays.map((e) => e.url).toSet(), {_Douyu.playV1});
      // 续完以后十分钟内不再续（这一份还是算过期的也一样）
      site.cookie = _loginCookie(exp: 1);
      await play(0);
      expect(renewed, 1);
    });

    test("带登录的请求还没回来就换了登录，回来是失败：新的登录不用等，马上带登录取", () async {
      douyu
        ..loginError = -1
        ..loginGate = Completer();
      var first = play(0);
      // 等带登录的取流请求发出去
      while (douyu.plays.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      // 这时重新登录了（或者关注那边续期了）
      site.cookie = "${_loginCookie()}; acf_new=1";
      douyu.loginGate!.complete();
      var old = await first;
      // 原来那次照游客取到了蓝光4M
      expect(old.servedQuality, "蓝光4M");
      douyu
        ..loginError = null
        ..loginGate = null
        ..requests.clear();
      var result = await play(0);
      expect(result.servedQuality, isNull);
      expect(douyu.plays.single.url, _Douyu.playV1);
      expect(
        DouyuCookie.read(douyu.plays.single.headers["Cookie"]!, "acf_new"),
        "1",
      );
    });

    test("密钥还没取回来就换了登录：这把密钥不留给新的登录", () async {
      douyu.keyGate = Completer();
      var first = play(0);
      while (douyu.keys.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      site.cookie = "${_loginCookie()}; acf_new=1";
      douyu.keyGate!.complete();
      await first;
      douyu.keyGate = null;
      await play(0);
      // 新的登录自己取一把
      expect(douyu.keys, hasLength(2));
      await play(0);
      expect(douyu.keys, hasLength(2));
    });

    test("取几条线路的中间退出了登录：剩下的线路照游客取", () async {
      douyu.onRequest = (request) {
        if (request.url == _Douyu.playV1) {
          site.cookie = "";
        }
      };
      var result = await play(0, cdns: ["ws-h5", "hw-h5", "scdn-h5"]);
      expect(douyu.plays.map((e) => e.url), [
        _Douyu.playV1,
        _Douyu.play,
        _Douyu.play,
      ]);
      // 有原画的那条线路留着（各线路给的档不一样时只留请求的那一档）
      expect(result.urls, hasLength(1));
      expect(result.servedQuality, isNull);
    });

    test("续期出错不影响取流；没有设备号时照游客取", () async {
      site.cookie = _loginCookie(exp: 1);
      site.onCookieExpired = () async => throw StateError("no network");
      var result = await play(3);
      expect(result.urls, hasLength(1));

      douyu.requests.clear();
      site
        ..cookie = _loginCookie()
        ..deviceId = "";
      await play(3);
      expect(douyu.requests.single.url, _Douyu.play);
      expect(douyu.requests.single.headers.containsKey("Cookie"), isFalse);
      expect(douyu.requests.single.form["did"], "anonymous");
    });

    test("续期的回调当场抛错（不是异步的）：这一次照样算续完，过了间隔下一次还会续", () async {
      site.cookie = _loginCookie(exp: 1);
      var asked = 0;
      site.onCookieExpired = () {
        asked++;
        throw StateError("no network");
      };
      for (var i = 0; i < 3; i++) {
        var result = await play(3);
        expect(result.urls, hasLength(1));
        now = now.add(const Duration(minutes: 11));
      }
      expect(asked, 3);
    });

    test("绑定的设备号是空的：用 Cookie 里的（acf_did、dy_did、acf_devid 依次找）", () async {
      site
        ..cookie = "${_loginCookie()}; dy_did=fromCookie; acf_devid=other"
        ..deviceId = "";
      await play(0);
      expect(douyu.keys.single.url, "${_Douyu.encryption}?did=fromCookie");
      expect(douyu.plays.single.form["did"], "fromCookie");
    });

    group("设置里关了“播放时使用登录账号”", () {
      setUp(() => PlayLogin.enabled = false);
      tearDown(() => PlayLogin.enabled = true);

      test("照游客取：不带 Cookie、不取密钥、不续期；斗鱼没给所选的一档时说明开关关着", () async {
        var renewed = 0;
        site
          ..cookie = _loginCookie(exp: 1)
          ..onCookieExpired = () async {
            renewed++;
            return null;
          };
        var list = await site.getPlayQualites(detail: _room());
        expect(list, hasLength(5));
        var result = await play(0, cdns: ["ws-h5", "hw-h5"]);
        expect(renewed, 0);
        expect(douyu.keys, isEmpty);
        expect(douyu.requests, hasLength(3));
        for (var request in douyu.requests) {
          expect(request.url, _Douyu.play);
          expect(request.headers.containsKey("Cookie"), isFalse);
          expect(request.headers.containsKey("Origin"), isFalse);
          expect(request.form["did"], "anonymous");
        }
        expect(result.urls, hasLength(2));
        expect(result.servedQuality, "蓝光4M");
        expect(result.servedNote, PlayLogin.offNote);
      });

      test("斗鱼给的就是所选的一档：不用说明", () async {
        var result = await play(3);
        expect(result.servedQuality, isNull);
        expect(result.servedNote, isNull);
      });

      test("只剩续期凭据（Cookie 是空的，设备号还在）也算登录着：说明开关关着，不提示登录", () async {
        site.cookie = "";
        var result = await play(0);
        expect(result.servedQuality, "蓝光4M");
        expect(result.servedNote, PlayLogin.offNote);
        expect(douyu.requests.single.headers.containsKey("Cookie"), isFalse);
      });

      test("取几条线路的中间关了开关：剩下的线路照游客取，说明开关关着", () async {
        PlayLogin.enabled = true;
        douyu.onRequest = (request) {
          if (request.url == _Douyu.playV1) {
            PlayLogin.enabled = false;
          }
        };
        var result = await play(0, cdns: ["ws-h5", "hw-h5", "scdn-h5"]);
        expect(douyu.plays.map((e) => e.url), [
          _Douyu.playV1,
          _Douyu.play,
          _Douyu.play,
        ]);
        for (var request in douyu.plays.skip(1)) {
          expect(request.headers.containsKey("Cookie"), isFalse);
          expect(request.form["did"], "anonymous");
        }
        // 第一条线路带登录取到了原画：就播它，不用说明
        expect(result.urls, hasLength(1));
        expect(result.servedQuality, isNull);
      });

      test("重新打开以后马上带登录取", () async {
        await play(0);
        PlayLogin.enabled = true;
        var result = await play(0);
        expect(result.servedQuality, isNull);
        expect(douyu.requests.last.url, _Douyu.playV1);
      });
    });
  });

  group("清晰度列表", () {
    test("照斗鱼给的顺序，钻粉专享的带标记，scdn 线路放最后，sort 从高到低", () async {
      douyu.reply = (request) => _answer(2, rates: [
        {"name": "原画4K", "rate": 0, "diamondFan": 1},
        ..._rates.skip(1),
        {"name": "", "rate": 9},
        {"name": "坏的", "rate": "x"},
        "不是对象",
      ]);
      var list = await site.getPlayQualites(detail: _room());
      expect(list.map((e) => e.quality), [
        "原画4K（钻粉）",
        "蓝光4M",
        "超清",
        "高清",
        "仅音频",
      ]);
      expect(list.map((e) => e.sort), [4, 3, 2, 1, 0]);
      // 仅音频取最低一档的地址
      expect(list.map((e) => (e.data as DouyuPlayData).rate), [0, 4, 3, 2, 2]);
      expect(list.last.audioOnly, isTrue);
      expect((list.last.data as DouyuPlayData).toJson(), {
        "rate": 2,
        "cdns": ["ws-h5", "hw-h5", "scdn-h5"],
        "audioOnly": true,
      });
      expect((list.first.data as DouyuPlayData).cdns, [
        "ws-h5",
        "hw-h5",
        "scdn-h5",
      ]);
      expect(list.first.audioOnly, isFalse);
      expect((list[1].data as DouyuPlayData).toJson(), {
        "rate": 4,
        "cdns": ["ws-h5", "hw-h5", "scdn-h5"],
      });
    });

    test("仅音频：每条线路的地址加 only-audio=1，给的是哪一档画面都不说明", () async {
      var result = await site.getPlayUrls(
        detail: _room(),
        quality: LivePlayQuality(
          quality: "仅音频",
          data: DouyuPlayData(0, ["ws-h5", "hw-h5"], const [], true),
          audioOnly: true,
        ),
      );
      expect(result.urls, [
        for (var i = 0; i < 2; i++)
          "https://ws.example/live/1r_4000.flv?wsAuth=x&token=y&only-audio=1",
      ]);
      expect(result.servedQuality, isNull);
      expect(result.servedNote, isNull);
      expect(douyu.requests.map((e) => e.form["rate"]), ["0", "0"]);
      // 不开系统画中画
      expect(
        await site.getAvPlayerUrls(
          detail: _room(),
          quality: LivePlayQuality(
            quality: "仅音频",
            data: DouyuPlayData(2, const []),
            audioOnly: true,
          ),
        ),
        isNull,
      );
    });

    test("douyuAudioOnlyUrl：没有查询串时用 ?，已经有了不重复加", () {
      expect(
        douyuAudioOnlyUrl("https://h/a.flv"),
        "https://h/a.flv?only-audio=1",
      );
      expect(
        douyuAudioOnlyUrl("https://h/a.flv?x=1"),
        "https://h/a.flv?x=1&only-audio=1",
      );
      expect(
        douyuAudioOnlyUrl("https://h/a.flv?only-audio=1"),
        "https://h/a.flv?only-audio=1",
      );
      expect(douyuAudioOnlyUrl(""), "");
    });

    test("斗鱼回了错误：把它给的原因抛出来；没有原因时带上错误码", () async {
      douyu.reply = (request) =>
          jsonEncode({"error": -5, "msg": "房间未开播", "data": ""});
      await expectLater(
        site.getPlayQualites(detail: _room()),
        throwsA(isA<CoreError>().having((e) => e.message, "message", "房间未开播")),
      );
      douyu.reply = (request) => jsonEncode({"error": 126, "data": null});
      await expectLater(
        play(0),
        throwsA(
          isA<CoreError>().having((e) => e.message, "message", "斗鱼返回错误（126）"),
        ),
      );
      douyu.reply = (request) => "<html>";
      await expectLater(play(0), throwsA(isA<CoreError>()));
      // 带着 data 的错误也算错误，不当成播放信息用
      douyu.reply = (request) => jsonEncode({
        "error": -9,
        "msg": "时间戳不对",
        "data": {"rtmp_url": "https://x/live", "rtmp_live": "1r.flv", "rate": 0},
      });
      await expectLater(
        play(0),
        throwsA(isA<CoreError>().having((e) => e.message, "message", "时间戳不对")),
      );
    });

    test("回答里缺了清晰度、线路、地址：空的，不出错", () async {
      douyu.reply = (request) => jsonEncode({"error": 0, "data": {}});
      expect(await site.getPlayQualites(detail: _room()), isEmpty);
      var result = await play(0);
      expect(result.urls, isEmpty);
      expect(result.servedQuality, isNull);
    });

    test("密钥的回答不对：认不出来的不用", () {
      Map<String, dynamic> data({Object? encTime = 1, String key = "K"}) => {
        "error": 0,
        "data": {
          "key": key,
          "rand_str": "R",
          "enc_data": "E",
          "enc_time": encTime,
          "expire_at": 1,
        },
      };
      expect(DouyuStreamKey.parse(data()).encTime, 1);
      expect(DouyuStreamKey.parse(data()).special, isFalse);
      for (var bad in [
        data(key: ""),
        data(encTime: -1),
        data(encTime: 99999),
        data(encTime: "x"),
        {"error": 1, "data": data()["data"]},
        {"error": 0, "data": ""},
        "<html>",
        null,
      ]) {
        expect(() => DouyuStreamKey.parse(bad), throwsA(isA<CoreError>()));
      }
      var key = DouyuStreamKey.parse(data());
      expect(key.validAt(DateTime.fromMillisecondsSinceEpoch(0)), isFalse);
      expect(
        DouyuStreamKey.parse({
          "error": 0,
          "data": {...data()["data"] as Map, "expire_at": 100},
        }).validAt(DateTime.fromMillisecondsSinceEpoch(69000)),
        isTrue,
      );
    });
  });

  group("各线路的回答合在一起", () {
    DouyuPlayAnswer answer(int rate, String url, {List<Object> rates = _rates}) =>
        DouyuPlayAnswer.parse(
          jsonDecode(_answer(rate, host: url, rates: rates)),
          loggedIn: false,
        );

    test("各线路给的档不一样：有请求的那一档就只留它", () {
      var result = douyuPlayUrl([
        answer(4, "https://a/live"),
        answer(0, "https://b/live"),
        answer(0, "https://c/live"),
      ], requested: 0);
      expect(result.urls, [
        "https://b/live/1r.flv?wsAuth=x&token=y",
        "https://c/live/1r.flv?wsAuth=x&token=y",
      ]);
      expect(result.servedQuality, isNull);
    });

    test("都不是请求的那一档：照第一条线路给的，只留和它同一档的", () {
      var result = douyuPlayUrl([
        answer(4, "https://a/live"),
        answer(3, "https://b/live"),
        answer(4, "https://c/live"),
      ], requested: 0);
      expect(result.urls, [
        "https://a/live/1r_4000.flv?wsAuth=x&token=y",
        "https://c/live/1r_4000.flv?wsAuth=x&token=y",
      ]);
      expect(result.servedQuality, "蓝光4M");
    });

    test("原因只在说得准的时候给", () {
      const diamond = [
        {"name": "原画4K", "rate": 0, "diamondFan": 1},
        {"name": "蓝光4M", "rate": 4, "diamondFan": 0},
      ];
      // 钻粉专享的一档：登不登录都说是钻粉专享
      for (var hasLogin in [false, true]) {
        var result = douyuPlayUrl(
          [answer(4, "https://a/live", rates: diamond)],
          requested: 0,
          hasLogin: hasLogin,
        );
        expect(result.servedQuality, "蓝光4M");
        expect(result.servedNote, "所选清晰度仅限钻粉观看");
      }
      // 请求的那一档已经不在列表里（主播换了推流）：不说要登录
      var gone = douyuPlayUrl(
        [answer(4, "https://a/live", rates: _rates.skip(1).toList())],
        requested: 0,
      );
      expect(gone.servedQuality, "蓝光4M");
      expect(gone.servedNote, isNull);
      // 给的反而是更高的一档：也不说
      var higher = douyuPlayUrl([answer(4, "https://a/live")], requested: 3);
      expect(higher.servedQuality, "蓝光4M");
      expect(higher.servedNote, isNull);
    });

    test("登录着但关了“播放时使用登录账号”：给了低一档、钻粉专享的都说明开关关着", () {
      const diamond = [
        {"name": "原画4K", "rate": 0, "diamondFan": 1},
        {"name": "蓝光4M", "rate": 4, "diamondFan": 0},
      ];
      for (var rates in [_rates, diamond]) {
        var result = douyuPlayUrl(
          [answer(4, "https://a/live", rates: rates)],
          requested: 0,
          hasLogin: true,
          loginOff: true,
        );
        expect(result.servedQuality, "蓝光4M");
        expect(result.servedNote, PlayLogin.offNote);
      }
      // 说不准原因的时候照样不说
      var gone = douyuPlayUrl(
        [answer(4, "https://a/live", rates: _rates.skip(1).toList())],
        requested: 0,
        hasLogin: true,
        loginOff: true,
      );
      expect(gone.servedNote, isNull);
      var higher = douyuPlayUrl(
        [answer(4, "https://a/live")],
        requested: 3,
        hasLogin: true,
        loginOff: true,
      );
      expect(higher.servedNote, isNull);
    });

    test("给的档在列表里找不到名字：未知清晰度；回答里没有 rate 时当作给的就是请求的", () {
      var odd = DouyuPlayAnswer.parse(jsonDecode(_answer(4, rates: [])),
          loggedIn: false);
      var result = douyuPlayUrl([odd], requested: 0);
      expect(result.servedQuality, "未知清晰度");
      expect(result.servedNote, isNull);

      var data = jsonDecode(_answer(3)) as Map;
      (data["data"] as Map).remove("rate");
      result = douyuPlayUrl(
        [DouyuPlayAnswer.parse(data, loggedIn: false)],
        requested: 0,
      );
      expect(result.urls, hasLength(1));
      expect(result.servedQuality, isNull);
      expect(douyuPlayUrl(const [], requested: 0).urls, isEmpty);
    });
  });

  group("系统画中画的地址（手机网页的 HLS）", () {
    late _MobileDouyu mobile;
    late HttpClientAdapter original;

    setUp(() {
      original = HttpClient.instance.dio.httpClientAdapter;
      mobile = _MobileDouyu();
      HttpClient.instance.dio.httpClientAdapter = mobile;
      // 登录着也一样：这条路不带登录
      site
        ..cookie = _loginCookie()
        ..deviceId = "device1";
    });
    tearDown(() => HttpClient.instance.dio.httpClientAdapter = original);

    /// 清晰度列表里的第 [index] 档（原画2K60、蓝光4M、超清、高清）
    Future<LivePlayQuality> tier(int index) async =>
        (await site.getPlayQualites(detail: _room()))[index];

    test("选的是原画，给的是超清：说明实际是哪一档", () async {
      var result = await site.getAvPlayerUrls(
        detail: _room(),
        quality: await tier(0),
      );
      expect(mobile.asked, [0]);
      expect(result!.urls, [
        "http://openhls.example/live/1r_2000.m3u8?txSecret=s&token=k",
      ]);
      expect(result.headers!["referer"], "https://m.douyu.com/1");
      expect(result.servedQuality, "超清");
      expect(result.servedNote, "斗鱼的画中画线路没有提供所选清晰度");
    });

    test("选的是手机网页没有的一档（蓝光4M）：接口报错，不指定档位再取一次", () async {
      var result = await site.getAvPlayerUrls(
        detail: _room(),
        quality: await tier(1),
      );
      expect(mobile.asked, [4, -1]);
      expect(result!.urls.single, contains("1r_2000.m3u8"));
      expect(result.servedQuality, "超清");
    });

    test("给的就是选的那一档：不用说明", () async {
      var result = await site.getAvPlayerUrls(
        detail: _room(),
        quality: await tier(2),
      );
      expect(mobile.asked, [3]);
      expect(result!.servedQuality, isNull);
      expect(result.servedNote, isNull);
    });

    test("没开播：两次都取不到，返回 null（改用 mpv 小窗）", () async {
      mobile.live = false;
      var result = await site.getAvPlayerUrls(
        detail: _room(),
        quality: await tier(0),
      );
      expect(result, isNull);
      expect(mobile.asked, [0, -1]);
      // 本来就没指定档位的：不再取第二次
      mobile.asked.clear();
      result = await site.getAvPlayerUrls(
        detail: _room(),
        quality: LivePlayQuality(quality: "x", data: "script"),
      );
      expect(result, isNull);
      expect(mobile.asked, [-1]);
    });

    test("清晰度不是斗鱼自己的（直播源修正给的）：不指定档位取，不说明", () async {
      var result = await site.getAvPlayerUrls(
        detail: _room(),
        quality: LivePlayQuality(quality: "x", data: "script"),
      );
      expect(mobile.asked, [-1]);
      expect(result!.urls, hasLength(1));
      expect(result.servedQuality, isNull);
    });

    test("按地址里的码率认是哪一档：说不准的不说", () {
      const rates = [
        DouyuRate("原画2K60", 0, bit: 12167),
        DouyuRate("蓝光4M", 4, bit: 4000),
        DouyuRate("超清", 3, bit: 2000),
        DouyuRate("高清", 2),
        DouyuRate("原画4K", 8, bit: 20000, diamondFan: true),
      ];
      String? served(String file, int requested) => douyuHlsServed(
            "http://h.example/live/$file?token=a_900.m3u8",
            rates,
            requested,
          );
      expect(served("1r_2000.m3u8", 0), "超清");
      expect(served("1r_4000.m3u8", 0), "蓝光4M");
      // 名字和清晰度列表里的一样（钻粉专享的带标记）
      expect(served("1r_20000.m3u8", 0), "原画4K（钻粉）");
      // 就是选的那一档
      expect(served("1r_2000.m3u8", 3), isNull);
      // 文件名里没有码率（查询串里的不算）、不是 m3u8：不说
      expect(served("1r.m3u8", 0), isNull);
      expect(served("1r_2000.flv", 0), isNull);
      expect(douyuHlsServed("::", rates, 0), isNull);
      // 没有码率一样的一档，但肯定不是选的那一档：选的是原画（原画的文件名不带码率），
      // 或者选的那一档码率和它不一样
      expect(served("1r_900.m3u8", 0), "未知清晰度");
      expect(served("1r_900.m3u8", 4), "未知清晰度");
      expect(douyuHlsServed("http://h/live/1r_2000.m3u8", const [], 0), "未知清晰度");
      // 选的那一档没写码率、不在列表里：说不准，不说
      expect(served("1r_900.m3u8", 2), isNull);
      expect(served("1r_900.m3u8", 7), isNull);
      expect(douyuHlsServed("http://h/live/1r_2000.m3u8", const [], 3), isNull);
    });

    test("给的码率在清晰度列表里找不到、选的是原画：说明给的不是原画", () async {
      // 这个直播间网页上只有原画和高清，手机网页给的还是 _2000.m3u8
      douyu.reply = (request) => _answer(2, rates: [
        {"name": "原画2K60", "rate": 0, "bit": 12167},
        {"name": "高清", "rate": 2, "bit": 900},
      ]);
      var list = await site.getPlayQualites(detail: _room());
      douyu.reply = null;
      var result = await site.getAvPlayerUrls(detail: _room(), quality: list[0]);
      expect(mobile.asked, [0]);
      expect(result!.servedQuality, "未知清晰度");
      expect(result.servedNote, "斗鱼的画中画线路没有提供所选清晰度");
      // 选的是高清（900），给的是 2000：也说明
      result = await site.getAvPlayerUrls(detail: _room(), quality: list[1]);
      expect(result!.servedQuality, "未知清晰度");
    });
  });
}
