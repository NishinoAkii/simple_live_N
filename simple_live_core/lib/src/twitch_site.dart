import 'dart:convert';
import 'dart:math';

import 'package:simple_live_core/src/account_follows/twitch_account_follows.dart';
import 'package:simple_live_core/src/common/account_follow_http.dart';
import 'package:simple_live_core/src/common/avplayer_url.dart';
import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/hls_master.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/play_login.dart';
import 'package:simple_live_core/src/common/room_area.dart';
import 'package:simple_live_core/src/common/search_parser.dart';
import 'package:simple_live_core/src/danmaku/twitch_danmaku.dart';
import 'package:simple_live_core/src/interface/live_account_follow_site.dart';
import 'package:simple_live_core/src/interface/live_danmaku.dart';
import 'package:simple_live_core/src/interface/live_site.dart';
import 'package:simple_live_core/src/model/live_category.dart';
import 'package:simple_live_core/src/model/live_category_result.dart';
import 'package:simple_live_core/src/model/live_message.dart';
import 'package:simple_live_core/src/model/live_play_quality.dart';
import 'package:simple_live_core/src/model/live_play_url.dart';
import 'package:simple_live_core/src/model/live_room_detail.dart';
import 'package:simple_live_core/src/model/live_room_item.dart';
import 'package:simple_live_core/src/model/live_search_result.dart';
import 'package:simple_live_core/src/model/live_suggestion.dart';
import 'package:simple_live_core/src/twitch_recommend.dart';
import 'package:simple_live_core/src/common/core_text.dart';

/// Twitch
///
/// 列表与详情走 Twitch 网页端的 GQL 接口（匿名可用）。
/// 带游标翻页的查询需要浏览器完整性令牌，因此各列表只取第一页；
/// 搜索例外：频道搜索（searchFor）可以带游标翻页，直播搜索（searchStreams）
/// 不给游标，按“多取一些再截取”翻页（最多 100 个）。
class TwitchSite
    with
        TwitchAccountFollows
    implements LiveSite {
  @override
  String id = "twitch";

  @override
  String name = "Twitch";

  /// 搜索直播每页的数量；searchStreams 一次最多给 100 个
  static const int kSearchStreamPageSize = 30;
  static const int kSearchStreamMax = 100;

  /// 频道搜索各页的游标：键为关键词，第 n 项是第 n + 2 页的游标
  final Map<String, List<String>> _channelCursors = {};

  /// 网页端 Client-ID
  static const String kClientId = "kimne78kx3ncx6brgo4mv6wki5h1ko";
  static const String kUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";

  /// 登录后的 OAuth 令牌（网页 Cookie 中的 auth-token）
  @override
  String token = "";

  /// 登录用户名（小写 login）
  @override
  String login = "";

  /// 登录用户显示名称
  String displayName = "";

  @override
  LiveDanmaku getDanmaku() => TwitchDanmaku(site: this);

  /// 匿名 GQL（带令牌的请求走 [_loginGql]）
  Future<dynamic> _gql(
    String query, [
    Map<String, dynamic>? variables,
  ]) async {
    var result = await HttpClient.instance.postJson(
      "https://gql.twitch.tv/gql",
      data: {"query": query, if (variables != null) "variables": variables},
      header: {
        "Client-ID": kClientId,
        "User-Agent": kUserAgent,
        "Content-Type": "application/json",
      },
    );
    var errors = result["errors"];
    if (errors is List && errors.isNotEmpty && result["data"] == null) {
      throw CoreError(errors.first["message"]?.toString() ?? "Twitch 返回了错误".t);
    }
    return result["data"];
  }

  /// 带令牌的 GQL，返回整个回答（含 data、errors）。
  /// 带着令牌，所以不经过 HttpClient（它的日志会记下请求头）；状态码不是 200 时报错
  Future<dynamic> _loginGql(
    String query,
    Map<String, dynamic> variables,
    String oauth,
  ) async {
    var response = await AccountFollowHttp.send(
      "POST",
      Uri.parse("https://gql.twitch.tv/gql"),
      headers: {
        "Client-ID": kClientId,
        "User-Agent": kUserAgent,
        "Content-Type": "application/json",
        "Authorization": "OAuth $oauth",
      },
      body: jsonEncode({"query": query, "variables": variables}),
    );
    if (response.statusCode != 200) {
      throw CoreError("", statusCode: response.statusCode);
    }
    return response.json;
  }

  static const String _streamFields =
      "id title viewersCount previewImageURL(width: 440, height: 248) broadcaster { login displayName }";

  LiveRoomItem _roomItem(dynamic node) {
    var broadcaster = node["broadcaster"] ?? {};
    var displayName = broadcaster["displayName"]?.toString() ?? "";
    var login = broadcaster["login"]?.toString() ?? "";
    return LiveRoomItem(
      roomId: login,
      title: node["title"]?.toString() ?? "",
      cover: node["previewImageURL"]?.toString() ?? "",
      userName: _displayName(displayName, login),
      online: (node["viewersCount"] as num?)?.toInt() ?? 0,
    );
  }

  /// 显示名称与 login 不同（如中日韩文名称）时附上 login
  String _displayName(String displayName, String login) {
    if (displayName.isEmpty) {
      return login;
    }
    if (displayName.toLowerCase() == login.toLowerCase()) {
      return displayName;
    }
    return "$displayName($login)";
  }

  List<LiveRoomItem> _edgesToRooms(dynamic connection) {
    var edges = (connection?["edges"] as List?) ?? [];
    return edges
        .where((e) => e?["node"] != null)
        .map((e) => _roomItem(e["node"]))
        .where((e) => e.roomId.isNotEmpty)
        .toList();
  }

  @override
  Future<List<LiveCategory>> getCategores() async {
    var data = await _gql(
      "query { games(first: 100) { edges { node { id slug displayName boxArtURL(width: 144, height: 192) } } } }",
    );
    var edges = (data?["games"]?["edges"] as List?) ?? [];
    var children = edges
        .where((e) => e?["node"] != null)
        .map(
          (e) => LiveSubCategory(
            id: e["node"]["slug"].toString(),
            name: e["node"]["displayName"].toString(),
            parentId: "top",
            pic: e["node"]["boxArtURL"]?.toString(),
          ),
        )
        .toList();
    return [LiveCategory(id: "top", name: "热门分类", children: children)];
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    if (page > 1) {
      return LiveCategoryResult(hasMore: false, items: []);
    }
    var data = await _gql(
      "query(\$slug: String!) { game(slug: \$slug) { streams(first: 100) { edges { node { $_streamFields } } } } }",
      {"slug": category.id},
    );
    return LiveCategoryResult(
      hasMore: false,
      items: _edgesToRooms(data?["game"]?["streams"]),
    );
  }

  /// 首页的翻页（第二页起读什么见 [TwitchRecommendPager]）
  late final TwitchRecommendPager _recommend = TwitchRecommendPager(
    fetchTop: _topStreams,
    fetchGames: _topGames,
    fetchGameStreams: _gameStreams,
  );

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) => _recommend
      .page(page, loggedIn: token.isNotEmpty && !_recentlyRejected(token));

  static const String _topStreamsQuery =
      "query(\$after: Cursor) { streams(first: ${TwitchRecommendPager.pageSize}, after: \$after) { edges { cursor node { $_streamFields } } pageInfo { hasNextPage } } }";

  /// 全站正在直播的前 30 个和最后一个的游标（没有下一页时游标为 null）。
  /// [withLogin] 为 true 时带登录令牌；Twitch 要完整性校验时抛出 [TwitchIntegrityError]
  Future<(List<LiveRoomItem>, String?)> _topStreams(
    String? after,
    bool withLogin,
  ) async {
    dynamic data;
    if (withLogin) {
      var result = await _loginGql(_topStreamsQuery, {"after": after}, token);
      var answer = result is Map ? result : const {};
      var errors = answer["errors"];
      if (errors is List &&
          errors.any(
            (e) =>
                e is Map && e["extensions"]?["code"] == "IntegrityCheckFailed",
          )) {
        throw const TwitchIntegrityError();
      }
      data = answer["data"];
      if (data?["streams"] == null) {
        throw CoreError(
          errors is List && errors.isNotEmpty
              ? errors.first["message"]?.toString() ?? ""
              : "Twitch 返回了错误".t,
        );
      }
    } else {
      data = await _gql(_topStreamsQuery, {"after": after});
    }
    var connection = data?["streams"];
    var edges = (connection?["edges"] as List?) ?? const [];
    String? cursor;
    if (connection?["pageInfo"]?["hasNextPage"] != false) {
      for (var edge in edges.reversed) {
        var value = edge?["cursor"];
        if (value is String && value.isNotEmpty) {
          cursor = value;
          break;
        }
      }
    }
    return (_edgesToRooms(connection), cursor);
  }

  /// 观看人数靠前的分类（slug）
  Future<List<String>> _topGames() async {
    var data = await _gql(
      "query { games(first: ${TwitchRecommendPager.maxGames}) { edges { node { slug } } } }",
    );
    var edges = (data?["games"]?["edges"] as List?) ?? const [];
    return [
      for (var edge in edges)
        if (edge?["node"]?["slug"] case String slug when slug.isNotEmpty) slug,
    ];
  }

  /// 几个分类里各自的前 30 个直播，一次请求（每个分类一个别名）
  Future<List<LiveRoomItem>> _gameStreams(List<String> slugs) async {
    if (slugs.isEmpty) {
      return const [];
    }
    var params = [
      for (var i = 0; i < slugs.length; i++) "\$s$i: String!",
    ].join(", ");
    var fields = [
      for (var i = 0; i < slugs.length; i++)
        "g$i: game(slug: \$s$i) { streams(first: ${TwitchRecommendPager.pageSize}) { edges { node { $_streamFields } } } }",
    ].join(" ");
    var data = await _gql("query($params) { $fields }", {
      for (var i = 0; i < slugs.length; i++) "s$i": slugs[i],
    });
    return [
      for (var i = 0; i < slugs.length; i++)
        ..._edgesToRooms(data?["g$i"]?["streams"]),
    ];
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    // searchStreams 的游标是空的，第 n 页取前 n × 30 个再截掉前面几页
    var first = page * kSearchStreamPageSize;
    if (first > kSearchStreamMax) first = kSearchStreamMax;
    var skip = (page - 1) * kSearchStreamPageSize;
    if (skip >= first) {
      return LiveSearchRoomResult(hasMore: false, items: []);
    }
    var data = await _gql(
      "query(\$q: String!) { searchStreams(userQuery: \$q, first: $first) { edges { node { $_streamFields } } pageInfo { hasNextPage } } }",
      {"q": keyword},
    );
    var connection = data?["searchStreams"];
    var edges = (connection?["edges"] as List?) ?? const [];
    var rooms = _edgesToRooms(connection);
    return LiveSearchRoomResult(
      hasMore:
          first < kSearchStreamMax &&
          edges.length >= first &&
          connection?["pageInfo"]?["hasNextPage"] != false,
      items: rooms.length > skip ? rooms.sublist(skip) : [],
    );
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    // 包括未开播的频道；后续页用上一页带回的游标（类型是 String，不是 Cursor）
    String? cursor;
    if (page <= 1) {
      if (_channelCursors.length > 50) {
        _channelCursors.clear();
      }
      _channelCursors[keyword] = [];
    } else {
      var cursors = _channelCursors[keyword];
      if (cursors == null || cursors.length < page - 1) {
        return LiveSearchAnchorResult(hasMore: false, items: []);
      }
      cursor = cursors[page - 2];
    }
    const fields =
        "channels { cursor items { login displayName profileImageURL(width: 70) stream { id } lastBroadcast { startedAt title } followers { totalCount } } }";
    var data = cursor == null
        ? await _gql(
            "query(\$q: String!) { searchFor(userQuery: \$q, platform: \"web\", options: { targets: [{ index: CHANNEL }] }) { $fields } }",
            {"q": keyword},
          )
        : await _gql(
            "query(\$q: String!, \$c: String) { searchFor(userQuery: \$q, platform: \"web\", options: { targets: [{ index: CHANNEL, cursor: \$c, limit: 15 }] }) { $fields } }",
            {"q": keyword, "c": cursor},
          );
    var result = parseTwitchSearchChannels(data, _displayName);
    var cursors = _channelCursors.putIfAbsent(keyword, () => []);
    if (cursors.length > page - 1) {
      cursors.removeRange(page - 1, cursors.length);
    }
    var next = result.cursor;
    if (next != null && next != cursor && cursors.length == page - 1) {
      cursors.add(next);
    }
    return LiveSearchAnchorResult(
      hasMore: next != null && next != cursor && result.items.isNotEmpty,
      items: result.items,
    );
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    var loginName = roomId.trim().toLowerCase();
    var data = await _gql(
      "query(\$login: String!) { user(login: \$login) { id login displayName description profileImageURL(width: 300) offlineImageURL stream { id title type viewersCount createdAt previewImageURL(width: 640, height: 360) game { displayName } } } }",
      {"login": loginName},
    );
    var user = data?["user"];
    if (user == null) {
      throw CoreError("Twitch 频道不存在：{roomId}".tf({"roomId": roomId}));
    }
    var stream = user["stream"];
    var login = user["login"].toString();
    int? startTime;
    var createdAt = DateTime.tryParse(stream?["createdAt"]?.toString() ?? "");
    if (createdAt != null) {
      startTime = createdAt.millisecondsSinceEpoch ~/ 1000;
    }
    var title = stream?["title"]?.toString() ?? "";
    var game = stream?["game"]?["displayName"]?.toString();
    return LiveRoomDetail(
      roomId: login,
      title: title.isEmpty ? user["displayName"].toString() : title,
      cover:
          stream?["previewImageURL"]?.toString() ??
          user["offlineImageURL"]?.toString() ??
          "",
      userName: _displayName(user["displayName"]?.toString() ?? "", login),
      userAvatar: user["profileImageURL"]?.toString() ?? "",
      online: (stream?["viewersCount"] as num?)?.toInt() ?? 0,
      status: stream != null && stream["type"] == "live",
      url: "https://www.twitch.tv/$login",
      introduction: [
        if (game != null && game.isNotEmpty) game,
        user["description"]?.toString() ?? "",
      ].where((e) => e.isNotEmpty).join("\n"),
      notice: "",
      danmakuData: TwitchDanmakuArgs(
        channel: login,
        userId: user["id"]?.toString() ?? "",
      ),
      showTime: startTime?.toString(),
      area: LiveRoomArea.clean(game),
    );
  }

  /// 播放授权、主播放列表里“没登录”的原因
  static const String kNotLoggedIn = "AUTHZ_NOT_LOGGED_IN";

  static const String _accessTokenQuery =
      "query(\$login: String!) { streamPlaybackAccessToken(channelName: \$login, params: { platform: \"web\", playerBackend: \"mediaplayer\", playerType: \"site\" }) { value signature } }";

  /// 主播放列表地址。
  ///
  /// supported_codecs 要有 h265：1440p 源画是 HEVC，只写 h264 时它被标为
  /// FR_CODEC_NOT_REQUESTED。include_unavailable 让 Twitch 把没给的几档和原因
  /// 写进主播放列表（网页播放器也带），见 [parseTwitchUnavailableMedia]
  static Uri _usherUrl(String login, String value, String signature) =>
      Uri.https("usher.ttvnw.net", "/api/v2/channel/hls/$login.m3u8", {
        "sig": signature,
        "token": value,
        "allow_source": "true",
        "allow_audio_only": "true",
        "fast_bread": "true",
        "playlist_include_framerate": "true",
        "player_backend": "mediaplayer",
        "supported_codecs": "h265,h264",
        "include_unavailable": "true",
        "platform": "web",
        "p": Random().nextInt(9000000).toString(),
      });

  /// 令牌被拒绝（401）以后，这么久之内取流不带它（失效时不每次都多请求一遍）
  static const Duration kLoginPlayRetry = Duration(minutes: 5);

  /// 现在的时间（测试时换掉）
  DateTime Function() playClock = DateTime.now;

  /// 被 Twitch 拒绝（401）的令牌和时间：[kLoginPlayRetry] 之内取流不带它；
  /// 过了这段时间、换了令牌或 [getTokenUser] 校验通过时再带
  String _rejectedToken = "";
  DateTime? _rejectedAt;

  /// 这个令牌刚被拒绝过，取流先不带
  bool _recentlyRejected(String oauth) {
    var at = _rejectedAt;
    if (oauth != _rejectedToken || at == null) {
      return false;
    }
    if (playClock().difference(at) < kLoginPlayRetry) {
      return true;
    }
    _rejectedToken = "";
    _rejectedAt = null;
    return false;
  }

  /// 日志里的取流方式：带登录、带登录但令牌没被认（未生效）、游客，
  /// 登录了但关了“播放时使用登录账号”时为开关关闭
  String _playMode(bool sent, {bool applied = true}) {
    if (sent) {
      return applied ? "带登录" : "带登录（未生效）";
    }
    return token.isNotEmpty && !PlayLogin.enabled ? "开关关闭，按游客" : "游客";
  }

  /// 获取播放凭证并读取主播放列表
  ///
  /// Twitch 只给登录用户 1440p、4K：游客的播放授权最高 FULL_HD，QUAD_HD、
  /// ULTRA_HD 的原因是 AUTHZ_NOT_LOGGED_IN，主播放列表里 1440p 源画（HEVC）
  /// 也标着这个原因。所以登录了先带令牌申请凭证、读主播放列表（都不经过
  /// HttpClient：凭证里有用户信息）；出错时照游客再取一次，令牌失效不影响播放。
  /// 关了“播放时使用登录账号”（[PlayLogin.enabled]）时只按游客取
  Future<_TwitchPlay> _getVariants(String login) async {
    var oauth = token;
    if (oauth.isNotEmpty && PlayLogin.enabled && !_recentlyRejected(oauth)) {
      var answered = false;
      try {
        var result = await _loginGql(
          _accessTokenQuery,
          {"login": login},
          oauth,
        );
        answered = true;
        var answer = result is Map ? result : const {};
        var access = answer["data"]?["streamPlaybackAccessToken"];
        if (access == null) {
          var errors = answer["errors"];
          throw CoreError(
            errors is List && errors.isNotEmpty
                ? errors.first["message"]?.toString() ?? ""
                : "拿不到 Twitch 的播放授权".t,
          );
        }
        var value = access["value"].toString();
        var url = _usherUrl(login, value, access["signature"].toString());
        var response = await AccountFollowHttp.send(
          "GET",
          url,
          headers: {"User-Agent": kUserAgent},
        );
        if (response.statusCode != 200) {
          throw CoreError("", statusCode: response.statusCode);
        }
        return _twitchPlay(login, value, response.body, url, true);
      } catch (e) {
        // GQL 拒绝了令牌（401）：一段时间内不再带它取流，免得每次播放都多一次
        // 请求；主播放列表的 401 不算（令牌已被 GQL 认了）
        var rejected = !answered && e is CoreError && e.statusCode == 401;
        if (rejected) {
          _rejectedToken = oauth;
          _rejectedAt = playClock();
        }
        var later = rejected
            ? "，${kLoginPlayRetry.inMinutes} 分钟内不再带这个令牌取流"
            : "";
        CoreLog.w("Twitch：带登录取流没成功，照游客再取一次（$e）$later");
      }
    }
    var data = await _gql(_accessTokenQuery, {"login": login});
    var accessToken = data?["streamPlaybackAccessToken"];
    if (accessToken == null) {
      throw CoreError("拿不到 Twitch 的播放授权".t);
    }
    var value = accessToken["value"].toString();
    var url = _usherUrl(login, value, accessToken["signature"].toString());
    var text = await HttpClient.instance.getText(
      url.toString(),
      header: {"User-Agent": kUserAgent},
    );
    return _twitchPlay(login, value, text, url, false);
  }

  /// 解析主播放列表，记一行日志：带没带登录、播放授权的限制、没给的几档
  /// （不含令牌和用户信息）
  _TwitchPlay _twitchPlay(
    String login,
    String value,
    String text,
    Uri url,
    bool withLogin,
  ) {
    var gate = TwitchTokenGate.parse(value);
    var hidden = parseTwitchUnavailableMedia(text);
    var variants = parseHlsMaster(text, url);
    // 带了令牌，授权仍说没登录：令牌没被认（多半已失效）
    var applied = withLogin && !gate.notLoggedIn;
    CoreLog.i(
      "Twitch 取流 $login：${_playMode(withLogin, applied: applied)}，"
      "播放授权 $gate，${variants.length} 路码流"
      "${hidden.isEmpty ? "" : "，没给 ${hidden.join("、")}"}",
    );
    if (withLogin && !applied) {
      CoreLog.w("Twitch：带登录申请的播放授权仍标为未登录，令牌可能已失效");
    }
    return (
      variants: variants,
      hidden: hidden,
      sent: withLogin,
      login: applied,
    );
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    var play = await _getVariants(detail.roomId);
    return hlsQualities(play.variants).qualities;
  }

  /// 把主播放列表的码流排好序（[sortHlsVariants]），做成一一对应的清晰度列表。
  ///
  /// 名字用 IVS-NAME（50 帧频道的 STABLE-VARIANT-ID、FRAME-RATE 写的是 60）。
  /// 源画：列表带 IVS-VARIANT-SOURCE 时只认标为 source 的一路，一路都不是时
  /// （未登录时 1440p 源画不给，最高一档是转码）不标；列表不带这个属性时认
  /// VIDEO 组 chunked，也没有则认排在最前的一路（旧格式）
  static ({List<HlsVariant> variants, List<LivePlayQuality> qualities})
  hlsQualities(List<HlsVariant> parsed) {
    var variants = sortHlsVariants(parsed);
    var marked = variants.any((e) => e.source || e.sourceMarked);
    var qualities = <LivePlayQuality>[];
    for (var i = 0; i < variants.length; i++) {
      var v = variants[i];
      var name = v.audioOnly ? "仅音频" : v.name;
      if (!v.audioOnly && (marked ? v.source : i == 0)) {
        name = "{name}(源画)".tf({"name": name});
      }
      qualities.add(
        LivePlayQuality(
          quality: name,
          data: v.id,
          sort: variants.length - i,
          audioOnly: v.audioOnly,
        ),
      );
    }
    return (variants: variants, qualities: qualities);
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) {
    return _playUrl(detail, quality);
  }

  /// 取所选一档的地址。[avPlayer]：给系统画中画用，所选的是 HEVC 时
  /// 改用 H.264 里最高的一档（HEVC 在 AVPlayer 里会黑屏）
  Future<LivePlayUrl> _playUrl(
    LiveRoomDetail detail,
    LivePlayQuality quality, {
    bool avPlayer = false,
  }) async {
    // 码流地址带有时效令牌，每次播放都重新获取
    var play = await _getVariants(detail.roomId);
    var list = hlsQualities(play.variants);
    var pick = pickHlsVariant(list.variants, list.qualities, quality);
    if (pick == null) {
      return LivePlayUrl(urls: []);
    }
    var variant = pick.variant;
    var served = pick.servedQuality;
    var note = pick.servedNote;
    if (served != null) {
      note = _hiddenNote(play, quality) ?? note;
    }
    if (avPlayer && variant.hevc) {
      var index = list.variants.indexWhere((e) => !e.audioOnly && !e.hevc);
      if (index >= 0) {
        variant = list.variants[index];
        served = list.qualities[index].quality;
        note = "画中画不支持 HEVC 编码，已改用 H.264 编码的一档".t;
      }
    }
    CoreLog.i(
      "Twitch 取流：请求 ${quality.quality}，给的是 ${served ?? quality.quality}"
      "（${_playMode(play.sent, applied: play.login)}"
      "${avPlayer ? "，画中画" : ""}）",
    );
    return LivePlayUrl(
      urls: [variant.url],
      servedQuality: served,
      servedNote: note,
    );
  }

  /// 所选的一档这次没给、主播放列表写了原因时，给用户看的一句话。
  /// 登录了但关了“播放时使用登录账号”、原因是授权（AUTHZ_，如没登录、
  /// 没订阅）时说开关关着：这次是按游客取的。
  /// 因为没登录不给时：没登录说要登录，带了令牌也不给时说登录未生效
  String? _hiddenNote(_TwitchPlay play, LivePlayQuality quality) {
    var id = quality.data?.toString();
    var hidden = play.hidden.where((e) => e.id == id).firstOrNull;
    if (hidden == null) {
      return null;
    }
    if (token.isNotEmpty &&
        !PlayLogin.enabled &&
        hidden.reasons.any((e) => e.startsWith("AUTHZ_"))) {
      return PlayLogin.offNote.t;
    }
    if (hidden.reasons.contains(kNotLoggedIn)) {
      return token.isEmpty
          ? "所选清晰度需要登录 Twitch".t
          : "Twitch 登录未生效，所选清晰度需要登录".t;
    }
    if (hidden.reasons.contains("AUTHZ_NOT_SUBSCRIBED")) {
      return "所选清晰度需要订阅该频道".t;
    }
    if (hidden.reasons.any((e) => e.startsWith("FR_CODEC"))) {
      return "暂不支持所选清晰度的视频编码".t;
    }
    return null;
  }

  /// iOS 系统画中画（AVPlayer）用的地址：直播本来就是 HLS，和 [getPlayUrls]
  /// 相同；所选的是 HEVC（登录后的 1440p 源画）时改用 H.264 的一档
  @override
  Future<LivePlayUrl?> getAvPlayerUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    return hlsOnlyPlayUrl(await _playUrl(detail, quality, avPlayer: true));
  }

  /// 搜索联想：频道卡片（含是否在播，包括未开播；能容错，shro → shroud）、分类、词
  @override
  Future<List<LiveSuggestion>> getSearchSuggestions(String keyword) async {
    var requestId = List.generate(
      16,
      (_) => Random().nextInt(16).toRadixString(16),
    ).join();
    var data = await _gql(
      "query(\$q: String!) { searchSuggestions(queryFragment: \$q, requestID: \"$requestId\", withOfflineChannelContent: true) { edges { node { id text content { __typename ... on SearchSuggestionChannel { id login isLive isVerified profileImageURL(width: 50) user { id login displayName stream { id } } } ... on SearchSuggestionCategory { id boxArtURL game { id slug displayName } } } } } } }",
      {"q": keyword},
    );
    return parseTwitchSuggestions(data, _displayName);
  }

  /// 按用户 id 读的频道（共享聊天里别的频道用），每个 id 只请求一次
  static final Map<String, Future<LiveLinkMicUser?>> _channelsById = {};

  /// 频道现在的观看人数（匿名 GQL）；没开播时为 null
  Future<int?> getViewers(String login) async {
    var data = await _gql(
      "query(\$login: String!) { user(login: \$login) { stream { viewersCount } } }",
      {"login": login.trim().toLowerCase()},
    );
    return (data?["user"]?["stream"]?["viewersCount"] as num?)?.toInt();
  }

  /// 按用户 id 读频道：名称（[_displayName]）、login（作为直播间号）、头像。
  /// 匿名 GQL；每个 id 只请求一次，失败了也不再请求；不存在或失败时为 null
  Future<LiveLinkMicUser?> getChannelById(String id) {
    var key = id.trim();
    if (key.isEmpty || int.tryParse(key) == null) {
      return Future.value(null);
    }
    var cached = _channelsById[key];
    if (cached != null) {
      return cached;
    }
    while (_channelsById.length >= 500) {
      _channelsById.remove(_channelsById.keys.first);
    }
    return _channelsById[key] = () async {
      try {
        var data = await _gql(
          "query(\$id: ID!) { user(id: \$id, lookupType: ALL) { id login displayName profileImageURL(width: 70) } }",
          {"id": key},
        );
        var user = data?["user"];
        var login = user?["login"]?.toString() ?? "";
        if (login.isEmpty) {
          return null;
        }
        return LiveLinkMicUser(
          name: _displayName(user["displayName"]?.toString() ?? "", login),
          face: user["profileImageURL"]?.toString() ?? "",
          roomId: login,
        );
      } catch (e) {
        CoreLog.error(e);
        return null;
      }
    }();
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var data = await _gql(
      "query(\$login: String!) { user(login: \$login) { stream { type } } }",
      {"login": roomId.trim().toLowerCase()},
    );
    return data?["user"]?["stream"]?["type"] == "live";
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    return Future.value([]);
  }

  /// 校验 OAuth 令牌并读取登录用户信息（不经过 HttpClient，见 [_loginGql]）
  Future<({String login, String displayName})> getTokenUser(
    String token,
  ) async {
    dynamic result;
    try {
      result = await _loginGql(
        "query { currentUser { login displayName } }",
        const {},
        token,
      );
    } on AccountFollowNetworkError {
      rethrow;
    } catch (_) {
      // 令牌不对时 GQL 回 401
      result = null;
    }
    var answer = result is Map ? result : const {};
    var user = answer["data"]?["currentUser"];
    if (user == null) {
      throw CoreError("Twitch 令牌无效或已过期".t);
    }
    // 令牌又能用了：之前取流时被拒绝过的话，下次取流照常带它
    if (token == _rejectedToken) {
      _rejectedToken = "";
      _rejectedAt = null;
    }
    return (
      login: user["login"].toString(),
      displayName: user["displayName"]?.toString() ?? user["login"].toString(),
    );
  }
}

/// 一次取流：主播放列表的各路码流、没给的几档、带没带令牌（sent）、
/// 令牌是否被认（login）
typedef _TwitchPlay = ({
  List<HlsVariant> variants,
  List<TwitchHiddenVariant> hidden,
  bool sent,
  bool login,
});

/// Twitch 播放授权（value 是 JSON）里的清晰度限制
class TwitchTokenGate {
  /// 允许的最高分辨率：FULL_HD（1080p）、QUAD_HD（1440p）、ULTRA_HD（4K）；
  /// 读不到时为空
  final String maxResolution;

  /// 不给的几档 → 原因，如 QUAD_HD: [AUTHZ_NOT_LOGGED_IN]
  final Map<String, List<String>> reasons;

  const TwitchTokenGate({this.maxResolution = "", this.reasons = const {}});

  /// 解析播放授权的 value；不是 JSON 时什么限制都不记
  static TwitchTokenGate parse(String value) {
    dynamic json;
    try {
      json = jsonDecode(value);
    } catch (_) {
      return const TwitchTokenGate();
    }
    if (json is! Map) {
      return const TwitchTokenGate();
    }
    var reasons = <String, List<String>>{};
    var raw = json["maximum_resolution_reasons"];
    if (raw is Map) {
      raw.forEach((key, list) {
        if (list is List) {
          reasons[key.toString()] = list.map((e) => e.toString()).toList();
        }
      });
    }
    return TwitchTokenGate(
      maxResolution: json["maximum_resolution"]?.toString() ?? "",
      reasons: reasons,
    );
  }

  /// 有没有哪一档因为没登录不给
  bool get notLoggedIn =>
      reasons.values.any((e) => e.contains(TwitchSite.kNotLoggedIn));

  /// 日志用：最高一档和不给的原因（只有这两项，不含用户信息）
  @override
  String toString() {
    var top = maxResolution.isEmpty ? "未知" : maxResolution;
    if (reasons.isEmpty) {
      return "最高 $top";
    }
    var why = reasons.entries
        .map((e) => "${e.key}: ${e.value.join("/")}")
        .join("，");
    return "最高 $top（$why）";
  }
}

/// 主播放列表没给的一档
class TwitchHiddenVariant {
  /// STABLE-VARIANT-ID，如 1440p60（与清晰度的 data 相同）
  final String id;

  /// IVS_NAME
  final String name;

  /// CODECS，如 hev1.1.6.L150.90.0.0.0.0.0,mp4a.40.2
  final String codecs;

  /// 是不是源画（IVS-VARIANT-SOURCE 为 source）
  final bool source;

  /// 原因：AUTHORIZATION_REASONS（AUTHZ_NOT_LOGGED_IN 等）和
  /// FILTER_REASONS（FR_CODEC_NOT_REQUESTED 等）
  final List<String> reasons;

  const TwitchHiddenVariant({
    required this.id,
    required this.name,
    this.codecs = "",
    this.source = false,
    this.reasons = const [],
  });

  @override
  String toString() => "$name（${reasons.join("/")}）";
}

/// 读主播放列表里没给的几档。请求带 include_unavailable=true 时，Twitch 把它们
/// 写在会话数据 com.amazon.ivs.unavailable-media 里（base64 的 JSON 数组）；
/// 没有这一行或读不出来时为空
List<TwitchHiddenVariant> parseTwitchUnavailableMedia(String master) {
  var line = master
      .split("\n")
      .where(
        (e) =>
            e.startsWith("#EXT-X-SESSION-DATA:") &&
            e.contains('"com.amazon.ivs.unavailable-media"'),
      )
      .firstOrNull;
  var value = RegExp(r'VALUE="([^"]*)"').firstMatch(line ?? "")?.group(1);
  if (value == null || value.isEmpty) {
    return [];
  }
  dynamic list;
  try {
    list = jsonDecode(utf8.decode(base64.decode(base64.normalize(value))));
  } catch (_) {
    return [];
  }
  if (list is! List) {
    return [];
  }
  List<String> strings(dynamic v) =>
      v is List ? v.map((e) => e.toString()).toList() : const [];
  return [
    for (var item in list.whereType<Map>())
      TwitchHiddenVariant(
        id: (item["STABLE-VARIANT-ID"] ?? item["IVS_NAME"] ?? "").toString(),
        name: (item["IVS_NAME"] ?? item["STABLE-VARIANT-ID"] ?? "").toString(),
        codecs: item["CODECS"]?.toString() ?? "",
        source: item["IVS-VARIANT-SOURCE"] == "source",
        reasons: [
          ...strings(item["AUTHORIZATION_REASONS"]),
          ...strings(item["FILTER_REASONS"]),
        ],
      ),
  ];
}
