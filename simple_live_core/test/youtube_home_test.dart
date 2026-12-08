import 'package:simple_live_core/src/common/youtube_parser.dart';
import 'package:simple_live_core/src/douyu_site.dart';
import 'package:simple_live_core/src/youtube_home.dart';
import 'package:test/test.dart';

const destination = "UC4R8DWoMoI7CAwX8_LjQHig";

/// 正在直播的视频（频道 [channel]）
Map<String, dynamic> live(String channel) => {
  "videoRenderer": {
    "videoId": "v_$channel",
    "title": {"simpleText": "t $channel"},
    "ownerText": {
      "runs": [
        {
          "text": channel,
          "navigationEndpoint": {
            "browseEndpoint": {"browseId": channel},
          },
        },
      ],
    },
    "badges": [
      {
        "metadataBadgeRenderer": {"style": "BADGE_STYLE_TYPE_LIVE_NOW"},
      },
    ],
  },
};

Map<String, dynamic> token(String value) => {
  "continuationItemRenderer": {
    "continuationEndpoint": {
      "continuationCommand": {"token": value},
    },
  },
};

/// 一页回答：这几个频道的直播，[next] 为下一页令牌
Map<String, dynamic> page(
  List<String> channels, {
  String? next,
  String? visitor,
}) => {
  if (visitor != null) "responseContext": {"visitorData": visitor},
  "items": [...channels.map(live), if (next != null) token(next)],
};

List<String> range(String prefix, int from, int to) => [
  for (var i = from; i <= to; i++) "UC$prefix$i",
];

/// 记下每次请求，按顺序回答
class FakeBrowse {
  FakeBrowse(this.answers);

  final List<dynamic> answers;
  final List<(Map<String, dynamic>, String?)> calls = [];

  Future<dynamic> call(Map<String, dynamic> body, {String? visitorData}) async {
    calls.add((body, visitorData));
    if (answers.isEmpty) {
      throw StateError("no more answers");
    }
    return answers.removeAt(0);
  }
}

YouTubeHomePager pager(FakeBrowse browse) => YouTubeHomePager(
  browse: browse.call,
  parse: (r) => parseYouTubeLiveVideos(r).map((e) => e.room).toList(),
  destination: destination,
);

/// 频道页：一个“正在直播”栏目（参数 [params]）和一个没有直播的栏目
Map<String, dynamic> destinationPage(List<String> channels, String params) => {
  "shelves": [
    {
      "richShelfRenderer": {
        "title": {"simpleText": "近期直播"},
        "endpoint": {
          "browseEndpoint": {"browseId": destination, "params": "PAST"},
        },
        "contents": [],
      },
    },
    {
      "richShelfRenderer": {
        "title": {"simpleText": "正在直播"},
        "endpoint": {
          "browseEndpoint": {"browseId": destination, "params": params},
        },
        "contents": channels.map(live).toList(),
      },
    },
  ],
};

void main() {
  group("YouTube 首页翻页", () {
    test("第二页起读“正在直播”栏目，令牌带上第一次的 visitorData，跳过显示过的频道", () async {
      var browse = FakeBrowse([
        destinationPage(range("a", 1, 10), "LIVE_NOW"),
        page(range("a", 1, 12), next: "t1", visitor: "V1"),
        page(range("a", 13, 30), next: "t2", visitor: "V2"),
      ]);
      var home = pager(browse);

      var first = await home.page(1);
      expect(first.items, hasLength(10));
      expect(first.hasMore, isTrue);
      expect(browse.calls[0].$1, {"browseId": destination});

      var second = await home.page(2);
      // 栏目第一页只有 2 个新的，不够 15 个，接着按令牌读
      expect(second.items.map((e) => e.roomId), [
        ...range("a", 11, 12),
        ...range("a", 13, 30),
      ]);
      expect(second.hasMore, isTrue);
      expect(browse.calls[1].$1, {
        "browseId": destination,
        "params": "LIVE_NOW",
      });
      expect(browse.calls[1].$2, isNull);
      expect(browse.calls[2].$1, {"continuation": "t1"});
      expect(browse.calls[2].$2, "V1");
    });

    test("没有令牌时到末尾，之后不再请求", () async {
      var browse = FakeBrowse([
        destinationPage(range("a", 1, 3), "LIVE_NOW"),
        page(range("b", 1, 20), next: "t1", visitor: "V"),
        page(range("b", 21, 25)),
      ]);
      var home = pager(browse);
      await home.page(1);
      var second = await home.page(2);
      expect(second.items, hasLength(20));
      expect(second.hasMore, isTrue);
      var third = await home.page(3);
      expect(third.items, hasLength(5));
      expect(third.hasMore, isFalse);
      var fourth = await home.page(4);
      expect(fourth.items, isEmpty);
      expect(fourth.hasMore, isFalse);
      expect(browse.calls, hasLength(3));
    });

    test("一页最多请求 3 次", () async {
      var browse = FakeBrowse([
        destinationPage(range("a", 1, 30), "LIVE_NOW"),
        page(range("a", 1, 10), next: "t1", visitor: "V"),
        page(range("a", 11, 20), next: "t2"),
        page(range("a", 21, 30), next: "t3"),
      ]);
      var home = pager(browse);
      await home.page(1);
      var second = await home.page(2);
      expect(second.items, isEmpty);
      expect(browse.calls, hasLength(4));
      expect(browse.calls[3].$2, "V");
    });

    test("频道页上找不到栏目时用内置参数；刷新后从头读", () async {
      var browse = FakeBrowse([
        page(range("a", 1, 2)),
        page(range("b", 1, 16), next: "t1", visitor: "V"),
        page(range("a", 1, 2)),
        page(range("b", 1, 16)),
      ]);
      var home = pager(browse);
      await home.page(1);
      await home.page(2);
      expect(browse.calls[1].$1["params"], YouTubeHomePager.kLiveNowParams);
      await home.page(1);
      var again = await home.page(2);
      // 刷新后显示过的频道清空，栏目从第一页重新读（不带令牌）
      expect(again.items, hasLength(16));
      expect(browse.calls[3].$1, {
        "browseId": destination,
        "params": YouTubeHomePager.kLiveNowParams,
      });
    });

    test("liveNowShelfParams 跳过没有直播的栏目和别的频道", () {
      expect(
        liveNowShelfParams(destinationPage(range("a", 1, 1), "P"), destination),
        "P",
      );
      expect(
        liveNowShelfParams(destinationPage(range("a", 1, 1), "P"), "UCother"),
        isNull,
      );
      expect(liveNowShelfParams(destinationPage([], "P"), destination), isNull);
    });
  });

  group("斗鱼首页、分类还有没有下一页", () {
    test("分类按总页数", () {
      expect(
        douyuHasMore({
          "pgcnt": 3,
          "rl": [1],
        }, 1),
        isTrue,
      );
      expect(
        douyuHasMore({
          "pgcnt": 3,
          "rl": [1],
        }, 3),
        isFalse,
      );
      expect(
        douyuHasMore({
          "pgcnt": 1,
          "rl": [1, 2],
        }, 1),
        isFalse,
      );
    });

    test("首页的总页数是 0：这一页有直播间就还有", () {
      expect(
        douyuHasMore({
          "pgcnt": 0,
          "rl": [1],
        }, 1),
        isTrue,
      );
      expect(
        douyuHasMore({
          "pgcnt": 0,
          "rl": [1],
        }, 5),
        isTrue,
      );
      expect(douyuHasMore({"pgcnt": 0, "rl": []}, 6), isFalse);
      expect(
        douyuHasMore({
          "rl": [1],
        }, 2),
        isTrue,
      );
      expect(douyuHasMore(null, 1), isFalse);
    });
  });
}
