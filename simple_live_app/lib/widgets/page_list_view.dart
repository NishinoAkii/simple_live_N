import 'dart:io';

import 'package:flutter/material.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/widgets/auto_load_more.dart';
import 'package:simple_live_app/widgets/status/app_empty_widget.dart';
import 'package:simple_live_app/widgets/status/app_error_widget.dart';
import 'package:simple_live_app/widgets/status/app_loadding_widget.dart';

import 'package:flutter_easyrefresh/easy_refresh.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/i18n/i18n.dart';

typedef IndexedWidgetBuilder = Widget Function(BuildContext context, int index);

class PageListView extends StatelessWidget {
  final BasePageController pageController;
  final IndexedWidgetBuilder itemBuilder;
  final IndexedWidgetBuilder? separatorBuilder;
  final EdgeInsets? padding;
  final bool firstRefresh;
  final Function()? onLoginSuccess;
  final bool showPageLoadding;
  final bool showPCRefreshButton;

  /// 列表撑不满一屏时自动读下一页（见 [AutoLoadMore]）
  final bool autoFill;
  const PageListView({
    required this.itemBuilder,
    required this.pageController,
    this.padding,
    this.firstRefresh = false,
    this.showPageLoadding = false,
    this.showPCRefreshButton = true,
    this.autoFill = true,
    this.separatorBuilder,
    this.onLoginSuccess,
    Key? key,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => Stack(
        children: [
          AutoLoadMore(
            controller: pageController,
            fill: autoFill,
            child: EasyRefresh(
              header: MaterialHeader(
                completeDuration: const Duration(milliseconds: 400),
              ),
              footer: MaterialFooter(
                completeDuration: const Duration(milliseconds: 400),
              ),
              scrollController: pageController.scrollController,
              controller: pageController.easyRefreshController,
              firstRefresh: firstRefresh,
              onLoad: pageController.loadData,
              onRefresh: pageController.refreshData,
              child: ListView.separated(
                padding: padding,
                itemCount: pageController.list.length,
                itemBuilder: itemBuilder,
                separatorBuilder:
                    separatorBuilder ?? (context, i) => const SizedBox(),
              ),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: // 加载更多按钮
                Visibility(
              visible: (Platform.isWindows ||
                      Platform.isLinux ||
                      Platform.isMacOS) &&
                  pageController.canLoadMore.value &&
                  !pageController.pageLoadding.value &&
                  !pageController.pageEmpty.value,
              child: Center(
                child: TextButton(
                  onPressed: pageController.loadData,
                  child: Text("加载更多".t),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 12,
            right: 12,
            child: // 加载更多按钮
                Visibility(
              visible: (Platform.isWindows ||
                      Platform.isLinux ||
                      Platform.isMacOS) &&
                  pageController.canLoadMore.value &&
                  !pageController.pageLoadding.value &&
                  !pageController.pageEmpty.value &&
                  showPCRefreshButton,
              child: Center(
                child: IconButton(
                  style: IconButton.styleFrom(
                    backgroundColor: Get.theme.cardColor.withAlpha(200),
                    elevation: 4,
                  ),
                  onPressed: () {
                    pageController.refreshData();
                  },
                  icon: const Icon(Icons.refresh),
                ),
              ),
            ),
          ),
          // 只在要显示时才建出来：这三个都带一直循环的动画，用 Offstage 藏起来时
          // 动画照样每帧都在跑，还会让整页跟着重画，空闲时也占满一个 CPU 核心
          if (pageController.pageEmpty.value)
            AppEmptyWidget(
              onRefresh: () => pageController.refreshData(),
            ),
          if (showPageLoadding && pageController.pageLoadding.value)
            const AppLoaddingWidget(),
          if (pageController.pageError.value)
            AppErrorWidget(
              errorMsg: pageController.errorMsg.value,
              onRefresh: () => pageController.refreshData(),
            ),
        ],
      ),
    );
  }
}
