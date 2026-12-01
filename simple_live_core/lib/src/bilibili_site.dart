import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:simple_live_core/src/account_follows/bilibili_account_follows.dart';
import 'package:simple_live_core/src/bilibili_rank.dart';
import 'package:simple_live_core/src/common/bili_cookie.dart';
import 'package:simple_live_core/src/common/bili_web.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/play_login.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/room_area.dart';
import 'package:simple_live_core/src/common/room_notice.dart';
import 'package:simple_live_core/src/danmaku/bilibili_history.dart';
import 'package:simple_live_core/src/common/search_parser.dart';
import 'package:simple_live_core/src/danmaku/bilibili_danmaku.dart';
import 'package:simple_live_core/src/danmaku/bilibili_room_stats.dart';
import 'package:simple_live_core/src/danmaku/bilibili_voice_room.dart';
import 'package:simple_live_core/src/model/live_voice_room.dart';
import 'package:simple_live_core/src/interface/live_danmaku.dart';
import 'package:simple_live_core/src/interface/live_search_all_site.dart';
import 'package:simple_live_core/src/interface/live_site.dart';
import 'package:simple_live_core/src/model/live_category.dart';
import 'package:simple_live_core/src/model/live_message.dart';
import 'package:simple_live_core/src/model/live_play_url.dart';
import 'package:simple_live_core/src/model/live_room_item.dart';
import 'package:simple_live_core/src/model/live_search_result.dart';
import 'package:simple_live_core/src/model/live_suggestion.dart';
import 'package:simple_live_core/src/model/live_room_detail.dart';
import 'package:simple_live_core/src/model/live_play_quality.dart';
import 'package:simple_live_core/src/model/live_category_result.dart';
import 'package:simple_live_core/src/common/core_text.dart';

class BiliBiliSite
    with
        BiliBiliAccountFollows,
        BiliBiliRank
    implements LiveSite, LiveSearchAllSite {
  @override
  String id = "bilibili";

  @override
  String name = "哔哩哔哩直播";

  @override
  String cookie = "";
  @override
  int userId = 0;

  /// 登录的账号是不是有效的大会员，由 [loadVipStatus] 读取（App 在登录和启动时调用）。
  bool vipActive = false;

  @override
  LiveDanmaku getDanmaku() => BiliBiliDanmaku(site: this);

  String buvid3 = "";
  String buvid4 = "";
  String accessId = "";

  /// 网页端的 LIVE_BUVID（Cookie）：直播接口第一次返回时设下，之后浏览器每次都带上。
  /// 登录 Cookie 里有就用它，没有时用 App 保存的 [savedLiveBuvid]：平台发的（见 [loadLiveBuvid]），
  /// 还没要到时是 App 生成一次后一直沿用的
  String savedLiveBuvid = "";

  /// [savedLiveBuvid] 是平台发的
  bool liveBuvidIssued = false;

  /// 要到了平台发的 LIVE_BUVID：App 存下来
  void Function(String value)? onLiveBuvidIssued;

  String get _cookieLiveBuvid =>
      RegExp(r"(?:^|;\s*)LIVE_BUVID=([^;]+)").firstMatch(cookie)?.group(1) ??
      "";
  String get liveBuvid =>
      _cookieLiveBuvid.isEmpty ? savedLiveBuvid : _cookieLiveBuvid;

  static const String liveBuvidUrl =
      "https://api.live.bilibili.com/news/v1/notice/recom";

  /// 没要到时隔这么久再要
  static const Duration liveBuvidRetry = Duration(minutes: 5);
  Future<void>? _liveBuvidLoading;
  DateTime? _liveBuvidTried;

  /// 登录以后还没有平台发的 LIVE_BUVID 时要一个：带着登录 Cookie（不带自己生成的）
  /// 读一次直播的公告接口，平台在 Set-Cookie 里给。没要到时照旧用生成的，
  /// 隔 [liveBuvidRetry] 再要。出错只记日志
  Future<void> loadLiveBuvid({DateTime? now}) =>
      _liveBuvidLoading ??= _loadLiveBuvid(
        now ?? DateTime.now(),
      ).whenComplete(() => _liveBuvidLoading = null);

  Future<void> _loadLiveBuvid(DateTime now) async {
    if (cookie.isEmpty || liveBuvidIssued || _cookieLiveBuvid.isNotEmpty) {
      return;
    }
    var tried = _liveBuvidTried;
    if (tried != null && now.difference(tried).abs() < liveBuvidRetry) {
      return;
    }
    _liveBuvidTried = now;
    try {
      var response = await HttpClient.instance.dio.get(
        liveBuvidUrl,
        queryParameters: {"product": "live"},
        options: Options(
          responseType: ResponseType.plain,
          headers: BiliWeb.apiHeaders(
            cookie: await _cookieJar(liveBuvid: false),
          ),
        ),
      );
      var value = BiliWeb.setCookieValue(
        response.headers["set-cookie"] ?? const [],
        "LIVE_BUVID",
      );
      if (value.isNotEmpty) {
        savedLiveBuvid = value;
        liveBuvidIssued = true;
        onLiveBuvidIssued?.call(value);
      }
    } catch (e) {
      CoreLog.error(e);
    }
  }

  @override
  Future<Map<String, String>> getHeader() async =>
      BiliWeb.apiHeaders(cookie: await _cookieJar());

  /// 请求带的 Cookie。[liveBuvid] 为 false 时不带 App 保存的 LIVE_BUVID
  Future<String> _cookieJar({bool liveBuvid = true}) async {
    if (buvid3.isEmpty) {
      var buvidInfo = await getBuvid();
      buvid3 = buvidInfo["b_3"] ?? "";
      buvid4 = buvidInfo["b_4"] ?? "";
    }
    // 和网页端一样：同一个浏览器身份，登录时带上登录 Cookie（见 BiliWeb），
    // 浏览器有的 LIVE_BUVID 也带上
    var jar = cookie.isEmpty
        ? 'buvid3=$buvid3;buvid4=$buvid4;'
        : cookie.contains("buvid3")
        ? cookie
        : "$cookie;buvid3=$buvid3;buvid4=$buvid4;";
    if (liveBuvid &&
        savedLiveBuvid.isNotEmpty &&
        !jar.contains("LIVE_BUVID=")) {
      jar = "${jar.endsWith(";") ? jar : "$jar;"}LIVE_BUVID=$savedLiveBuvid;";
    }
    return jar;
  }

  /// 账号关注请求用的 Cookie：登录 Cookie 里缺 buvid 时补上（见 [getHeader]）
  @override
  Future<String> biliCommentCookie() async => (await getHeader())["cookie"]!;

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/room/v1/Area/getList",
      queryParameters: {"need_entrance": 1, "parent_id": 0},
      header: await getHeader(),
    );
    for (var item in result["data"]) {
      List<LiveSubCategory> subs = [];
      for (var subItem in item["list"]) {
        var subCategory = LiveSubCategory(
          id: subItem["id"].toString(),
          name: asT<String?>(subItem["name"]) ?? "",
          parentId: asT<String?>(subItem["parent_id"]) ?? "",
          pic: "${asT<String?>(subItem["pic"]) ?? ""}@100w.png",
        );
        subs.add(subCategory);
      }
      var category = LiveCategory(
        children: subs,
        id: item["id"].toString(),
        name: asT<String?>(item["name"]) ?? "",
      );
      categories.add(category);
    }
    return categories;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    const baseUrl =
        "https://api.live.bilibili.com/xlive/web-interface/v1/second/getList";

    var url =
        "$baseUrl?platform=web&parent_area_id=${category.parentId}&area_id=${category.id}&sort_type=&page=$page&w_webid=${await getAccessId()}";

    var queryParams = await getWbiSign(url);

    var result = await HttpClient.instance.getJson(
      baseUrl,
      queryParameters: queryParams,
      header: await getHeader(),
    );

    var hasMore = result["data"]["has_more"] == 1;
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["list"]) {
      var roomItem = LiveRoomItem(
        roomId: item["roomid"].toString(),
        title: item["title"].toString(),
        cover: "${item["cover"]}@400w.jpg",
        userName: item["uname"].toString(),
        online: int.tryParse(item["online"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  /// 网页端直播间页面的 spm_prefix，接口参数 web_location 用它
  static const String kWebLocation = "444.8";

  /// 进房时直播间页面里带的播放信息（roomInitRes），按真实房间号存，连同读页面时
  /// 取流用的身份（见 [_playMode]）。网页端第一次播放用页面里的这份，切换清晰度或
  /// 重新加载时才调 getRoomPlayInfo；这里也只用一次。地址约 1 小时过期，超过 50 分钟
  /// 就不再用；之后换了账号、开关，或进了照游客读的等待期，也不再用
  final Map<String, _BiliPlayInfo> _pagePlayInfo = {};

  _BiliPlayInfo? _pagePlay(String roomId) {
    var entry = _pagePlayInfo[roomId];
    if (entry == null) {
      return null;
    }
    if (playClock().difference(entry.at) > const Duration(minutes: 50)) {
      _pagePlayInfo.remove(roomId);
      return null;
    }
    return entry.mode.same(_playMode()) ? entry : null;
  }

  /// 带登录读取没成功以后，这么久之内照游客读（登录失效时不每次都多请求一遍）
  static const Duration kLoginPlayRetry = Duration(minutes: 5);

  /// 现在的时间（测试时换掉）
  DateTime Function() playClock = DateTime.now;

  /// 带登录读取没成功：到什么时候之前照游客读、当时的 Cookie（换了账号不算）、
  /// 是不是登录被拒（code -101）
  ({DateTime until, String cookie, bool rejected})? _loginPlayFailed;

  /// 现在取流（直播间页面、getRoomPlayInfo）用的身份：没登录时是游客；登录着但关了
  /// “播放时使用登录账号”（[PlayLogin.enabled]）、或带登录没成功后的
  /// [kLoginPlayRetry] 之内照游客；其余带登录
  _BiliPlayMode _playMode() {
    var off = !PlayLogin.enabled;
    if (cookie.isEmpty) {
      return _BiliPlayMode(_BiliPlayLogin.guest, "", off);
    }
    if (off) {
      return _BiliPlayMode(_BiliPlayLogin.off, cookie, true);
    }
    var failed = _loginPlayFailed;
    if (failed != null &&
        failed.cookie == cookie &&
        playClock().isBefore(failed.until)) {
      return _BiliPlayMode(
        failed.rejected ? _BiliPlayLogin.rejected : _BiliPlayLogin.failed,
        cookie,
        false,
      );
    }
    return _BiliPlayMode(_BiliPlayLogin.login, cookie, false);
  }

  /// 照游客请求时的 Cookie：同一个浏览器退出登录后的样子，只有 buvid3、buvid4 和
  /// LIVE_BUVID，不带登录 Cookie。没登录时就是 [getHeader] 的 Cookie。
  /// buvid3 先取登录 Cookie 里的（带登录的请求带的也是它），没有时用已有的，
  /// 都没有时不带 Cookie 去要（finger/spi）
  Future<String> _guestJar() async {
    if (cookie.isEmpty) {
      return _cookieJar();
    }
    var b3 = biliCookieValue(cookie, "buvid3");
    var b4 = biliCookieValue(cookie, "buvid4");
    if (b3.isEmpty) {
      if (buvid3.isEmpty) {
        await _loadGuestBuvid();
      }
      b3 = buvid3;
      b4 = buvid4;
    }
    var jar = "buvid3=$b3;buvid4=$b4;";
    var device = liveBuvid;
    return device.isEmpty ? jar : "${jar}LIVE_BUVID=$device;";
  }

  /// 不带 Cookie 要一对 buvid3、buvid4（finger/spi），写进 [buvid3]、[buvid4]。
  /// 没要到时不改，同 [getBuvid]
  Future<void> _loadGuestBuvid() async {
    try {
      var result = await HttpClient.instance.getJson(
        "https://api.bilibili.com/x/frontend/finger/spi",
        queryParameters: {},
        header: BiliWeb.apiHeaders(),
      );
      var data = result is Map ? result["data"] : null;
      if (data is Map) {
        buvid3 = data["b_3"]?.toString() ?? "";
        buvid4 = data["b_4"]?.toString() ?? "";
      }
    } catch (_) {
      // 没要到时 buvid3 为空，同没登录时的 [getHeader]
    }
  }

  static const String _roomPlayInfoUrl =
      "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo";

  /// getRoomPlayInfo 的 data（参数与网页端播放器重新加载时一致，WBI 签名），
  /// 连同这次用的身份。
  ///
  /// 该带登录时（见 [_playMode]）先带登录 Cookie 读；请求出错或 code 不为 0 时用同样的
  /// 参数照游客再读一次，登录失效不影响播放。游客读到了时 [kLoginPlayRetry] 之内都照
  /// 游客读；游客也没读到（直播间本身的错误、断网等）、或带登录的请求没有回应时不等。
  /// 其余照游客读一次。读不到时抛 [CoreError]（游客那次的错误）
  Future<_BiliPlayInfo> _roomPlayInfo(String roomId, {Object qn = 0}) async {
    var mode = _playMode();
    // 照游客时先备好 Cookie：还没有 buvid3 时由它不带登录去要
    var guestJar = mode.how == _BiliPlayLogin.login ? null : await _guestJar();
    var query = await getWbiSign(
      "$_roomPlayInfoUrl?room_id=$roomId&protocol=0,1&format=0,1,2&codec=0,1,2&qn=$qn"
      "&platform=web&ptype=8&dolby=5&panorama=1&eotf=0,1,2&req_reason=0"
      "&supported_drms=0,1,2,3&web_location=$kWebLocation",
    );
    Future<Map> guest() async => biliRoomPlayData(
      await HttpClient.instance.getJson(
        _roomPlayInfoUrl,
        queryParameters: query,
        header: BiliWeb.apiHeaders(cookie: guestJar ??= await _guestJar()),
      ),
    );
    if (mode.how != _BiliPlayLogin.login) {
      return _BiliPlayInfo(await guest(), mode, playClock());
    }
    var answered = false;
    var rejected = false;
    Object? error;
    try {
      var result = await HttpClient.instance.getJson(
        _roomPlayInfoUrl,
        queryParameters: query,
        header: await getHeader(),
      );
      answered = true;
      rejected = result is Map && _biliQn(result["code"]) == -101;
      var data = biliRoomPlayData(result);
      _loginPlayFailed = null;
      return _BiliPlayInfo(data, mode, playClock());
    } catch (e) {
      error = e;
    }
    Map data;
    try {
      data = await guest();
    } catch (e) {
      // 游客也没读到：不是登录的问题，不进等待期
      CoreLog.w("哔哩哔哩：带登录和照游客都没读到播放信息（$error；$e）");
      rethrow;
    }
    // 带登录的请求没有 HTTP 回应（断网、超时）多半是一时连不上，不进等待期
    var noAnswer = !answered && error is CoreError && error.statusCode == 0;
    if (noAnswer) {
      CoreLog.w("哔哩哔哩：带登录读取播放信息没成功，这次照游客读（$error）");
    } else {
      _loginPlayFailed = (
        until: playClock().add(kLoginPlayRetry),
        cookie: mode.cookie,
        rejected: rejected,
      );
      CoreLog.w("哔哩哔哩：带登录读取播放信息没成功，接下来照游客读（$error）");
    }
    return _BiliPlayInfo(
      data,
      _BiliPlayMode(
        rejected ? _BiliPlayLogin.rejected : _BiliPlayLogin.failed,
        mode.cookie,
        false,
      ),
      playClock(),
    );
  }

  /// 播放信息转成播放地址（[hls] 为 true 时是 AVPlayer 用的），说明按读它时的身份
  LivePlayUrl _playUrl(_BiliPlayInfo info, Object? qn, {bool hls = false}) =>
      parseBiliLivePlayUrl(
        info.data,
        qn,
        hls: hls,
        loggedIn: info.mode.how != _BiliPlayLogin.guest,
        loginFailed: info.mode.how == _BiliPlayLogin.rejected,
        loginOff: info.mode.off,
        headers: kPlayHeaders,
      );

  /// 取流结果记一条日志（不含 Cookie 和地址）：请求的 qn、实际给的、用的身份
  void _logPlay(String what, Object? qn, LivePlayUrl play, _BiliPlayLogin how) {
    var served = play.urls.isEmpty
        ? "没有线路"
        : play.servedQuality ?? "所选的一档";
    CoreLog.i(
      "哔哩哔哩$what：请求 qn $qn，给的是 $served"
      "（${how.label}，${play.urls.length} 条线路）",
    );
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    var info = _pagePlay(detail.roomId);
    if (info == null) {
      info = await _roomPlayInfo(detail.roomId);
      // 接下来按默认清晰度播放时可以直接用这份，不用再请求一次
      _pagePlayInfo[detail.roomId] = info;
    }
    var qualities = parseBiliQualities(info.data);
    CoreLog.i(
      "哔哩哔哩清晰度：${qualities.map((e) => e.data).join("/")}"
      "（${info.mode.how.label}）",
    );
    return qualities;
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    var cached = _pagePlay(detail.roomId);
    _pagePlayInfo.remove(detail.roomId);
    var info = cached != null && biliPlayInfoHasQn(cached.data, quality.data)
        ? cached
        : await _roomPlayInfo(detail.roomId, qn: quality.data);
    var play = _playUrl(info, quality.data);
    _logPlay("取流", quality.data, play, info.mode.how);
    return play;
  }

  /// 播放直播流时带的请求头（mpv 和 AVPlayer 一样），与接口请求同一个浏览器身份
  static Map<String, String> get kPlayHeaders => BiliWeb.playHeaders();

  /// iOS 系统画中画（AVPlayer）用的 HLS 地址
  ///
  /// 同一接口（参数同网页端），只取 http_hls、H.264（HEVC 在 AVPlayer 里会黑屏），
  /// 清晰度和所选的一样（没有时见 [parseBiliLivePlayUrl]）；fMP4 在前、TS 在后，
  /// 见 [parseBiliLiveHlsUrls]。地址约 58 分钟过期，过期后 App 会重新读取
  @override
  Future<LivePlayUrl?> getAvPlayerUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    // 请求和网页端播放器一样，从返回的全部线路里挑 HLS、H.264
    var info = await _roomPlayInfo(detail.roomId, qn: quality.data);
    var play = _playUrl(info, quality.data, hls: true);
    _logPlay("画中画取流", quality.data, play, info.mode.how);
    return play.urls.isEmpty ? null : play;
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    const baseUrl =
        "https://api.live.bilibili.com/xlive/web-interface/v1/second/getListByArea";
    var url = "$baseUrl?platform=web&sort=online&page_size=30&page=$page";

    var queryParams = await getWbiSign(url);

    var result = await HttpClient.instance.getJson(
      baseUrl,
      queryParameters: queryParams,
      header: await getHeader(),
    );

    var hasMore = (result["data"]["list"] as List).isNotEmpty;
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["list"]) {
      var roomItem = LiveRoomItem(
        roomId: item["roomid"].toString(),
        title: item["title"].toString(),
        cover: "${item["cover"]}@400w.jpg",
        userName: item["uname"].toString(),
        online: int.tryParse(item["online"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  /// 登录 Cookie 里的账号（DedeUserID）。弹幕认证包的 uid 必须和取弹幕 token 的账号一致
  int get cookieUid =>
      int.tryParse(
        RegExp(r"(?:^|;\s*)DedeUserID=(\d+)").firstMatch(cookie)?.group(1) ??
            "",
      ) ??
      0;

  /// 打开直播间页面，取出页面里的房间信息和播放信息（网页端进房时这两份都不另调接口），
  /// 连同打开时用的身份。页面里的播放信息也用于取流：取流照游客时（见 [_playMode]）
  /// 页面也照游客打开。页面打不开或格式变了时返回 null，改用接口
  Future<(BiliRoomPage, _BiliPlayMode)?> _loadRoomPage(String roomId) async {
    var mode = _playMode();
    try {
      var jar = mode.how == _BiliPlayLogin.login
          ? (await getHeader())["cookie"] ?? ""
          : await _guestJar();
      var html = await HttpClient.instance.getText(
        "https://live.bilibili.com/$roomId",
        header: BiliWeb.pageHeaders(cookie: jar),
      );
      var page = parseBiliRoomPage(html);
      return page == null ? null : (page, mode);
    } catch (e) {
      CoreLog.error(e);
      return null;
    }
  }

  /// 进直播间时的最近聊天（[parseBiliChatHistory]）。[roomId] 是长房号，
  /// 不用 WBI 签名，没登录也能读（名字可能打了码）
  Future<List<LiveMessage>> getChatHistory(int roomId) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/xlive/web-room/v1/dM/gethistory",
      queryParameters: {"roomid": roomId, "room_type": 0},
      header: await getHeader(),
    );
    return parseBiliChatHistory(result);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    var loaded = await _loadRoomPage(roomId);
    var page = loaded?.$1;
    var roomInfo = page != null
        ? Map<String, dynamic>.from(page.info)
        : await getRoomInfo(roomId: roomId);
    var realRoomId = roomInfo["room_info"]["room_id"].toString();
    var pagePlay = page?.play;
    if (pagePlay != null) {
      _pagePlayInfo[realRoomId] = _BiliPlayInfo(
        pagePlay,
        loaded!.$2,
        playClock(),
      );
    }

    const danmuInfoBaseUrl =
        "https://api.live.bilibili.com/xlive/web-room/v1/index/getDanmuInfo";
    var danmuInfoUrl =
        "$danmuInfoBaseUrl?id=$realRoomId&type=0&web_location=$kWebLocation";
    var queryParams = await getWbiSign(danmuInfoUrl);
    var roomDanmakuResult = await HttpClient.instance.getJson(
      danmuInfoBaseUrl,
      queryParameters: queryParams,
      header: await getHeader(),
    );
    List<String> serverHosts = (roomDanmakuResult["data"]["host_list"] as List)
        .map<String>((e) => e["host"].toString())
        .toList();

    //var buvid = await getBuvid();
    // 从 roomInfo 中提取 live_start_time
    String? liveStartTime = roomInfo["room_info"]?["live_start_time"]
        ?.toString();

    // 计算开播时长并打印到控制台 (参考斗鱼的实现)
    if (liveStartTime != null &&
        liveStartTime.isNotEmpty &&
        liveStartTime != "0") {
      // 检查是否为0，0可能表示未开播或无此信息
      try {
        int startTimeStamp = int.parse(liveStartTime);
        int currentTimeStamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        int durationInSeconds = currentTimeStamp - startTimeStamp;

        int hours = durationInSeconds ~/ 3600;
        int minutes = (durationInSeconds % 3600) ~/ 60;
        int seconds = durationInSeconds % 60;

        String formattedDuration =
            '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
        print('Bilibili直播间 $roomId 开播时长: $formattedDuration');
      } catch (e) {
        print('计算 Bilibili 开播时长出错: $e');
      }
    }

    return LiveRoomDetail(
      roomId: realRoomId,
      title: roomInfo["room_info"]["title"].toString(),
      cover: roomInfo["room_info"]["cover"].toString(),
      userName: roomInfo["anchor_info"]["base_info"]["uname"].toString(),
      userAvatar: "${roomInfo["anchor_info"]["base_info"]["face"]}@100w.jpg",
      online: asT<int?>(roomInfo["room_info"]["online"]) ?? 0,
      status: (asT<int?>(roomInfo["room_info"]["live_status"]) ?? 0) == 1,
      url: "https://live.bilibili.com/$roomId",
      introduction: roomInfo["room_info"]["description"].toString(),
      // 主播公告就在房间信息里（news_info），不用另外请求
      notice: parseBiliRoomNews(roomInfo),
      danmakuData: BiliBiliDanmakuArgs(
        roomId: int.tryParse(realRoomId) ?? 0,
        uid: cookie.isEmpty ? 0 : (cookieUid > 0 ? cookieUid : userId),
        token: roomDanmakuResult["data"]["token"].toString(),
        serverHost: serverHosts.isNotEmpty
            ? serverHosts.first
            : "broadcastlv.chat.bilibili.com",
        buvid: buvid3,
        // 浏览器连弹幕服务器时带着全部 .bilibili.com 的 Cookie（含 buvid3）
        cookie: (await getHeader())["cookie"] ?? cookie,
        anchorUid: asT<int?>(roomInfo["room_info"]["uid"]) ?? 0,
        parentAreaId: asT<int?>(roomInfo["room_info"]["parent_area_id"]) ?? 0,
        areaId: asT<int?>(roomInfo["room_info"]["area_id"]) ?? 0,
      ),
      showTime: liveStartTime, // 将 liveStartTime 赋值给 showTime 字段
      stats: BiliRoomStats.fromRoomInfo(roomInfo),
      voiceRoom: BiliVoiceRoom.fromRoomInfo(roomInfo),
      area: LiveRoomArea.bilibili(roomInfo),
    );
  }

  /// 语聊房现在的房主和麦位（重新读一次房间信息）；不是语聊房时为 null。
  /// 麦位变化没有单独的推送，App 隔一会儿调一次
  Future<LiveVoiceRoom?> getVoiceRoom(String roomId) async =>
      BiliVoiceRoom.fromRoomInfo(await getRoomInfo(roomId: roomId));

  @override
  Future<Map<String, dynamic>> getRoomInfo({required String roomId}) async {
    var url =
        "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom"
        "?room_id=$roomId&web_location=$kWebLocation";
    var queryParams = await getWbiSign(url);
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom",
      queryParameters: queryParams,
      header: await getHeader(),
    );
    print("【B站接口返回】roomId=$roomId, result=$result");
    return result["data"];
  }

  /// 搜索接口（非 wbi 版，带 buvid3 匿名可用）
  Future<dynamic> _search(String type, String keyword, int page) async {
    return await HttpClient.instance.getJson(
      "https://api.bilibili.com/x/web-interface/search/type?context=&search_type=$type&cover_type=user_cover",
      queryParameters: {
        "order": "",
        "keyword": keyword,
        "category_id": "",
        "__refresh__": "",
        "_extra": "",
        "highlight": 0,
        "single_column": 0,
        "page": page,
      },
      header: await getHeader(),
    );
  }

  /// 只有在播的直播间；分页看 data.pageinfo.live_room.numPages
  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    var result = await _search("live", keyword, page);
    return parseBiliRoomSearch(result, page);
  }

  /// 有直播间的用户，包括未开播的；每页 30 个，分页看 data.numPages
  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    var result = await _search("live_user", keyword, page);
    return parseBiliAnchorSearch(result, page);
  }

  /// 综合搜索：search_type=live 一次就有在播的直播间和主播（每页约 6 个，含未开播）
  @override
  Future<LiveSearchAllResult> searchAll(String keyword, {int page = 1}) async {
    var result = await _search("live", keyword, page);
    return parseBiliLiveSearch(result, page);
  }

  /// 用户 UID 对应的直播间号，没有开通直播间时返回 null
  Future<String?> getRoomIdByUid(String uid) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/room/v1/Room/getRoomInfoOld",
      queryParameters: {"mid": uid},
      header: await getHeader(),
    );
    return parseBiliRoomIdByUid(result);
  }

  /// 搜索联想：只要主播。全站联想词（main/suggest）大多是视频词，不用；
  /// 改成主播搜索（live_user，包括未开播的）的前 5 个。和搜索用同一个接口，
  /// 请求太频繁会 -412，App 输入时要放慢（防抖更久、每秒最多一次）
  @override
  Future<List<LiveSuggestion>> getSearchSuggestions(String keyword) async {
    var result = await _search("live_user", keyword, 1);
    return anchorSuggestions(parseBiliAnchorSearch(result, 1).items);
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/room/v1/Room/get_info",
      queryParameters: {"room_id": roomId},
      header: await getHeader(),
    );
    return (asT<int?>(result["data"]["live_status"]) ?? 0) == 1;
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/av/v1/SuperChat/getMessageList",
      queryParameters: {"room_id": roomId},
      header: await getHeader(),
    );
    List<LiveSuperChatMessage> ls = [];
    for (var item in result["data"]?["list"] ?? []) {
      var message = LiveSuperChatMessage(
        id: item["id"]?.toString(),
        backgroundBottomColor: item["background_bottom_color"].toString(),
        backgroundColor: item["background_color"].toString(),
        endTime: DateTime.fromMillisecondsSinceEpoch(item["end_time"] * 1000),
        face: "${item["user_info"]["face"]}@200w.jpg",
        message: item["message"].toString(),
        price: item["price"],
        startTime: DateTime.fromMillisecondsSinceEpoch(
          item["start_time"] * 1000,
        ),
        userName: item["user_info"]["uname"].toString(),
        userId: liveUserId(item["uid"]),
      );
      ls.add(message);
    }
    return ls;
  }

  /// 获取 buvid3 和 buvid4
  /// 返回buvid3和buvid4
  /// ``` json
  /// {
  ///   "b_3": "buvid3",
  ///   "b_4": "buvid4",
  /// }
  /// ```
  Future<Map> getBuvid() async {
    try {
      if (cookie.contains("buvid3")) {
        return {
          "b_3": RegExp(r"buvid3=(.*?);").firstMatch(cookie)?.group(1) ?? "",
          "b_4": RegExp(r"buvid4=(.*?);").firstMatch(cookie)?.group(1) ?? "",
        };
      }

      var result = await HttpClient.instance.getJson(
        "https://api.bilibili.com/x/frontend/finger/spi",
        queryParameters: {},
        header: BiliWeb.apiHeaders(cookie: cookie),
      );
      return result["data"];
    } catch (e) {
      return {"b_3": "", "b_4": ""};
    }
  }

  static String kImgKey = '';
  static String kSubKey = '';
  static const List<int> mixinKeyEncTab = [
    46,
    47,
    18,
    2,
    53,
    8,
    23,
    32,
    15,
    50,
    10,
    31,
    58,
    3,
    45,
    35,
    27,
    43,
    5,
    49,
    33,
    9,
    42,
    19,
    29,
    28,
    14,
    39,
    12,
    38,
    41,
    13,
    37,
    48,
    7,
    16,
    24,
    55,
    40,
    61,
    26,
    17,
    0,
    1,
    60,
    51,
    30,
    4,
    22,
    25,
    54,
    21,
    56,
    59,
    6,
    63,
    57,
    62,
    11,
    36,
    20,
    34,
    44,
    52,
  ];
  Future<(String, String)> getWbiKeys() async {
    if (kImgKey.isNotEmpty && kSubKey.isNotEmpty) {
      return (kImgKey, kSubKey);
    }
    // 获取最新的 img_key 和 sub_key
    var resp = await HttpClient.instance.getJson(
      'https://api.bilibili.com/x/web-interface/nav',
      header: await getHeader(),
    );
    // 带着登录 Cookie 时顺便更新大会员状态
    if (cookie.isNotEmpty) {
      vipActive = parseBiliNavVip(resp);
    }

    var imgUrl = resp["data"]["wbi_img"]["img_url"].toString();
    var subUrl = resp["data"]["wbi_img"]["sub_url"].toString();
    var imgKey = imgUrl.substring(imgUrl.lastIndexOf('/') + 1).split('.').first;
    var subKey = subUrl.substring(subUrl.lastIndexOf('/') + 1).split('.').first;

    kImgKey = imgKey;
    kSubKey = subKey;

    return (imgKey, subKey);
  }

  /// 读取登录账号的大会员状态（x/web-interface/nav），结果同时写入 [vipActive]。
  /// 没登录时为 false，不发请求
  Future<bool> loadVipStatus() async {
    if (cookie.isEmpty) {
      vipActive = false;
      return false;
    }
    var resp = await HttpClient.instance.getJson(
      'https://api.bilibili.com/x/web-interface/nav',
      header: await getHeader(),
    );
    vipActive = parseBiliNavVip(resp);
    return vipActive;
  }

  String getMixinKey(String origin) {
    // 对 imgKey 和 subKey 进行字符顺序打乱编码
    return mixinKeyEncTab.fold("", (s, i) => s + origin[i]).substring(0, 32);
  }

  Future<Map<String, String>> getWbiSign(String url) async {
    var (imgKey, subKey) = await getWbiKeys();

    // 为请求参数进行 wbi 签名
    var mixinKey = getMixinKey(imgKey + subKey);
    var currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    var queryParams = Map<String, String>.from(Uri.parse(url).queryParameters);

    queryParams["wts"] = currentTime.toString(); // 添加 wts 字段

    //按照 key 重排参数
    Map<String, String> map = {};
    var sortedKeys = queryParams.keys.toList()..sort();
    for (var key in sortedKeys) {
      var value = queryParams[key]!;
      // 过滤 value 中的 "!'()*" 字符
      map[key] = value
          .toString()
          .split('')
          .where((c) => "!'()*".contains(c) == false)
          .join('');
    }

    var query = map.keys
        .map((key) => "$key=${Uri.encodeQueryComponent(map[key]!)}")
        .join("&");
    var wbiSign = md5.convert(utf8.encode("$query$mixinKey")).toString();
    queryParams["w_rid"] = wbiSign;
    return queryParams;
  }

  /// 登录 Cookie 中的 csrf（bili_jct）
  String get csrf =>
      RegExp(r"bili_jct=([^;]+)").firstMatch(cookie)?.group(1) ?? "";

  Future<String> getAccessId() async {
    if (accessId.isNotEmpty) {
      return accessId;
    }

    // 获取 access_id
    var resp = await HttpClient.instance.getText(
      "https://live.bilibili.com/lol",
      queryParameters: {},
      header: await getHeader(),
    );
    var id = RegExp(
      r'"access_id":"(.*?)"',
    ).firstMatch(resp)?.group(1)?.replaceAll("\\", "");
    accessId = id ?? "";
    return accessId;
  }
}

/// 直播间页面里的两份数据：[info] 与 getInfoByRoom 的 data 相同，
/// [play] 与 getRoomPlayInfo 的 data 相同（没开播时可能没有）
class BiliRoomPage {
  final Map info;
  final Map? play;
  const BiliRoomPage(this.info, this.play);
}

/// 解析直播间页面里的 `window.__NEPTUNE_IS_MY_WAIFU__ = {...}`
/// （roomInfoRes、roomInitRes）。房间信息缺失或格式不对时返回 null
BiliRoomPage? parseBiliRoomPage(String html) {
  var start = html.indexOf("window.__NEPTUNE_IS_MY_WAIFU__");
  if (start < 0) {
    return null;
  }
  var brace = html.indexOf("{", start);
  var end = brace < 0 ? -1 : html.indexOf("</script>", brace);
  if (end < 0) {
    return null;
  }
  var text = html.substring(brace, end).trim();
  if (text.endsWith(";")) {
    text = text.substring(0, text.length - 1);
  }
  dynamic obj;
  try {
    obj = json.decode(text);
  } catch (_) {
    return null;
  }
  Map? dataOf(dynamic res) =>
      res is Map && res["code"] == 0 && res["data"] is Map ? res["data"] : null;
  var info = obj is Map ? dataOf(obj["roomInfoRes"]) : null;
  if (info == null || info["room_info"] is! Map) {
    return null;
  }
  var play = dataOf(obj["roomInitRes"]);
  return BiliRoomPage(info, play?["playurl_info"] is Map ? play : null);
}

/// 直播间取流用的身份（日志里的写法见 [label]）
enum _BiliPlayLogin {
  /// 没登录
  guest,

  /// 带登录
  login,

  /// 登录着，但关了“播放时使用登录账号”，照游客读
  off,

  /// 登录被拒（code -101），照游客读
  rejected,

  /// 带登录的请求出错（网络、风控等），照游客读
  failed;

  String get label => switch (this) {
    _BiliPlayLogin.login => "带登录",
    _BiliPlayLogin.off => "开关关闭",
    _ => "游客",
  };
}

/// 取流用的身份：[how] 见 [_BiliPlayLogin]；[cookie] 是当时的登录 Cookie（没登录时为空，
/// 换了账号就不是同一个身份）；[off] 是“播放时使用登录账号”关着（没登录时也记下，
/// 这时降档说明不提示去登录）
class _BiliPlayMode {
  final _BiliPlayLogin how;
  final String cookie;
  final bool off;

  const _BiliPlayMode(this.how, this.cookie, this.off);

  bool same(_BiliPlayMode other) =>
      how == other.how && cookie == other.cookie && off == other.off;
}

/// 读到的播放信息（getRoomPlayInfo 或直播间页面里的 data）、读它时用的身份、读的时间
class _BiliPlayInfo {
  final Map data;
  final _BiliPlayMode mode;
  final DateTime at;

  const _BiliPlayInfo(this.data, this.mode, this.at);
}

List<Map> _biliMaps(dynamic value) =>
    value is List ? value.whereType<Map>().toList() : const [];

/// qn 统一成 int（接口偶尔给字符串），读不出时为 null
int? _biliQn(dynamic value) =>
    value is num ? value.toInt() : int.tryParse("${value ?? ""}".trim());

/// getRoomPlayInfo 返回里的 data。code 不为 0 时抛 [CoreError]（用接口的 message；
/// message 为空或只是个数字，如风控的“-352”，时用“读取播放地址失败(code)”）；
/// 没有 data（没开播、换流中）时为空 Map，解析出的地址为空列表
Map biliRoomPlayData(dynamic result) {
  if (result is Map && result["code"] != null && result["code"] != 0) {
    var message = result["message"]?.toString().trim() ?? "";
    throw CoreError(
      message.isNotEmpty && !RegExp(r"^-?\d+$").hasMatch(message)
          ? message
          : "读取播放地址失败({result})".tf({"result": result["code"]}),
    );
  }
  var data = result is Map ? result["data"] : null;
  return data is Map ? data : const {};
}

/// getRoomPlayInfo 的 codec 列表（按 stream、format 的顺序）：协议名、格式名、codec
Iterable<(String, String, Map)> _biliCodecs(dynamic data) sync* {
  var playurlInfo = data is Map ? data["playurl_info"] : null;
  var playurl = playurlInfo is Map ? playurlInfo["playurl"] : null;
  for (var stream in _biliMaps(playurl is Map ? playurl["stream"] : null)) {
    for (var format in _biliMaps(stream["format"])) {
      for (var codec in _biliMaps(format["codec"])) {
        yield (
          stream["protocol_name"]?.toString() ?? "",
          format["format_name"]?.toString() ?? "",
          codec,
        );
      }
    }
  }
}

/// g_qn_desc 里各 qn 的名字
Map<int, String> _biliQnNames(dynamic data) {
  var playurlInfo = data is Map ? data["playurl_info"] : null;
  var playurl = playurlInfo is Map ? playurlInfo["playurl"] : null;
  var names = <int, String>{};
  for (var item in _biliMaps(playurl is Map ? playurl["g_qn_desc"] : null)) {
    var qn = _biliQn(item["qn"]);
    var desc = item["desc"]?.toString().trim() ?? "";
    if (qn != null && desc.isNotEmpty) {
      names[qn] = desc;
    }
  }
  return names;
}

/// 可选清晰度：名称取 g_qn_desc，列表取第一个 H.264 编码的 accept_qn（没有 H.264 时
/// 取第一个编码）。qn 存为 int，按 qn 从高到低排；没有名字的叫“未知清晰度（qn）”，
/// 名字重复时后面的加上 qn，两项不会同名
List<LivePlayQuality> parseBiliQualities(dynamic data) {
  var names = _biliQnNames(data);
  var codecs = _biliCodecs(data).map((e) => e.$3).toList();
  var codec = codecs.firstWhere(
    (e) => e["codec_name"] == "avc",
    orElse: () => codecs.isEmpty ? const {} : codecs.first,
  );
  var accept = codec["accept_qn"];
  var qns = {
    for (var qn in accept is List ? accept : const []) _biliQn(qn),
  }.whereType<int>().toList()..sort((a, b) => b.compareTo(a));
  var used = <String>{};
  var list = <LivePlayQuality>[];
  for (var qn in qns) {
    var name = names[qn] ?? "未知清晰度（{qn}）".tf({"qn": qn});
    if (!used.add(name)) {
      name = "$name（$qn）";
      used.add(name);
    }
    list.add(LivePlayQuality(quality: name, data: qn));
  }
  return list;
}

/// 要播的编码（格式名、codec）：mpv 用 FLV 和 fMP4 的 H.264，没有能播的 H.264 时
/// 用 FLV 和 fMP4 的其他编码（如 HEVC，mpv 能解）；
/// [hls] 为 true 时是 AVPlayer 用的 http_hls 里 fMP4 和 TS 的 H.264（HEVC 会黑屏）
List<(String, Map)> _biliPlayCodecs(dynamic data, {bool hls = false}) {
  var codecs = [
    for (var (protocol, format, codec) in _biliCodecs(data))
      if (hls
          ? (protocol.isEmpty || protocol == "http_hls") &&
                (format == "fmp4" || format == "ts")
          : format == "flv" || format == "fmp4")
        (format, codec),
  ];
  var avc = codecs.where((e) => e.$2["codec_name"] == "avc").toList();
  if (hls || avc.any((e) => _biliHasUrl(e.$2))) {
    return avc;
  }
  return codecs;
}

/// 实际要播的一档，只看有地址的编码：有编码的 current_qn 等于请求的 [qn] 时就是它；
/// 都不等时取不高于请求的最高一档，没有时取高于请求的最低一档（没请求 qn 时取最高）；
/// 都没写 current_qn 时为 null（不知道，线路全留）
int? _biliPickQn(List<(String, Map)> codecs, Object? qn) {
  var served = codecs
      .where((e) => _biliHasUrl(e.$2))
      .map((e) => _biliQn(e.$2["current_qn"]))
      .whereType<int>()
      .toSet();
  if (served.isEmpty) {
    return null;
  }
  var want = _biliQn(qn);
  if (want == null) {
    return served.reduce((a, b) => a > b ? a : b);
  }
  if (served.contains(want)) {
    return want;
  }
  var below = served.where((e) => e < want);
  if (below.isNotEmpty) {
    return below.reduce((a, b) => a > b ? a : b);
  }
  return served.reduce((a, b) => a < b ? a : b);
}

/// 只留实际要播的那一档的编码，同一清晰度的线路不混用不同的 qn。
/// 给的就是请求的那一档时，没写 current_qn 的编码也留着，排在后面
List<(String, Map)> _biliServedCodecs(
  List<(String, Map)> codecs,
  Object? qn,
) {
  var pick = _biliPickQn(codecs, qn);
  if (pick == null) {
    return codecs;
  }
  return [
    ...codecs.where((e) => _biliQn(e.$2["current_qn"]) == pick),
    if (pick == _biliQn(qn))
      ...codecs.where((e) => _biliQn(e.$2["current_qn"]) == null),
  ];
}

/// codec 的每路地址：url_info.host + base_url + url_info.extra，只要 http 开头的
Iterable<String> _biliCodecUrls(Map codec) sync* {
  var baseUrl = codec["base_url"]?.toString() ?? "";
  if (baseUrl.isEmpty) {
    return;
  }
  for (var info in _biliMaps(codec["url_info"])) {
    var url = "${info["host"] ?? ""}$baseUrl${info["extra"] ?? ""}";
    if (url.startsWith("http")) {
      yield url;
    }
  }
}

/// codec 至少有一路地址
bool _biliHasUrl(Map codec) => _biliCodecUrls(codec).isNotEmpty;

/// 把 codec 的每路地址加进 [urls]，去重
void _biliAddUrls(List<String> urls, Map codec) {
  for (var url in _biliCodecUrls(codec)) {
    if (!urls.contains(url)) {
      urls.add(url);
    }
  }
}

List<String> _biliMcdnLast(List<String> urls) => [
  ...urls.where((e) => !e.contains("mcdn")),
  ...urls.where((e) => e.contains("mcdn")),
];

/// 播放地址：只取 FLV 和 fMP4 格式的 H.264（与以前只请求 format=0,2、codec=0 时相同；
/// 没有能播的 H.264 时取其他编码，见 [_biliPlayCodecs]），
/// 每路为 url_info.host + base_url + url_info.extra，mcdn 线路排在后面。
/// 线路只留同一档清晰度：current_qn 等于 [qn] 的；没有时取最接近的一档（见 [_biliPickQn]）
List<String> parseBiliPlayUrls(dynamic data, {Object? qn}) {
  var urls = <String>[];
  for (var (_, codec) in _biliServedCodecs(_biliPlayCodecs(data), qn)) {
    _biliAddUrls(urls, codec);
  }
  return _biliMcdnLast(urls);
}

/// 这份播放信息里 mpv 要播的地址是不是 [qn] 这个清晰度的（见 [_biliPickQn]）
bool biliPlayInfoHasQn(dynamic data, Object? qn) {
  var want = _biliQn(qn);
  return want != null && _biliPickQn(_biliPlayCodecs(data), want) == want;
}

/// 实际给的 qn 和请求的 [qn] 不同时为实际给的；相同、或接口没写 current_qn 时为 null。
/// 只看要播的编码（见 [_biliPlayCodecs]）
int? biliServedQn(dynamic data, Object? qn, {bool hls = false}) {
  var want = _biliQn(qn);
  var pick = _biliPickQn(_biliPlayCodecs(data, hls: hls), qn);
  return want == null || pick == null || pick == want ? null : pick;
}

/// 直播线路的顺序：FLV 在前、HLS（fMP4）在后，同一种里 mcdn 排在后面，其余保持接口给的顺序。
///
/// 原来的排序比较函数前后不一致（两个都不含 mcdn 时也返回 -1），结果要看排序算法。
/// FLV 放前面：主播重新推流时 FLV 会带上新的编码参数，ffmpeg 能接着正常解码；
/// HLS（fMP4）换了初始化段时 ffmpeg 会跳过它，之后一直按旧参数解码，画面花到重新打开为止
List<String> orderBiliLiveUrls(List<String> urls) {
  bool flv(String url) =>
      (Uri.tryParse(url)?.path ?? url).toLowerCase().endsWith(".flv");
  bool mcdn(String url) => url.contains("mcdn");
  return [
    ...urls.where((e) => flv(e) && !mcdn(e)),
    ...urls.where((e) => flv(e) && mcdn(e)),
    ...urls.where((e) => !flv(e) && !mcdn(e)),
    ...urls.where((e) => !flv(e) && mcdn(e)),
  ];
}

/// 从直播间 getRoomPlayInfo 返回的 data 里取出 AVPlayer 能播的 HLS 地址
///
/// 只看 http_hls 协议、H.264（avc）编码：fMP4 格式在前，TS 在后；
/// 每路地址为 url_info.host + base_url + url_info.extra，同一格式里 mcdn 线路排在后面。
/// 线路只留同一档清晰度，见 [_biliPickQn]。没开播或没有 HLS 时返回空列表
List<String> parseBiliLiveHlsUrls(dynamic data, {Object? qn}) {
  var codecs = _biliPlayCodecs(data, hls: true);
  var byFormat = <String, List<String>>{"fmp4": [], "ts": []};
  for (var (format, codec) in _biliServedCodecs(codecs, qn)) {
    _biliAddUrls(byFormat[format]!, codec);
  }
  return [
    ..._biliMcdnLast(byFormat["fmp4"]!),
    ..._biliMcdnLast(byFormat["ts"]!),
  ];
}

/// getRoomPlayInfo 的 data 转成播放地址（[hls] 为 true 时是 AVPlayer 用的 HLS）。
/// 给出的线路里没有请求的 [qn] 时，用最接近的一档（见 [_biliPickQn]），
/// servedQuality 是它的名字（与清晰度列表里的写法相同），servedNote 说明原因。
/// [loggedIn]：App 里登录着账号；[loginFailed]：带登录的请求被拒，[data] 是游客的返回；
/// [loginOff]：关了“播放时使用登录账号”，[data] 是游客的返回
LivePlayUrl parseBiliLivePlayUrl(
  dynamic data,
  Object? qn, {
  bool hls = false,
  bool loggedIn = false,
  bool loginFailed = false,
  bool loginOff = false,
  Map<String, String>? headers,
}) {
  var urls = hls
      ? parseBiliLiveHlsUrls(data, qn: qn)
      : orderBiliLiveUrls(parseBiliPlayUrls(data, qn: qn));
  var served = urls.isEmpty ? null : biliServedQn(data, qn, hls: hls);
  if (served == null) {
    return LivePlayUrl(urls: urls, headers: headers);
  }
  var name = parseBiliQualities(
    data,
  ).where((e) => e.data == served).firstOrNull?.quality;
  var lower = served < _biliQn(qn)!;
  var note = "哔哩哔哩暂时没有提供所选清晰度".t;
  if (lower && loginOff) {
    // 开关关着时登录也不会带上，不提示去登录
    note = PlayLogin.offNote.t;
  } else if (lower && !loggedIn) {
    note = "哔哩哔哩没有提供所选清晰度，登录后可能可用".t;
  } else if (lower && loginFailed) {
    note = "哔哩哔哩登录未生效，已按游客播放，可重新登录后再试".t;
  }
  return LivePlayUrl(
    urls: urls,
    headers: headers,
    servedQuality:
        name ??
        _biliQnNames(data)[served] ??
        "未知清晰度（{qn}）".tf({"qn": served}),
    servedNote: note,
  );
}

/// 从 x/web-interface/nav 的返回判断是不是有效的大会员
///
/// 要求已登录（isLogin），会员开通状态为 1（vipStatus，新字段 vip.status），
/// 会员类型不为 0（vipType / vip.type：1 月度、2 年度及以上）；
/// 到期时间（vipDueDate / vip.due_date，毫秒）已过时也算无效。
/// 未登录时接口返回 code -101，data 里只有 isLogin=false 和 wbi_img。
bool parseBiliNavVip(dynamic resp, {DateTime? now}) {
  var data = resp is Map ? resp["data"] : null;
  if (data is! Map || data["isLogin"] != true) {
    return false;
  }
  var vip = data["vip"] is Map ? data["vip"] as Map : const {};
  int value(dynamic v) => v is num ? v.toInt() : int.tryParse("$v") ?? 0;
  var status = value(data["vipStatus"] ?? vip["status"]);
  var type = value(data["vipType"] ?? vip["type"]);
  if (status != 1 || type == 0) {
    return false;
  }
  var due = value(data["vipDueDate"] ?? vip["due_date"]);
  // 个别字段（如 tv_due_date）是秒，按数量级兼容
  if (due > 0 && due < 100000000000) {
    due *= 1000;
  }
  var nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  return due <= 0 || due > nowMs;
}
