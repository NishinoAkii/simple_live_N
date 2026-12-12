import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart' show DioException, DioExceptionType;
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/room_area.dart';
import 'package:simple_live_core/src/common/search_parser.dart';
import 'package:crypto/crypto.dart';
import 'package:simple_live_core/src/danmaku/huya_headline.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_req.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_resp.dart';
import 'package:simple_live_core/src/model/tars/get_expression_emoticon_package_req.dart';
import 'package:simple_live_core/src/model/tars/get_expression_emoticon_package_resp.dart';
import 'package:simple_live_core/src/model/tars/huya_user_id.dart';
import 'package:tars_dart/tars/net/base_tars_http.dart';

class HuyaSite implements LiveSite, LiveSearchAllSite {
  /// 登录 Cookie（网页登录 huya.com 后的整串 Cookie），没登录时为空。
  /// “播放时使用登录账号”开着时取播放地址的令牌带上它，用来获取登录用户
  /// 可看的清晰度（见 [getCndTokenInfoEx]）。不登录也能看直播
  String cookie = "";

  /// 登录账号的 uid（Cookie 里的 yyuid），没登录时为 0
  int get loginUid => huyaCookieUid(cookie);

  static const baseUrl = "https://m.huya.com/";
  final String kUserAgent =
      "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36 Edg/117.0.0.0";

  static const String HYSDK_UA =
      "HYSDK(Windows, 30000002)_APP(pc_exe&7060000&official)_SDK(trans&2.32.3.5646)";

  static Map<String, String> requestHeaders =  {
      'Origin': baseUrl,
      'Referer': baseUrl,
      'User-Agent': HYSDK_UA,
  };

  final BaseTarsHttp tupClient =
  BaseTarsHttp("http://wup.huya.com", "liveui", headers: requestHeaders);

  /// 带登录取令牌用的 wup 入口：走 https，Cookie 不走明文 http
  late final BaseTarsHttp tupLoginClient =
      BaseTarsHttp("https://wup.huya.com", "liveui", headers: requestHeaders);

  String? playUserAgent;
  @override
  String id = "huya";

  @override
  String name = "虎牙直播";

  @override
  LiveDanmaku getDanmaku() => HuyaDanmaku(site: this);

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [
      LiveCategory(id: "1", name: "网游", children: []),
      LiveCategory(id: "2", name: "单机", children: []),
      LiveCategory(id: "8", name: "娱乐", children: []),
      LiveCategory(id: "3", name: "手游", children: []),
    ];

    for (var item in categories) {
      var items = await getSubCategores(item.id);
      item.children.addAll(items);
    }
    return categories;
  }

  Future<List<LiveSubCategory>> getSubCategores(String id) async {
    var result = await HttpClient.instance.getJson(
      "https://live.cdn.huya.com/liveconfig/game/bussLive",
      queryParameters: {
        "bussType": id,
      },
    );

    List<LiveSubCategory> subs = [];
    for (var item in result["data"]) {
      var gid = "";

      if (item["gid"] is Map) {
        gid = item["gid"]["value"].toString().split(",").first;
      } else if (item["gid"] is double) {
        gid = item["gid"].toInt().toString();
      } else if (item["gid"] is int) {
        gid = item["gid"].toString();
      } else {
        gid = item["gid"].toString();
      }

      var subCategory = LiveSubCategory(
        id: gid,
        name: item["gameFullName"].toString(),
        parentId: id,
        pic: "https://huyaimg.msstatic.com/cdnimage/game/$gid-MS.jpg",
      );
      subs.add(subCategory);
    }

    return subs;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(LiveSubCategory category,
      {int page = 1}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://www.huya.com/cache.php",
      queryParameters: {
        "m": "LiveList",
        "do": "getLiveListByPage",
        "tagAll": 0,
        "gameId": category.id,
        "page": page
      },
    );
    var result = json.decode(resultText);
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["datas"]) {
      var cover = item["screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }
      var title = item["introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["roomName"]?.toString() ?? "";
      }

      var roomItem = LiveRoomItem(
        roomId: item["profileRoom"].toString(),
        title: title,
        cover: cover,
        userName: item["nick"].toString(),
        online: int.tryParse(item["totalCount"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["page"] < result["data"]["totalPage"];
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites(
      {required LiveRoomDetail detail}) {
    List<LivePlayQuality> qualities = <LivePlayQuality>[];
    var urlData = detail.data as HuyaUrlDataModel;
    if (urlData.bitRates.isEmpty) {
      urlData.bitRates = [
        HuyaBitRateModel(
          name: "原画",
          bitRate: 0,
        ),
        HuyaBitRateModel(name: "超清", bitRate: 2000),
      ];
    }
    // if (urlData.lines.isEmpty) {
    //   urlData.lines = [
    //     HuyaLineModel(line: "tx.flv.huya.com", lineType: HuyaLineType.flv,),
    //     HuyaLineModel(line: "bd.flv.huya.com", lineType: HuyaLineType.flv),
    //     HuyaLineModel(line: "al.flv.huya.com", lineType: HuyaLineType.flv),
    //     HuyaLineModel(line: "hw.flv.huya.com", lineType: HuyaLineType.flv),
    //   ];
    // }
    //var url = getRealUrl(urlData.url);

    // 服务器的顺序（高的在前）；sort 越大越清晰
    var bitRates = urlData.bitRates;
    for (var i = 0; i < bitRates.length; i++) {
      var item = bitRates[i];
      // var urls = <String>[];
      // for (var line in urlData.lines) {
      //   var src = line.line;
      //   src += "/${line.streamName}";
      //   if (line.lineType == HuyaLineType.flv) {
      //     //src = src.replaceAll(".m3u8", ".flv");
      //     src += ".flv";
      //   }
      //   if (line.lineType == HuyaLineType.hls) {
      //     src += ".m3u8";
      //   }
      //   var parms = processAnticode(
      //     line.lineType == HuyaLineType.flv
      //         ? line.flvAntiCode
      //         : line.hlsAntiCode,
      //     urlData.uid,
      //     line.streamName,
      //   );
      //   src += "?$parms";
      //   if (item.bitRate > 0) {
      //     src += "&ratio=${item.bitRate}";
      //   }
      //   urls.add(src);
      // }

      qualities.add(LivePlayQuality(
        data: {
          "urls": urlData.lines,
          "bitRate": item.bitRate,
        },
        quality: item.name,
        sort: bitRates.length - i,
      ));
    }

    return Future.value(qualities);
  }

  // 每次访问播放虎牙都需要获取一次，不太合理，倾向于在客户端获取保存替换
  Future<String> getHuYaUA() async {
    if (playUserAgent != null) {
      return playUserAgent!;
    }
    try {
      var result = await HttpClient.instance.getJson(
        "https://github.iill.moe/xiaoyaocz/dart_simple_live/master/assets/play_config.json",
        queryParameters: {
          "ts": DateTime.now().millisecondsSinceEpoch,
        },
      );
      playUserAgent = json.decode(result)['huya']['user_agent'];
    } catch (e) {
      CoreLog.error(e);
    }
    return playUserAgent ?? HYSDK_UA;
  }

  @override
  Future<LivePlayUrl> getPlayUrls(
      {required LiveRoomDetail detail,
      required LivePlayQuality quality}) async {
    var ls = <String>[];
    int bitRate = quality.data["bitRate"];
    var lines = <HuyaLineModel>[
      for (var element in quality.data["urls"]) element as HuyaLineModel,
    ];
    // 登录、开关和暂停只看开头的，日志照这时的情况写
    var hasLogin = loginUid > 0;
    var switchOff = hasLogin && !PlayLogin.enabled;
    var paused = hasLogin && !switchOff && _loginTokenPaused;
    // 带登录取令牌没成功一次后，其余线路照游客取，不再每条线路都试
    var withLogin = hasLogin && !switchOff && !paused;
    var loggedIn = 0;
    for (var line in lines) {
      var token = await _cdnToken(line.streamName, withLogin: withLogin);
      withLogin = token.loggedIn;
      if (token.loggedIn) {
        loggedIn++;
      }
      ls.add(_playUrl(line, bitRate, token.token));
    }
    // 全部线路用的是带登录的令牌时，另加一条游客令牌的线路（第一条线路），
    // 带登录的令牌不被 CDN 接受时，换线路、断流重连能换到它
    var guestLine = 0;
    if (withLogin && loggedIn > 0) {
      try {
        var token = await _cdnToken(lines.first.streamName, withLogin: false);
        ls.add(_playUrl(lines.first, bitRate, token.token));
        guestLine = 1;
      } catch (e) {
        CoreLog.w("虎牙：另加的游客令牌线路没取到（${e.runtimeType}）");
      }
    }
    // 虎牙的令牌回复里没有实际给的码率档，这里只记请求的档和令牌是不是带登录取的。
    // 游客也能取到列出的全部档，开关关着时不给说明
    var how = !hasLogin
        ? "游客"
        : switchOff
            ? "开关关闭，照游客取令牌"
            : paused
                ? "带登录取令牌暂停（上次连不上），照游客取"
                : "带登录取令牌 $loggedIn/${lines.length} 条线路"
                    "${guestLine > 0 ? "，另加 $guestLine 条游客令牌线路" : ""}";
    CoreLog.i("虎牙取流：请求码率档 ${bitRate > 0 ? bitRate : "原画"}，$how");
    // 最新UA需要额外验证，此方法暂时弃用
    // var ua = await getHuYaUA();
    return LivePlayUrl(
      urls: ls,
      headers: {"user-agent": HYSDK_UA},
    );
  }

  /// iOS 系统画中画（AVPlayer）用的 HLS 地址
  ///
  /// 和 [getPlayUrls] 同样的线路和签名，只把 FLV 地址换成 HLS 写法（见 [huyaHlsUrl]）；
  /// 换不了的线路跳过
  @override
  Future<LivePlayUrl?> getAvPlayerUrls(
      {required LiveRoomDetail detail,
      required LivePlayQuality quality}) async {
    var play = await getPlayUrls(detail: detail, quality: quality);
    var urls = play.urls.map(huyaHlsUrl).whereType<String>().toList();
    if (urls.isEmpty) {
      return null;
    }
    return LivePlayUrl(urls: urls, headers: play.headers);
  }

  Future<String> getPlayUrl(HuyaLineModel line, int bitRate) async {
    var antiCode = await getCndTokenInfoEx(line.streamName);
    return _playUrl(line, bitRate, antiCode);
  }

  /// 用令牌 [antiCode] 拼一条线路的 FLV 地址。地址里没有登录信息
  String _playUrl(HuyaLineModel line, int bitRate, String antiCode) {
    antiCode = buildAntiCode(line.streamName, line.presenterUid, antiCode);
    var url = '${line.line}/${line.streamName}.flv?${antiCode}&codec=264';
    if (bitRate > 0) {
      url += "&ratio=$bitRate";
    }
    return url;
  }

  // 构造 anticode, python转写
  /// [stream] streamname [presenterUid] 用户id [antiCode] 页面anti
  ///
  /// return ture anticode
  String buildAntiCode(String stream, int presenterUid, String antiCode) {
    var mapAnti = Uri(query: antiCode).queryParametersAll;
    if (!mapAnti.containsKey("fm")) {
      return antiCode;
    }

    var ctype = mapAnti["ctype"]?.first ?? "huya_pc_exe";
    var platformId = int.tryParse(mapAnti["t"]?.first ?? "0");

    bool isWap = platformId == 103;
    var clacStartTime = DateTime.now().millisecondsSinceEpoch;

    CoreLog.i(
        "using $presenterUid | ctype-{$ctype} | platformId - {$platformId} | isWap - {$isWap} | $clacStartTime");

    var seqId = presenterUid + clacStartTime;
    final secretHash =
        md5.convert(utf8.encode('$seqId|$ctype|$platformId')).toString();

    final convertUid = rotl64(presenterUid);
    final calcUid = isWap ? presenterUid : convertUid;
    final fm = Uri.decodeComponent(mapAnti['fm']!.first);
    final secretPrefix = utf8.decode(base64.decode(fm)).split('_').first;
    var wsTime = mapAnti['wsTime']!.first;
    final secretStr =
        '${secretPrefix}_${calcUid}_${stream}_${secretHash}_$wsTime';

    final wsSecret = md5.convert(utf8.encode(secretStr)).toString();

    final rnd = Random();
    final ct =
        ((int.parse(wsTime, radix: 16) + rnd.nextDouble()) * 1000).toInt();
    final uuid = (((ct % 1e10) + rnd.nextDouble()) * 1e3 % 0xffffffff)
        .toInt()
        .toString();
    final Map<String, dynamic> antiCodeRes = {
      'wsSecret': wsSecret,
      'wsTime': wsTime,
      'seqid': seqId,
      'ctype': ctype,
      'ver': '1',
      'fs': mapAnti['fs']!.first,
      'fm': Uri.encodeComponent(mapAnti['fm']!.first),
      't': platformId,
    };
    if (isWap) {
      antiCodeRes.addAll({
        'uid': presenterUid,
        'uuid': uuid,
      });
    } else {
      antiCodeRes['u'] = convertUid;
    }

    return antiCodeRes.entries.map((e) => '${e.key}=${e.value}').join('&');
  }

  /// 网页端的 wup 接口（servant wupui），读表情包用，不需要登录
  late final BaseTarsHttp wupuiClient = BaseTarsHttp(
    "https://wup.huya.com",
    "wupui",
    headers: {
      "Origin": "https://www.huya.com",
      "Referer": "https://www.huya.com/",
      "User-Agent":
          "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36",
    },
  );

  /// 直播间的表情包（默认表情、贵族/等级表情、梗表情…），和网页端
  /// roomEmoticon 模块的请求一样，匿名即可。
  /// [presenterUid] 是主播 uid（网页端的 lp），[gid] 是分类 id
  Future<List<HuyaExpressionEmoticonPackage>> getEmoticonPackages({
    required int presenterUid,
    required int gid,
  }) async {
    var req = GetExpressionEmoticonPackageReq()
      ..lPid = presenterUid
      ..iGid = gid
      ..iSceneType = 1;
    req.tId.sHuYaUA = "webh5&2610260926&websocket";
    var resp = await wupuiClient.tupRequest(
      "getExpressionEmoticonPackage",
      req,
      GetExpressionEmoticonPackageResp(),
    );
    // 网页端：sMessage 不为空时是错误
    if (resp.sMessage.isNotEmpty && resp.vPackage.isEmpty) {
      throw CoreError("虎牙表情包读取失败：{sMessage}".tf({"sMessage": resp.sMessage}));
    }
    return resp.vPackage;
  }

  /// 一条流的 CDN 令牌（sFlvToken）。登录了先带登录取，见 [_cdnToken]
  Future<String> getCndTokenInfoEx(String stream) async {
    return (await _cdnToken(stream, withLogin: _playWithLogin)).token;
  }

  /// 取令牌时带登录：已登录且“播放时使用登录账号”开着（[PlayLogin.enabled]）。
  /// 开关关着时取令牌的请求和游客的一样
  bool get _playWithLogin => PlayLogin.enabled && loginUid > 0;

  /// 带登录取令牌最多等这么久，过了照游客取。也是带登录那个 wup 入口的
  /// 连接和等回复时限，超时的请求由 dio 断开（wup 入口本身几乎不限时）
  Duration loginTokenTimeout = const Duration(seconds: 8);

  /// 带登录取令牌超时或连不上后，这么久内直接照游客取，不再每次多等
  Duration loginTokenPause = const Duration(minutes: 5);

  DateTime? _loginTokenPauseUntil;

  bool get _loginTokenPaused {
    var until = _loginTokenPauseUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// 超时、连不上算网络问题，暂停带登录取令牌；登录失效等别的错误回得快，不暂停
  static bool _isNetworkFailure(Object e) {
    if (e is TimeoutException) {
      return true;
    }
    if (e is DioException) {
      return e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError;
    }
    return false;
  }

  /// 取令牌时请求里的用户信息。[withLogin]、已登录且开关开着时带上 uid
  /// （Cookie 的 yyuid）、设备号（guid）和整串 Cookie，和网页播放器取令牌时
  /// 一样（vplayer.js 的 _getUserId）；否则只有客户端标识，和以前一样
  HuyaUserId cdnTokenUserId({required bool withLogin}) {
    var tid = HuyaUserId()..sHuYaUA = "pc_exe&7060000&official";
    if (withLogin && _playWithLogin) {
      tid
        ..lUid = loginUid
        ..sGuid = huyaCookieValue(cookie, "guid")
        ..sCookie = cookie;
    }
    return tid;
  }

  Future<String> _requestCdnToken(
    BaseTarsHttp client,
    String stream, {
    required bool withLogin,
  }) async {
    var tReq = GetCdnTokenExReq()
      ..tId = cdnTokenUserId(withLogin: withLogin)
      ..sStreamName = stream;
    var resp = await client.tupRequest(
      "getCdnTokenInfoEx",
      tReq,
      GetCdnTokenExResp(),
    );
    return resp.sFlvToken;
  }

  /// 取一条流的令牌，[loggedIn] 表示用的是带登录取到的。
  ///
  /// 虎牙网页播放器取令牌时请求里带着登录信息。网页上游客选 3M 以上的档时
  /// 提示“请先登录”（vplayerUI.js），只是网页的限制：游客令牌实测能取到列出的
  /// 全部档。虎牙VIP 的 4K 等会员档按账号开放，所以登录了先带登录取（走
  /// https）；出错、超时或令牌为空时照游客再取一次，登录失效不影响播放。
  /// 超时、连不上后 [loginTokenPause] 内只照游客取。开关关着时只照游客取
  Future<({String token, bool loggedIn})> _cdnToken(
    String stream, {
    required bool withLogin,
  }) async {
    if (withLogin && _playWithLogin && !_loginTokenPaused) {
      tupLoginClient.dio.options
        ..connectTimeout = loginTokenTimeout
        ..sendTimeout = loginTokenTimeout
        ..receiveTimeout = loginTokenTimeout;
      try {
        var token = await _requestCdnToken(
          tupLoginClient,
          stream,
          withLogin: true,
        ).timeout(loginTokenTimeout);
        if (token.isNotEmpty) {
          return (token: token, loggedIn: true);
        }
        CoreLog.w("虎牙：带登录取令牌返回为空，照游客再取一次");
      } catch (e) {
        if (_isNetworkFailure(e)) {
          _loginTokenPauseUntil = DateTime.now().add(loginTokenPause);
        }
        CoreLog.w("虎牙：带登录取令牌没成功，照游客再取一次（${e.runtimeType}）");
      }
    }
    var token = await _requestCdnToken(tupClient, stream, withLogin: false);
    return (token: token, loggedIn: false);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://www.huya.com/cache.php",
      queryParameters: {
        "m": "LiveList",
        "do": "getLiveListByPage",
        "tagAll": 0,
        "page": page
      },
    );
    var result = json.decode(resultText);
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["datas"]) {
      var cover = item["screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }
      var title = item["introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["roomName"]?.toString() ?? "";
      }

      var roomItem = LiveRoomItem(
        roomId: item["profileRoom"].toString(),
        title: title,
        cover: cover,
        userName: item["nick"].toString(),
        online: int.tryParse(item["totalCount"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["page"] < result["data"]["totalPage"];
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    var roomInfo = await _getRoomInfo(roomId);
    var tLiveInfo = roomInfo["roomInfo"]["tLiveInfo"];
    var tProfileInfo = roomInfo["roomInfo"]["tProfileInfo"];

    var title = tLiveInfo["sIntroduction"]?.toString() ?? "";
    if (title.isEmpty) {
      title = tLiveInfo["sRoomName"]?.toString() ?? "";
    }
    var huyaLines = <HuyaLineModel>[];
    var huyaBiterates = <HuyaBitRateModel>[];
    //读取可用线路
    var lines = tLiveInfo["tLiveStreamInfo"]["vStreamInfo"]["value"];
    for (var item in lines) {
      if ((item["sFlvUrl"]?.toString() ?? "").isNotEmpty) {
        huyaLines.add(HuyaLineModel(
          line: item["sFlvUrl"].toString(),
          lineType: HuyaLineType.flv,
          flvAntiCode: item["sFlvAntiCode"].toString(),
          hlsAntiCode: item["sHlsAntiCode"].toString(),
          streamName: item["sStreamName"].toString(),
          cdnType: item["sCdnType"].toString(),
          presenterUid: roomInfo["topSid"]??0,
        ));
      }
    }

    //清晰度
    var biterates = tLiveInfo["tLiveStreamInfo"]["vBitRateInfo"]["value"];
    huyaBiterates.addAll(huyaBitRates(biterates));

    var topSid = roomInfo["topSid"];
    var subSid = roomInfo["subSid"];
    // 表情包、上头条按主播 uid 读；lUid 和 lChannelId（topSid）一般相同
    int presenterUid = _toInt(tLiveInfo["lUid"]) ?? topSid ?? 0;
    _rememberPresenter(roomId, presenterUid);
    _rememberPresenter("${tLiveInfo["lProfileRoom"] ?? ""}", presenterUid);

    return LiveRoomDetail(
      cover: tLiveInfo["sScreenshot"].toString(),
      online: tLiveInfo["lTotalCount"],
      roomId: tLiveInfo["lProfileRoom"].toString(),
      title: title,
      userName: tProfileInfo["sNick"].toString(),
      userAvatar: tProfileInfo["sAvatar180"].toString(),
      introduction: tLiveInfo["sIntroduction"].toString(),
      notice: roomInfo["welcomeText"].toString(),
      status: roomInfo["roomInfo"]["eLiveStatus"] == 2,
      showTime: huyaShowTime(tLiveInfo),
      data: HuyaUrlDataModel(
        url:
            "https:${utf8.decode(base64.decode(roomInfo["roomProfile"]["liveLineUrl"].toString()))}",
        lines: huyaLines,
        bitRates: huyaBiterates,
        uid: getUid(t: 13, e: 10),
      ),
      danmakuData: HuyaDanmakuArgs(
        ayyuid: tLiveInfo["lYyid"] ?? 0,
        topSid: topSid ?? 0,
        subSid: subSid ?? 0,
        presenterUid: presenterUid,
        gid: _toInt(tLiveInfo["iGid"]) ?? 0,
      ),
      url: "https://www.huya.com/$roomId",
      area: LiveRoomArea.huya(roomInfo["roomInfo"]),
    );
  }

  /// 直播间的清晰度（vBitRateInfo），保持服务器的顺序，名字带 HDR 的不要。
  ///
  /// 码率 0 的一项是原画（请求不带 ratio）。虎牙给它的名字是直播间的蓝光上限
  /// （蓝光20M）或超清、流畅，同样的名字在别的直播间是转码档，按名字记住的
  /// 清晰度会选错，所以这一项叫“原画”；已有别的项叫原画时不改
  static List<HuyaBitRateModel> huyaBitRates(dynamic items) {
    var list = <HuyaBitRateModel>[];
    for (var item in items) {
      var name = item["sDisplayName"].toString();
      if (name.contains("HDR")) {
        continue;
      }
      list.add(HuyaBitRateModel(
        bitRate: item["iBitRate"],
        name: name,
      ));
    }
    var source = list.indexWhere((e) => e.bitRate == 0);
    if (source >= 0 && list.every((e) => e.name != "原画")) {
      list[source] = HuyaBitRateModel(bitRate: 0, name: "原画");
    }
    return list;
  }

  /// 开播时间（秒级时间戳，和其他平台的 showTime 一样）。
  /// 在播时 tLiveInfo.iStartTime 是这场的开播时间，没开播时是 0
  static String? huyaShowTime(dynamic tLiveInfo) {
    var start = tLiveInfo is Map ? _toInt(tLiveInfo["iStartTime"]) : null;
    return start == null ? null : "$start";
  }

  static int? _toInt(dynamic value) {
    var n = value is num ? value.toInt() : int.tryParse(value?.toString() ?? "");
    return n == null || n <= 0 ? null : n;
  }

  Future<Map> _getRoomInfo(String roomId) async {
    var resultText = await HttpClient.instance.getText(
      "https://m.huya.com/$roomId",
      queryParameters: {},
      header: {
        "user-agent": kUserAgent,
      },
    );
    var text = RegExp(
            r"window\.HNF_GLOBAL_INIT.=.\{[\s\S]*?\}[\s\S]*?</script>",
            multiLine: false)
        .firstMatch(resultText)
        ?.group(0);
    var jsonText = text!
        .replaceAll(RegExp(r"window\.HNF_GLOBAL_INIT.=."), '')
        .replaceAll("</script>", "")
        .replaceAllMapped(RegExp(r'function.*?\(.*?\).\{[\s\S]*?\}'), (match) {
      return '""';
    });

    var jsonObj = json.decode(jsonText);
    var topSid = int.tryParse(
        RegExp(r'lChannelId":([0-9]+)').firstMatch(resultText)?.group(1) ??
            "0");
    var subSid = int.tryParse(
        RegExp(r'lSubChannelId":([0-9]+)').firstMatch(resultText)?.group(1) ??
            "0");
    jsonObj["topSid"] = topSid;
    jsonObj["subSid"] = subSid;
    return jsonObj;
  }

  /// 搜索接口：不管 v 是几，响应里都同时有主播（"1"，含未开播）和直播间（"3"）
  Future<LiveSearchAllResult> _search(String keyword, int page, int v) async {
    var resultText = await HttpClient.instance.getJson(
      "https://search.cdn.huya.com/",
      queryParameters: {
        "m": "Search",
        "do": "getSearchContent",
        "q": keyword,
        "uid": 0,
        "v": v,
        "typ": -5,
        "livestate": 0,
        "rows": 20,
        "start": (page - 1) * 20,
      },
    );
    return parseHuyaSearch(resultText, page, 20);
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(String keyword,
      {int page = 1}) async {
    // v=4 现在常常 20 秒都不返回（2026-10 实测），v=1 的响应里一样有直播间
    var result = await _search(keyword, page, 1);
    return LiveSearchRoomResult(
        hasMore: result.hasMoreRooms, items: result.rooms);
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(String keyword,
      {int page = 1}) async {
    var result = await _search(keyword, page, 1);
    return LiveSearchAnchorResult(
        hasMore: result.hasMoreAnchors, items: result.anchors);
  }

  /// 综合搜索：一次请求同时拿主播和直播间
  @override
  Future<LiveSearchAllResult> searchAll(String keyword, {int page = 1}) {
    return _search(keyword, page, 1);
  }

  /// 搜索联想：只要主播。typ=-7 的联想只有词（没有房间号），很多是视频、话题词，不用；
  /// 改成主播搜索（v=1，包括未开播的）的前 5 个
  @override
  Future<List<LiveSuggestion>> getSearchSuggestions(String keyword) async {
    var result = await _search(keyword, 1, 1);
    return anchorSuggestions(result.anchors);
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var roomInfo = await _getRoomInfo(roomId);
    return roomInfo["roomInfo"]["eLiveStatus"] == 2;
  }

  /// 匿名登录获取uid
  Future<String> getAnonymousUid() async {
    var result = await HttpClient.instance.postJson(
      "https://udblgn.huya.com/web/anonymousLogin",
      data: {
        "appId": 5002,
        "byPass": 3,
        "context": "",
        "version": "2.4",
        "data": {}
      },
      header: {
        "user-agent": kUserAgent,
      },
    );
    return result["data"]["uid"].toString();
  }

  int rotl64(int t) {
    final low = t & 0xFFFFFFFF;
    final rotatedLow =
    ((low << 8) | (low >> 24)) & 0xFFFFFFFF;
    final high = t & ~0xFFFFFFFF;
    return high | rotatedLow;
  }

  String getUUid() {
    var currentTime = DateTime.now().millisecondsSinceEpoch;
    var randomValue = Random().nextInt(4294967295);
    var result = (currentTime % 10000000000 * 1000 + randomValue) % 4294967295;
    return result.toString();
  }

  String getUid({int? t, int? e}) {
    var n = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
        .split("");
    var o = List.filled(36, '');
    if (t != null) {
      for (var i = 0; i < t; i++) {
        o[i] = n[Random().nextInt(e ?? n.length)];
      }
    } else {
      o[8] = o[13] = o[18] = o[23] = "-";
      o[14] = "4";
      for (var i = 0; i < 36; i++) {
        if (o[i].isEmpty) {
          var r = Random().nextInt(16);
          o[i] = n[19 == i ? 3 & r | 8 : r];
        }
      }
    }
    return o.join("");
  }

  // String getRealUrl(String e) {
  //   //https://github.com/wbt5/real-url/blob/master/huya.py
  //   //由其他语言的实现转换为 Dart 的代码
  //   List<String> iAndB = e.split('?');
  //   String i = iAndB[0];
  //   String b = iAndB[1];
  //   List<String> r = i.split('/');
  //   String s = r[r.length - 1].replaceAll(RegExp(r'.(flv|m3u8)'), '');
  //   List<String> bs = b.split('&');
  //   List<String> c = [];
  //   c.addAll(bs.take(3));
  //   c.add(bs.skip(3).join("&"));
  //   Map<String, String> n = {};
  //   for (var str in c) {
  //     List<String> keyValue = str.split('=');
  //     n[keyValue[0]] = keyValue[1];
  //   }
  //   String fm = Uri.decodeFull(n['fm'] ?? "").split("&")[0];
  //   String u = utf8.decode(base64Decode(fm));
  //   String p = u.split('_')[0];
  //   String f = (DateTime.now().millisecondsSinceEpoch * 1000).toString();
  //   String l = n['wsTime'] ?? "";
  //   String t = '0';
  //   String h = [p, t, s, f, l].join("_");
  //   String m = md5.convert(utf8.encode(h)).toString();
  //   String y = c[c.length - 1];
  //   String url = "$i?wsSecret=$m&wsTime=$l&u=$t&seqid=$f&$y";
  //   url = url.replaceAll("&ctype=tars_mobile", "");
  //   url = url.replaceAll(RegExp(r"ratio=\d+&"), "");
  //   url = url.replaceAll(RegExp(r"imgplus_\d+"), "imgplus");
  //   return url;
  // }

  String processAnticode(String anticode, String uid, String streamname) {
    // 来源：https://github.com/iceking2nd/real-url/blob/master/huya.py
    // https://github.com/SeaHOH/ykdl/blob/master/ykdl/extractors/huya/live.py
    // 由其他语言的实现转换为 Dart 的代码
    var query = Uri.splitQueryString(anticode);

    query["t"] = "103";
    query["ctype"] = "tars_mobile";

    final wsTime = (DateTime.now().millisecondsSinceEpoch ~/ 1000 + 21600)
        .toRadixString(16);
    final seqId =
        (DateTime.now().millisecondsSinceEpoch + int.parse(uid)).toString();

    final fm = utf8.decode(base64.decode(Uri.decodeComponent(query['fm']!)));
    final wsSecretPrefix = fm.split('_').first;
    final wsSecretHash = md5
        .convert(utf8.encode('$seqId|${query["ctype"]}|${query["t"]}'))
        .toString();
    final wsSecret = md5
        .convert(utf8.encode(
            '${wsSecretPrefix}_${uid}_${streamname}_${wsSecretHash}_$wsTime'))
        .toString();

    return Uri(queryParameters: {
      "wsSecret": wsSecret,
      "wsTime": wsTime,
      "seqid": seqId,
      "ctype": query["ctype"]!,
      "ver": "1",
      "fs": query["fs"]!,
      // "sphdcdn": query["sphdcdn"] ?? "",
      // "sphdDC": query["sphdDC"] ?? "",
      // "sphd": query["sphd"] ?? "",
      // "exsphd": query["exsphd"] ?? "",
      "dMod": "mseh-0",
      "sdkPcdn": "1_1",
      "uid": uid,
      "uuid": getUUid(),
      "t": query["t"]!,
      "sv": "202411221719",
      "sdk_sid": "1732862566708",
      "a_block": "0"
    }).query;
  }

  /// 读上头条（当作 SC）用的接口
  late final HuyaHeadlineBoard headlineBoard = HuyaHeadlineBoard();

  /// 房间号 → 主播 uid（[getRoomDetail] 时记下）
  final Map<String, int> _presenterUids = {};

  /// 测试用：记下房间号对应的主播 uid，不读直播间信息
  void debugSetPresenter(String roomId, int presenterUid) =>
      _rememberPresenter(roomId, presenterUid);

  void _rememberPresenter(String roomId, int presenterUid) {
    if (roomId.isEmpty || presenterUid <= 0) {
      return;
    }
    _presenterUids.remove(roomId);
    _presenterUids[roomId] = presenterUid;
    while (_presenterUids.length > 200) {
      _presenterUids.remove(_presenterUids.keys.first);
    }
  }

  /// 直播间当前的上头条，按开始时间从新到旧。读不到时返回空列表（只记日志）
  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) async {
    try {
      var pid = _presenterUids[roomId];
      if (pid == null) {
        var roomInfo = await _getRoomInfo(roomId);
        pid =
            _toInt(roomInfo["roomInfo"]?["tLiveInfo"]?["lUid"]) ??
            _toInt(roomInfo["topSid"]) ??
            0;
        _rememberPresenter(roomId, pid);
      }
      if (pid <= 0) {
        return [];
      }
      return await headlineBoard.fetch(pid);
    } catch (e) {
      CoreLog.w("虎牙：上头条读取失败（${e.runtimeType}）");
      return [];
    }
  }
}

/// 把虎牙的 FLV 播放地址换成同一线路的 HLS 地址
///
/// 主机 `xx.flv.huya.com` 换成 `xx.hls.huya.com`，`{流名}.flv?` 换成 `{流名}.m3u8?`，
/// 签名（anticode）不变。主机或路径不是这种写法时返回 null
String? huyaHlsUrl(String flvUrl) {
  var index = flvUrl.indexOf("?");
  var base = index < 0 ? flvUrl : flvUrl.substring(0, index);
  var query = index < 0 ? "" : flvUrl.substring(index);
  var uri = Uri.tryParse(base);
  if (uri == null ||
      !uri.host.endsWith(".flv.huya.com") ||
      !uri.path.endsWith(".flv")) {
    return null;
  }
  var host = uri.host;
  var hlsHost =
      "${host.substring(0, host.length - ".flv.huya.com".length)}.hls.huya.com";
  var hlsBase = base.replaceFirst(host, hlsHost);
  return "${hlsBase.substring(0, hlsBase.length - ".flv".length)}.m3u8$query";
}

class HuyaUrlDataModel {
  final String url;
  final String uid;
  List<HuyaLineModel> lines;
  List<HuyaBitRateModel> bitRates;

  HuyaUrlDataModel({
    required this.bitRates,
    required this.lines,
    required this.url,
    required this.uid,
  });

  @override
  String toString() {
    return json.encode({
      "url": url,
      "uid": uid,
      "lines": lines.map((e) => e.toString()).toList(),
      "bitRates": bitRates.map((e) => e.toString()).toList(),
    });
  }
}

enum HuyaLineType {
  flv,
  hls,
}

class HuyaLineModel {
  final String line;
  final String cdnType;
  final String flvAntiCode;
  final String hlsAntiCode;
  final String streamName;
  final HuyaLineType lineType;
  int bitRate;
  final int presenterUid; // topSid = subSid = presenterUid

  HuyaLineModel({
    required this.line,
    required this.lineType,
    required this.flvAntiCode,
    required this.hlsAntiCode,
    required this.streamName,
    required this.cdnType,
    this.bitRate = 0,
    required this.presenterUid,
  });

  @override
  String toString() {
    return json.encode({
      "line": line,
      "cdnType": cdnType,
      "flvAntiCode": flvAntiCode,
      "hlsAntiCode": hlsAntiCode,
      "streamName": streamName,
      "lineType": lineType.toString(),
      "presenterUid": presenterUid,
    });
  }
}

class HuyaBitRateModel {
  final String name;
  final int bitRate;

  HuyaBitRateModel({
    required this.bitRate,
    required this.name,
  });

  @override
  String toString() {
    return json.encode({
      "name": name,
      "bitRate": bitRate,
    });
  }
}
