import 'package:flutter/material.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/follow_user/follow_user_controller.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_service.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/site_logo.dart';

/// 手动排序：拖动调整关注页“手动”排序的顺序。置顶的排在最前，只在置顶的或者
/// 没置顶的那一块里挪（见 [FollowUserController.moveManual]），挪完马上保存
class FollowOrderPage extends StatefulWidget {
  final FollowUserController controller;
  const FollowOrderPage({required this.controller, super.key});

  @override
  State<FollowOrderPage> createState() => _FollowOrderPageState();
}

class _FollowOrderPageState extends State<FollowOrderPage> {
  late List<FollowUser> _list = widget.controller.manualOrderList();

  Future<void> _move(int from, int to) async {
    var before = _list;
    // 先在界面上挪过去，保存以后按存下的顺序再排一次
    setState(() {
      _list = [...before];
      var pinned = _pinnedCount(before);
      var start = from < pinned ? 0 : pinned;
      var end = from < pinned ? pinned : before.length;
      var target = to < start ? start : (to >= end ? end - 1 : to);
      _list.insert(target, _list.removeAt(from));
    });
    await widget.controller.moveManual(before, from, to);
    if (mounted) {
      setState(() => _list = widget.controller.manualOrderList());
    }
  }

  static int _pinnedCount(List<FollowUser> list) {
    var meta = FollowMetaService.maybe;
    return meta == null ? 0 : list.where((e) => meta.isPinned(e.id)).length;
  }

  @override
  Widget build(BuildContext context) {
    var meta = FollowMetaService.maybe;
    return Scaffold(
      appBar: AppBar(title: Text("调整顺序".t)),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              "拖动调整关注页“手动”排序的顺序，置顶的排在最前".t,
              style: const TextStyle(fontSize: 13, color: Colors.grey),
            ),
          ),
          Expanded(
            child: ReorderableListView.builder(
              itemCount: _list.length,
              onReorderItem: _move,
              itemBuilder: (context, i) {
                var item = _list[i];
                var site = Sites.allSites[item.siteId];
                var pinned = meta?.isPinned(item.id) ?? false;
                return ListTile(
                  key: ValueKey(item.id),
                  leading: NetImage(
                    item.face,
                    width: 36,
                    height: 36,
                    borderRadius: 18,
                  ),
                  title: Text(
                    followShownName(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Row(
                    children: [
                      SiteLogo(site, width: 14),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          site?.name ?? Sites.missingSiteText(item.siteId),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                          ),
                        ),
                      ),
                      if (pinned) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.push_pin,
                          size: 14,
                          color: Theme.of(context).colorScheme.primary,
                          semanticLabel: "置顶".t,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
