import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/follow_user/follow_dialogs.dart';
import 'package:simple_live_app/modules/follow_user/follow_manage.dart';
import 'package:simple_live_app/modules/follow_user/follow_user_controller.dart';
import 'package:simple_live_app/modules/mine/watch_time/watch_time_page.dart'
    show WatchTimeFormat;
import 'package:simple_live_app/services/account_follow_service.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/watch_time/watch_time_service.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/site_logo.dart';

/// 整理关注：列出 30、90、180 天以上没看的关注（最后一次看的时间取观看记录和观看时长里
/// 晚的那个，没看过的从关注那天算），选几个一起取消关注。取消和一个个取消一样，
/// 跟着同步，打开了“同步到账号”的平台同时在账号上取关
class FollowTidyPage extends StatefulWidget {
  const FollowTidyPage({
    this.follows,
    this.onUnfollow,
    this.now,
    super.key,
  });

  /// 全部关注；为 null 时用关注列表里的
  final List<FollowUser> Function()? follows;

  /// 取消关注选中的；为 null 时交给关注页
  final Future<void> Function(List<FollowUser> items, bool localOnly)?
      onUnfollow;

  /// 测试用：当前时间
  final DateTime Function()? now;

  @override
  State<FollowTidyPage> createState() => _FollowTidyPageState();
}

class _FollowTidyPageState extends State<FollowTidyPage> {
  int _days = 90;
  final Set<String> _selected = {};
  bool _busy = false;

  List<FollowUser> _follows() =>
      widget.follows?.call() ?? FollowService.instance.followList.toList();

  static DateTime? _lastWatched(FollowUser item) {
    DateTime? history;
    try {
      history = DBService.instance.getHistory(item.id)?.updateTime;
    } catch (_) {}
    var end = WatchTimeService.maybeInstance?.room(item.id)?.lastEnd ?? 0;
    var watched =
        end > 0 ? DateTime.fromMillisecondsSinceEpoch(end * 1000) : null;
    return laterOf(history, watched);
  }

  static int _watchSeconds(FollowUser item) =>
      WatchTimeService.maybeInstance?.room(item.id)?.total ?? 0;

  List<StaleFollow> _items() => staleFollows(
        _follows(),
        days: _days,
        now: widget.now?.call() ?? DateTime.now(),
        lastWatched: _lastWatched,
        watchSeconds: _watchSeconds,
      );

  Future<void> _unfollow(List<StaleFollow> items) async {
    var chosen = [
      for (var e in items)
        if (_selected.contains(e.follow.id)) e.follow,
    ];
    if (chosen.isEmpty || _busy) {
      return;
    }
    var localOnly = await Get.dialog<bool>(FollowUnfollowManyDialog(
      count: chosen.length,
      writeBack: chosen.any((e) => AccountFollowService.writesBack(e.siteId)),
    ));
    if (localOnly == null) {
      return;
    }
    setState(() => _busy = true);
    try {
      var unfollow = widget.onUnfollow ??
          (items, localOnly) => Get.find<FollowUserController>()
              .removeMany(items, localOnly: localOnly);
      await unfollow(chosen, localOnly);
      SmartDialog.showToast("已取消关注 {count} 个主播".tf({"count": chosen.length}));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _selected.clear();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    var items = _items();
    var ids = {for (var e in items) e.follow.id};
    _selected.retainAll(ids);
    var allSelected = items.isNotEmpty && _selected.length == items.length;
    var header = [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (var days in followTidyDays)
              ChoiceChip(
                label: Text("{days} 天以上没看".tf({"days": days})),
                selected: _days == days,
                onSelected: (_) => setState(() => _days = days),
              ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 0),
        child: Row(
          children: [
            Expanded(
              child: Text(
                "{count} 个关注".tf({"count": items.length}),
                style: const TextStyle(fontSize: 13, color: Colors.grey),
              ),
            ),
            TextButton(
              onPressed: items.isEmpty
                  ? null
                  : () => setState(() {
                        if (allSelected) {
                          _selected.clear();
                        } else {
                          _selected.addAll(ids);
                        }
                      }),
              child: Text(allSelected ? "全不选".t : "全选".t),
            ),
          ],
        ),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text("整理关注".t)),
      // 天数和全选跟着列表滚动，小窗里也放得下
      body: ListView.builder(
        itemCount: header.length + (items.isEmpty ? 1 : items.length),
        itemBuilder: (_, i) {
          if (i < header.length) {
            return header[i];
          }
          if (items.isEmpty) {
            return Padding(
              padding: AppStyle.edgeInsetsA24,
              child: Text(
                "没有这么久没看的关注".t,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
            );
          }
          var entry = items[i - header.length];
          return FollowTidyRow(
            entry: entry,
            selected: _selected.contains(entry.follow.id),
            onChanged: (value) => setState(() {
              if (value) {
                _selected.add(entry.follow.id);
              } else {
                _selected.remove(entry.follow.id);
              }
            }),
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: FilledButton.icon(
            onPressed:
                _selected.isEmpty || _busy ? null : () => _unfollow(items),
            icon: const Icon(Icons.person_remove_outlined),
            label: Text(
              "取消关注（{count}）".tf({"count": _selected.length}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}

/// 整理页的一行：勾选框、头像、名字（有备注时是备注）、平台、多久没看、看了多久
class FollowTidyRow extends StatelessWidget {
  final StaleFollow entry;
  final bool selected;
  final ValueChanged<bool> onChanged;
  const FollowTidyRow({
    required this.entry,
    required this.selected,
    required this.onChanged,
    super.key,
  });

  /// 第二行：平台、多久没看（没看过时写关注了多久）、看了多久
  static String detail(StaleFollow e) {
    var site = Sites.allSites[e.follow.siteId];
    return [
      site?.name ?? Sites.missingSiteText(e.follow.siteId),
      e.lastWatched == null
          ? "关注了 {days} 天，没看过".tf({"days": e.days})
          : "{days} 天没看".tf({"days": e.days}),
      if (e.watchSeconds > 0)
        "共看了 {time}".tf({"time": WatchTimeFormat.duration(e.watchSeconds)}),
    ].join(" · ");
  }

  @override
  Widget build(BuildContext context) {
    var item = entry.follow;
    return CheckboxListTile(
      value: selected,
      onChanged: (value) => onChanged(value ?? false),
      controlAffinity: ListTileControlAffinity.leading,
      secondary: Stack(
        clipBehavior: Clip.none,
        children: [
          NetImage(item.face, width: 40, height: 40, borderRadius: 20),
          Positioned(
            right: -2,
            bottom: -2,
            child: SiteLogo(Sites.allSites[item.siteId], width: 16),
          ),
        ],
      ),
      title: Text(
        followShownName(item),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        detail(entry),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: Colors.grey),
      ),
    );
  }
}
