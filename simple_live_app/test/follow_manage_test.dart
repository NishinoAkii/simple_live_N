import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/follow_view_settings.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/modules/follow_user/follow_manage.dart';
import 'package:simple_live_app/modules/follow_user/follow_user_controller.dart';
import 'package:simple_live_app/modules/follow_user/follow_view.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/follow_tags.dart';

import 'fakes/follow_fakes.dart';

List<String> rooms(Iterable<FollowUser> list) =>
    list.map((e) => e.roomId).toList();

FollowUserTag tag(String id, String name, List<String> members) =>
    FollowUserTag(id: id, tag: name, userId: members);

/// 关注管理：备注、置顶、手动排序、特别关注、多个标签、整理、迁移
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("排序和搜索", () {
    test("手动：排过的按位置，没排过的放后面、先关注的在前", () {
      var list = [
        fakeFollow("twitch", "a", addTime: DateTime(2026, 3)),
        fakeFollow("twitch", "b", addTime: DateTime(2026, 1)),
        fakeFollow("twitch", "c"),
        fakeFollow("twitch", "d"),
      ];
      var orders = {"twitch_c": 2.0, "twitch_d": 1.5};
      var sorted = sortFollows(list, FollowViewSettings.sortManual,
          orderOf: (e) => orders[e.id]);
      expect(rooms(sorted), ["d", "c", "b", "a"]);
      // 都没排过：按关注时间
      expect(rooms(sortFollows(list, FollowViewSettings.sortManual)),
          ["b", "a", "c", "d"]);
    });

    test("置顶的在最前，各自顺序不变；没有置顶的原样返回同一个列表", () {
      var list = [
        for (var r in ["a", "b", "c", "d"]) fakeFollow("twitch", r)
      ];
      expect(identical(pinnedFirst(list, (e) => false), list), isTrue);
      var pinned = {"twitch_c", "twitch_d"};
      expect(rooms(pinnedFirst(list, (e) => pinned.contains(e.id))),
          ["c", "d", "a", "b"]);
    });

    test("按名字排序用备注；搜索时备注和原名都能搜到", () {
      var list = [
        fakeFollow("twitch", "a", name: "bbb"),
        fakeFollow("twitch", "b", name: "ccc"),
      ];
      var remarks = {"twitch_b": "aaa"};
      var sorted = sortFollows(list, FollowViewSettings.sortName,
          nameOf: (e) => remarks[e.id] ?? e.userName);
      expect(rooms(sorted), ["b", "a"]);
      var keys = FollowNameKeys();
      String? remarkOf(FollowUser e) => remarks[e.id];
      expect(
          rooms(searchFollows(list, "aaa", keys, remarkOf: remarkOf)), ["b"]);
      expect(
          rooms(searchFollows(list, "ccc", keys, remarkOf: remarkOf)), ["b"]);
      expect(rooms(searchFollows(list, "aaa", keys)), isEmpty);
    });
  });

  group("多个标签", () {
    test("所在的标签：成员里有它的，加上单个标签字段记着的，不重复", () {
      var tags = [
        tag("t1", "朋友", ["twitch_a"]),
        tag("t2", "游戏", ["twitch_a", "twitch_b"]),
        tag("t3", "音乐", []),
      ];
      var a = fakeFollow("twitch", "a", tag: "游戏");
      var b = fakeFollow("twitch", "b", tag: "音乐");
      var c = fakeFollow("twitch", "c");
      expect(followTagsOf(a, tags).map((e) => e.id), ["t1", "t2"]);
      expect(followTagsOf(b, tags).map((e) => e.id), ["t2", "t3"]);
      expect(followTagsOf(c, tags), isEmpty);
    });

    test("按标签分组：在几个标签里就出现在几个组里", () {
      var tags = [
        tag("t1", "朋友", ["twitch_a"]),
        tag("t2", "游戏", ["twitch_b", "twitch_a"]),
      ];
      var list = [
        fakeFollow("twitch", "a", tag: "朋友"),
        fakeFollow("twitch", "b", tag: "游戏"),
        fakeFollow("twitch", "c"),
      ];
      var groups = groupFollows(list, FollowViewSettings.groupTag, tags: tags);
      expect(groups.map((e) => e.key), ["tag:t1", "tag:t2", "tag:"]);
      expect(rooms(groups[0].members), ["a"]);
      expect(rooms(groups[1].members), ["a", "b"]);
      expect(rooms(groups[2].members), ["c"]);
    });

    test("单个标签字段：记着的标签还选着时不变，否则存第一个，都没有时存“全部”", () {
      var tags = [tag("t1", "朋友", []), tag("t2", "游戏", [])];
      expect(primaryFollowTag("游戏", tags), "游戏");
      expect(primaryFollowTag("音乐", tags), "朋友");
      expect(primaryFollowTag("全部", tags), "朋友");
      expect(primaryFollowTag("游戏", const []), "全部");
    });
  });

  group("整理", () {
    var now = DateTime(2026, 12, 12);

    test("列出多少天以上没看的；没看过的从关注那天算；很久没看的在前", () {
      var list = [
        fakeFollow("twitch", "a", addTime: DateTime(2026, 1, 1)),
        fakeFollow("twitch", "b", addTime: DateTime(2026, 11, 1)),
        fakeFollow("twitch", "c", addTime: DateTime(2025, 1, 1)),
        fakeFollow("twitch", "d", addTime: DateTime(2025, 1, 1)),
      ];
      var watched = {
        "twitch_a": DateTime(2026, 9, 1),
        "twitch_c": DateTime(2026, 12, 1),
      };
      var stale = staleFollows(list,
          days: 30,
          now: now,
          lastWatched: (e) => watched[e.id],
          watchSeconds: (e) => e.roomId == "a" ? 3600 : 0);
      expect(rooms(stale.map((e) => e.follow)), ["d", "a", "b"]);
      expect(stale[0].lastWatched, isNull);
      expect(stale[0].since, DateTime(2025, 1, 1));
      expect(stale[1].days, now.difference(DateTime(2026, 9, 1)).inDays);
      expect(stale[1].watchSeconds, 3600);
      expect(
          rooms(staleFollows(list,
              days: 90,
              now: now,
              lastWatched: (e) => watched[e.id]).map((e) => e.follow)),
          ["d", "a"]);
      expect(
          staleFollows(list,
              days: 180, now: now, lastWatched: (e) => watched[e.id]),
          hasLength(1));
    });

    test("最后一次看的时间取观看记录和观看时长里晚的", () {
      expect(laterOf(null, null), isNull);
      expect(laterOf(DateTime(2026), null), DateTime(2026));
      expect(laterOf(DateTime(2026), DateTime(2025)), DateTime(2026));
      expect(laterOf(DateTime(2025), DateTime(2026)), DateTime(2026));
    });
  });

  group("迁移", () {
    test("新的关注沿用加关注时间、开播提醒、标签；标签成员换成新的，位置不变", () {
      var old =
          fakeFollow("douyu", "1", tag: "游戏", addTime: DateTime(2024, 5, 1))
            ..notify = true;
      var target = fakeFollow("twitch", "NewRoom", name: "新名字");
      var tags = [
        tag("t1", "朋友", ["x", "douyu_1", "y"]),
        tag("t2", "游戏", ["douyu_1"]),
        tag("t3", "音乐", ["z"]),
      ];
      var plan = planMigration(old, target, tags: tags);
      expect(plan.follow.id, "twitch_newroom");
      expect(plan.follow.roomId, "newroom");
      expect(plan.follow.userName, "新名字");
      expect(plan.follow.addTime, DateTime(2024, 5, 1));
      expect(plan.follow.notify, isTrue);
      expect(plan.follow.tag, "游戏");
      expect(plan.tags.map((e) => e.id), ["t1", "t2"]);
      expect(plan.tags[0].userId, ["x", "twitch_newroom", "y"]);
      expect(tags[0].userId, ["x", "douyu_1", "y"], reason: "传进来的标签不改");
      expect(migrationTargetId(target), "twitch_newroom");
    });

    test("已经关注了新的直播间：合在一起，加关注时间取早的，标签里不重复", () {
      var old = fakeFollow("douyu", "1", addTime: DateTime(2025));
      var existing =
          fakeFollow("twitch", "n", tag: "音乐", addTime: DateTime(2023))
            ..notify = true;
      var plan = planMigration(old, fakeFollow("twitch", "n"),
          existing: existing,
          tags: [
            tag("t1", "朋友", ["twitch_n", "douyu_1"]),
          ]);
      expect(plan.follow.addTime, DateTime(2023));
      expect(plan.follow.tag, "音乐");
      expect(plan.follow.notify, isTrue);
      expect(plan.tags.single.userId, ["twitch_n"]);
    });
  });

  group("关注页", () {
    var env = FollowTestEnv();
    late FollowMetaService meta;
    late FollowUserController controller;
    late int now;

    setUp(() async {
      await env.setUp();
      now = 1800000000000;
      meta = Get.put(FollowMetaService(clock: () => now));
      await meta.init();
    });

    tearDown(() => env.tearDown());

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    /// a、b、c、d 四个关注（按这个顺序关注的），两个标签（按标签的顺序返回）
    Future<(FollowUserTag, FollowUserTag)> prepare() async {
      var db = DBService.instance;
      for (var r in ["a", "b", "c", "d"]) {
        await db.addFollow(fakeFollow("twitch", r,
            addTime: DateTime(2026, 1, r.codeUnitAt(0) - 96)));
      }
      await db.addFollowTag("朋友");
      await db.addFollowTag("游戏");
      await env.service.loadData(updateStatus: false);
      controller = Get.put(FollowUserController());
      controller.updateTagList();
      controller.filterData();
      var tags = controller.userTagList;
      return (tags[0], tags[1]);
    }

    FollowUser item(String room) =>
        FollowService.instance.followList.firstWhere((e) => e.roomId == room);

    test("置顶的在前，只看特别关注，按备注搜索；改了马上重排", () async {
      await prepare();
      expect(rooms(controller.list), ["a", "b", "c", "d"]);
      await controller.togglePinned(item("c"));
      await settle();
      expect(rooms(controller.list), ["c", "a", "b", "d"]);
      await controller.toggleSpecial(item("d"));
      controller.setSpecialOnly(true);
      expect(rooms(controller.list), ["d"]);
      expect(controller.showSpecialChip, isTrue);
      controller.setSpecialOnly(false);
      await controller.setRemark(item("b"), "小乙");
      controller.searching.value = true;
      controller.keyword.value = "小乙";
      controller.filterData();
      expect(rooms(controller.list), ["b"]);
    });

    test("设置几个标签：两个标签里都有它，单个标签字段存一个；全去掉时是“全部”", () async {
      var (t1, t2) = await prepare();
      controller.setItemTags(item("a"), {t1.id, t2.id});
      await settle();
      expect(item("a").tag, t1.tag);
      expect(DBService.instance.followBox.get("twitch_a")!.tag, t1.tag);
      var tags = DBService.instance.getFollowTagList();
      expect(tags.where((t) => t.userId.contains("twitch_a")), hasLength(2));
      expect(controller.tagsOf(item("a")).map((e) => e.id), [t1.id, t2.id]);
      // 去掉单个标签字段存的那个：换成剩下的
      controller.setItemTags(item("a"), {t2.id});
      expect(item("a").tag, t2.tag);
      controller.setItemTags(item("a"), {});
      expect(item("a").tag, "全部");
      expect(DBService.instance.getFollowTagList().expand((t) => t.userId),
          isEmpty);
    });

    test("取消关注：从它所在的每个标签里删掉，备注等也清掉", () async {
      var (t1, t2) = await prepare();
      controller.setItemTags(item("a"), {t1.id, t2.id});
      await controller.setRemark(item("a"), "甲");
      await controller.removeMany([item("a"), item("b")], localOnly: true);
      await settle();
      expect(rooms(FollowService.instance.followList), ["c", "d"]);
      expect(DBService.instance.getFollowTagList().expand((t) => t.userId),
          isEmpty);
      expect(meta.remarkOf("twitch_a"), isNull);
      expect(meta.of("twitch_a")!.remarkAt, greaterThan(0));
    });

    test("删除标签：单个标签字段存它的换成下一个；改名只改存它的", () async {
      var (t1, t2) = await prepare();
      var first = t1.tag;
      controller.setItemTags(item("a"), {t1.id, t2.id});
      controller.setItemTags(item("b"), {t1.id});
      controller.setItemTags(item("c"), {t2.id});
      controller.updateTagName(
          controller.userTagList.firstWhere((t) => t.id == t2.id), "改名");
      expect(item("c").tag, "改名");
      expect(item("a").tag, first);
      await controller
          .removeTag(controller.userTagList.firstWhere((t) => t.id == t1.id));
      expect(DBService.instance.followBox.get("twitch_a")!.tag, "改名");
      expect(DBService.instance.followBox.get("twitch_b")!.tag, "全部");
      expect(DBService.instance.getFollowTagList().map((t) => t.tag), ["改名"]);
    });

    test("标签调整过顺序以后再改：写回存着它的键，不多出一份", () async {
      var (t1, t2) = await prepare();
      var db = DBService.instance;
      await db.updateFollowTagOrder([t2, t1]);
      t2.userId.add("twitch_a");
      await db.updateFollowTag(t2);
      expect(db.tagBox.length, 2);
      expect(db.getFollowTagList().map((t) => t.id), [t2.id, t1.id]);
      expect(db.getFollowTagList().first.userId, ["twitch_a"]);
      await db.deleteFollowTag(t2.id);
      expect(db.getFollowTagList().map((t) => t.id), [t1.id]);
    });

    test("手动排序：先整个编号，之后挪到两个之间取中间；只在置顶的那一块里挪", () async {
      await prepare();
      controller.view.setSortMode(FollowViewSettings.sortManual);
      var list = controller.manualOrderList();
      expect(rooms(list), ["a", "b", "c", "d"]);
      await controller.moveManual(list, 3, 0);
      expect(rooms(controller.manualOrderList()), ["d", "a", "b", "c"]);
      expect(meta.orderOf("twitch_d"), 1);
      list = controller.manualOrderList();
      await controller.moveManual(list, 0, 2);
      expect(rooms(controller.manualOrderList()), ["a", "b", "d", "c"]);
      expect(meta.orderOf("twitch_d"), 3.5);
      // 置顶的 c 在最前；没置顶的挪不到它前面
      await meta.setPinned("twitch_c", true);
      list = controller.manualOrderList();
      expect(rooms(list), ["c", "a", "b", "d"]);
      await controller.moveManual(list, 3, 0);
      expect(rooms(controller.manualOrderList()), ["c", "d", "a", "b"]);
      controller.filterData();
      expect(rooms(controller.list), ["c", "d", "a", "b"]);
    });

    test("迁移：新的换掉旧的，标签、备注、置顶、特别关注、开播提醒、关注时间都在", () async {
      var (t1, t2) = await prepare();
      var old = item("b")..notify = true;
      controller.setItemTags(old, {t1.id, t2.id});
      await controller.setRemark(old, "乙");
      await controller.togglePinned(old);
      await controller.toggleSpecial(old);
      var target = fakeFollow("kick", "NEW", name: "新平台的乙");
      var added = await controller.migrate(old, target);
      await settle();
      expect(added.id, "kick_new");
      var db = DBService.instance;
      expect(db.getFollowExist("twitch_b"), isFalse);
      var saved = db.followBox.get("kick_new")!;
      expect(saved.userName, "新平台的乙");
      expect(saved.addTime, DateTime(2026, 1, 2));
      expect(saved.notify, isTrue);
      expect(saved.tag, t1.tag);
      for (var t in db.getFollowTagList()) {
        expect(t.userId, ["kick_new"], reason: t.tag);
      }
      expect(meta.remarkOf("kick_new"), "乙");
      expect(meta.isPinned("kick_new"), isTrue);
      expect(meta.isSpecial("kick_new"), isTrue);
      expect(meta.of("twitch_b")!.isBlank, isTrue);
      expect(rooms(FollowService.instance.followList),
          containsAll(["a", "c", "d", "new"]));
      expect(rooms(controller.list).first, "new");
    });
  });
}
