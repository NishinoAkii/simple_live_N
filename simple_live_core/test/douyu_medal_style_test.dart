import 'dart:convert';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

// 斗鱼粉丝牌的样子：等级档位的颜色、金边，直播间自己的小图标。
// 全部离线：配置是照 2026-12-02 网页端 fans_medal_web_v5.json 的格式编的

const String _a = "https://sta-op.douyucdn.cn/dygev/2026/01/01/aaaa.webp";
const String _b = "https://sta-op.douyucdn.cn/dygev/2026/01/02/bbbb.png";

Map<String, dynamic> _item(String? pic, dynamic rooms, {String id = "1"}) => {
  "t": "3",
  "resource": {"webHdPic": ?pic},
  "isSuperFans": 0,
  "room_ids_v2": rooms,
  "start_time": "1591372800",
  "end_time": "3042979200",
  "c_id": "special_$id",
};

String _config(List<Map<String, dynamic>> medals) => json.encode({
  "callback": "fansMedalConfigV5",
  "data": {
    "commBg": {"bg_0": "com_bg_0"},
    "bgPics": {"com_bg_0": "https://sta-op.douyucdn.cn/x.png"},
    "fansMedals": medals,
  },
});

void main() {
  setUp(() {
    CoreLog.enableLog = false;
    DouyuMedalIcons.debugReset();
  });
  tearDown(() {
    DouyuMedalIcons.debugFetch = null;
    DouyuMedalIcons.debugReset();
  });

  group("等级档位", () {
    test("底色每 5 级一档，60 级、61 级以上各一档；0 级是灰的", () {
      var tiers = <int, int>{
        0: 0x727272,
        1: 0x4BB26F,
        6: 0x249EA6,
        11: 0x3980D1,
        16: 0x6C67D7,
        21: 0xF1611E,
        26: 0xE12845,
        31: 0xD31980,
        36: 0xAE34ED,
        41: 0xF14C01,
        46: 0xFB9A03,
        51: 0x2E2332,
        60: 0xB99DD3,
        61: 0xB8860B,
      };
      var starts = tiers.keys.toList();
      for (var i = 0; i < starts.length; i++) {
        var last = i + 1 < starts.length ? starts[i + 1] - 1 : 66;
        for (var level = starts[i]; level <= last; level++) {
          expect(douyuMedalColor(level), tiers[starts[i]], reason: "$level 级");
        }
      }
      // 各档的颜色都不一样
      expect(tiers.values.toSet(), hasLength(tiers.length));
      // 不对的数字当 0 级
      expect(douyuMedalColor(-3), 0x727272);
    });

    test("41 级起有金边，低的没有", () {
      for (var level in [0, 1, 20, 40]) {
        expect(douyuMedalRim(level), isNull, reason: "$level 级");
      }
      for (var level in [41, 45, 46, 51, 59, 60, 61, 66]) {
        expect(douyuMedalRim(level), 0xFFD23F, reason: "$level 级");
      }
    });
  });

  group("直播间自己的小图标", () {
    test("按房间号取；房间号 0（个人特权的图标）、没开的、不是 https 的不收", () {
      var icons = parseDouyuMedalIcons(
        _config([
          // 按个人特权发的，不分直播间
          _item("https://sta-op.douyucdn.cn/personal.webp", {"0": 1}),
          _item(_a, {"111": 1, "222": 1, "333": 0, "abc": 1}),
          // 一个房间有两项时用前面的
          _item(_b, {"222": 1, "444": "1"}, id: "2"),
          _item("http://sta-op.douyucdn.cn/plain.png", {"555": 1}, id: "3"),
          _item(null, {"666": 1}, id: "4"),
          _item(_b, const [], id: "5"),
        ]),
      )!;
      expect(icons, {"111": _a, "222": _a, "444": _b});
    });

    test("包了一层 callback(...) 的也认；格式不认识时是 null", () {
      var wrapped = "fansMedalConfigV5(${_config([
        _item(_a, {"111": 1}),
      ])});";
      expect(parseDouyuMedalIcons(wrapped), {"111": _a});
      // 没有 data 这一层的
      expect(
        parseDouyuMedalIcons(
          json.encode({
            "fansMedals": [
              _item(_b, {"9": 1}),
            ],
          }),
        ),
        {"9": _b},
      );
      expect(parseDouyuMedalIcons(_config([])), isEmpty);
      for (var bad in ["", "not json", "[]", "{", '{"data":{"fansMedals":3}}']) {
        expect(parseDouyuMedalIcons(bad), isNull, reason: bad);
      }
    });

    test("读一次配置，所有直播间共用；12 小时内不再读", () async {
      var requested = <String>[];
      DouyuMedalIcons.debugFetch = (url) async {
        requested.add(url);
        return _config([
          _item(_a, {"111": 1}),
        ]);
      };
      expect(DouyuMedalIcons.of("111"), isNull);
      // 同时进两个直播间：只读一次
      await Future.wait([DouyuMedalIcons.ensure(), DouyuMedalIcons.ensure()]);
      expect(requested, [DouyuMedalIcons.kUrl]);
      expect(DouyuMedalIcons.of("111"), _a);
      expect(DouyuMedalIcons.of("222"), isNull);
      expect(DouyuMedalIcons.of(null), isNull);
      await DouyuMedalIcons.ensure();
      expect(requested, hasLength(1));
    });

    test("读不到、格式不认识：没有小图标，不报错，10 分钟内不再读", () async {
      var count = 0;
      DouyuMedalIcons.debugFetch = (url) async {
        count++;
        throw StateError("offline");
      };
      await DouyuMedalIcons.ensure();
      expect(DouyuMedalIcons.of("111"), isNull);
      await DouyuMedalIcons.ensure();
      expect(count, 1);

      DouyuMedalIcons.debugReset();
      DouyuMedalIcons.debugFetch = (url) async => "<html>404</html>";
      await DouyuMedalIcons.ensure();
      expect(DouyuMedalIcons.of("111"), isNull);
    });
  });
}
