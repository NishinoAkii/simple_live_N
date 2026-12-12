import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/modules/follow_user/follow_dialogs.dart';
import 'package:simple_live_app/modules/follow_user/follow_manage.dart';
import 'package:simple_live_app/modules/follow_user/follow_migrate_page.dart';
import 'package:simple_live_app/modules/follow_user/follow_order_page.dart';
import 'package:simple_live_app/modules/follow_user/follow_tidy_page.dart';
import 'package:simple_live_app/modules/follow_user/follow_user_controller.dart';
import 'package:simple_live_app/modules/follow_user/follow_view_widgets.dart';
import 'package:simple_live_app/modules/search/search_merge.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_service.dart';
import 'package:simple_live_app/widgets/follow_actions_sheet.dart';
import 'package:simple_live_app/widgets/follow_remark_dialog.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_core/simple_live_core.dart';

import '../fakes/follow_fakes.dart';
import 'layout_matrix.dart';

// 关注管理新加的页面和对话框（整理、调整顺序、迁移、备注、标签、取关确认）和带备注、
// 特别关注的关注行：各种尺寸、语言、文字缩放下不溢出。名字 20 个字，备注 30 个字

const longName = "名字特别特别特别特别长的一位主播啊啊啊啊";
const longRemark = "备注也写得特别特别特别特别特别特别特别特别长啊啊";

/// 搜索、解析、读直播间信息都是假的，不发请求
class _FakeSource extends FollowMigrateSource {
  final List<SearchEntry> entries;
  final Object? error;
  _FakeSource({this.entries = const [], this.error});

  final searched = <String>[];

  @override
  Future<List<SearchEntry>> search(Site site, String keyword) async {
    searched.add("${site.id}:$keyword");
    if (error != null) throw error!;
    return entries;
  }

  @override
  Future<(Site, String)?> parse(String text) async =>
      text.contains("kick") ? (Sites.allSites["kick"]!, "pasted") : null;

  @override
  Future<FollowUser> resolve(Site site, String roomId,
          {String name = "", String face = ""}) async =>
      fakeFollow(site.id, roomId, name: name.isEmpty ? "新的$roomId" : name);
}

/// 一打开就弹出长按的卡片
class _OpenActions extends StatefulWidget {
  final FollowUser item;
  final VoidCallback? onMigrate;
  const _OpenActions(this.item, {this.onMigrate});

  @override
  State<_OpenActions> createState() => _OpenActionsState();
}

class _OpenActionsState extends State<_OpenActions> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => showFollowActions(
          widget.item,
          onUnfollow: () {},
          onSetTag: () {},
          onMigrate: widget.onMigrate ?? () {},
        ));
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  var env = FollowTestEnv();
  late FollowMetaService meta;

  setUp(() async {
    await env.setUp();
    // 放在内存里：控件测试的假时钟里写文件写不完
    meta = Get.put(FollowMetaService());
    await meta.init(
        box:
            await Hive.openBox(FollowMetaService.boxName, bytes: Uint8List(0)));
  });

  tearDown(() => env.tearDown());

  FollowUser follow(String site, String room,
      {String name = longName, DateTime? added}) {
    var item = fakeFollow(site, room, name: name, addTime: added);
    item.liveStatus.value = 2;
    return item;
  }

  Future<void> remarkAll(List<FollowUser> list) async {
    for (var (i, e) in list.indexed) {
      if (i.isEven) await meta.setRemark(e.id, longRemark);
      if (i % 3 == 0) await meta.setSpecial(e.id, true);
      if (i % 4 == 0) await meta.setPinned(e.id, true);
    }
  }

  Widget toastApp(Widget home) => GetMaterialApp(
        debugShowCheckedModeBanner: false,
        navigatorObservers: [FlutterSmartDialog.observer],
        builder: FlutterSmartDialog.init(),
        home: home,
      );

  /// 提示走完再结束
  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
  }

  testWidgets("带备注、特别关注的关注行（列表、紧凑、卡片）", (tester) async {
    var items = [
      follow("twitch", "a"),
      follow("kick", "b"),
      follow("js:gone", "c"),
    ];
    await remarkAll(items);
    var problems = await layoutMatrix(
      tester,
      () => ListView(
        children: [
          for (var e in items) FollowUserItem(item: e, onToggleNotify: () {}),
          for (var e in items) FollowCompactRow(item: e, onTap: () {}),
          SizedBox(
            height: 260,
            child: Row(
              children: [
                for (var e in items.take(2))
                  Expanded(
                    child: FollowLiveCard(
                      item: e,
                      site: Sites.allSites[e.siteId]!,
                      cover: "",
                      title: longName,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    expect(problems, isEmpty);
    // 备注在前，原名小字跟在后面；星号读屏读作“特别关注”
    CoreText.lookup = null;
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: FollowUserItem(item: items.first))));
    expect(find.textContaining(longRemark, findRichText: true), findsOneWidget);
    expect(find.textContaining(longName, findRichText: true), findsOneWidget);
    expect(iconLabeled("特别关注"), findsOneWidget);
  });

  testWidgets("整理页：很久没看的、没看过的、看了很久的；选中以后确认再取消关注", (tester) async {
    var now = DateTime(2026, 12, 12);
    var list = [
      for (var i = 0; i < 8; i++)
        follow(i.isEven ? "twitch" : "kick", "r$i",
            added: DateTime(2025, 1, 1 + i)),
    ];
    await remarkAll(list);
    var problems = await layoutMatrix(
      tester,
      () => FollowTidyPage(follows: () => list, now: () => now),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);
    // 看过的一行：多少天没看、看了多久
    problems = await layoutMatrix(
      tester,
      () => ListView(children: [
        for (var e in list.take(3))
          FollowTidyRow(
            entry: StaleFollow(e,
                lastWatched: DateTime(2026, 5, 1),
                since: DateTime(2026, 5, 1),
                days: 225,
                watchSeconds: 123456),
            selected: true,
            onChanged: (_) {},
          ),
      ]),
    );
    expect(problems, isEmpty);
    // 没有这么久没看的
    problems = await layoutMatrix(
      tester,
      () => FollowTidyPage(follows: () => const [], now: () => now),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);

    CoreText.lookup = null;
    tester.view.physicalSize = const Size(400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    List<FollowUser>? removed;
    bool? onlyLocal;
    await tester.pumpWidget(toastApp(FollowTidyPage(
      follows: () => list,
      now: () => now,
      onUnfollow: (items, localOnly) async {
        removed = items;
        onlyLocal = localOnly;
      },
    )));
    await tester.pump();
    expect(find.text("8 个关注"), findsOneWidget);
    await tester.tap(find.text("30 天以上没看"));
    await tester.pump();
    expect(find.byType(FollowTidyRow), findsNWidgets(8));
    await tester.tap(find.byType(FollowTidyRow).at(1));
    await tester.tap(find.byType(FollowTidyRow).at(2));
    await tester.pump();
    expect(find.text("取消关注（2）"), findsOneWidget);
    await tester.tap(find.text("取消关注（2）"));
    await tester.pumpAndSettle();
    expect(find.text("确定要取消关注选中的 2 个主播吗？"), findsOneWidget);
    // 没有打开“同步到账号”的平台：没有“仅在 App 里取消”
    expect(find.text("仅在 App 里取消"), findsNothing);
    await tester.tap(find.text("确定"));
    await tester.pumpAndSettle();
    expect(removed!.map((e) => e.roomId), ["r1", "r2"]);
    expect(onlyLocal, isFalse);
    expect(find.text("取消关注（0）"), findsOneWidget);
    await drain(tester);
  });

  testWidgets("调整顺序页：置顶的在前；拖动以后存下顺序", (tester) async {
    late FollowUserController controller;
    await tester.runAsync(() async {
      for (var (i, r) in ["a", "b", "c", "d"].indexed) {
        await DBService.instance.addFollow(fakeFollow(
            i.isEven ? "twitch" : "kick", r,
            name: i == 0 ? longName : "主播$r",
            addTime: DateTime(2026, 1, i + 1)));
      }
      await env.service.loadData(updateStatus: false);
    });
    await meta.setRemark("kick_b", longRemark);
    await meta.setPinned("twitch_c", true);
    controller = Get.put(FollowUserController());
    var problems = await layoutMatrix(
      tester,
      () => FollowOrderPage(controller: controller),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);

    CoreText.lookup = null;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        GetMaterialApp(home: FollowOrderPage(controller: controller)));
    await tester.pump();
    List<String> shown() => [
          for (var t in tester.widgetList<ListTile>(find.byType(ListTile)))
            (t.key as ValueKey<String>).value,
        ];
    expect(shown(), ["twitch_c", "twitch_a", "kick_b", "kick_d"]);
    expect(iconLabeled("置顶"), findsOneWidget);
    // 长按 d 拖到 a 上面
    var from = tester.getCenter(find.text("主播d"));
    var to = tester.getRect(find.byKey(const ValueKey("twitch_a"))).topCenter;
    var gesture = await tester.startGesture(from);
    await tester.pump(const Duration(seconds: 1));
    // 一点一点往上拖，拖过 a 的上边
    for (var y = from.dy; y > to.dy - 8; y -= 8) {
      await gesture.moveTo(Offset(from.dx, y));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 500));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(shown(), ["twitch_c", "kick_d", "twitch_a", "kick_b"]);
    expect(rooms(controller.manualOrderList()), ["c", "d", "a", "b"]);
    expect(meta.orderOf("kick_d"), isNotNull);
  });

  testWidgets("迁移页：搜索结果、搜不到、搜索失败；选一个确认以后迁移", (tester) async {
    var old = follow("twitch", "old");
    await meta.setRemark(old.id, longRemark);
    var entries = [
      for (var i = 0; i < 6; i++)
        SearchEntry(
          roomId: "${1000000000 + i}",
          anchor: LiveAnchorItem(
            roomId: "${1000000000 + i}",
            avatar: "",
            userName: i.isEven ? longName : "主播$i",
            liveStatus: i == 0,
          ),
        ),
    ];

    // 每种组合下打开以后点一次搜索（按钮在小窗里可能在屏幕外：先往下滚，再直接调用）
    Future<void> search() async {
      var button = find.widgetWithIcon(IconButton, Icons.search);
      for (var i = 0; i < 6 && button.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -100),
            warnIfMissed: false);
        await tester.pump();
      }
      tester.widget<IconButton>(button).onPressed!();
      await tester.pump();
      await tester.pump();
    }

    for (var source in [
      _FakeSource(entries: entries),
      _FakeSource(),
      _FakeSource(error: CoreError("服务器开小差了，服务器开小差了，服务器开小差了")),
    ]) {
      var problems = await matrixThen(
        tester,
        () => FollowMigratePage(item: old, source: source),
        search,
      );
      expect(problems, isEmpty);
      expect(source.searched, isNotEmpty);
    }

    CoreText.lookup = null;
    tester.view.physicalSize = const Size(400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var source = _FakeSource(entries: entries);
    (FollowUser, FollowUser)? migrated;
    await tester.pumpWidget(toastApp(Builder(
      builder: (context) => TextButton(
        onPressed: () => Get.to(() => FollowMigratePage(
              item: old,
              source: source,
              onMigrate: (item, target) async {
                migrated = (item, target);
                return target;
              },
            )),
        child: const Text("open"),
      ),
    )));
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    // 名字已经填好，默认选的是别的平台
    expect(find.widgetWithText(TextField, longName), findsOneWidget);
    var chips = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).toList();
    var chosen = chips.firstWhere((c) => c.selected);
    expect((chosen.label as Text).data, isNot(Sites.allSites["twitch"]!.name));
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(source.searched.single, endsWith(":$longName"));
    expect(find.text("房间号 1000000000 · 直播中"), findsOneWidget);
    await tester.tap(find.text("主播1"));
    await tester.pumpAndSettle();
    expect(find.textContaining("备注、标签、开播提醒、置顶和特别关注都保留"), findsOneWidget);
    await tester.tap(find.text("迁移"));
    await tester.pumpAndSettle();
    expect(migrated!.$1.id, old.id);
    expect(migrated!.$2.roomId, "1000000001");
    expect(migrated!.$2.userName, "主播1");
    // 迁移完回到关注页
    expect(find.text("open"), findsOneWidget);
    await drain(tester);

    // 粘贴链接：认不出的提示，认得出的同样确认
    migrated = null;
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, "直播间链接"), "https://kick.com/x");
    await tester.tap(find.text("使用链接"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("迁移"));
    await tester.pumpAndSettle();
    expect(migrated!.$2.id, "kick_pasted");
    await drain(tester);
  });

  testWidgets("对话框：备注、设置标签、整理的取关确认、迁移确认", (tester) async {
    var tags = [
      for (var i = 0; i < 12; i++)
        FollowUserTag(
            id: "t$i", tag: i.isEven ? "标签$i" : "八个字的长标签名", userId: []),
    ];
    for (var builder in <Widget Function()>[
      () => const FollowRemarkDialog(name: longName, initial: longRemark),
      () => const FollowRemarkDialog(name: longName),
      () => FollowTagsDialog(tags: tags, selected: const {"t1", "t4"}),
      () => const FollowTagsDialog(tags: [], selected: {}),
      () => const FollowUnfollowManyDialog(count: 123, writeBack: true),
      () => const FollowUnfollowManyDialog(count: 3),
      () => const FollowMigrateConfirmDialog(
          fromName: longRemark, toName: longName, siteName: "哔哩哔哩"),
    ]) {
      var problems = await layoutMatrix(tester, builder);
      expect(problems, isEmpty, reason: "${builder().runtimeType}");
    }
  });

  testWidgets("备注对话框：写了保存，清除时去掉；设置标签返回选中的", (tester) async {
    var item = follow("twitch", "a");
    await tester.pumpWidget(GetMaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => editFollowRemark(item),
            child: const Text("open"),
          ),
        ),
      ),
    ));
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    expect(find.text("原名：$longName"), findsOneWidget);
    expect(find.text("清除备注"), findsNothing);
    await tester.enterText(find.byType(TextField), "  小甲  ");
    await tester.tap(find.text("确定"));
    await tester.pumpAndSettle();
    expect(meta.remarkOf(item.id), "小甲");
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("清除备注"));
    await tester.pumpAndSettle();
    expect(meta.remarkOf(item.id), isNull);

    Set<String>? picked;
    await tester.pumpWidget(GetMaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                picked = await Get.dialog<Set<String>>(FollowTagsDialog(tags: [
              FollowUserTag(id: "t1", tag: "朋友", userId: []),
              FollowUserTag(id: "t2", tag: "游戏", userId: []),
            ], selected: const {
              "t1"
            })),
            child: const Text("tags"),
          ),
        ),
      ),
    ));
    await tester.tap(find.text("tags"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("游戏"));
    await tester.pump();
    await tester.tap(find.text("确定"));
    await tester.pumpAndSettle();
    expect(picked, {"t1", "t2"});
  });

  testWidgets("长按的卡片：备注、置顶、特别关注、迁移；各种尺寸下不溢出", (tester) async {
    var item = follow("twitch", "a");
    await meta.setRemark(item.id, longRemark);
    var problems = await layoutMatrix(
      tester,
      () => _OpenActions(item),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);

    CoreText.lookup = null;
    tester.view.physicalSize = const Size(400, 1000);
    tester.view.devicePixelRatio = 1;
    var migrateTaps = 0;
    await tester.pumpWidget(GetMaterialApp(
        home: _OpenActions(item, onMigrate: () => migrateTaps++)));
    await tester.pumpAndSettle();
    expect(find.text(longRemark), findsOneWidget);
    expect(find.textContaining("$longName · "), findsOneWidget);
    expect(find.text("设置备注"), findsOneWidget);
    expect(find.text("设为特别关注"), findsOneWidget);
    await tester.tap(find.text("置顶"));
    await tester.pumpAndSettle();
    expect(meta.isPinned(item.id), isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(GetMaterialApp(
        home: _OpenActions(item, onMigrate: () => migrateTaps++)));
    await tester.pumpAndSettle();
    expect(find.text("取消置顶"), findsOneWidget);
    await tester.tap(find.text("迁移到其他平台"));
    await tester.pumpAndSettle();
    expect(migrateTaps, 1);
  });
}

List<String> rooms(Iterable<FollowUser> list) =>
    list.map((e) => e.roomId).toList();

/// 读屏读作 [label] 的图标
Finder iconLabeled(String label) =>
    find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == label);

/// 同 [layoutMatrix]（页面不放进 Scaffold），每种组合建好以后再做一次 [action]，
/// 之后的溢出和异常也记下来
Future<List<String>> matrixThen(
  WidgetTester tester,
  Widget Function() builder,
  Future<void> Function() action,
) async {
  var problems = <String>[];
  for (var language in layoutLanguages) {
    for (var size in layoutSizes) {
      for (var scale in layoutTextScales) {
        problems.addAll(await layoutMatrix(
          tester,
          builder,
          sizes: [size],
          languages: [language],
          textScales: [scale],
          wrapInScaffold: false,
        ));
        var errors = <String>[];
        var previous = FlutterError.onError;
        FlutterError.onError = (details) =>
            errors.add(details.exceptionAsString().split("\n").first);
        try {
          await action();
          await tester.pump(const Duration(milliseconds: 50));
        } catch (e) {
          errors.add(e.toString().split("\n").first);
        } finally {
          FlutterError.onError = previous;
        }
        var exception = tester.takeException();
        if (exception != null) {
          errors.add(exception.toString().split("\n").first);
        }
        var name = LayoutCase(size, language, scale);
        problems.addAll([for (var e in errors.toSet()) "$name: $e"]);
      }
    }
  }
  return problems;
}
