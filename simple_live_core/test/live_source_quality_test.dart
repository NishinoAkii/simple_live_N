// 清晰度：脚本的 qualities / playUrls 的新字段（audioOnly、servedQuality），修正的清晰度换成
// 内置的时候按位置换、报出实际的那一档，系统画中画，空结果改用内置，虎牙、斗鱼交给脚本的 data。
// 不访问外网
//   dart test test/live_source_quality_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/script/script_convert.dart';
import 'package:simple_live_core/src/script/script_metadata.dart';
import 'package:test/test.dart';

late Directory tmp;

ScriptLiveSite loadSite(
  String key,
  String body, {
  String target = "bilibili",
}) {
  var code =
      'class Fix extends LiveSource { key = "$key"; name = "修正"; '
      'version = "1.0.0"; overrides = "$target"; domains = []; $body }';
  var dir = Directory("${tmp.path}/sources")..createSync(recursive: true);
  var file = File("${dir.path}/$key.live.js")..writeAsStringSync(code);
  var meta = parseLiveSourceScript(code, filename: "$key.live.js");
  return ScriptLiveSite(
    meta.toInfo(file.path),
    dataDirectory: "${tmp.path}/data/$key",
  );
}

/// 普通直播源（不是修正）
ScriptLiveSite loadPlain(String key, String body) {
  var code =
      'class Src extends LiveSource { key = "$key"; name = "源"; '
      'version = "1.0.0"; domains = []; $body }';
  var dir = Directory("${tmp.path}/sources")..createSync(recursive: true);
  var file = File("${dir.path}/$key.live.js")..writeAsStringSync(code);
  var meta = parseLiveSourceScript(code, filename: "$key.live.js");
  return ScriptLiveSite(
    meta.toInfo(file.path),
    dataDirectory: "${tmp.path}/data/$key",
  );
}

/// 内置平台：原画 / 蓝光10M / 超清 / 流畅（高的在前），可以再加一档只有声音的
class FakeBuiltIn extends LiveSite {
  FakeBuiltIn({this.audio = false, this.served}) {
    id = "bilibili";
    name = "假的内置平台";
  }

  final bool audio;

  /// 内置代码自己报的实际清晰度（像没登录时的哔哩哔哩）
  final String? served;

  final calls = <String>[];

  static const names = ["原画", "蓝光10M", "超清", "流畅"];

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    calls.add("room");
    return LiveRoomDetail(
      roomId: roomId,
      title: "内置",
      cover: "",
      userName: "主播",
      userAvatar: "",
      online: 1,
      status: true,
      url: "https://example.com/$roomId",
    );
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    calls.add("qualities");
    return [
      for (var i = 0; i < names.length; i++)
        LivePlayQuality(
          quality: names[i],
          data: "q$i",
          sort: names.length - i,
        ),
      if (audio)
        LivePlayQuality(quality: "仅音频", data: "audio", audioOnly: true),
    ];
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    calls.add("playUrls:${quality.data}");
    return LivePlayUrl(
      urls: ["https://builtin.example/${quality.data}"],
      servedQuality: served,
      servedNote: served == null ? null : "内置的原因",
    );
  }

  @override
  Future<LivePlayUrl?> getAvPlayerUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    calls.add("avPlayerUrls:${quality.data}");
    return LivePlayUrl(urls: ["https://builtin.example/${quality.data}.m3u8"]);
  }
}

class OvFake extends FakeBuiltIn with OverridableLiveSite {
  OvFake({super.audio, super.served});
}

void main() {
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync("live_source_quality_test_");
  });
  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test("App.features 含 audioOnly、servedQuality", () {
    expect(kLiveSourceFeatures, containsAll(["audioOnly", "servedQuality"]));
  });

  test("qualities()：有名字的项时名字为空的丢掉，重名的加序号，audioOnly", () {
    var list = scriptQualities([
      {"name": "", "data": 1},
      {"name": "  ", "data": 2},
      {"name": "高清", "data": 3},
      {"name": "高清", "data": 4},
      {"name": " 高清 ", "data": 5},
      {"name": "1080", "data": 6},
      {"name": "仅音频", "data": 7, "audioOnly": true},
    ]);
    expect(list.map((q) => q.quality), [
      "高清",
      "高清（2）",
      "高清（3）",
      "1080",
      "仅音频",
    ]);
    var args = list.map(scriptQualityArg).toList();
    expect(args.map((a) => a["data"]), [3, 4, 5, 6, 7]);
    // 交回脚本的是脚本自己的名字（重名的不带序号）
    expect(args.map((a) => a["name"]), ["高清", "高清", "高清", "1080", "仅音频"]);
    expect(list.map((q) => q.audioOnly), [false, false, false, false, true]);
    // sort 不写时仍为原来的序号
    expect(list.first.sort, 2);
    expect(scriptQualityArg(list.last)["audioOnly"], isTrue);
    expect(scriptQualityArg(list.first).containsKey("audioOnly"), isFalse);
  });

  test("playUrls()：servedQuality、servedNote", () {
    var url = scriptPlayUrl(
      {
        "urls": ["https://a.example/1.flv"],
        "servedQuality": " 高清 ",
        "servedNote": "登录后可观看原画",
      },
      "playUrls()",
      requested: "原画",
    );
    expect(url.servedQuality, "高清");
    expect(url.servedNote, "登录后可观看原画");
    // 和请求的相同：当作没写
    url = scriptPlayUrl(
      {
        "urls": ["https://a.example/1.flv"],
        "servedQuality": "原画",
        "servedNote": "x",
      },
      "playUrls()",
      requested: "原画",
    );
    expect(url.servedQuality, isNull);
    expect(url.servedNote, isNull);
    // 只有 servedNote：忽略
    url = scriptPlayUrl(
      {
        "urls": ["https://a.example/1.flv"],
        "servedNote": "x",
      },
      "playUrls()",
    );
    expect(url.servedNote, isNull);
    var plain = scriptPlayUrl(["https://a.example/1.flv"], "x");
    expect(plain.servedQuality, isNull);
  });

  test("脚本源：servedQuality 经过 http(s) 过滤后还在", () async {
    var site = loadSite("served", '''
      async playUrls(room, quality) {
        return { urls: ["file:///etc/passwd", "https://cdn.example/a.flv"],
          servedQuality: "高清", servedNote: "没登录" }
      }''');
    var url = await site.playUrlsFor(
      {"roomId": "1"},
      {"name": "原画", "data": 1, "sort": 0},
    );
    expect(url.urls, ["https://cdn.example/a.flv"]);
    expect(url.servedQuality, "高清");
    expect(url.servedNote, "没登录");
    await site.dispose();
  });

  test("qualities()：全都没有名字时按位置起名", () {
    var one = scriptQualities([
      {"data": "u"},
    ]);
    expect(one.single.quality, "默认");
    expect(scriptQualityArg(one.single), {"name": "", "data": "u", "sort": 0});
    var two = scriptQualities([
      {"name": null, "data": 1},
      {"name": " ", "data": 2},
    ]);
    expect(two.map((q) => q.quality), ["清晰度 1", "清晰度 2"]);
  });

  test("普通直播源：qualities 没有名字照样能放", () async {
    var site = loadPlain("nameless", '''
      async room(id) { return { roomId: id, live: true } }
      async qualities(room) { return [{ data: "https://cdn.example/1.flv" }] }
      async playUrls(room, quality) {
        return { urls: [quality.data], servedQuality: quality.name }
      }''');
    var detail = await site.getRoomDetail(roomId: "1");
    var list = await site.getPlayQualites(detail: detail);
    expect(list.map((q) => q.quality), ["默认"]);
    var url = await site.getPlayUrls(detail: detail, quality: list.single);
    expect(url.urls, ["https://cdn.example/1.flv"]);
    expect(url.servedQuality, isNull);
    await site.dispose();
  });

  test("重名的清晰度：脚本拿到原名，按原名报的 servedQuality 不算换了", () async {
    const body = '''
      async room(id) { return { roomId: id, live: true } }
      async qualities(room) {
        return [{ name: "线路", data: 1 }, { name: "线路", data: 2 }]
      }
      async playUrls(room, quality) {
        const u = "https://cdn.example/" + quality.data + "?" + quality.name
        return { urls: [u], servedQuality: quality.name }
      }''';
    var site = loadPlain("dup", body);
    var detail = await site.getRoomDetail(roomId: "1");
    var list = await site.getPlayQualites(detail: detail);
    expect(list.map((q) => q.quality), ["线路", "线路（2）"]);
    var url = await site.getPlayUrls(detail: detail, quality: list[1]);
    expect(url.urls.single, "https://cdn.example/2?线路");
    expect(url.servedQuality, isNull);
    await site.dispose();

    // 修正的清晰度：同样
    var fix = loadSite("dupfix", body);
    var b = OvFake()..overrideLookup = (_) => LiveSourceOverrideBinding(fix);
    var d = await b.getRoomDetail(roomId: "1");
    var q = await b.getPlayQualites(detail: d);
    expect(q.map((e) => e.quality), ["线路", "线路（2）"]);
    var u = await b.getPlayUrls(detail: d, quality: q[1]);
    expect(u.urls.single, "https://cdn.example/2?线路");
    expect(u.servedQuality, isNull);
    await fix.dispose();
  });

  test("脚本的 playUrls 失败：没有同名的按位置换，报出实际的那一档", () async {
    var site = loadSite("broken", '''
      async qualities(room) {
        return [{ name: "1080P60", data: 1 }, { name: "720P", data: 2 },
          { name: "流畅", data: 3 }]
      }
      async playUrls(room, quality) { throw new Error("坏了") }''');
    var b = OvFake()..overrideLookup = (_) => LiveSourceOverrideBinding(site);
    var detail = await b.getRoomDetail(roomId: "1");
    var list = await b.getPlayQualites(detail: detail);
    expect(list.map((q) => q.quality), ["1080P60", "720P", "流畅"]);

    Future<LivePlayUrl> play(int i) =>
        b.getPlayUrls(detail: detail, quality: list[i]);
    // 两个都没有同名的：第一个对第一个，中间的按比例，不会都放第一个
    var top = await play(0);
    expect(top.urls.single, "https://builtin.example/q0");
    expect(top.servedQuality, "原画");
    expect(top.servedNote, "直播源修正读取播放地址失败，已改用内置的清晰度");
    var mid = await play(1);
    expect(mid.urls.single, "https://builtin.example/q2");
    expect(mid.servedQuality, "超清");
    expect(mid.servedNote, isNotNull);
    // 同名的：放的就是这一档，不报
    var low = await play(2);
    expect(low.urls.single, "https://builtin.example/q3");
    expect(low.servedQuality, isNull);
    expect(low.servedNote, isNull);
    await site.dispose();
  });

  test("修正关掉、换了别的修正：旧的脚本清晰度按位置换，报出来", () async {
    var site = loadSite("first", '''
      async qualities(room) {
        return [{ name: "1080P", data: 1 }, { name: "720P", data: 2 },
          { name: "480P", data: 3 }, { name: "360P", data: 4 },
          { name: "音频", data: 5, audioOnly: true }]
      }
      async playUrls(room, quality) { return ["https://script.example/" + quality.data] }''');
    var other = loadSite("second", '''
      async playUrls(room, quality) { return ["https://other.example/x"] }''');
    LiveSourceOverrideBinding? current = LiveSourceOverrideBinding(site);
    var b = OvFake(audio: true)..overrideLookup = (_) => current;
    var detail = await b.getRoomDetail(roomId: "1");
    var list = await b.getPlayQualites(detail: detail);
    expect(list.last.audioOnly, isTrue);
    expect(
      (await b.getPlayUrls(detail: detail, quality: list[1])).urls.single,
      "https://script.example/2",
    );

    current = null;
    var names = <String?>[];
    for (var q in list) {
      var url = await b.getPlayUrls(detail: detail, quality: q);
      names.add(url.servedQuality);
      expect(url.servedNote, "直播源修正已关闭或已更换，已改用内置的清晰度");
    }
    // 4 档有画面的对 4 档，只有声音的对只有声音的
    expect(names, ["原画", "蓝光10M", "超清", "流畅", "仅音频"]);

    current = LiveSourceOverrideBinding(other);
    var url = await b.getPlayUrls(detail: detail, quality: list[0]);
    expect(url.urls.single, "https://builtin.example/q0");
    expect(url.servedQuality, "原画");
    await site.dispose();
    await other.dispose();
  });

  test("内置代码自己报了实际的那一档时用内置的", () async {
    var site = loadSite("off", '''
      async qualities(room) { return [{ name: "1080P", data: 1 }] }
      async playUrls(room, quality) { throw new Error("坏了") }''');
    var b = OvFake(served: "流畅")
      ..overrideLookup = (_) => LiveSourceOverrideBinding(site);
    var detail = await b.getRoomDetail(roomId: "1");
    var q = (await b.getPlayQualites(detail: detail)).single;
    var url = await b.getPlayUrls(detail: detail, quality: q);
    expect(url.urls.single, "https://builtin.example/q0");
    expect(url.servedQuality, "流畅");
    expect(url.servedNote, "内置的原因");
    await site.dispose();
  });

  test("脚本的清晰度没有 avPlayerUrls：系统画中画为 null（用 mpv 画中画）", () async {
    var site = loadSite("nopip", '''
      async qualities(room) { return [{ name: "原画", data: 1 }, { name: "720P", data: 2 }] }
      async playUrls(room, quality) { return ["https://script.example/" + quality.data] }''');
    LiveSourceOverrideBinding? current = LiveSourceOverrideBinding(site);
    var b = OvFake()..overrideLookup = (_) => current;
    var detail = await b.getRoomDetail(roomId: "1");
    var list = await b.getPlayQualites(detail: detail);
    for (var q in list) {
      expect(await b.getAvPlayerUrls(detail: detail, quality: q), isNull);
    }
    expect(b.calls.where((c) => c.startsWith("avPlayerUrls")), isEmpty);

    // 关掉之后：内置的清晰度照常有系统画中画
    current = null;
    var builtIn = (await b.getPlayQualites(detail: detail)).first;
    expect(
      (await b.getAvPlayerUrls(detail: detail, quality: builtIn))!.urls.single,
      "https://builtin.example/q0.m3u8",
    );
    await site.dispose();
  });

  test("空结果：允许改用内置时改用内置，不允许时原样", () async {
    var site = loadSite("empty", '''
      async qualities(room) { return Storage.get("q") }
      async playUrls(room, quality) { return { urls: [] } }
      async setQ(v) { await Storage.set("q", v) }''');
    LiveSourceOverrideBinding? current = LiveSourceOverrideBinding(site);
    var b = OvFake()..overrideLookup = (_) => current;
    var detail = await b.getRoomDetail(roomId: "1");

    // undefined、[]：都改用内置的清晰度
    for (var v in [null, []]) {
      await site.callScript("setQ", [v]);
      var list = await b.getPlayQualites(detail: detail);
      expect(list.map((q) => q.quality), FakeBuiltIn.names);
    }
    // 只有空名字：不算空列表，按位置起名（同普通直播源）
    await site.callScript("setQ", [
      [
        {"name": "", "data": 1},
      ],
    ]);
    expect(
      (await b.getPlayQualites(detail: detail)).map((q) => q.quality),
      ["默认"],
    );
    await site.callScript("setQ", [[]]);
    current = LiveSourceOverrideBinding(site, fallback: false);
    expect(await b.getPlayQualites(detail: detail), isEmpty);

    // playUrls 没有地址：改用内置
    current = LiveSourceOverrideBinding(site);
    await site.callScript("setQ", [
      [
        {"name": "原画", "data": 1},
        {"name": "1080P", "data": 2},
      ],
    ]);
    var list = await b.getPlayQualites(detail: detail);
    var same = await b.getPlayUrls(detail: detail, quality: list[0]);
    expect(same.urls.single, "https://builtin.example/q0");
    expect(same.servedQuality, isNull);
    var other = await b.getPlayUrls(detail: detail, quality: list[1]);
    expect(other.urls.single, "https://builtin.example/q3");
    expect(other.servedQuality, "流畅");
    current = LiveSourceOverrideBinding(site, fallback: false);
    expect(
      (await b.getPlayUrls(detail: detail, quality: list[0])).urls,
      isEmpty,
    );
    await site.dispose();
  });

  test("只替换 playUrls：斗鱼给 rate、cdns；虎牙只给码率", () async {
    var douyu = scriptBuiltInQualityArg(
      LivePlayQuality(quality: "蓝光8M", data: DouyuPlayData(4, ["hw-h5"])),
    );
    expect(douyu["data"], {
      "rate": 4,
      "cdns": ["hw-h5"],
    });

    var site = loadSite("huya_echo", '''
      async playUrls(room, quality) {
        return ["https://cdn.example/play?" + encodeURIComponent(JSON.stringify(quality))]
      }''', target: "huya");
    var huya = OvFake2()
      ..overrideLookup = (id) =>
          id == "huya" ? LiveSourceOverrideBinding(site) : null;
    var detail = LiveRoomDetail(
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
        uid: "uid-placeholder",
        lines: [
          HuyaLineModel(
            line: "tx.flv.huya.com",
            lineType: HuyaLineType.flv,
            flvAntiCode: "anticode-placeholder",
            hlsAntiCode: "anticode-placeholder",
            streamName: "stream-placeholder",
            cdnType: "TX",
            presenterUid: 42,
          ),
        ],
        bitRates: [
          HuyaBitRateModel(name: "蓝光10M", bitRate: 0),
          HuyaBitRateModel(name: "超清", bitRate: 2000),
        ],
      ),
    );
    var list = await huya.getPlayQualites(detail: detail);
    expect(list.map((q) => q.sort), [2, 1]);
    var url = (await huya.getPlayUrls(detail: detail, quality: list[1]))
        .urls
        .single;
    expect(url, isNot(contains("placeholder")));
    var sent = jsonDecode(Uri.decodeComponent(url.split("?")[1]));
    expect(sent, {
      "name": "超清",
      "data": {"bitRate": 2000},
      "sort": 1,
      "builtIn": true,
    });
    await site.dispose();
  });

  test("虎牙没有清晰度列表时：原画、超清（和虎牙的叫法一样）", () async {
    var detail = LiveRoomDetail(
      roomId: "1",
      title: "",
      cover: "",
      userName: "",
      userAvatar: "",
      online: 0,
      status: true,
      url: "",
      data: HuyaUrlDataModel(url: "", uid: "", lines: [], bitRates: []),
    );
    var list = await HuyaSite().getPlayQualites(detail: detail);
    expect(list.map((q) => q.quality), ["原画", "超清"]);
    expect(list.map((q) => q.data["bitRate"]), [0, 2000]);
    expect(list.map((q) => q.sort), [2, 1]);
  });
}

class OvFake2 extends OverridableHuyaSite {}
