// Twitch 首页的翻页：第一页是全站前 30 个；第二页起登录了先带令牌按游标读，
// Twitch 要完整性校验（IntegrityCheckFailed）或没登录时读热门分类里的直播，
// 去掉已经显示的，按观看人数排好。
//
// 全部离线：游客的请求经 HttpClient 的 httpClientAdapter，带令牌的请求经
// AccountFollowHttp.transport，都换成假的回答。完整性校验的错误照 2026-12-08
// 匿名带游标请求时 Twitch 的回答写（message、path、extensions.code）；
// 登录后按游标读能不能成功没有用真实账号试过，两种回答都测。令牌是假的占位符。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/twitch_recommend.dart';
import 'package:test/test.dart';

const _oauth = "fake-oauth-for-tests";

LiveRoomItem _item(String id, int online) => LiveRoomItem(
  roomId: id,
  title: id,
  cover: "",
  userName: id,
  online: online,
);

Map<String, dynamic> _stream(String login, int viewers) => {
  "id": "id_$login",
  "title": "t $login",
  "viewersCount": viewers,
  "previewImageURL": "",
  "broadcaster": {"login": login, "displayName": login},
};

/// 假的 Twitch：游客、带令牌的请求都记下来
class _Twitch implements HttpClientAdapter {
  final sent = <({String via, Map body})>[];

  /// 带令牌按游标读时的回答："integrity"（要校验）、"ok"（给下一页）、"401"
  String loginMode = "integrity";

  /// 热门分类的个数
  int games = 25;

  late HttpClientAdapter _original;

  void install() {
    _original = HttpClient.instance.dio.httpClientAdapter;
    HttpClient.instance.dio.httpClientAdapter = this;
    AccountFollowHttp.transport = (channel, method, url, headers, body) async {
      var json = jsonDecode(body!) as Map;
      sent.add((via: "account", body: json));
      expect(headers["Authorization"], "OAuth $_oauth");
      if (loginMode == "401") {
        return AccountFollowHttpResponse(401, jsonEncode({"status": 401}));
      }
      if (loginMode == "integrity") {
        return AccountFollowHttpResponse(200, jsonEncode(_integrity));
      }
      var after = json["variables"]["after"];
      expect(after, "c29");
      return AccountFollowHttpResponse(
        200,
        jsonEncode({
          "data": {
            "streams": {
              "edges": [
                // 第一页最后一个又出现一次：去掉
                {"cursor": "c29", "node": _stream("top29", 971)},
                for (var i = 30; i < 60; i++)
                  {"cursor": "c$i", "node": _stream("top$i", 1000 - i)},
              ],
              "pageInfo": {"hasNextPage": true},
            },
          },
        }),
      );
    };
  }

  void uninstall() {
    HttpClient.instance.dio.httpClientAdapter = _original;
    AccountFollowHttp.transport = null;
  }

  static const _integrity = {
    "errors": [
      {
        "message": "failed integrity check",
        "path": ["streams"],
        "extensions": {"code": "IntegrityCheckFailed"},
      },
    ],
    "data": {"streams": null},
  };

  Map _answer(Map body) {
    var query = body["query"].toString();
    var variables = (body["variables"] as Map?) ?? const {};
    if (query.contains("streams(first: 30, after:")) {
      if (variables["after"] != null) {
        return _integrity;
      }
      return {
        "data": {
          "streams": {
            "edges": [
              for (var i = 0; i < 30; i++)
                {"cursor": "c$i", "node": _stream("top$i", 1000 - i)},
            ],
            "pageInfo": {"hasNextPage": true},
          },
        },
      };
    }
    if (query.contains("games(first: 30)")) {
      return {
        "data": {
          "games": {
            "edges": [
              for (var i = 0; i < games; i++)
                {
                  "node": {"slug": "game$i"},
                },
            ],
          },
        },
      };
    }
    if (query.contains("g0: game(slug: \$s0)")) {
      var data = <String, dynamic>{};
      for (var i = 0; variables.containsKey("s$i"); i++) {
        var slug = variables["s$i"];
        var index = int.parse(slug.toString().substring(4));
        data["g$i"] = {
          "streams": {
            "edges": [
              // 全站前几个也在分类里：去掉
              {"node": _stream("top$index", 1000 - index)},
              for (var j = 0; j < 3; j++)
                {"node": _stream("${slug}_$j", 500 - index * 10 - j)},
            ],
          },
        };
      }
      return {"data": data};
    }
    return {
      "errors": [
        {"message": "unexpected query"},
      ],
      "data": null,
    };
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var bytes = requestStream == null
        ? <int>[]
        : await requestStream.expand((e) => e).toList();
    var body = jsonDecode(utf8.decode(bytes)) as Map;
    sent.add((via: "http", body: body));
    expect(options.uri.host, "gql.twitch.tv");
    return ResponseBody.fromString(
      jsonEncode(_answer(body)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}

  int count(String via) => sent.where((e) => e.via == via).length;
}

void main() {
  var logs = <String>[];
  setUp(() {
    logs.clear();
    CoreLog.onPrintLog = (Level level, String message) => logs.add(message);
  });
  tearDown(() => CoreLog.onPrintLog = null);

  group("翻页本身", () {
    late List<String?> topCalls;
    late int gameCalls;
    late List<List<String>> streamCalls;
    late TwitchRecommendPager pager;
    var gameList = [for (var i = 0; i < 12; i++) "g$i"];

    setUp(() {
      topCalls = [];
      gameCalls = 0;
      streamCalls = [];
      pager = TwitchRecommendPager(
        fetchTop: (after, login) async {
          topCalls.add("${after ?? "-"}:$login");
          if (after == null) {
            return (
              [for (var i = 0; i < 30; i++) _item("top$i", 1000 - i)],
              "c29",
            );
          }
          throw const TwitchIntegrityError();
        },
        fetchGames: () async {
          gameCalls++;
          return gameList;
        },
        fetchGameStreams: (slugs) async {
          streamCalls.add(slugs);
          return [
            for (var slug in slugs) ...[
              _item("top0", 1000),
              for (var j = 0; j < 4; j++)
                _item("${slug}_$j", 100 + slugs.indexOf(slug) * 4 + j),
            ],
          ];
        },
      );
    });

    test("没登录：第二页起读热门分类，去掉看过的，按观看人数排，最后一页没有更多", () async {
      var first = await pager.page(1, loggedIn: false);
      expect(first.items, hasLength(30));
      expect(first.hasMore, isTrue);

      var second = await pager.page(2, loggedIn: false);
      // 没登录不试游标
      expect(topCalls, ["-:false"]);
      expect(gameCalls, 1);
      expect(streamCalls, [gameList.take(10).toList()]);
      expect(second.items, hasLength(30));
      expect(second.items.map((e) => e.roomId), isNot(contains("top0")));
      var online = second.items.map((e) => e.online).toList();
      expect(online, [...online]..sort((a, b) => b.compareTo(a)));
      expect(second.items.first.roomId, "g9_3");
      expect(second.hasMore, isTrue);

      // 第一批 40 个，第二页给了 30 个，剩下 10 个不够一页：再读最后两个分类
      var third = await pager.page(3, loggedIn: false);
      expect(streamCalls, hasLength(2));
      expect(streamCalls.last, ["g10", "g11"]);
      expect(third.items, hasLength(18));
      expect(third.hasMore, isFalse);
      var all = [...first.items, ...second.items, ...third.items];
      expect(all.map((e) => e.roomId).toSet(), hasLength(all.length));
      expect(logs.any((e) => e.contains("没有登录，第二页起读热门分类里的直播")), isTrue);
    });

    test("登录了：Twitch 仍要完整性校验时改读热门分类，这次刷新之内不再试", () async {
      await pager.page(1, loggedIn: true);
      var second = await pager.page(2, loggedIn: true);
      expect(topCalls, ["-:false", "c29:true"]);
      expect(second.items, hasLength(30));
      expect(gameCalls, 1);
      await pager.page(3, loggedIn: true);
      expect(topCalls, hasLength(2));
      expect(logs.any((e) => e.contains("登录后按页读取仍要完整性校验")), isTrue);

      // 刷新后重新试一次
      await pager.page(1, loggedIn: true);
      await pager.page(2, loggedIn: true);
      expect(topCalls, ["-:false", "c29:true", "-:false", "c29:true"]);
      expect(gameCalls, 2);
    });

    test("刷新时还在读的下一页丢掉", () async {
      await pager.page(1, loggedIn: false);
      var stale = pager.page(2, loggedIn: false);
      var fresh = await pager.page(1, loggedIn: false);
      expect(fresh.items, hasLength(30));
      expect((await stale).items, isEmpty);
      // 刷新后第二页照常有内容
      expect((await pager.page(2, loggedIn: false)).items, hasLength(30));
    });
  });

  group("站点", () {
    late _Twitch twitch;
    setUp(() => (twitch = _Twitch())..install());
    tearDown(() => twitch.uninstall());

    test("没登录：第一页 30 个、还有下一页；第二页一次请求读十个分类", () async {
      var site = TwitchSite();
      var first = await site.getRecommendRooms(page: 1);
      expect(first.items, hasLength(30));
      expect(first.hasMore, isTrue);
      expect(first.items.first.roomId, "top0");
      expect(first.items.first.online, 1000);

      var second = await site.getRecommendRooms(page: 2);
      expect(twitch.count("account"), 0);
      // 第一页、热门分类、十个分类的直播（一次请求）
      expect(twitch.count("http"), 3);
      var query = twitch.sent.last.body["query"].toString();
      expect(
        RegExp(r"g\d+: game\(slug: \$s\d+\)").allMatches(query),
        hasLength(10),
      );
      expect(second.items, hasLength(30));
      expect(
        second.items.map((e) => e.roomId),
        everyElement(startsWith("game")),
      );
      expect(second.hasMore, isTrue);
    });

    test("登录了，Twitch 要完整性校验：改读热门分类", () async {
      var site = TwitchSite()..token = _oauth;
      await site.getRecommendRooms(page: 1);
      var second = await site.getRecommendRooms(page: 2);
      expect(twitch.count("account"), 1);
      expect(
        twitch.sent.firstWhere((e) => e.via == "account").body["variables"],
        {"after": "c29"},
      );
      expect(second.items, hasLength(30));
      expect(
        second.items.map((e) => e.roomId),
        everyElement(startsWith("game")),
      );
      expect(logs.any((e) => e.contains("登录后按页读取仍要完整性校验")), isTrue);
      // 令牌不进日志
      expect(logs.any((e) => e.contains(_oauth)), isFalse);
    });

    test("登录了，Twitch 给下一页：按游标接着读全站的直播", () async {
      twitch.loginMode = "ok";
      var site = TwitchSite()..token = _oauth;
      await site.getRecommendRooms(page: 1);
      var second = await site.getRecommendRooms(page: 2);
      expect(second.items.map((e) => e.roomId), [
        for (var i = 30; i < 60; i++) "top$i",
      ]);
      expect(second.hasMore, isTrue);
      expect(twitch.count("http"), 1);
      expect(logs.any((e) => e.contains("登录后可以按页读取全站的直播")), isTrue);
    });

    test("登录了，令牌被拒：改读热门分类", () async {
      twitch.loginMode = "401";
      var site = TwitchSite()..token = _oauth;
      await site.getRecommendRooms(page: 1);
      var second = await site.getRecommendRooms(page: 2);
      expect(second.items, hasLength(30));
      expect(logs.any((e) => e.contains("登录后按页读取出错")), isTrue);
      expect(logs.any((e) => e.contains(_oauth)), isFalse);
    });

    test("分类页还是一页 100 个，没有下一页", () async {
      var site = TwitchSite();
      var result = await site.getCategoryRooms(
        LiveSubCategory(id: "game0", name: "g", parentId: "top"),
        page: 2,
      );
      expect(result.items, isEmpty);
      expect(result.hasMore, isFalse);
      expect(twitch.count("http"), 0);
    });
  });
}
