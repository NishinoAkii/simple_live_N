import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_data.dart';
import 'package:simple_live_app/services/follow_meta/follow_meta_service.dart';

/// 给关注写备注：弹出 [FollowRemarkDialog]，确定后保存
Future<void> editFollowRemark(FollowUser item) async {
  var meta = FollowMetaService.maybe;
  if (meta == null) {
    return;
  }
  var text = await Get.dialog<String>(FollowRemarkDialog(
    name: item.userName,
    initial: meta.remarkOf(item.id) ?? "",
  ));
  if (text != null) {
    await meta.setRemark(item.id, text);
  }
}

/// 关注的备注：写一个显示用的名字，原名小字显示在后面。返回写的备注，
/// 清除时返回空字符串，取消时返回 null
class FollowRemarkDialog extends StatefulWidget {
  /// 原名
  final String name;
  final String initial;
  const FollowRemarkDialog({required this.name, this.initial = "", super.key});

  @override
  State<FollowRemarkDialog> createState() => _FollowRemarkDialogState();
}

class _FollowRemarkDialogState extends State<FollowRemarkDialog> {
  late final TextEditingController _text =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() => Get.back(result: _text.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text("设置备注".t),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "原名：{name}".tf({"name": widget.name}),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: Colors.grey),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            autofocus: true,
            maxLength: FollowMeta.maxRemark,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _done(),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              isDense: true,
              hintText: "备注名".t,
            ),
          ),
        ],
      ),
      actions: [
        if (widget.initial.isNotEmpty)
          TextButton(
            onPressed: () => Get.back(result: ""),
            child: Text("清除备注".t),
          ),
        TextButton(
          onPressed: () => Get.back(),
          child: Text("取消".t),
        ),
        TextButton(
          onPressed: _done,
          child: Text("确定".t),
        ),
      ],
    );
  }
}
