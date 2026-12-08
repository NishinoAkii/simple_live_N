import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/youtube_parser.dart';
import 'package:simple_live_core/src/model/live_category_result.dart';
import 'package:simple_live_core/src/model/live_room_item.dart';

/// 读 YouTube 接口：[body] 不带 context；[visitorData] 为第一次回答里的访客标识
typedef YouTubeBrowse =
    Future<dynamic> Function(Map<String, dynamic> body, {String? visitorData});

/// YouTube 首页（官方“直播”频道页）的翻页。
///
/// 频道页本身没有下一页，只有几个栏目（正在直播、新闻、游戏、体育，各十来个）。
/// 第二页起读“正在直播”栏目的完整列表：按令牌翻页，且令牌要和第一次回答里的
/// visitorData 一起发，否则回答是空的。已经显示过的频道跳过，
/// 每页至少凑 [minItems] 个，最多请求 [maxRequests] 次。
class YouTubeHomePager {
  YouTubeHomePager({
    required this.browse,
    required this.parse,
    required this.destination,
  });

  final YouTubeBrowse browse;

  /// 解析回答里正在直播的频道（站点顺带记下各频道对应的视频）
  final List<LiveRoomItem> Function(dynamic response) parse;

  /// 官方“直播”频道的 ID
  final String destination;

  static const int minItems = 15;
  static const int maxRequests = 3;

  /// “正在直播”栏目在频道页上的参数（频道页上找不到时用它）
  static const String kLiveNowParams = "EgdsaXZldGFikgEDCKEK";

  int _generation = 0;
  final Set<String> _shown = {};
  String _params = kLiveNowParams;
  bool _started = false;
  String? _token;
  String? _visitor;
  bool _done = false;

  Future<LiveCategoryResult> page(int page) async {
    if (page <= 1) {
      _generation++;
      _shown.clear();
      _started = false;
      _token = null;
      _visitor = null;
      _done = false;
      var result = await browse({"browseId": destination});
      var items = parse(result);
      _shown.addAll(items.map((e) => e.roomId));
      _params = liveNowShelfParams(result, destination) ?? kLiveNowParams;
      return LiveCategoryResult(hasMore: true, items: items);
    }
    var generation = _generation;
    var items = <LiveRoomItem>[];
    var requests = 0;
    while (items.length < minItems && !_done && requests < maxRequests) {
      dynamic result;
      if (!_started) {
        result = await browse({"browseId": destination, "params": _params});
      } else {
        result = await browse({"continuation": _token}, visitorData: _visitor);
      }
      requests++;
      if (generation != _generation) {
        // 读的时候首页刷新了
        return LiveCategoryResult(hasMore: false, items: []);
      }
      _started = true;
      _visitor ??= _visitorData(result);
      _token = ytContinuationToken(result);
      _done = _token == null;
      for (var item in parse(result)) {
        if (_shown.add(item.roomId)) {
          items.add(item);
        }
      }
    }
    CoreLog.i(
      "YouTube 首页：读“正在直播”栏目 $requests 次，新增 ${items.length} 个直播"
      "${_done ? "，已到末尾" : ""}",
    );
    return LiveCategoryResult(hasMore: !_done, items: items);
  }

  static String? _visitorData(dynamic result) {
    var value = result is Map
        ? (result["responseContext"]?["visitorData"]?.toString())
        : null;
    return value == null || value.isEmpty ? null : value;
  }
}

/// 频道页上第一个有正在直播视频的栏目（即“正在直播”）的参数
String? liveNowShelfParams(dynamic response, String destination) {
  for (var shelf in ytFindAll(response, "richShelfRenderer")) {
    if (shelf is! Map) {
      continue;
    }
    var endpoint = shelf["endpoint"]?["browseEndpoint"];
    if (endpoint is! Map || endpoint["browseId"] != destination) {
      continue;
    }
    var params = endpoint["params"]?.toString() ?? "";
    if (params.isNotEmpty && parseYouTubeLiveVideos(shelf).isNotEmpty) {
      return params;
    }
  }
  return null;
}
