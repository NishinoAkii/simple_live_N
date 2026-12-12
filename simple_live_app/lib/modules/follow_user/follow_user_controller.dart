// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/controller/follow_view_settings.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/modules/follow_user/follow_view.dart';
import 'package:simple_live_app/services/account_follow_service.dart';
import 'package:simple_live_app/services/account_follow/account_follow_models.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_data.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/follow_tags.dart';
import 'package:simple_live_app/services/live_notify_service.dart';
import 'package:simple_live_app/modules/follow_user/follow_manage.dart';
import 'package:simple_live_app/i18n/i18n.dart';

/// 内置的三个分组（全部、直播中、未开播）按界面语言显示，自己建的标签原样显示。
/// 分组的名字同时是存进数据库的标识，所以存的、比较的一直是简体中文
String followTagLabel(String tag) =>
    const {"全部", "直播中", "未开播"}.contains(tag) ? tag.t : tag;

class FollowUserController extends BasePageController<FollowUser> {
  StreamSubscription<dynamic>? onUpdatedIndexedStream;
  StreamSubscription<dynamic>? onUpdatedListStream;
  Worker? _metaWorker;

  /// 0:全部 1:直播中 2:未直播
  var filterMode = FollowUserTag(id: "0", tag: "全部", userId: []).obs;
  RxList<FollowUserTag> tagList = [
    FollowUserTag(id: "0", tag: "全部", userId: []),
    FollowUserTag(id: "1", tag: "直播中", userId: []),
    FollowUserTag(id: "2", tag: "未开播", userId: []),
  ].obs;

  // 用户自定义标签
  RxList<FollowUserTag> userTagList = <FollowUserTag>[].obs;

  /// 分组、排序、样式（只存在本机，默认和原来一样）
  final view = FollowViewSettings();

  /// 菜单里点了“搜索”：顶栏换成搜索框
  final searching = false.obs;
  final keyword = "".obs;
  final nameKeys = FollowNameKeys();

  /// 正在刷新的那一组（组的键）
  final refreshingGroup = RxnString();

  /// 分组时往下滚了一屏以上：显示“回到顶部”
  final showBackToTop = false.obs;

  @override
  void onInit() {
    view.load();
    scrollController.addListener(_onScroll);
    onUpdatedIndexedStream = EventBus.instance.listen(
      EventBus.kBottomNavigationBarClicked,
          (index) {
        if (index == 1) {
          scrollToTopOrRefresh();
        }
      },
    );
    onUpdatedListStream =
        FollowService.instance.updatedListStream.listen((event) {
      filterData();
    });
    // 备注、置顶、手动顺序和特别关注改了（包括同步来的）：重排
    if (FollowMetaService.maybe case var meta?) {
      _metaWorker = ever(meta.version, (_) => filterData());
    }
    super.onInit();
  }

  @override
  Future refreshData() async {
    await FollowService.instance.loadData();
    updateTagList();
    super.refreshData();
  }

  @override
  Future<List<FollowUser>> getData(int page, int pageSize) async {
    if (page > 1) {
      return Future.value([]);
    }
    // 关注一次全部列出，没有下一页
    lastPageHasMore = false;
    if (filterMode.value.tag == "全部") {
      return present(FollowService.instance.followList.value);
    } else if (filterMode.value.tag == "直播中") {
      return present(FollowService.instance.liveList.value);
    } else if (filterMode.value.tag == "未开播") {
      return present(FollowService.instance.notLiveList.value);
    } else {
      FollowService.instance.filterDataByTag(filterMode.value);
      return present(FollowService.instance.curTagFollowList.value);
    }
  }

  /// 搜索和排序。默认（没在搜、直播中的在前）原样返回同一个列表，和原来一样。
  /// 打开了只看特别关注时只留特别关注；置顶的排在最前
  List<FollowUser> present(List<FollowUser> source) {
    var result = source;
    var meta = FollowMetaService.maybe;
    if (meta != null && view.specialOnly.value) {
      result = result.where((e) => meta.isSpecial(e.id)).toList();
    }
    var word = keyword.value.trim();
    if (searching.value && word.isNotEmpty) {
      nameKeys.trim();
      result = searchFollows(
        result,
        word,
        nameKeys,
        remarkOf: meta == null ? null : (e) => meta.remarkOf(e.id),
      );
    }
    result = sortFollows(
      result,
      view.sortMode.value,
      watchedAt: _watchedAt,
      keys: nameKeys,
      nameOf: meta == null ? null : (e) => meta.remarkOf(e.id) ?? e.userName,
      orderOf: meta == null ? null : (e) => meta.orderOf(e.id),
    );
    return meta == null
        ? result
        : pinnedFirst(result, (e) => meta.isPinned(e.id));
  }

  static DateTime? _watchedAt(FollowUser item) {
    try {
      return DBService.instance.getHistory(item.id)?.updateTime;
    } catch (_) {
      return null;
    }
  }

  void _onScroll() {
    var show = view.grouped.value &&
        scrollController.hasClients &&
        scrollController.position.pixels >
            scrollController.position.viewportDimension;
    if (show != showBackToTop.value) {
      showBackToTop.value = show;
    }
  }

  void scrollToTop() {
    if (scrollController.hasClients) {
      scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  // ---- 菜单里的显示方式 ----

  void startSearch() {
    searching.value = true;
  }

  void setKeyword(String value) {
    keyword.value = value;
    filterData();
  }

  void stopSearch() {
    searching.value = false;
    keyword.value = "";
    filterData();
  }

  void setGrouped(bool value) {
    view.setGrouped(value);
    if (!value) showBackToTop.value = false;
  }

  void setGroupMode(String mode) => view.setGroupMode(mode);

  void setSortMode(String mode) {
    view.setSortMode(mode);
    filterData();
  }

  void setStyle(String style) => view.setStyle(style);

  /// 只看特别关注
  void setSpecialOnly(bool value) {
    view.setSpecialOnly(value);
    filterData();
  }

  /// 有特别关注的（或者正只看特别关注）：标签前面显示“特别关注”
  bool get showSpecialChip {
    var meta = FollowMetaService.maybe;
    if (meta == null) return false;
    meta.version.value;
    return view.specialOnly.value ||
        FollowService.instance.followList.any((e) => meta.isSpecial(e.id));
  }

  void toggleGroup(String key) => view.toggleCollapsed(key);

  /// 把列表分组；不分组时整个列表是一组（键是空的）
  List<FollowGroup> groupsOf(List<FollowUser> items) {
    if (!view.grouped.value) {
      return [FollowGroup("", "", items)];
    }
    return groupFollows(
      items,
      view.groupMode.value,
      siteOrder: [for (var s in Sites.supportSites) s.id],
      tags: FollowService.instance.followTagList,
      siteName: (id) => Sites.allSites[id]?.name ?? Sites.missingSiteText(id),
    );
  }

  /// 刷新一组：查这一组全部的人（不管上面选的是“直播中”还是在搜索），
  /// 别的组的状态不动。正在刷新时不再开始
  Future<void> refreshFollowGroup(String key) async {
    var service = FollowService.instance;
    if (service.updating.value || key.isEmpty) return;
    var group = groupFollows(
      service.followList.toList(),
      view.groupMode.value,
      siteOrder: const [],
      tags: service.followTagList,
    ).firstWhereOrNull((e) => e.key == key);
    if (group == null || group.members.isEmpty) return;
    refreshingGroup.value = key;
    try {
      await service.startUpdateStatus(only: group.members);
    } finally {
      refreshingGroup.value = null;
    }
  }

  /// 卡片的封面：这次查到的，没有时用进直播间时记下的
  String coverOf(FollowUser item) {
    var cover = item.liveCover;
    if (cover != null && cover.isNotEmpty) return cover;
    try {
      return DBService.instance.getHistory(item.id)?.cover ?? "";
    } catch (_) {
      return "";
    }
  }

  String titleOf(FollowUser item) {
    var title = item.liveTitle;
    if (title != null && title.isNotEmpty) return title;
    try {
      return DBService.instance.getHistory(item.id)?.title ?? "";
    } catch (_) {
      return "";
    }
  }

  void updateTagList() {
    userTagList.assignAll(FollowService.instance.followTagList);
    tagList.value = tagList.take(3).toList();
    for (var i in userTagList) {
      if (!tagList.contains(i)) {
        tagList.add(i);
      }
    }
  }

  void filterData() {
    if (filterMode.value.tag == "全部") {
      list.assignAll(present(FollowService.instance.followList.value));
    } else if (filterMode.value.tag == "直播中") {
      list.assignAll(present(FollowService.instance.liveList.value));
    } else if (filterMode.value.tag == "未开播") {
      list.assignAll(present(FollowService.instance.notLiveList.value));
    } else {
      FollowService.instance.filterDataByTag(filterMode.value);
      list.assignAll(present(FollowService.instance.curTagFollowList));
    }
  }

  void setFilterMode(FollowUserTag tag) {
    filterMode.value = tag;
    filterData();
  }

  void removeItem(FollowUser item) async {
    // 打开了“同步到账号”时会多一个“仅在 App 里取消”的选项
    var localOnly =
        await AccountFollowService.confirmUnfollow(item.siteId, item.userName);
    if (localOnly == null) {
      return;
    }
    await removeConfirmed(item, localOnly: localOnly);
  }

  /// 确认以后取消关注：只在本地拿掉这一个，其他主播的开播状态不重查
  Future<void> removeConfirmed(FollowUser item, {bool localOnly = false}) async {
    // 取消关注同时从它所在的每个标签里删掉
    for (var tag in userTagList.where((t) => t.userId.contains(item.id))) {
      tag.userId.remove(item.id);
      updateTag(tag);
    }
    await FollowService.instance.unfollow(item, localOnly: localOnly);
    FollowService.instance.removeLocal(item.id);
    filterData();
  }

  /// 整理：选中的几个一起取消关注，和一个个取消一样（打开了“同步到账号”的平台
  /// 同时在账号上取关，[localOnly] 时只在 App 里取消）
  Future<void> removeMany(Iterable<FollowUser> items,
      {bool localOnly = false}) async {
    for (var item in items.toList()) {
      await removeConfirmed(item, localOnly: localOnly);
    }
  }

  void updateItem(FollowUser item){
    FollowService.instance.addFollow(item);
  }

  /// 这个关注所在的标签（自己建的，按标签的顺序）
  List<FollowUserTag> tagsOf(FollowUser item) =>
      followTagsOf(item, userTagList);

  /// 设置标签（可以选几个）：[tagIds] 里的标签加上它，其他标签去掉它；
  /// 单个标签字段存其中一个（见 [primaryFollowTag]），官方版照常可用
  void setItemTags(FollowUser item, Set<String> tagIds) {
    for (var tag in userTagList) {
      var want = tagIds.contains(tag.id);
      var has = tag.userId.contains(item.id);
      if (want && !has) {
        tag.userId.add(item.id);
        updateTag(tag);
      } else if (!want && has) {
        tag.userId.remove(item.id);
        updateTag(tag);
      }
    }
    var memberOf = userTagList.where((t) => tagIds.contains(t.id)).toList();
    var primary = primaryFollowTag(item.tag, memberOf);
    if (primary != item.tag) {
      item.tag = primary;
      updateItem(item);
    }
    filterData();
  }

  // ---- 备注、置顶、特别关注、手动顺序 ----

  Future<void> setRemark(FollowUser item, String text) async {
    await FollowMetaService.maybe?.setRemark(item.id, text);
  }

  Future<void> togglePinned(FollowUser item) async {
    var meta = FollowMetaService.maybe;
    await meta?.setPinned(item.id, !meta.isPinned(item.id));
  }

  Future<void> toggleSpecial(FollowUser item) async {
    var meta = FollowMetaService.maybe;
    await meta?.setSpecial(item.id, !meta.isSpecial(item.id));
  }

  /// 手动排序页的列表：全部关注，置顶的在前，各自按手动的顺序
  List<FollowUser> manualOrderList() {
    var meta = FollowMetaService.maybe;
    var list = sortFollows(
      FollowService.instance.followList.toList(),
      FollowViewSettings.sortManual,
      orderOf: meta == null ? null : (e) => meta.orderOf(e.id),
    );
    return meta == null ? list : pinnedFirst(list, (e) => meta.isPinned(e.id));
  }

  /// 手动排序：[list]（[manualOrderList] 的顺序）里第 [from] 个挪到第 [to] 个。
  /// 只在置顶的或者没置顶的那一块里挪，挪不过界
  Future<void> moveManual(List<FollowUser> list, int from, int to) async {
    var meta = FollowMetaService.maybe;
    if (meta == null || from == to) return;
    var pinned = list.where((e) => meta.isPinned(e.id)).length;
    var inPinned = from < pinned;
    var start = inPinned ? 0 : pinned;
    var end = inPinned ? pinned : list.length;
    to = to < start ? start : (to >= end ? end - 1 : to);
    if (from == to) return;
    var block = [for (var e in list.sublist(start, end)) e.id];
    var order = manualOrderAfterMove(
      block,
      meta.orderOf,
      from - start,
      to - start,
    );
    if (order != null) {
      await meta.setOrders({block[from - start]: order});
      return;
    }
    // 有没排过的、或者挨得太近：按挪过以后的顺序全部重新编号
    var ids = [for (var e in list) e.id];
    ids.insert(to, ids.removeAt(from));
    await meta.setOrders(renumberFollows(ids));
  }

  // ---- 迁移到其他平台 ----

  /// 用 [target]（新平台的直播间）换掉 [item]：加关注的时间、开播提醒、标签、
  /// 备注、置顶、手动顺序和特别关注都跟过去。已经关注了 [target] 时合在一起。
  /// 不同步到账号（和导入、恢复一样）
  Future<FollowUser> migrate(FollowUser item, FollowUser target) async {
    var db = DBService.instance;
    var plan = planMigration(
      item,
      target,
      existing: db.followBox.get(migrationTargetId(target)),
      tags: userTagList,
    );
    for (var tag in plan.tags) {
      var index = userTagList.indexWhere((t) => t.id == tag.id);
      if (index >= 0) {
        userTagList[index].userId
          ..clear()
          ..addAll(tag.userId);
        updateTag(userTagList[index]);
      }
    }
    await FollowMetaService.maybe?.move(item.id, plan.follow.id);
    var service = FollowService.instance;
    await service.follow(plan.follow, origin: FollowChangeOrigin.migrate);
    await service.unfollow(item, origin: FollowChangeOrigin.migrate);
    LiveNotifyService.maybe?.onSubscriptionChanged(plan.follow);
    await service.loadData(updateStatus: false);
    updateTagList();
    return plan.follow;
  }

  // 修改item的标签
  void setItemTag(FollowUser item, FollowUserTag targetTag) {
    FollowUserTag tarTag = targetTag;
    FollowUserTag curTag =
    tagList.firstWhere((tag) => tag.tag == item.tag);
    // 从当前标签（非全部）删除item 向目标标签(全部包含所有item == 非全部)添加item
    curTag.userId.remove(item.id);
    tarTag.userId.addIf(!tarTag.userId.contains(item.id), item.id);
    // 数据库更新
    item.tag = tarTag.tag;
    updateTag(curTag);
    updateTag(tarTag);
    updateItem(item);
    filterData();
  }

  Future<void> removeTag(FollowUserTag tag) async {
    // 单个标签字段存的是这个标签的：换成它所在的下一个标签，没有时设为全部
    var rest = userTagList.where((t) => t.id != tag.id).toList();
    for (var follow in DBService.instance.followBox.values.toList()) {
      if (follow.tag == tag.tag) {
        follow.tag = primaryFollowTag(
          "全部",
          rest.where((t) => t.userId.contains(follow.id)).toList(),
        );
        updateItem(follow);
      }
    }
    await FollowService.instance.delFollowUserTag(tag);
    updateTagList();
    Log.i('删除tag${tag.tag}');
  }

  void addTag(String tag) async {
    FollowService.instance
        .addFollowUserTag(tag)
        .then((value) => updateTagList());
  }

  void updateTag(FollowUserTag followUserTag) {
    if(followUserTag.tag == '全部'){
      return;
    }
    FollowService.instance.updateFollowUserTag(followUserTag);
  }

  void updateTagName(FollowUserTag followUserTag, String newTagName) {
    // 未操作
    if (followUserTag.tag == newTagName) {
      return;
    }
    // 避免重名
    if (tagList.any((item) => item.tag == newTagName)) {
      SmartDialog.showToast("已有同名标签，换个名字吧".t);
      return;
    }
    final FollowUserTag newTag = followUserTag.copyWith(tag: newTagName);
    updateTag(newTag);
    // 单个标签字段存的是这个标签的跟着改名（存的是别的标签的不动）
    for (var follow in DBService.instance.followBox.values.toList()) {
      if (follow.tag == followUserTag.tag) {
        follow.tag = newTagName;
        updateItem(follow);
      }
    }
    SmartDialog.showToast("标签已改名".t);
    updateTagList();
  }

  // 调整标签顺序
  void updateTagOrder(int oldIndex, int newIndex) {
    final item = userTagList.removeAt(oldIndex);
    userTagList.insert(newIndex, item);
    tagList.value = tagList.take(3).toList();
    tagList.addAll(userTagList);
    DBService.instance.updateFollowTagOrder(userTagList);
  }

  @override
  void onClose() {
    _metaWorker?.dispose();
    onUpdatedIndexedStream?.cancel();
    scrollController.removeListener(_onScroll);
    super.onClose();
  }
}
