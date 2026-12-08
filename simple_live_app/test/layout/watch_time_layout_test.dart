import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/modules/mine/watch_time/watch_time_page.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/watch_time/watch_time_data.dart';
import 'package:simple_live_app/services/watch_time/watch_time_service.dart';

import '../fakes/memory_storage.dart';
import 'layout_matrix.dart';

// 观看时长页（1.27.12）的布局：12 个直播间，名字很长、时长很长，各种尺寸、语言、文字缩放下不溢出；
// 默认只显示前十名；条从同一条线开始，长度和时长成正比；可以按本周、本月、今年统计

const longName = "名字特别特别特别特别长的一位主播啊啊啊啊";
const t = 1800000000;

void main() {
  late Directory temp;
  late MemoryStorage storage;
  late WatchTimeService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp("watch_time_layout");
    Hive.init(temp.path);
    // 切换“前十名/全部”会写设置：控件测试里写 Hive 完成不了，设置放在内存里
    storage = MemoryStorage.install();
    service = Get.put(WatchTimeService());
    await service.init();
  });

  tearDown(() async {
    Get.reset();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  /// 12 个直播间：第一名 125 小时，之后依次减少，最后一个不到 1 分钟
  Future<void> fill() async {
    for (var i = 1; i <= 12; i++) {
      var seconds = i == 12 ? 30 : (450000 ~/ i);
      await service.record(
        WatchTimeRoomInfo(
          id: "douyu_$i",
          siteId: "douyu",
          roomId: "$i",
          userName: i.isEven ? longName : "主播$i",
        ),
        t,
        t + seconds,
      );
    }
  }

  Future<void> pumpPage(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const GetMaterialApp(home: WatchTimePage()));
    await tester.pump();
  }

  testWidgets("各种尺寸、语言、文字缩放下不溢出", (tester) async {
    await tester.runAsync(fill);
    var problems = await layoutMatrix(
      tester,
      () => const WatchTimePage(),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);
  });

  testWidgets("没有时长时：提示，不溢出", (tester) async {
    // 先看中文的提示（布局检查最后停在英文）
    await pumpPage(tester, const Size(390, 844));
    expect(find.text("还没有观看时长"), findsOneWidget);
    expect(find.byType(WatchTimeBar), findsNothing);
    var problems = await layoutMatrix(
      tester,
      () => const WatchTimePage(),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);
  });

  testWidgets("默认只显示前十名，点“查看全部”显示全部", (tester) async {
    await tester.runAsync(fill);
    // 窗口够高，全部的行都建出来
    await pumpPage(tester, const Size(390, 2400));
    expect(find.byType(WatchTimeBar), findsNWidgets(10));
    expect(
        find.text(
            "12 个直播间，共 ${WatchTimeFormat.duration(service.ranking().fold(0, (s, e) => s + e.total))}"),
        findsOneWidget);
    await tester.tap(find.text("查看全部 12 个直播间"));
    await tester.pump();
    expect(find.byType(WatchTimeBar), findsNWidgets(12));
    expect(find.text("查看全部 12 个直播间"), findsNothing);
    // 时长写在条上面一行（“直播  不到 1 分钟”）
    expect(find.textContaining("不到 1 分钟", findRichText: true), findsOneWidget);
    expect(storage.values[LocalStorageService.kWatchTimeShowAll], isTrue);
    // 换回前十名
    await tester.tap(find.text("前十名"));
    await tester.pump();
    expect(find.byType(WatchTimeBar), findsNWidgets(10));
    expect(storage.values[LocalStorageService.kWatchTimeShowAll], isFalse);
  });

  testWidgets("上次选了“全部”，再打开时还是全部", (tester) async {
    await tester.runAsync(fill);
    storage.values[LocalStorageService.kWatchTimeShowAll] = true;
    await pumpPage(tester, const Size(390, 2400));
    expect(find.byType(WatchTimeBar), findsNWidgets(12));
  });

  testWidgets("条从同一条线开始，长度和时长成正比，很短的也看得见", (tester) async {
    await tester.runAsync(fill);
    await pumpPage(tester, const Size(390, 2400));
    await tester.tap(find.text("全部"));
    await tester.pump();
    Rect bar(int i) => tester.getRect(find.descendant(
          of: find.byType(WatchTimeBar).at(i),
          matching: find.byKey(WatchTimeBar.fillKey),
        ));
    var first = bar(0);
    for (var i = 1; i < 12; i++) {
      expect(bar(i).left, first.left, reason: "第 ${i + 1} 名的起点");
    }
    // 第二名的时长是第一名的一半
    expect(bar(1).width, closeTo(first.width / 2, 1));
    expect(bar(1).height, WatchTimeBar.thickness);
    expect(bar(11).width, greaterThanOrEqualTo(2));
  });

  /// 本周看过的一个（主播本周），一年多以前看过的一个（主播去年）
  Future<void> fillPeriods() async {
    var now = DateTime.now();
    var week = WatchPeriod.week.start(now);
    var old = WatchPeriod.year.start(now) - 86400 * 40;
    await service.record(
      const WatchTimeRoomInfo(
          id: "douyu_1", siteId: "douyu", roomId: "1", userName: "主播本周"),
      week + 60,
      week + 660,
    );
    await service.record(
      const WatchTimeRoomInfo(
          id: "huya_2", siteId: "huya", roomId: "2", userName: "主播去年"),
      old,
      old + 7200,
    );
  }

  testWidgets("按本周统计：只列本周看过的，写出从哪天算起；再打开时还是本周", (tester) async {
    await tester.runAsync(fillPeriods);
    await pumpPage(tester, const Size(390, 1600));
    // 默认累计
    expect(find.byKey(WatchTimePage.periodKey), findsOneWidget);
    expect(find.byType(WatchTimeBar), findsNWidgets(2));
    expect(find.textContaining("日起"), findsNothing);
    await tester.tap(find.text("本周"));
    await tester.pump();
    expect(find.byType(WatchTimeBar), findsOneWidget);
    expect(find.text("主播本周"), findsOneWidget);
    expect(find.text("1 个直播间，共 10 分钟"), findsOneWidget);
    var monday = DateTime.fromMillisecondsSinceEpoch(
        WatchPeriod.week.start(DateTime.now()) * 1000);
    expect(find.text("自 ${monday.month} 月 ${monday.day} 日起"), findsOneWidget);
    expect(storage.values[LocalStorageService.kWatchTimePeriod], "week");
    // 重新打开
    await tester.pumpWidget(const SizedBox());
    await pumpPage(tester, const Size(390, 1600));
    expect(find.byType(WatchTimeBar), findsOneWidget);
    // 换回累计
    await tester.tap(find.text("累计"));
    await tester.pump();
    expect(find.byType(WatchTimeBar), findsNWidgets(2));
    expect(storage.values[LocalStorageService.kWatchTimePeriod], "all");
  });

  testWidgets("所选的时间范围里没有时长：提示，留着选择按钮，不溢出", (tester) async {
    await tester.runAsync(() async {
      var old = WatchPeriod.year.start(DateTime.now()) - 86400 * 40;
      await service.record(
        const WatchTimeRoomInfo(id: "huya_2", siteId: "huya", roomId: "2"),
        old,
        old + 7200,
      );
    });
    storage.values[LocalStorageService.kWatchTimePeriod] = "week";
    await pumpPage(tester, const Size(390, 844));
    expect(find.text("这段时间没有观看时长"), findsOneWidget);
    expect(find.text("还没有观看时长"), findsNothing);
    expect(find.byType(WatchTimeBar), findsNothing);
    expect(find.byKey(WatchTimePage.periodKey), findsOneWidget);
    var problems = await layoutMatrix(
      tester,
      () => const WatchTimePage(),
      wrapInScaffold: false,
    );
    expect(problems, isEmpty);
  });

  testWidgets("点一行进直播间（右边有箭头）", (tester) async {
    await tester.runAsync(fill);
    await pumpPage(tester, const Size(390, 1600));
    expect(
        find.descendant(
            of: find.byType(WatchTimeBar).first,
            matching: find.byIcon(Icons.chevron_right)),
        findsOneWidget);
  });
}
