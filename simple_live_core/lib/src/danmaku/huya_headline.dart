import 'dart:async';
import 'dart:collection';

import 'package:html_unescape/html_unescape.dart';
import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/danmaku/huya_danmaku.dart';
import 'package:simple_live_core/src/model/live_message.dart';
import 'package:simple_live_core/src/model/tars/huya_headline.dart';
import 'package:tars_dart/tars/net/base_tars_http.dart';

/// 虎牙“上头条”当作 SC。
///
/// - 进直播间时读一次接口（wupui.getHeadLineMessageBoard，匿名即可，每页 50 条）；
/// - 之后靠推送：“live:主播uid”消息组的 uri 2001314（GameEventMessageBoardPanel）。
///   推送里有没有完整列表还没有样本，所以推送里的条目照发，同时排一次重读；
///   空的面板（最后一条结束时的收起通知）不清掉已有的 SC，SC 按结束时间自然到期；
/// - id 用 lMessageId，时间用 mExt.lExpireTime（结束时刻）减 iTotalSec，
///   不用“现在 + 倒计时”现算，每次读到的同一条 id 和时间都一样。
///
/// 上头条是用道具礼物买的，礼物广播里也有它。SC 带上 [LiveSuperChatMessage.giftKey]，
/// 礼物页合计时按它去掉礼物里已经算过的

/// 上头条面板的推送
const int kHuyaHeadlineUri = 2001314;

/// 聊天里上头条的那条普通弹幕的后缀，形如“……（来自10元上头条）”
final RegExp kHuyaHeadlineChatSuffix = RegExp(r'[（(]来自.{1,12}?上头条[）)]');

/// SC 卡片的颜色（上半浅色、下半深色），按档位。取自网页端样式表（2–5 档）的
/// 浅色进度条和浅色主题文字色，去掉透明度；1 档没有样式，用 2 档的
const Map<int, (String, String)> kHuyaHeadlineColors = {
  2: ("#B9DDF2", "#2789C0"),
  3: ("#B8CAFF", "#3360FF"),
  4: ("#D4C0FD", "#6E30F2"),
  5: ("#F4CCA5", "#983B0D"),
};

final HtmlUnescape _unescape = HtmlUnescape();

/// 一条上头条 → SC；没有 id（lMessageId）时为 null。
///
/// [pid] 是主播 uid，id 为“huya:主播uid:lMessageId”。
/// 价格：实付 iCostPay（分）大于 0 时按它换成元，否则用档位价 iCost（元）。
/// 时间：结束时刻是 mExt.lExpireTime，开始时刻是结束时刻减 iTotalSec；
/// 没有 lExpireTime 时用 [now] 加剩余秒数
LiveSuperChatMessage? huyaHeadlineSuperChat(
  HuyaMessageBoardInfo info,
  int pid, {
  DateTime? now,
}) {
  if (info.lMessageId <= 0) {
    return null;
  }
  var expire = int.tryParse(info.mExt["lExpireTime"] ?? "") ?? 0;
  var end = expire > 0
      ? DateTime.fromMillisecondsSinceEpoch(expire * 1000)
      : (now ?? DateTime.now()).add(Duration(seconds: info.iCountDown));
  var start = end.subtract(Duration(seconds: info.iTotalSec));
  var colors =
      kHuyaHeadlineColors[info.iLevel] ??
      (info.iLevel > 5 ? kHuyaHeadlineColors[5]! : kHuyaHeadlineColors[2]!);
  var user = info.tMessageUser;
  var name = _unescape.convert(user.sNick).trim();
  var message = _unescape.convert(info.sContent).trim();
  // 道具礼物广播里的主播 uid 是被上头条的主播，优先用条目里的
  var target = int.tryParse(info.mExt["lPid"] ?? "") ?? 0;
  if (target <= 0) {
    target = info.tTarUser.lUid > 0 ? info.tTarUser.lUid : pid;
  }
  var item = int.tryParse(info.mExt["iItemType"] ?? "") ?? 0;
  return LiveSuperChatMessage(
    id: "huya:$pid:${info.lMessageId}",
    userName: name.isEmpty && user.lUid > 0 ? "${user.lUid}" : name,
    face: liveEmoteUrl(user.sAvatar),
    message: message,
    price: info.iCostPay > 0 ? (info.iCostPay / 100).round() : info.iCost,
    startTime: start,
    endTime: end,
    backgroundColor: colors.$1,
    backgroundBottomColor: colors.$2,
    emotes: parseHuyaEmotes(message, packages: HuyaRoomEmotes.of(pid)),
    userId: liveUserId(user.lUid),
    giftKey: item > 0 && user.lUid > 0
        ? "huya:$target:${user.lUid}:$item"
        : null,
  );
}

/// 面板里的全部上头条 → SC（没有 id 的跳过，同一 id 只留一条）
List<LiveSuperChatMessage> huyaHeadlineSuperChats(
  HuyaMessageBoardPanel panel,
  int pid, {
  DateTime? now,
}) {
  var seen = <String>{};
  return [
    for (var info in panel.vGameEventMessageBoardInfo)
      if (huyaHeadlineSuperChat(info, pid, now: now) case var sc?)
        if (seen.add(sc.id!)) sc,
  ];
}

/// 读上头条列表（匿名的 wupui 接口）
class HuyaHeadlineBoard {
  /// 每页条数：网页端用 10，大直播间低档的会被挤出去，实测 50 有效
  static const int kPageSize = 50;

  /// 一次最多读几页
  static const int kMaxPages = 3;

  /// 单独的 wup 入口（测试里换掉它的 dio.httpClientAdapter）。
  /// 连接、发送、等回复的时限是 5、5、8 秒，不用 tars_dart 默认的时限
  late final BaseTarsHttp client = () {
    var http = BaseTarsHttp(
      "https://wup.huya.com",
      "wupui",
      headers: {
        "Origin": "https://www.huya.com",
        "Referer": "https://www.huya.com/",
        "User-Agent":
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36",
      },
    );
    http.dio.options
      ..connectTimeout = const Duration(seconds: 5)
      ..sendTimeout = const Duration(seconds: 5)
      ..receiveTimeout = const Duration(seconds: 8);
    return http;
  }();

  /// 主播 [pid] 的直播间里当前的上头条，按开始时间从新到旧。
  /// 一页正好 [pageSize] 条时接着读下一页，最多 [kMaxPages] 页。出错时抛异常
  Future<List<LiveSuperChatMessage>> fetch(
    int pid, {
    int pageSize = kPageSize,
  }) async {
    var result = <LiveSuperChatMessage>[];
    var seen = <String>{};
    var offset = "";
    for (var page = 0; page < kMaxPages; page++) {
      var req = HuyaGetMessageBoardReq()
        ..lPid = pid
        ..sOffset = offset
        ..iPageSize = pageSize;
      req.tId.sHuYaUA = "webh5&0.1.0&websocket";
      var rsp = await client.tupRequest(
        "getHeadLineMessageBoard",
        req,
        HuyaGetMessageBoardRsp(),
      );
      var list = rsp.tMessageBoardPanel.vGameEventMessageBoardInfo;
      for (var sc in huyaHeadlineSuperChats(rsp.tMessageBoardPanel, pid)) {
        if (seen.add(sc.id!)) {
          result.add(sc);
        }
      }
      if (list.length < pageSize || list.last.sOffset.isEmpty) {
        break;
      }
      offset = list.last.sOffset;
    }
    result.sort((a, b) => b.startTime.compareTo(a.startTime));
    return result;
  }
}

/// 记住发过的上头条 id（最多 [maxCount] 个），同一条只发一次
class HuyaHeadlineSeen {
  HuyaHeadlineSeen({this.maxCount = 2048});

  final int maxCount;
  final LinkedHashSet<String> _ids = LinkedHashSet();

  /// 记下 [id]，没见过时返回 true
  bool add(String id) {
    if (!_ids.add(id)) {
      return false;
    }
    while (_ids.length > maxCount) {
      _ids.remove(_ids.first);
    }
    return true;
  }

  void clear() => _ids.clear();
}

/// 推送触发的重读：收到后等 [debounce] 再读（这段时间里再来的合成一次），
/// 两次读之间至少隔 [minGap]，不够时等到够了再读。正在读时来的，读完再排一次
class HuyaHeadlineRefresher {
  HuyaHeadlineRefresher({
    required this.fetch,
    required this.onResult,
    this.debounce = const Duration(milliseconds: 1500),
    this.minGap = const Duration(seconds: 10),
    DateTime Function()? clock,
    Timer Function(Duration delay, void Function() callback)? timer,
  }) : _clock = clock ?? DateTime.now,
       _timer = timer ?? Timer.new;

  final Future<List<LiveSuperChatMessage>> Function() fetch;
  final void Function(List<LiveSuperChatMessage> list) onResult;
  final Duration debounce;
  final Duration minGap;
  final DateTime Function() _clock;
  final Timer Function(Duration delay, void Function() callback) _timer;

  Timer? _pending;
  DateTime? _lastFetch;
  bool _busy = false;
  bool _again = false;
  bool _closed = false;

  /// 排一次重读（已经排着的不重复排）
  void schedule() {
    if (_closed) {
      return;
    }
    if (_busy) {
      _again = true;
      return;
    }
    if (_pending != null) {
      return;
    }
    var delay = debounce;
    var last = _lastFetch;
    if (last != null) {
      var left = minGap - _clock().difference(last);
      if (left > delay) {
        delay = left;
      }
    }
    _pending = _timer(delay, _run);
  }

  Future<void> _run() async {
    _pending = null;
    if (_closed) {
      return;
    }
    _busy = true;
    _lastFetch = _clock();
    try {
      var list = await fetch();
      if (!_closed) {
        onResult(list);
      }
    } catch (e) {
      CoreLog.w("虎牙：上头条重读失败（${e.runtimeType}）");
    } finally {
      _busy = false;
    }
    if (_again) {
      _again = false;
      schedule();
    }
  }

  /// 不再重读（离开直播间）
  void close() {
    _closed = true;
    _pending?.cancel();
    _pending = null;
  }
}
