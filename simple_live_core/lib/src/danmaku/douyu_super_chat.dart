import 'dart:collection';
import 'dart:convert';

import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/core_text.dart';
import 'package:simple_live_core/src/danmaku/douyu_danmaku.dart';
import 'package:simple_live_core/src/danmaku/douyu_emotes.dart';
import 'package:simple_live_core/src/danmaku/douyu_gifts.dart';
import 'package:simple_live_core/src/model/live_message.dart';

/// 斗鱼的高能弹幕（付费留言，含平台赠送的免费高能），按 SC 显示。
///
/// 弹幕连接上有两种推送：
/// - `comm_chatmsg` 且 `btype=voiceDanmu`：房间广播，带房间号 `rid`、事件 ID `vrid`、
///   档位价 `cprice` 和实付 `crealPrice`（单位分）、停留秒数 `cet`、颜色档 `danmucr`，
///   发送人的资料在内嵌的 `chatmsg` 里。`btype=pandora` 是开箱通知（价格为 0），
///   开出的礼物另有 `dgb`，不出 SC；
/// - `voice_trlt`：高能队列的变动，`mtype` 1 为全量、2 为新增、其他为移除，
///   条目里的 `vrId` 与 `vrid` 相同。
///
/// 进房时的队列读网页接口 queryQueue（[parseDouyuVoiceQueue]），字段名另成一套。
///
/// 做法参考 Otiosum-coder/dart_simple_live（GPL-3.0）douyu_danmaku.dart 的
/// `_handleCommChatMsg`、`_handleVoiceTrlt`、`parseSuperChatQueue`：两种推送共用一个出口，
/// 按 vrid 去重（10 分钟、最多 2048 个），免费高能也出卡。档位价和停留时间
/// （10 元 30 秒、30 元 60 秒、50 元 120 秒、100 元 300 秒）按
/// forzenfox/douyu-monitor（MIT）tests/data/superChatTestData.txt 的实抓。

String _unescape(String value) =>
    value.replaceAll("@S", "/").replaceAll("@A", "@");

/// STT 包体按一层解析成“键 → 值”，每个值只反转义一次。
/// 内嵌的包（如 comm_chatmsg 的 chatmsg）把值再交给本函数解析。
/// 与 [DouyuDanmaku.sttToJObject] 不同，正文和地址里的 // 保持原样
Map<String, String> douyuSttFields(String body) {
  var out = <String, String>{};
  for (var part in body.split("/")) {
    var i = part.indexOf("@=");
    if (i <= 0) {
      continue;
    }
    out[part.substring(0, i)] = _unescape(part.substring(i + 2));
  }
  return out;
}

/// STT 列表的各项，每项反转义一次后可交给 [douyuSttFields]。
/// [value] 本身是一个包（含未转义的 `@=`）时只有这一项
List<String> douyuSttItems(String value) {
  if (value.contains("@=")) {
    return [value];
  }
  return [
    for (var part in value.split("/"))
      if (part.isNotEmpty) _unescape(part),
  ];
}

/// 数字、数字字符串都认；空的、读不出的为 null
int? _int(dynamic value) {
  if (value is num) {
    return value.round();
  }
  var text = "${value ?? ""}".trim();
  if (text.isEmpty) {
    return null;
  }
  return int.tryParse(text) ?? double.tryParse(text)?.round();
}

/// [keys] 中第一个有值的字段（去掉首尾空白），都没有时为空串
String _pick(Map item, List<String> keys) {
  for (var key in keys) {
    var value = item[key];
    if (value == null) {
      continue;
    }
    var text = "$value".trim();
    if (text.isNotEmpty && text != "null") {
      return text;
    }
  }
  return "";
}

/// 时间戳：大于 10^11 的按毫秒，其余按秒；没有或不大于 0 时为 null
DateTime? _epoch(int? value) {
  if (value == null || value <= 0) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch(
    value > 100000000000 ? value : value * 1000,
  );
}

/// 实付 [paid] 和档位价 [listed]（单位分）。实付为 0、档位价大于 0 的是免费高能；
/// 两者都为 0（开箱通知一类）或读不出时不算高能，返回 null
({int paid, int listed})? _price(dynamic paid, dynamic listed) {
  var p = _int(paid) ?? _int(listed);
  var l = _int(listed) ?? p;
  if (p == null || l == null || p < 0 || (p == 0 && l <= 0)) {
    return null;
  }
  return (paid: p, listed: l);
}

/// 分换成整元（四舍五入）。现有档位都是整元，出现零头时记一条日志
int _yuan(int fen) {
  if (fen % 100 != 0) {
    CoreLog.w("斗鱼高能弹幕的金额不是整元：$fen 分");
  }
  return (fen / 100).round();
}

String? _id(String value) => value.isEmpty ? null : value;

String _name(String value) => value.isEmpty ? "神秘人".t : value;

/// 房间号 [rid] 为空，或与 [roomId] 相同
bool _sameRoom(dynamic rid, String roomId) {
  var value = "${rid ?? ""}".trim();
  return value.isEmpty || roomId.isEmpty || value == roomId;
}

/// 开始时间：服务器时间 [server] 不晚于本机时间 [now] 且相差不到 10 分钟时用它，
/// 否则用本机时间
DateTime _start(DateTime? server, DateTime now) {
  if (server == null || server.isAfter(now)) {
    return now;
  }
  return now.difference(server) < const Duration(minutes: 10) ? server : now;
}

/// 卡片的颜色（上半截浅、下半截深），取哔哩哔哩同色 SC 的配色：
/// [danmucr] 1 蓝（30 元档）、2 红（1000 元档）、3 黄（100 元档）。
/// 没有 [danmucr] 时按档位价 [fen] 分：满 50 元为红，其余为蓝
({String top, String bottom}) douyuSuperChatColors(int? danmucr, int fen) {
  var tier = danmucr ?? 0;
  if (tier < 1 || tier > 3) {
    tier = fen >= 5000 ? 2 : 1;
  }
  return switch (tier) {
    2 => (top: "#FFE7E4", bottom: "#E54D4D"),
    3 => (top: "#FFF1C5", bottom: "#E2B52B"),
    _ => (top: "#EDF5FF", bottom: "#2A60B2"),
  };
}

/// SC 包成弹幕连接的消息；[badges] 是发送人的身份（只有 comm_chatmsg 带）
LiveMessage douyuSuperChatMessage(
  LiveSuperChatMessage sc, {
  List<LiveBadge>? badges,
}) => LiveMessage(
  type: LiveMessageType.superChat,
  userName: sc.userName,
  message: sc.message,
  color: LiveMessageColor.white,
  face: sc.face.isEmpty ? null : sc.face,
  data: sc,
  emotes: sc.emotes,
  badges: badges,
  userId: sc.userId,
);

/// 一条 comm_chatmsg（由 [douyuSttFields] 解出）→ SC 消息。
/// 不是高能（btype 不为 voiceDanmu）、别的房间的、没有正文或价格的返回 null。
/// - 价格：实付按分换成整元；免费高能的 priceText 为“免费”，不计入合计；
/// - 时间：服务器时间 now 见 [_start]，停留 cet 秒（没有时 60 秒）；
/// - [now] 是收到的时间，[room] 是房间的表情
LiveMessage? parseDouyuVoiceDanmu(
  Map<String, String> msg, {
  required String roomId,
  required DateTime now,
  Map<String, LiveEmote>? room,
}) {
  if (msg["btype"] != "voiceDanmu" || !_sameRoom(msg["rid"], roomId)) {
    return null;
  }
  var chat = douyuSttFields(msg["chatmsg"] ?? "");
  var text = (chat["txt"] ?? "").trim();
  var price = _price(msg["crealPrice"], msg["cprice"]);
  if (text.isEmpty || price == null) {
    return null;
  }
  var seconds = _int(msg["cet"]) ?? 0;
  var start = _start(_epoch(_int(msg["now"])), now);
  var colors = douyuSuperChatColors(_int(msg["danmucr"]), price.listed);
  var sc = LiveSuperChatMessage(
    id: _id((msg["vrid"] ?? "").trim()),
    userName: _name((chat["nn"] ?? "").trim()),
    face: douyuAvatarUrl((chat["ic"] ?? "").trim()),
    message: text,
    emotes: parseDouyuEmotes(text, room: room),
    price: _yuan(price.paid),
    priceText: price.paid == 0 ? "免费".t : null,
    startTime: start,
    endTime: start.add(Duration(seconds: seconds > 0 ? seconds : 60)),
    backgroundColor: colors.top,
    backgroundBottomColor: colors.bottom,
    userId: liveUserId(msg["uid"]) ?? liveUserId(chat["uid"]),
    giftKey:
        douyuPaidKey(msg["uid"], price.paid) ??
        douyuPaidKey(chat["uid"], price.paid),
  );
  return douyuSuperChatMessage(sc, badges: DouyuDanmaku.parseChatBadges(chat));
}

/// 高能队列的一项（voice_trlt 的条目、queryQueue 的一项）→ SC；没有正文或价格的返回 null。
/// 两边的字段名不同，别名都认：
/// - ID：vrId、vrid、voiceRecordId；昵称：un、userNick、nn；头像：uat、userIcon、ic；
/// - 正文 content，为空的语音高能（isVoc=1）写“（语音弹幕）”；
/// - 实付 realPrice、档位价 price（单位分）；
/// - 结束 etimeV2、expireV2At、etime；开始 acptime，没有时为结束减去停留秒数
///   （stime、hoverTime，没有时 60 秒），都没有时为 [now]。已结束的照样返回
LiveSuperChatMessage? parseDouyuVoiceItem(
  Map item, {
  required DateTime now,
  Map<String, LiveEmote>? room,
}) {
  var price = _price(item["realPrice"], item["price"]);
  var text = _pick(item, const ["content"]);
  if (text.isEmpty && _int(item["isVoc"]) == 1) {
    text = "（语音弹幕）".t;
  }
  if (text.isEmpty || price == null) {
    return null;
  }
  var seconds = _int(_pick(item, const ["stime", "hoverTime"])) ?? 0;
  var stay = Duration(seconds: seconds > 0 ? seconds : 60);
  var end = _epoch(_int(_pick(item, const ["etimeV2", "expireV2At", "etime"])));
  var start =
      _epoch(_int(_pick(item, const ["acptime"]))) ??
      end?.subtract(stay) ??
      now;
  if (end == null || !end.isAfter(start)) {
    end = start.add(stay);
  }
  var colors = douyuSuperChatColors(null, price.listed);
  return LiveSuperChatMessage(
    id: _id(_pick(item, const ["vrId", "vrid", "voiceRecordId"])),
    userName: _name(_pick(item, const ["un", "userNick", "nn"])),
    face: douyuAvatarUrl(_pick(item, const ["uat", "userIcon", "ic"])),
    message: text,
    emotes: parseDouyuEmotes(text, room: room),
    price: _yuan(price.paid),
    priceText: price.paid == 0 ? "免费".t : null,
    startTime: start,
    endTime: end,
    backgroundColor: colors.top,
    backgroundBottomColor: colors.bottom,
    userId: liveUserId(item["uid"]),
    giftKey: douyuPaidKey(item["uid"], price.paid),
  );
}

/// 一项：对象、JSON 对象字符串或 STT 包；都不是时为 null
Map? _voiceItem(dynamic item) {
  if (item is Map) {
    return item;
  }
  if (item is! String) {
    return null;
  }
  var text = item.trim();
  if (text.startsWith("{")) {
    try {
      var value = json.decode(text);
      return value is Map ? value : null;
    } catch (_) {
      return null;
    }
  }
  return text.contains("@=") ? douyuSttFields(text) : null;
}

/// 队列的各项：JSON 数组（项可以是 JSON 字符串）、单个对象或 STT 列表
List<Map> _voiceItems(dynamic list) {
  var value = list;
  if (value is String) {
    var text = value.trim();
    if (!text.startsWith("[") && !text.startsWith("{")) {
      return [
        for (var item in douyuSttItems(text))
          if (item.contains("@=")) douyuSttFields(item),
      ];
    }
    try {
      value = json.decode(text);
    } catch (_) {
      return const [];
    }
  }
  return [
    for (var item in value is List ? value : [value])
      if (_voiceItem(item) case var map?) map,
  ];
}

/// 逐项解析，坏的项跳过
List<LiveSuperChatMessage> _parseItems(
  Iterable<Map> items, {
  required String roomId,
  required DateTime now,
  Map<String, LiveEmote>? room,
}) {
  var out = <LiveSuperChatMessage>[];
  var seen = <String>{};
  for (var item in items) {
    try {
      if (!_sameRoom(item["rid"], roomId)) {
        continue;
      }
      var sc = parseDouyuVoiceItem(item, now: now, room: room);
      if (sc != null && (sc.id == null || seen.add(sc.id!))) {
        out.add(sc);
      }
    } catch (e) {
      CoreLog.error(e);
    }
  }
  return out;
}

/// 一条 voice_trlt（由 [douyuSttFields] 解出）→ 新增的高能。
/// 只认 mtype=2：全量（1）在匿名连接上无法确定属于哪个房间，其他值是移除。
/// 外层或条目带的 rid 与 [roomId] 不同的不要
List<LiveSuperChatMessage> parseDouyuVoiceTrlt(
  Map<String, String> msg, {
  required String roomId,
  required DateTime now,
  Map<String, LiveEmote>? room,
}) {
  if (_int(msg["mtype"]) != 2 || !_sameRoom(msg["rid"], roomId)) {
    return const [];
  }
  return _parseItems(
    _voiceItems(msg["list"] ?? ""),
    roomId: roomId,
    now: now,
    room: room,
  );
}

/// 网页的高能队列（queryQueue 的返回或其中的 data）→ SC。
/// data 的每项是 JSON 字符串或对象，坏的项跳过，同一个 ID 只留一次
List<LiveSuperChatMessage> parseDouyuVoiceQueue(
  dynamic data, {
  String roomId = "",
  required DateTime now,
  Map<String, LiveEmote>? room,
}) {
  var value = data;
  if (value is Map && value.containsKey("data")) {
    value = value["data"];
  }
  if (value == null || value == "") {
    return const [];
  }
  return _parseItems(_voiceItems(value), roomId: roomId, now: now, room: room);
}

/// 一条弹幕连接上出过卡的高能 ID（vrid）。comm_chatmsg 和 voice_trlt 会送同一条，按 ID 只出一次。
/// 记 [kWindow] 内的，最多 [kMax] 个，重复的不续期；换房间时清空。
/// 计时用 [Stopwatch]，不受修改系统时间的影响
class DouyuSuperChatIds {
  static const Duration kWindow = Duration(minutes: 10);
  static const int kMax = 2048;

  /// [elapsed] 是单调递增的计时（测试里换成假的）
  DouyuSuperChatIds({Duration Function()? elapsed})
    : _elapsed = elapsed ?? _stopwatch();

  static Duration Function() _stopwatch() {
    var watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final Duration Function() _elapsed;
  final LinkedHashMap<String, Duration> _seen = LinkedHashMap();
  String _roomId = "";

  /// 记着的 ID 个数
  int get length => _seen.length;

  /// 记下 [id]：没出过时返回 true，出过的返回 false。[roomId] 与上次不同时先清空
  bool add(String id, {String roomId = ""}) {
    if (roomId != _roomId) {
      _seen.clear();
      _roomId = roomId;
    }
    var now = _elapsed();
    // 按记下的先后排列，从最早的开始清过期的
    while (_seen.isNotEmpty && now - _seen.values.first >= kWindow) {
      _seen.remove(_seen.keys.first);
    }
    if (_seen.containsKey(id)) {
      return false;
    }
    if (_seen.length >= kMax) {
      _seen.remove(_seen.keys.first);
    }
    _seen[id] = now;
    return true;
  }

  void clear() {
    _seen.clear();
    _roomId = "";
  }
}
