// 设置“播放时使用登录账号”（PlayLogin.enabled）在直播源里的效果：
// 标了 play 的请求在开关关着时按游客发（不带内置平台的帐号；有 login 的源登录着时
// 用游客的 Cookie 罐，不带、不改登录的罐），guest 总按游客发，别的请求照常带登录；
// 没登录时开关不改变请求；脚本读到 App.playLogin、App.accountLoggedIn。不访问外网
//   dart test test/live_source_play_login_test.dart
import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/script/script_convert.dart';
import 'package:simple_live_core/src/script/script_metadata.dart';
import 'package:simple_live_core/src/script/script_worker.dart';
import 'package:test/test.dart';

late Directory tmp;
late HttpServer server;
late String base;

/// 路径 → "Cookie|Authorization"（最后一次）
final seen = <String, String>{};

ScriptLiveSite loadSite(String key, String code) {
  var dir = Directory("${tmp.path}/sources")..createSync(recursive: true);
  var file = File("${dir.path}/$key.live.js")..writeAsStringSync(code);
  var meta = parseLiveSourceScript(code, filename: "$key.live.js");
  return ScriptLiveSite(
    meta.toInfo(file.path),
    dataDirectory: "${tmp.path}/data/$key",
  );
}

/// 一个源：qualities / playUrls 的请求标了 play，probe 的请求没标
String source(String key, {String extra = "", String? body}) =>
    'class Src extends LiveSource { key = "$key"; name = "源"; '
    'version = "1.0.0"; domains = ["127.0.0.1"]; $extra '
    '${body ?? _body} }';

const _body = '''
  async room(id) { return { roomId: id, live: true, base: id } }
  async qualities(room) {
    await Http.get(room.base + "/q", { play: true })
    await Http.get(room.base + "/set", { play: true })
    return [{ name: "原画", data: { base: room.base, on: App.playLogin } }]
  }
  async playUrls(room, quality) {
    await Http.get(quality.data.base + "/p", { play: true })
    return [quality.data.base + "/v.flv"]
  }
  async probe(base) {
    await Http.get(base + "/other")
    await Http.get(base + "/g", { guest: true })
    return { on: App.playLogin, features: App.features }
  }
  async readOnly() {
    try { App.playLogin = !App.playLogin } catch (e) {}
    return App.playLogin
  }
''';

/// room() 的请求（没标 play）拿到游客的 Cookie（csrf），之后取播放地址要带上
const _roomCookieBody = '''
  async room(id) {
    await Http.get(id + "/room")
    return { roomId: id, live: true, base: id }
  }
  async qualities(room) {
    await Http.get(room.base + "/q", { play: true })
    await Http.get(room.base + "/set", { play: true })
    return [{ name: "原画", data: { base: room.base } }]
  }
  async playUrls(room, quality) {
    await Http.get(quality.data.base + "/p", { play: true })
    return [quality.data.base + "/v.flv"]
  }
  async who() { return App.accountLoggedIn }
''';

const _login =
    'login = { url: "https://127.0.0.1/login", '
    'cookieUrl: "https://127.0.0.1/", cookieNames: ["auth"] };';

String cookieOf(String path) => (seen[path] ?? "|").split("|").first;
String authOf(String path) => (seen[path] ?? "|").split("|").last;

/// 取清晰度、播放地址（走 ScriptLiveSite 的 LiveSite 函数）
Future<List<LivePlayQuality>> watch(ScriptLiveSite site) async {
  var detail = await site.getRoomDetail(roomId: base);
  var list = await site.getPlayQualites(detail: detail);
  await site.getPlayUrls(detail: detail, quality: list.single);
  return list;
}

/// 内置平台（像哔哩哔哩），有登录
class FakeBuiltIn extends LiveSite {
  FakeBuiltIn() {
    id = "bilibili";
    name = "假的内置平台";
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async =>
      LiveRoomDetail(
        roomId: roomId,
        title: "",
        cover: "",
        userName: "",
        userAvatar: "",
        online: 0,
        status: true,
        url: roomId,
      );
}

class OvFake extends FakeBuiltIn with OverridableLiveSite {
  @override
  LiveSourceAccountAuth? overrideAccountAuth() =>
      const LiveSourceAccountAuth(cookie: "SESSDATA=account");
}

void main() {
  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync("live_source_play_login_test_");
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = "http://127.0.0.1:${server.port}";
    server.listen((req) async {
      seen[req.uri.path] =
          "${req.headers.value("cookie") ?? ""}|"
          "${req.headers.value("authorization") ?? ""}";
      if (req.uri.path == "/set") {
        req.response.headers.add("set-cookie", "g=1; Path=/");
      }
      if (req.uri.path == "/room") {
        req.response.headers.add("set-cookie", "csrf=guest1; Path=/");
      }
      req.response.write("ok");
      await req.response.close();
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  setUp(seen.clear);

  tearDown(() {
    PlayLogin.enabled = true;
    ScriptWorkerSettings.accountHostsForTest = null;
    CoreText.lookup = null;
  });

  test("App.features 含 playLogin；App.playLogin 只读", () async {
    expect(kLiveSourceFeatures, contains("playLogin"));
    var site = loadSite("ro", source("ro"));
    try {
      var r = await site.callScript("probe", [base]);
      expect(r["features"], contains("playLogin"));
      expect(r["on"], isTrue);
      expect(await site.callScript("readOnly"), isTrue);
      PlayLogin.enabled = false;
      expect(await site.callScript("readOnly"), isFalse);
    } finally {
      await site.dispose();
    }
  });

  test("有 login 的源登录着：开关关着时 play 请求用游客的罐，"
      "登录的罐不带、不改，别的请求照常带登录", () async {
    var site = loadSite("own", source("own", extra: _login));
    try {
      expect(await site.loginWithCookies("auth=secret-token"), isTrue);

      PlayLogin.enabled = false;
      var list = await watch(site);
      // 脚本看到开关关着（可以据此写提示）
      expect((list.single.data as Map)["on"], isFalse);
      expect(cookieOf("/q"), isEmpty);
      expect(cookieOf("/set"), isEmpty);
      // 前一个游客请求拿到的 Cookie 照常带上（游客的罐），登录的不带
      expect(cookieOf("/p"), "g=1");
      // 游客请求的 Set-Cookie 没进登录的罐，登录还在
      expect(await site.getCookies("$base/"), "auth=secret-token");
      expect(await site.isLoggedIn(), isTrue);
      var r = await site.callScript("probe", [base]);
      expect(r["on"], isFalse);
      expect(cookieOf("/other"), "auth=secret-token"); // 没标 play：照常带
      expect(cookieOf("/g"), "g=1");

      // 开着：play 请求带登录，Set-Cookie 照常保存
      seen.clear();
      PlayLogin.enabled = true;
      list = await watch(site);
      expect((list.single.data as Map)["on"], isTrue);
      expect(cookieOf("/q"), "auth=secret-token");
      expect(cookieOf("/p"), contains("auth=secret-token"));
      expect(await site.getCookies("$base/"), contains("g=1"));
      // guest 开着也按游客发（游客的罐）
      await site.callScript("probe", [base]);
      expect(cookieOf("/g"), "g=1");
      expect(cookieOf("/g"), isNot(contains("auth=")));
      expect(cookieOf("/other"), contains("auth=secret-token"));
    } finally {
      await site.dispose();
    }
  });

  test("有 login 的源没登录：开关不改变请求，room() 拿到的游客 Cookie 照常带上",
      () async {
    Future<(Map<String, String>, String)> run(String key, bool on) async {
      seen.clear();
      PlayLogin.enabled = on;
      var site = loadSite(
        key,
        source(key, extra: _login, body: _roomCookieBody),
      );
      try {
        await watch(site);
        expect(await site.isLoggedIn(), isFalse);
        return (Map.of(seen), await site.getCookies("$base/"));
      } finally {
        await site.dispose();
      }
    }

    var (onSeen, onJar) = await run("nl_on", true);
    expect(onSeen["/q"], "csrf=guest1|");
    expect(onSeen["/p"], "csrf=guest1; g=1|");
    var (offSeen, offJar) = await run("nl_off", false);
    expect(offSeen, onSeen);
    expect(offJar, onJar);
  });

  test("有 login 的源：退出登录后开关关着的请求和没登录时一样", () async {
    var site = loadSite("relog", source("relog", extra: _login));
    try {
      expect(await site.loginWithCookies("auth=secret-token"), isTrue);
      await site.logout();
      expect(await site.isLoggedIn(), isFalse);
      await site.setCookies("$base/", "did=guest-device");
      PlayLogin.enabled = false;
      await watch(site);
      expect(cookieOf("/q"), "did=guest-device");
      expect(cookieOf("/p"), "did=guest-device; g=1");
    } finally {
      await site.dispose();
    }
  });

  test("useAccount 修正：关过开关之后，带帐号的请求和之前一样", () async {
    ScriptWorkerSettings.accountHostsForTest = {
      "bilibili": ["127.0.0.1"],
    };
    var site = loadSite(
      "acct_again",
      source(
        "acct_again",
        extra: 'overrides = "bilibili"; useAccount = true;',
        body: '$_body async liveStatus() { return true }',
      ),
    );
    try {
      var b = OvFake()..overrideLookup = (_) => LiveSourceOverrideBinding(site);
      var detail = await b.getRoomDetail(roomId: base);
      Future<Map<String, String>> play() async {
        seen.clear();
        var list = await b.getPlayQualites(detail: detail);
        await b.getPlayUrls(detail: detail, quality: list.single);
        return Map.of(seen);
      }

      var first = await play();
      expect(first["/q"], "SESSDATA=account|");
      expect(first["/p"], "SESSDATA=account|");
      PlayLogin.enabled = false;
      var off = await play();
      expect(off["/q"], "|");
      // 游客请求的 Set-Cookie 只给之后的游客请求
      expect(off["/p"], "g=1|");
      PlayLogin.enabled = true;
      var again = await play();
      expect(again, first);
      await site.callScript("probe", [base]);
      expect(cookieOf("/other"), "SESSDATA=account");
    } finally {
      await site.dispose();
    }
  });

  test("App.accountLoggedIn：只在 useAccount 修正拿到帐号时为 true", () async {
    ScriptWorkerSettings.accountHostsForTest = {
      "bilibili": ["127.0.0.1"],
    };
    var plain = loadSite(
      "who_plain",
      source("who_plain", body: _roomCookieBody),
    );
    var fix = loadSite(
      "who_fix",
      source(
        "who_fix",
        extra: 'overrides = "bilibili"; useAccount = true;',
        body: _roomCookieBody,
      ),
    );
    try {
      expect(await plain.callScript("who"), isFalse);
      expect(await fix.callScript("who"), isFalse);
      fix.accountAuth = const LiveSourceAccountAuth(cookie: "SESSDATA=account");
      expect(await fix.callScript("who"), isTrue);
      // 开关关着也知道帐号登录着（据此写开关的提示，不让用户去登录）
      PlayLogin.enabled = false;
      expect(await fix.callScript("who"), isTrue);
      fix.accountAuth = null;
      expect(await fix.callScript("who"), isFalse);
    } finally {
      await plain.dispose();
      await fix.dispose();
    }
  });

  test("没有 login 的源：Cookie 罐里只有游客的，开关不改变什么", () async {
    Future<(Map<String, String>, String)> run(String key, bool on) async {
      seen.clear();
      PlayLogin.enabled = on;
      var site = loadSite(key, source(key));
      try {
        await site.setCookies("$base/", "did=guest-device");
        await watch(site);
        await site.callScript("probe", [base]);
        return (Map.of(seen), await site.getCookies("$base/"));
      } finally {
        await site.dispose();
      }
    }

    var (offSeen, offJar) = await run("plain_off", false);
    expect(offSeen["/q"], "did=guest-device|");
    expect(offSeen["/p"], "did=guest-device; g=1|");
    expect(offJar, "did=guest-device; g=1");
    var (onSeen, onJar) = await run("plain_on", true);
    expect(onSeen, offSeen);
    expect(onJar, offJar);
  });

  test("useAccount 修正：开关关着时 play 请求不带内置平台的帐号", () async {
    ScriptWorkerSettings.accountHostsForTest = {
      "bilibili": ["127.0.0.1"],
    };
    var site = loadSite(
      "acct",
      source(
        "acct",
        extra: 'overrides = "bilibili"; useAccount = true;',
        body: '$_body async liveStatus() { return true }',
      ),
    );
    try {
      // 替换了 room、liveStatus：不是只管播放，帐号照常交给脚本的 isolate
      var b = OvFake()..overrideLookup = (_) => LiveSourceOverrideBinding(site);
      PlayLogin.enabled = false;
      var detail = await b.getRoomDetail(roomId: base);
      var list = await b.getPlayQualites(detail: detail);
      await b.getPlayUrls(detail: detail, quality: list.single);
      expect(site.accountAuth, isNotNull);
      expect(cookieOf("/q"), isEmpty);
      // 本来带帐号的主机：游客请求拿到的 Cookie（/set 给的）进游客的罐，之后的游客请求带上
      expect(cookieOf("/p"), "g=1");
      await site.callScript("probe", [base]);
      // 没标 play：照常带帐号，游客的 Cookie 不混进来
      expect(cookieOf("/other"), "SESSDATA=account");
      expect(cookieOf("/g"), "g=1");

      seen.clear();
      PlayLogin.enabled = true;
      list = await b.getPlayQualites(detail: detail);
      await b.getPlayUrls(detail: detail, quality: list.single);
      expect(cookieOf("/q"), startsWith("SESSDATA=account"));
      expect(cookieOf("/p"), startsWith("SESSDATA=account"));
    } finally {
      await site.dispose();
    }
  });

  test("只替换取清晰度、播放地址的 useAccount 修正：开关关着时没标 play 也不带帐号",
      () async {
    ScriptWorkerSettings.accountHostsForTest = {
      "bilibili": ["127.0.0.1"],
    };
    var site = loadSite(
      "playfix",
      source(
        "playfix",
        extra: 'overrides = "bilibili"; useAccount = true;',
        body: '''
          async qualities(room) {
            await Http.get(room.url + "/q")
            await Http.get(room.url + "/set")
            return [{ name: "原画", data: room.url }]
          }
          async playUrls(room, quality) {
            await Http.get(quality.data + "/p")
            return [quality.data + "/v.flv"]
          }''',
      ),
    );
    try {
      var b = OvFake()..overrideLookup = (_) => LiveSourceOverrideBinding(site);
      var detail = await b.getRoomDetail(roomId: base);
      PlayLogin.enabled = false;
      var list = await b.getPlayQualites(detail: detail);
      await b.getPlayUrls(detail: detail, quality: list.single);
      // 帐号照常交给后台（脚本据此知道登录着），后台把这个修正的请求都按游客发
      expect(site.accountAuth, isNotNull);
      expect(seen["/q"], "|");
      expect(seen["/p"], "g=1|");

      seen.clear();
      PlayLogin.enabled = true;
      list = await b.getPlayQualites(detail: detail);
      await b.getPlayUrls(detail: detail, quality: list.single);
      expect(site.accountAuth, isNotNull);
      // 开关关着时游客请求拿到的 Cookie 不混进带帐号的请求
      expect(cookieOf("/q"), "SESSDATA=account");
      expect(cookieOf("/p"), "SESSDATA=account");
    } finally {
      await site.dispose();
    }
  });

  test("servedNote 写的是开关的说明时按界面语言显示", () {
    CoreText.lookup = (key) =>
        key == PlayLogin.offNote ? "Signed-in playback is off" : null;
    var url = scriptPlayUrl(
      {
        "urls": ["https://cdn.example/1.flv"],
        "servedQuality": "高清",
        "servedNote": " ${PlayLogin.offNote} ",
      },
      "playUrls()",
      requested: "原画",
    );
    expect(url.servedQuality, "高清");
    expect(url.servedNote, "Signed-in playback is off");
    // 别的说明原样
    url = scriptPlayUrl(
      {
        "urls": ["https://cdn.example/1.flv"],
        "servedQuality": "高清",
        "servedNote": "平台的原因",
      },
      "playUrls()",
      requested: "原画",
    );
    expect(url.servedNote, "平台的原因");
  });
}
