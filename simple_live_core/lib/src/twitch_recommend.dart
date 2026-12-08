import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/model/live_category_result.dart';
import 'package:simple_live_core/src/model/live_room_item.dart';

/// Twitch 拒绝按游标翻页：回答里的错误码是 IntegrityCheckFailed（要网页上的完整性校验）
class TwitchIntegrityError implements Exception {
  const TwitchIntegrityError();

  @override
  String toString() => "Twitch integrity check failed";
}

/// Twitch 首页（全站正在直播，按观看人数）的翻页。
///
/// 匿名请求一次最多 30 个，按游标读下一页时 Twitch 要完整性校验（IntegrityCheckFailed）。
/// 所以第二页起：
/// - 登录了先带登录令牌按游标读；Twitch 仍然要校验或者出错时，这次刷新之内不再试；
/// - 否则读观看人数靠前的分类，每次 [gamesPerBatch] 个分类、各取前 30 个直播，
///   去掉已经显示的，按观看人数排好，每页给 [pageSize] 个，最多读到第 [maxGames] 个分类。
class TwitchRecommendPager {
  TwitchRecommendPager({
    required this.fetchTop,
    required this.fetchGames,
    required this.fetchGameStreams,
  });

  /// 全站的前 30 个直播和最后一个的游标（没有下一页时为 null）。[after] 为 null 时是第一页；
  /// [login] 为 true 时带登录令牌（要完整性校验时抛出 [TwitchIntegrityError]）
  final Future<(List<LiveRoomItem>, String?)> Function(
    String? after,
    bool login,
  )
  fetchTop;

  /// 观看人数靠前的分类（slug）
  final Future<List<String>> Function() fetchGames;

  /// 这几个分类里各自的前 30 个直播
  final Future<List<LiveRoomItem>> Function(List<String> slugs)
  fetchGameStreams;

  static const int pageSize = 30;
  static const int gamesPerBatch = 10;
  static const int maxGames = 30;

  /// 每次刷新（读第一页）加一；刷新前发出的请求回来时丢掉
  int _generation = 0;
  final Set<String> _shown = {};
  final List<LiveRoomItem> _pool = [];
  List<String>? _games;
  int _gameIndex = 0;
  String? _cursor;
  bool _cursorPaging = false;
  bool _cursorWorked = false;

  /// 读第 [page] 页；[loggedIn] 为 true 时第二页起先试着带登录令牌按游标读
  Future<LiveCategoryResult> page(int page, {required bool loggedIn}) async {
    if (page <= 1) {
      var generation = ++_generation;
      _shown.clear();
      _pool.clear();
      _games = null;
      _gameIndex = 0;
      _cursorWorked = false;
      var (items, cursor) = await fetchTop(null, false);
      if (generation != _generation) {
        return LiveCategoryResult(hasMore: true, items: const []);
      }
      _cursor = cursor;
      _cursorPaging = cursor != null;
      return LiveCategoryResult(hasMore: true, items: _fresh(items));
    }
    var generation = _generation;
    if (_cursorPaging && loggedIn) {
      try {
        var (items, cursor) = await fetchTop(_cursor, true);
        if (generation != _generation) {
          return LiveCategoryResult(hasMore: true, items: const []);
        }
        if (!_cursorWorked) {
          _cursorWorked = true;
          CoreLog.i("Twitch 首页：登录后可以按页读取全站的直播");
        }
        _cursor = cursor;
        _cursorPaging = cursor != null;
        var fresh = _fresh(items);
        if (fresh.isNotEmpty) {
          return LiveCategoryResult(hasMore: true, items: fresh);
        }
      } on TwitchIntegrityError {
        _cursorPaging = false;
        CoreLog.i("Twitch 首页：登录后按页读取仍要完整性校验，改读热门分类里的直播");
      } catch (e) {
        _cursorPaging = false;
        CoreLog.w("Twitch 首页：登录后按页读取出错，改读热门分类里的直播（$e）");
      }
      if (generation != _generation) {
        return LiveCategoryResult(hasMore: true, items: const []);
      }
    } else if (_games == null && _pool.isEmpty) {
      CoreLog.i(
        loggedIn ? "Twitch 首页：第二页起读热门分类里的直播" : "Twitch 首页：没有登录，第二页起读热门分类里的直播",
      );
    }
    while (_pool.length < pageSize && await _fillPool(generation)) {}
    if (generation != _generation) {
      return LiveCategoryResult(hasMore: true, items: const []);
    }
    var items = _pool.take(pageSize).toList();
    _pool.removeRange(0, items.length);
    return LiveCategoryResult(
      hasMore: _pool.isNotEmpty || _gamesLeft,
      items: items,
    );
  }

  bool get _gamesLeft => _games == null || _gameIndex < _games!.length;

  /// 去掉已经显示过的（同一个直播间只出现一次）
  List<LiveRoomItem> _fresh(List<LiveRoomItem> items) => [
    for (var item in items)
      if (_shown.add(item.roomId)) item,
  ];

  /// 再读一批分类的直播放进 [_pool]；没有更多分类（或已经刷新）时返回 false
  Future<bool> _fillPool(int generation) async {
    var games = _games;
    if (games == null) {
      games = (await fetchGames()).take(maxGames).toList();
      if (generation != _generation) {
        return false;
      }
      _games = games;
    }
    if (_gameIndex >= games.length) {
      return false;
    }
    var from = _gameIndex;
    var batch = games.skip(from).take(gamesPerBatch).toList();
    _gameIndex += batch.length;
    var streams = await fetchGameStreams(batch);
    if (generation != _generation) {
      return false;
    }
    var fresh = _fresh(streams);
    _pool
      ..addAll(fresh)
      ..sort((a, b) => b.online.compareTo(a.online));
    CoreLog.i(
      "Twitch 首页：读了第 ${from + 1}～$_gameIndex 个热门分类，新增 ${fresh.length} 个直播",
    );
    return true;
  }
}
