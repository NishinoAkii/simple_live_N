import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/multi_window/multi_window.dart';
import 'package:simple_live_app/app/multi_window/window_changes.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/models/db/history.dart';
import 'package:uuid/uuid.dart';
import 'package:collection/collection.dart';

class DBService extends GetxService {
  static DBService get instance => Get.find<DBService>();
  late Box<History> historyBox;
  late Box<FollowUser> followBox;
  late Box<FollowUserTag> tagBox;
  final Uuid uuid = const Uuid();

  Future init() async {
    historyBox = await Hive.openBox("History");
    followBox = await Hive.openBox("FollowUser");
    tagBox = await Hive.openBox("FollowUserTag");
  }

  // follow_user_tag 相关逻辑
  bool getFollowTagExist(String id) {
    return tagBox.containsKey(id);
  }

  /// 存着这个标签的键。调整过顺序的标签存在序号下（见 [updateFollowTagOrder]），
  /// 不一定是标签的 id
  List<dynamic> _tagKeys(String id) => [
        for (var key in tagBox.keys)
          if (key == id || tagBox.get(key)?.id == id) key,
      ];

  // 删除标签
  Future deleteFollowTag(String id) async {
    await tagBox.deleteAll([id, ..._tagKeys(id)]);
  }

  FollowUserTag? getFollowTag(String tag) {
    return tagBox.values.firstWhereOrNull((item) => item.tag == tag);
  }

  // 判断标签名称是否重复
  bool getFollowTagExistByTag(String tag) {
    return tagBox.values.any((item) => item.tag == tag);
  }

  // 获取标签列表
  List<FollowUserTag> getFollowTagList() {
    return tagBox.values.toList();
  }

  // 修改标签：写回存着它的键，不另存一份
  Future updateFollowTag(FollowUserTag followTag) async {
    var keys = _tagKeys(followTag.id);
    await tagBox.putAll({
      for (var key in keys.isEmpty ? [followTag.id] : keys) key: followTag,
    });
  }

  // 添加标签
  Future<FollowUserTag> addFollowTag(String tag) async {
    // 限制标签唯一且长度不超过8个字符
    if (getFollowTagExistByTag(tag) && tag.length > 8) {
      return getFollowTag(tag)!;
    }
    final String uniqueId = uuid.v4();
    final followUserTag = FollowUserTag(id: uniqueId, tag: tag, userId: []);
    await tagBox.put(uniqueId, followUserTag);
    return followUserTag;
  }

  // 调整标签顺序
  Future updateFollowTagOrder(List<FollowUserTag> userTagList) async {
    final Map<int, FollowUserTag> updatedMap = {
      for (int i = 0; i < userTagList.length; i++) i: userTagList[i]
    };
    await tagBox.clear();
    await tagBox.putAll(updatedMap);
  }

  bool getFollowExist(String id) {
    return followBox.containsKey(id);
  }

  List<FollowUser> getFollowList() {
    return followBox.values.toList();
  }

  Future addFollow(FollowUser follow) async {
    await followBox.put(follow.id, follow);
  }

  Future deleteFollow(String id) async {
    await followBox.delete(id);
  }

  History? getHistory(String id) {
    if (historyBox.containsKey(id)) {
      return historyBox.get(id);
    }
    return null;
  }

  /// 多开的副窗口里另外交给主窗口保存（下同）
  Future addOrUpdateHistory(History history) async {
    // 官方版、旧版同步来的记录没有分区，留着本机记下的
    history.area ??= historyBox.get(history.id)?.area;
    await historyBox.put(history.id, history);
    MultiWindow.forward(HistoryPut(history));
  }

  Future deleteHistory(String id) async {
    await historyBox.delete(id);
    MultiWindow.forward(HistoryRemoved([id]));
  }

  /// 清空观看记录（[live] 为 false 时不清）
  Future clearHistories({bool live = true}) async {
    if (live) {
      await historyBox.clear();
    }
    MultiWindow.forward(HistoryCleared(live: live));
  }

  List<History> getHistores() {
    var his = historyBox.values.toList();
    his.sort((a, b) => b.updateTime.compareTo(a.updateTime));
    return his;
  }
}
