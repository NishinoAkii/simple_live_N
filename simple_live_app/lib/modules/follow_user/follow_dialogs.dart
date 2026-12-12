import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';

/// 设置标签：可以选几个。返回选中的标签 id，取消时返回 null
class FollowTagsDialog extends StatefulWidget {
  final List<FollowUserTag> tags;
  final Set<String> selected;
  const FollowTagsDialog({
    required this.tags,
    required this.selected,
    super.key,
  });

  @override
  State<FollowTagsDialog> createState() => _FollowTagsDialogState();
}

class _FollowTagsDialogState extends State<FollowTagsDialog> {
  late final Set<String> _selected = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text("设置标签".t),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: double.maxFinite,
        child: widget.tags.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text("还没有标签，可以在“标签管理”里添加".t),
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  for (var tag in widget.tags)
                    CheckboxListTile(
                      value: _selected.contains(tag.id),
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        tag.tag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onChanged: (value) => setState(() {
                        if (value == true) {
                          _selected.add(tag.id);
                        } else {
                          _selected.remove(tag.id);
                        }
                      }),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Get.back(),
          child: Text("取消".t),
        ),
        TextButton(
          onPressed: () => Get.back(result: _selected),
          child: Text("确定".t),
        ),
      ],
    );
  }
}

/// 整理：选中的几个一起取消关注前确认。[writeBack] 为 true（选中的有打开了
/// “同步到账号”的平台）时可以选“仅在 App 里取消”。返回 null 表示不取消，
/// 否则返回是否仅在 App 里取消
class FollowUnfollowManyDialog extends StatefulWidget {
  final int count;
  final bool writeBack;
  const FollowUnfollowManyDialog({
    required this.count,
    this.writeBack = false,
    super.key,
  });

  @override
  State<FollowUnfollowManyDialog> createState() =>
      _FollowUnfollowManyDialogState();
}

class _FollowUnfollowManyDialogState extends State<FollowUnfollowManyDialog> {
  bool _localOnly = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text("取消关注".t),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("确定要取消关注选中的 {count} 个主播吗？".tf({"count": widget.count})),
          if (widget.writeBack) ...[
            const SizedBox(height: 8),
            Text(
              _localOnly
                  ? "只在 App 里取消，各平台账号不变。".t
                  : "打开了“同步到账号”的平台，会同时在账号上取消关注。".t,
              style: const TextStyle(fontSize: 13, color: Colors.grey),
            ),
            CheckboxListTile(
              value: _localOnly,
              onChanged: (v) => setState(() => _localOnly = v ?? false),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
              title: Text("仅在 App 里取消".t),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Get.back(),
          child: Text("取消".t),
        ),
        TextButton(
          onPressed: () => Get.back(result: _localOnly),
          child: Text("确定".t),
        ),
      ],
    );
  }
}

/// 迁移到其他平台前确认：用 [siteName] 的 [toName] 换掉 [fromName]
class FollowMigrateConfirmDialog extends StatelessWidget {
  final String fromName;
  final String toName;
  final String siteName;
  const FollowMigrateConfirmDialog({
    required this.fromName,
    required this.toName,
    required this.siteName,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text("迁移到其他平台".t),
      scrollable: true,
      content: Text(
        "用{site}的“{to}”换掉“{from}”？备注、标签、开播提醒、置顶和特别关注都保留。".tf({
          "site": siteName,
          "to": toName,
          "from": fromName,
        }),
      ),
      actions: [
        TextButton(
          onPressed: () => Get.back(result: false),
          child: Text("取消".t),
        ),
        TextButton(
          onPressed: () => Get.back(result: true),
          child: Text("迁移".t),
        ),
      ],
    );
  }
}
