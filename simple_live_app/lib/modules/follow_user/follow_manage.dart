import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/services/account_follow/account_follow_models.dart'
    show normalizeFollowRoomId;

/// 整理关注和迁移到其他平台。只处理数据，不碰界面和存储

/// 整理时可以选的天数
const followTidyDays = [30, 90, 180];

/// 整理：很久没看的一个关注
class StaleFollow {
  final FollowUser follow;

  /// 最后一次看的时间；没看过时为 null
  final DateTime? lastWatched;

  /// 从什么时候起没看（最后一次看的时间，没看过时是关注的时间）
  final DateTime since;

  /// 多少天没看
  final int days;

  /// 一共看了多少秒（观看时长）
  final int watchSeconds;

  const StaleFollow(
    this.follow, {
    required this.lastWatched,
    required this.since,
    required this.days,
    this.watchSeconds = 0,
  });
}

/// 列出 [days] 天以上没看的关注。最后一次看的时间由 [lastWatched] 给出（观看记录和
/// 观看时长里晚的那个），没看过的从关注那天算。很久没看的在前
List<StaleFollow> staleFollows(
  Iterable<FollowUser> follows, {
  required int days,
  required DateTime now,
  DateTime? Function(FollowUser item)? lastWatched,
  int Function(FollowUser item)? watchSeconds,
}) {
  var result = <StaleFollow>[];
  for (var e in follows) {
    var last = lastWatched?.call(e);
    var since = last ?? e.addTime;
    var idle = now.difference(since).inDays;
    if (idle < days) {
      continue;
    }
    result.add(StaleFollow(
      e,
      lastWatched: last,
      since: since,
      days: idle,
      watchSeconds: watchSeconds?.call(e) ?? 0,
    ));
  }
  result.sort((a, b) {
    var r = a.since.compareTo(b.since);
    return r != 0 ? r : a.follow.id.compareTo(b.follow.id);
  });
  return result;
}

/// 两个时间里晚的那个，都没有时为 null
DateTime? laterOf(DateTime? a, DateTime? b) {
  if (a == null || b == null) {
    return a ?? b;
  }
  return a.isAfter(b) ? a : b;
}

/// 迁移的结果：新的关注，和改了成员的标签
typedef FollowMigration = ({FollowUser follow, List<FollowUserTag> tags});

/// 迁移后新关注的 id（房间号按各平台的写法统一）
String migrationTargetId(FollowUser target) =>
    "${target.siteId}_${normalizeFollowRoomId(target.siteId, target.roomId)}";

/// 迁移到其他平台：[target] 是新的直播间（平台、房间号、名字、头像）。
///
/// 新的关注沿用 [old] 的加关注时间（已经关注了新的直播间时，即 [existing]，取早的）、
/// 开播提醒（有一边开着就开）和单个标签字段（[old] 没有标签时用 [existing] 的）；
/// 标签成员里 [old] 的 id 换成新的，位置不变，已经在里面的不重复
FollowMigration planMigration(
  FollowUser old,
  FollowUser target, {
  FollowUser? existing,
  required List<FollowUserTag> tags,
}) {
  var siteId = target.siteId;
  var roomId = normalizeFollowRoomId(siteId, target.roomId);
  var id = migrationTargetId(target);
  var changed = <FollowUserTag>[];
  for (var t in tags) {
    if (!t.userId.contains(old.id)) {
      continue;
    }
    var ids = <String>[];
    for (var e in t.userId) {
      var value = e == old.id ? id : e;
      if (!ids.contains(value)) {
        ids.add(value);
      }
    }
    changed.add(t.copyWith(userId: ids));
  }
  var addTime = existing != null && existing.addTime.isBefore(old.addTime)
      ? existing.addTime
      : old.addTime;
  var follow = FollowUser(
    id: id,
    roomId: roomId,
    siteId: siteId,
    userName: target.userName,
    face: target.face,
    addTime: addTime,
    tag: old.tag != "全部" ? old.tag : (existing?.tag ?? "全部"),
    notify: old.notify || (existing?.notify ?? false),
  );
  return (follow: follow, tags: changed);
}
