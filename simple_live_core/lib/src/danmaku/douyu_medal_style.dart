import 'dart:convert';

import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/core_text.dart';
import 'package:simple_live_core/src/common/http_client.dart';

/// 斗鱼粉丝牌的样子（按网页端的 dy-fan-medal，2026-12-02 核对）。
///
/// 网页上每档等级一张底图，41 级起带一圈金边；这里取各档底图的主色，不下载底图。
/// 少数直播间有自己的小图标，放在牌子最前面，见 [DouyuMedalIcons]

/// 各档从哪一级开始、底色 0xRRGGBB，从高到低
const List<(int, int)> _tiers = [
  (61, 0xB8860B), // 超级粉丝 S1～S6：金
  (60, 0xB99DD3), // 水晶
  (51, 0x2E2332), // 星空黑
  (46, 0xFB9A03), // 金橙
  (41, 0xF14C01), // 橙红
  (36, 0xAE34ED), // 紫
  (31, 0xD31980), // 洋红
  (26, 0xE12845), // 红
  (21, 0xF1611E), // 橙
  (16, 0x6C67D7), // 靛
  (11, 0x3980D1), // 蓝
  (6, 0x249EA6), // 青
  (1, 0x4BB26F), // 绿
];

/// 0 级（没点亮）的灰
const int _grey = 0x727272;

/// 金边
const int _gold = 0xFFD23F;

/// [level] 级粉丝牌的底色 0xRRGGBB
int douyuMedalColor(int level) {
  for (var (from, color) in _tiers) {
    if (level >= from) {
      return color;
    }
  }
  return _grey;
}

/// [level] 级粉丝牌的描边 0xRRGGBB：41 级起是金边，低的没有（null）
int? douyuMedalRim(int level) => level >= 41 ? _gold : null;

/// 直播间自己的粉丝牌小图标。
///
/// 在网页端的公开配置 fans_medal_web_v5.json 里（不用登录），只有少数直播间有
/// （2026-12-02：87 个房间）。进直播间时在后台读一次，所有直播间共用，12 小时后过期；
/// 失败后 10 分钟内不再读。没读到时牌子只是没有小图标
class DouyuMedalIcons {
  DouyuMedalIcons._();

  static const String kUrl =
      "https://wconf.douyucdn.cn/resource/common/fans_medal_web_v5.json";
  static const Duration _ttl = Duration(hours: 12);
  static const Duration _retryAfter = Duration(minutes: 10);

  static Map<String, String>? _icons;
  static DateTime? _loadedAt;
  static DateTime? _failedAt;
  static Future<void>? _loading;

  /// 测试用：替换网络请求
  static Future<String> Function(String url)? debugFetch;

  static Future<String> _fetch(String url) {
    if (debugFetch != null) {
      return debugFetch!(url);
    }
    return HttpClient.instance.getText(
      url,
      queryParameters: {},
      header: {
        "Referer": "https://www.douyu.com/",
        "User-Agent":
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36",
      },
    );
  }

  /// 房间 [roomId] 的小图标地址，没有、还没读到时为 null
  static String? of(String? roomId) =>
      roomId == null ? null : _icons?[roomId];

  /// 需要时在后台读一次。读过且没过期、正在读、刚失败过时什么都不做
  static Future<void> ensure() {
    var now = DateTime.now();
    if (_loading != null) {
      return _loading!;
    }
    if (_icons != null &&
        _loadedAt != null &&
        now.difference(_loadedAt!) < _ttl) {
      return Future.value();
    }
    if (_failedAt != null && now.difference(_failedAt!) < _retryAfter) {
      return Future.value();
    }
    return _loading = _load().whenComplete(() => _loading = null);
  }

  static Future<void> _load() async {
    try {
      var icons = parseDouyuMedalIcons(await _fetch(kUrl));
      if (icons == null) {
        throw StateError("斗鱼粉丝牌配置的格式不认识".t);
      }
      _icons = icons;
      _loadedAt = DateTime.now();
      _failedAt = null;
    } catch (e) {
      CoreLog.error(e);
      _failedAt = DateTime.now();
    }
  }

  /// 测试用：清空缓存
  static void debugReset() {
    _icons = null;
    _loadedAt = null;
    _failedAt = null;
    _loading = null;
  }
}

/// 配置里“房间号 → 小图标地址”的部分，格式不认识时为 null。
///
/// fansMedals 的每一项：resource.webHdPic 是图标，room_ids_v2 是用它的房间
/// （房间号 → 1）。房间号 0 的那些是按个人特权发的图标，不分直播间，不收。
/// 一个房间有几项时用前面的（网页端也是取第一项）。
/// [text] 是 JSON，或者 callback(JSON) 这样包了一层的
Map<String, String>? parseDouyuMedalIcons(String text) {
  dynamic root;
  try {
    var start = text.indexOf("{");
    var end = text.lastIndexOf("}");
    if (start < 0 || end <= start) {
      return null;
    }
    root = json.decode(text.substring(start, end + 1));
  } catch (_) {
    return null;
  }
  var data = root is Map && root["data"] is Map ? root["data"] : root;
  var medals = data is Map ? data["fansMedals"] : null;
  if (medals is! List) {
    return null;
  }
  var icons = <String, String>{};
  for (var item in medals) {
    if (item is! Map) {
      continue;
    }
    var resource = item["resource"];
    var url = resource is Map ? resource["webHdPic"] : null;
    var rooms = item["room_ids_v2"];
    if (url is! String || !url.startsWith("https://") || rooms is! Map) {
      continue;
    }
    for (var entry in rooms.entries) {
      var room = "${entry.key}";
      var on = entry.value;
      if (room == "0" ||
          int.tryParse(room) == null ||
          on == null ||
          on == 0 ||
          on == false ||
          on == "") {
        continue;
      }
      icons.putIfAbsent(room, () => url);
    }
  }
  return icons;
}
