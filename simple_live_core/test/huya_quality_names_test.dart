import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

// 虎牙清晰度的名字：码率 0（不带 ratio，原画）那一项叫“原画”，同一个名字在
// 不同直播间指同一档（按名字记住的清晰度不会选错）。数据照 m.huya.com 的
// vBitRateInfo 编的，不访问网络

List<Map<String, Object>> _items(List<(String, int)> list) => [
  for (var (name, rate) in list) {"sDisplayName": name, "iBitRate": rate},
];

List<String> _names(List<(String, int)> list) =>
    HuyaSite.huyaBitRates(_items(list)).map((e) => e.name).toList();

LiveRoomDetail _room(List<(String, int)> list) => LiveRoomDetail(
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
    lines: [],
    bitRates: HuyaSite.huyaBitRates(_items(list)),
  ),
);

void main() {
  test('蓝光直播间：码率 0 的一项叫原画，其余照虎牙的名字', () {
    expect(
      _names([
        ("蓝光20M", 0),
        ("蓝光8M", 8000),
        ("蓝光4M", 4000),
        ("超清", 2000),
        ("流畅", 500),
      ]),
      ["原画", "蓝光8M", "蓝光4M", "超清", "流畅"],
    );
  });

  test('没有蓝光的直播间：原画原来叫超清、流畅，现在叫原画', () {
    expect(_names([("超清", 0), ("流畅", 500)]), ["原画", "流畅"]);
    expect(_names([("流畅", 0)]), ["原画"]);
  });

  test('原画不在第一项时保持服务器的顺序', () {
    expect(
      _names([("2K", 14000), ("蓝光10M", 0), ("蓝光8M", 8000)]),
      ["2K", "原画", "蓝光8M"],
    );
  });

  test('名字带 HDR 的照旧不要，码率照旧', () {
    var list = HuyaSite.huyaBitRates(
      _items([
        ("2K HDR", 14100),
        ("蓝光20M", 0),
        ("HDR(10M)", 4200),
        ("超清", 2000),
      ]),
    );
    expect(list.map((e) => e.name), ["原画", "超清"]);
    expect(list.map((e) => e.bitRate), [0, 2000]);
  });

  test('已有一项叫原画、有两项码率 0 时不改出重名', () {
    expect(_names([("原画", 0), ("超清", 2000)]), ["原画", "超清"]);
    expect(_names([("蓝光8M", 0), ("原画", 4000)]), ["蓝光8M", "原画"]);
    expect(_names([("蓝光8M", 0), ("蓝光4M", 0)]), ["原画", "蓝光4M"]);
    expect(_names([]), isEmpty);
  });

  test('取清晰度：同一个名字在两个直播间指同一档', () async {
    var site = HuyaSite();
    Future<Map<String, int>> rates(LiveRoomDetail detail) async => {
      for (var q in await site.getPlayQualites(detail: detail))
        q.quality: q.data["bitRate"] as int,
    };
    var plain = await rates(_room([("超清", 0), ("流畅", 500)]));
    var bluRay = await rates(
      _room([("蓝光20M", 0), ("蓝光8M", 8000), ("超清", 2000), ("流畅", 500)]),
    );
    expect(plain.keys.first, "原画");
    expect(bluRay.keys.first, "原画");
    for (var name in plain.keys.where(bluRay.containsKey)) {
      expect(plain[name], bluRay[name], reason: name);
    }
  });
}
