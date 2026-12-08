import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/widgets/auto_load_more.dart';
import 'package:simple_live_app/widgets/page_grid_view.dart';
import 'package:simple_live_app/widgets/page_list_view.dart';

/// 首页、分类、搜索等列表的“加载更多”：EasyRefresh 只在列表比一屏长、滚到底时读下一页，
/// 第一页撑不满一屏（窗口宽、一页只有二三十个，如 B 站首页）时滚轮读不到下一页。
/// 撑不满时接着读；到底了再往下滚滚轮也读；站点说没有下一页时不再读，也不显示按钮。
class _Pages extends BasePageController<int> {
  _Pages({this.perPage = 3, this.lastPage = 100});

  final int perPage;
  final int lastPage;
  final requested = <int>[];
  Completer<void>? gate;

  @override
  Future<List<int>> getData(int page, int pageSize) async {
    requested.add(page);
    var wait = gate;
    if (wait != null) {
      await wait.future;
    }
    if (page > lastPage) {
      return [];
    }
    lastPageHasMore = page < lastPage;
    return [for (var i = 0; i < perPage; i++) (page - 1) * perPage + i];
  }
}

Future<void> _settle(WidgetTester tester, [int frames = 40]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Widget _list(_Pages controller, {bool autoFill = true, double height = 100}) =>
    GetMaterialApp(
      home: Scaffold(
        body: PageListView(
          pageController: controller,
          autoFill: autoFill,
          itemBuilder: (_, i) => height == 0
              ? const SizedBox.shrink()
              : SizedBox(height: height, child: Text("第 $i 个")),
        ),
      ),
    );

void _window(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
}

Future<void> _wheel(WidgetTester tester, double dy) async {
  var pointer = TestPointer(1, PointerDeviceKind.mouse);
  var center = tester.getCenter(find.byType(Scaffold));
  await tester.sendEventToBinding(pointer.hover(center));
  await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
}

void main() {
  testWidgets("撑不满一屏时自动接着读，能滚动了就停下；窗口变高后再读", (tester) async {
    _window(tester, const Size(400, 800));
    addTearDown(tester.view.reset);
    var controller = _Pages();
    await tester.pumpWidget(_list(controller));
    controller.refreshData();
    await _settle(tester);
    // 一页 3 个、每个 100：第 3 页后 900 加底部 52 超过 800
    expect(controller.requested, [1, 2, 3]);
    expect(controller.list, hasLength(9));
    expect(
        controller.scrollController.position.maxScrollExtent, greaterThan(0));

    _window(tester, const Size(400, 1600));
    await _settle(tester);
    expect(controller.requested, [1, 2, 3, 4, 5, 6]);

    // 刷新以后照样接着读
    _window(tester, const Size(400, 800));
    controller.refreshData();
    await _settle(tester);
    expect(controller.requested.skip(6), [1, 2, 3]);
    controller.onClose();
  });

  testWidgets("网格也一样：一行 4 个，读到能滚动为止", (tester) async {
    _window(tester, const Size(800, 800));
    addTearDown(tester.view.reset);
    var controller = _Pages(perPage: 4);
    await tester.pumpWidget(
      GetMaterialApp(
        home: Scaffold(
          body: PageGridView(
            pageController: controller,
            crossAxisCount: 4,
            itemBuilder: (_, i) => SizedBox(height: 100, child: Text("$i")),
          ),
        ),
      ),
    );
    controller.refreshData();
    await _settle(tester, 60);
    expect(controller.requested, [1, 2, 3, 4, 5, 6, 7, 8]);
    controller.onClose();
  });

  testWidgets("列表一直撑不满（卡片都藏起来了）：连着自动读 10 页后停下，滚轮还能再读", (tester) async {
    _window(tester, const Size(400, 800));
    addTearDown(tester.view.reset);
    var controller = _Pages();
    await tester.pumpWidget(_list(controller, height: 0));
    controller.refreshData();
    await _settle(tester, 80);
    expect(controller.requested, hasLength(1 + AutoLoadMore.maxAutoPages));

    await _wheel(tester, 120);
    await _settle(tester, 5);
    expect(controller.requested.length,
        greaterThan(1 + AutoLoadMore.maxAutoPages));
    controller.onClose();
  });

  testWidgets("不自动读的列表：到底了往下滚滚轮读下一页，往上滚不读", (tester) async {
    _window(tester, const Size(400, 800));
    addTearDown(tester.view.reset);
    var controller = _Pages();
    await tester.pumpWidget(_list(controller, autoFill: false));
    controller.refreshData();
    await _settle(tester);
    expect(controller.requested, [1]);
    // 桌面端还有“加载更多”
    expect(find.text("加载更多"), findsOneWidget);

    await _wheel(tester, -120);
    await _settle(tester, 5);
    expect(controller.requested, [1]);

    await _wheel(tester, 120);
    await _settle(tester, 5);
    expect(controller.requested, [1, 2]);
    expect(controller.list, hasLength(6));
    controller.onClose();
  });

  testWidgets("站点说没有下一页：不再读，也不显示加载更多", (tester) async {
    _window(tester, const Size(400, 800));
    addTearDown(tester.view.reset);
    var controller = _Pages(lastPage: 1);
    await tester.pumpWidget(_list(controller));
    controller.refreshData();
    await _settle(tester);
    expect(controller.requested, [1]);
    expect(controller.canLoadMore.value, isFalse);
    expect(find.text("加载更多"), findsNothing);

    await _wheel(tester, 120);
    await controller.loadData();
    await _settle(tester, 5);
    expect(controller.requested, [1]);
    expect(controller.list, hasLength(3));
    controller.onClose();
  });

  test("正在读的时候再叫 loadData：不会读两次，也不会把正在读的标记清掉", () async {
    var controller = _Pages();
    var gate = controller.gate = Completer<void>();
    var first = controller.loadData();
    await Future<void>.delayed(Duration.zero);
    expect(controller.loadding, isTrue);
    await controller.loadData();
    expect(controller.loadding, isTrue);
    expect(controller.requested, [1]);
    gate.complete();
    await first;
    expect(controller.loadding, isFalse);
    expect(controller.requested, [1]);
    expect(controller.list, hasLength(3));
    controller.onClose();
  });
}
