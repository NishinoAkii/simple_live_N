import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/modules/live_room/live_gifts.dart';
import 'package:simple_live_app/modules/live_room/rank/live_rank_panel.dart';
import 'package:simple_live_app/modules/live_room/rank/live_rank_state.dart';
import 'package:simple_live_app/modules/live_room/user_card/chat_user_card.dart';
import 'package:simple_live_app/services/chat_users/chat_user.dart';
import 'package:simple_live_app/services/chat_users/chat_users_service.dart';
import 'package:simple_live_app/services/chat_users/room_user_blocks.dart';
import 'package:simple_live_core/simple_live_core.dart';

// 用户卡片上的“榜单名次”：这个人在哪些榜单上（LiveRankState.spotsOf）、打开卡片时把
// 没读过的榜单读一次（loadAll）、点一项后榜单切过去并滚到这个人、标出来（focusOn +
// LiveRankPanel），以及卡片上的那一行和第二级

const _online = LiveRankBoard(
  id: "online",
  title: "在线贡献榜",
  shortTitle: "贡献榜",
  scoreLabel: "贡献值",
  live: true,
);
const _guard = LiveRankBoard(id: "guard", title: "大航海", scoreLabel: "陪伴天数");

/// [count] 个人，名次 1..count，用户 ID 同名次；单数名次的戴着粉丝牌
List<LiveRankItem> people(int count, {String prefix = "观众"}) => [
      for (var i = 1; i <= count; i++)
        LiveRankItem(
          rank: i,
          userName: "$prefix$i",
          userId: "$i",
          score: 10000 - i,
          badges: [
            if (i.isOdd) LiveBadge(LiveBadgeKind.medal, "牌子", level: i),
          ],
        ),
    ];

class _Fetcher {
  final calls = <String>[];
  Map<String, List<LiveRankItem> Function()> next = {
    "online": () => people(60),
    "guard": () => [
          for (var i = 1; i <= 5; i++)
            LiveRankItem(
              rank: i,
              userName: "舰长$i",
              userId: "g$i",
              badges: [LiveBadge(LiveBadgeKind.medal, "牌子", level: 20)],
            ),
        ],
  };

  Future<LiveRankList> call(String boardId) async {
    calls.add(boardId);
    return LiveRankList(boardId, next[boardId]!());
  }
}

void main() {
  late _Fetcher fetcher;
  late DateTime now;
  late LiveRankState state;
  late GiftBook book;
  late bool ready;
  late List<String> toasts;

  setUp(() {
    Get.testMode = true;
    fetcher = _Fetcher();
    now = DateTime(2026, 12, 3, 20, 0, 0);
    book = GiftBook();
    ready = true;
    toasts = [];
    state = LiveRankState(
      platformBoards: () => const [_online, _guard],
      fetch: fetcher.call,
      giftRanking: book.ranking,
      ready: () => ready,
      now: () => now,
    );
    LiveRankPanel.now = () => now;
    LiveRankPanel.toast = toasts.add;
  });
  tearDown(() {
    LiveRankPanel.now = DateTime.now;
    Get.reset();
  });

  void gift(String name, String? id, String price) => book.add(
        LiveGiftMessage(
          userName: name,
          userId: id,
          giftName: "小心心",
          priceText: price,
        ),
      );

  group("这个人在哪些榜单上", () {
    test("只算读到过的平台榜单，本场礼物榜现算；按榜单顺序", () async {
      expect(state.spotsOf(userId: "7", userName: "观众7"), isEmpty);
      gift("观众7", "7", "¥5");
      var spots = state.spotsOf(userId: "7", userName: "观众7");
      expect(spots.single.board, kGiftRankBoard);
      expect(spots.single.item.rank, 1);
      state.loadAll();
      await pumpEventQueue();
      spots = state.spotsOf(userId: "7", userName: "观众7");
      expect(spots.map((e) => e.board.id), ["online", kGiftRankBoard.id]);
      expect(spots.first.item.rank, 7);
    });

    test("有 ID 比 ID（同名的别人不算），弹幕没有 ID 时比名字", () async {
      state.loadAll();
      await pumpEventQueue();
      expect(state.spotsOf(userId: "999", userName: "观众3"), isEmpty);
      expect(
        state.spotsOf(userId: null, userName: "观众3").single.item.rank,
        3,
      );
      expect(
        state.spotsOf(userId: "2", userName: "改过名").single.item.rank,
        2,
      );
      expect(state.spotsOf(userId: null, userName: ""), isEmpty);
    });

    test("同一个人在两个平台榜单上：两项", () async {
      fetcher.next["guard"] = () => [
            const LiveRankItem(rank: 1, userName: "观众4", userId: "4"),
          ];
      state.loadAll();
      await pumpEventQueue();
      var spots = state.spotsOf(userId: "4", userName: "观众4");
      expect(spots.map((e) => "${e.board.id}:${e.item.rank}"),
          ["online:4", "guard:1"]);
    });
  });

  group("打开卡片时读一次", () {
    test("没读过的平台榜单各读一次，不换选中的榜单；读过的、读失败的不再读", () async {
      state.loadAll();
      await pumpEventQueue();
      expect(fetcher.calls, ["online", "guard"]);
      expect(state.current, _online);
      state.loadAll();
      await pumpEventQueue();
      expect(fetcher.calls, ["online", "guard"]);
    });

    test("直播间信息还没读到时不读", () async {
      ready = false;
      state.loadAll();
      await pumpEventQueue();
      expect(fetcher.calls, isEmpty);
    });
  });

  group("切到榜单并找出这个人", () {
    test("切到那个榜单；会把他藏起来的筛选关掉，不会藏的留着", () async {
      state.loadAll();
      await pumpEventQueue();
      state.topTen.value = true;
      state.medalOnly.value = true;
      // 第 40 名没戴牌子（双数）：两个筛选都关
      state.focusOn(_online, state.dataOf("online").items[39]);
      expect(state.current, _online);
      expect(state.topTen.value, isFalse);
      expect(state.medalOnly.value, isFalse);
      expect(state.focus.value!.boardId, "online");
      expect(state.focus.value!.userId, "40");
      // 舰长3 是第 3 名、戴着牌子：筛选不用动
      state.topTen.value = true;
      state.medalOnly.value = true;
      state.focusOn(_guard, state.dataOf("guard").items[2]);
      expect(state.current, _guard);
      expect(state.topTen.value, isTrue);
      expect(state.medalOnly.value, isTrue);
    });

    test("礼物榜切过去时重新算，和卡片上的名次一致", () {
      gift("甲", "1", "¥5");
      state.focusOn(kGiftRankBoard, state.spotsOf(userId: "1", userName: "甲").single.item);
      expect(state.currentData.items.single.userName, "甲");
      gift("乙", "2", "¥50");
      var spot = state.spotsOf(userId: "1", userName: "甲").single;
      expect(spot.item.rank, 2);
      state.focusOn(kGiftRankBoard, spot.item);
      expect(state.currentData.items.map((e) => e.userName), ["乙", "甲"]);
    });

    test("换到别的榜单、换直播间时不再标出来；每次定位编号不同；没找到只提示一次", () async {
      state.loadAll();
      await pumpEventQueue();
      state.focusOn(_online, state.dataOf("online").items[4]);
      var first = state.focus.value!;
      state.focusOn(_online, state.dataOf("online").items[4]);
      expect(state.focus.value!.seq, isNot(first.seq));
      expect(state.missed(state.focus.value!), isTrue);
      expect(state.missed(state.focus.value!), isFalse);
      state.select("guard");
      expect(state.focus.value, isNull);
      state.focusOn(_online, state.dataOf("online").items[4]);
      state.reset();
      expect(state.focus.value, isNull);
    });
  });

  group("榜单面板滚过去并标出来", () {
    Future<void> pumpPanel(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: LiveRankPanel(state: state, onTapItem: (_) {}),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    double pixels(WidgetTester tester) =>
        tester.state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .pixels;

    Color? inkColor(WidgetTester tester, Key key) {
      var decoration = tester.widget<Ink>(find.byKey(key)).decoration;
      return decoration is BoxDecoration ? decoration.color : null;
    }

    testWidgets("第 45 名：滚到他那一行（在屏幕中间附近），这一行有底色，别的行没有",
        (tester) async {
      await pumpPanel(tester);
      expect(pixels(tester), 0);
      state.focusOn(_online, state.dataOf("online").items[44]);
      await tester.pumpAndSettle();
      var key = const ValueKey("rank_row_45_45");
      expect(find.byKey(key), findsOneWidget);
      var rect = tester.getRect(find.byKey(key));
      expect(rect.top, greaterThan(100));
      expect(rect.bottom, lessThan(650));
      expect(pixels(tester), greaterThan(1000));
      expect(inkColor(tester, key), isNotNull);
      expect(inkColor(tester, const ValueKey("rank_row_44_44")), isNull);
      expect(toasts, isEmpty);
    });

    testWidgets("榜单还没读：读到以后滚过去", (tester) async {
      ready = false;
      await pumpPanel(tester);
      ready = true;
      state.focusOn(
        _online,
        const LiveRankItem(rank: 30, userName: "观众30", userId: "30"),
      );
      await tester.pumpAndSettle();
      expect(fetcher.calls, ["online"]);
      expect(find.byKey(const ValueKey("rank_row_30_30")), findsOneWidget);
      expect(pixels(tester), greaterThan(500));
    });

    testWidgets("前三名在领奖台上：回到顶上，领奖台上的他有底色", (tester) async {
      await pumpPanel(tester);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1500));
      await tester.pumpAndSettle();
      expect(pixels(tester), greaterThan(0));
      state.focusOn(_online, state.dataOf("online").items[1]);
      await tester.pumpAndSettle();
      expect(pixels(tester), 0);
      // 第二名在领奖台左边
      expect(inkColor(tester, const ValueKey("rank_podium_1")), isNotNull);
      expect(inkColor(tester, const ValueKey("rank_podium_0")), isNull);
    });

    testWidgets("刷新后他不在榜上了：提示一次，不滚", (tester) async {
      await pumpPanel(tester);
      fetcher.next["online"] = () => people(20);
      state.focusOn(
        _online,
        const LiveRankItem(rank: 50, userName: "观众50", userId: "50"),
      );
      await state.refresh();
      await tester.pumpAndSettle();
      expect(toasts, ["榜单已更新，这个人不在榜上了"]);
      expect(pixels(tester), 0);
    });

    testWidgets("要求过了半分钟以后才打开的榜单：只标出来，不滚", (tester) async {
      state.loadAll();
      await tester.pump();
      state.focusOn(_online, state.dataOf("online").items[44]);
      now = now.add(const Duration(minutes: 1));
      await pumpPanel(tester);
      await tester.pumpAndSettle();
      expect(pixels(tester), 0);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey("rank_row_45_45")),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(inkColor(tester, const ValueKey("rank_row_45_45")), isNotNull);
    });
  });

  group("卡片上的“榜单名次”", () {
    late ChatUsersService service;
    late RoomUserBlocks blocks;

    setUp(() async {
      service = Get.put(
        ChatUsersService(storage: MemoryChatUsersStorage(), purgeInterval: null),
      );
      await service.init();
      blocks = RoomUserBlocks(
        siteId: () => "bilibili",
        roomId: () => "100",
        roomLabel: () => "主播",
      );
    });
    tearDown(() => service.onClose());

    Future<void> openCard(WidgetTester tester, ChatUserRanks ranks) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showChatUserCard(
                  user: const ChatUser("bilibili", userId: "7", name: "观众7"),
                  blocks: blocks,
                  body: (_) => const Text("内容"),
                  ranks: ranks,
                ),
                child: const Text("打开"),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text("打开"));
      await tester.pumpAndSettle();
    }

    testWidgets("不在榜上时没有这一行；读到榜单后出现，下面写着在哪些榜上", (tester) async {
      var version = 0.obs;
      var spots = <ChatUserRankSpot>[];
      var loads = 0;
      await openCard(
        tester,
        ChatUserRanks(
          spots: () {
            version.value;
            return spots;
          },
          load: () => loads++,
        ),
      );
      expect(loads, 1);
      expect(find.text("榜单名次"), findsNothing);
      spots = [
        ChatUserRankSpot(
          title: "在线贡献榜第 7 名",
          short: "贡献榜第 7 名",
          subtitle: "贡献值 9993",
          onTap: () {},
        ),
        ChatUserRankSpot(title: "本场礼物榜第 1 名", short: "礼物榜第 1 名", onTap: () {}),
      ];
      version.value++;
      await tester.pumpAndSettle();
      expect(find.text("榜单名次"), findsOneWidget);
      expect(find.text("贡献榜第 7 名 · 礼物榜第 1 名"), findsOneWidget);
      // 排在“只看这个人的弹幕”之类的操作前面，屏蔽之前
      expect(
        tester.getTopLeft(find.text("榜单名次")).dy,
        lessThan(tester.getTopLeft(find.text("屏蔽这个人")).dy),
      );
    });

    testWidgets("点了进第二级：一个榜单一行；点一行先关卡片，再打开那个榜单", (tester) async {
      var opened = <String>[];
      await openCard(
        tester,
        ChatUserRanks(
          spots: () {
            0.obs.value;
            return [
              ChatUserRankSpot(
                title: "在线贡献榜第 7 名",
                short: "贡献榜第 7 名",
                subtitle: "贡献值 9993",
                onTap: () => opened.add("online"),
              ),
              ChatUserRankSpot(
                title: "大航海第 2 名",
                short: "大航海第 2 名",
                onTap: () => opened.add("guard"),
              ),
            ];
          },
        ),
      );
      await tester.tap(find.text("榜单名次"));
      await tester.pumpAndSettle();
      expect(find.text("在线贡献榜第 7 名"), findsOneWidget);
      expect(find.text("贡献值 9993"), findsOneWidget);
      expect(find.text("大航海第 2 名"), findsOneWidget);
      expect(find.text("屏蔽这个人"), findsNothing);
      expect(find.byTooltip("返回"), findsOneWidget);
      await tester.tap(find.text("大航海第 2 名"));
      await tester.pumpAndSettle();
      expect(opened, ["guard"]);
      expect(find.byType(ChatUserCard), findsNothing);
    });

    testWidgets("第二级里榜单刷新后不在了：说明一句", (tester) async {
      var version = 0.obs;
      var spots = [
        ChatUserRankSpot(title: "在线贡献榜第 7 名", short: "贡献榜第 7 名", onTap: () {}),
      ];
      await openCard(
        tester,
        ChatUserRanks(
          spots: () {
            version.value;
            return spots;
          },
        ),
      );
      await tester.tap(find.text("榜单名次"));
      await tester.pumpAndSettle();
      spots = [];
      version.value++;
      await tester.pumpAndSettle();
      expect(find.text("榜单已更新，这个人不在榜上了"), findsOneWidget);
    });
  });
}
