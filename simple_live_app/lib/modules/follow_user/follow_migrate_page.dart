import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/follow_user/follow_dialogs.dart';
import 'package:simple_live_app/modules/follow_user/follow_user_controller.dart';
import 'package:simple_live_app/modules/mine/parse/parse_controller.dart';
import 'package:simple_live_app/modules/search/search_merge.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/site_logo.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 迁移时找新直播间：搜索、解析链接、读直播间信息。测试里换成假的
class FollowMigrateSource {
  const FollowMigrateSource();

  /// 在 [site] 上搜 [keyword]：直播间和主播一起搜，按房间号合并。
  /// 两种都搜不了时抛出第一个错误
  Future<List<SearchEntry>> search(Site site, String keyword) async {
    var liveSite = site.liveSite;
    if (liveSite case LiveSearchAllSite all) {
      var r = await all.searchAll(keyword);
      return mergeSearchEntries(
        keyword: keyword,
        rooms: r.rooms,
        anchors: r.anchors,
      );
    }
    var rooms = <LiveRoomItem>[];
    var anchors = <LiveAnchorItem>[];
    var errors = <Object>[];
    Future<void> run(Future<void> Function() action) async {
      try {
        await action();
      } catch (e) {
        errors.add(e);
      }
    }

    await Future.wait([
      run(() async => rooms = (await liveSite.searchRooms(keyword)).items),
      if (site.hasSearchAnchors)
        run(() async =>
            anchors = (await liveSite.searchAnchors(keyword)).items),
    ]);
    if (errors.length == (site.hasSearchAnchors ? 2 : 1)) {
      throw errors.first;
    }
    return mergeSearchEntries(keyword: keyword, rooms: rooms, anchors: anchors);
  }

  /// 解析粘贴的链接（和“链接解析”页一样），返回平台和房间号；认不出时返回 null。
  /// YouTube 查不到频道时抛出 [ParseLinkError]
  Future<(Site, String)?> parse(String text) async {
    var result = await ParseController().parse(text.trim());
    if (result.length < 2 || result.first is! String || result.first == "") {
      return null;
    }
    return (result[1] as Site, result.first as String);
  }

  /// 读直播间信息，拿到平台认的房间号、名字和头像；读不到时用搜索结果里的
  Future<FollowUser> resolve(
    Site site,
    String roomId, {
    String name = "",
    String face = "",
  }) async {
    var id = roomId;
    var userName = name;
    var avatar = face;
    try {
      var detail = await site.liveSite.getRoomDetail(roomId: roomId);
      if (detail.roomId.isNotEmpty) id = detail.roomId;
      if (detail.userName.isNotEmpty) userName = detail.userName;
      if (detail.userAvatar.isNotEmpty) avatar = detail.userAvatar;
    } catch (e) {
      Log.logPrint(e);
      if (name.isEmpty) {
        rethrow;
      }
    }
    return FollowUser(
      id: "${site.id}_$id",
      roomId: id,
      siteId: site.id,
      userName: userName,
      face: avatar,
      addTime: DateTime.now(),
    );
  }
}

/// 迁移到其他平台：主播换了平台时，从搜索结果（默认搜这个主播的名字）或者粘贴的链接里
/// 选新的直播间，换掉这个关注。备注、标签、开播提醒、置顶、特别关注和加关注的时间都保留
class FollowMigratePage extends StatefulWidget {
  final FollowUser item;
  final FollowMigrateSource source;

  /// 迁移；为 null 时交给关注页
  final Future<FollowUser> Function(FollowUser item, FollowUser target)?
      onMigrate;
  const FollowMigratePage({
    required this.item,
    this.source = const FollowMigrateSource(),
    this.onMigrate,
    super.key,
  });

  @override
  State<FollowMigratePage> createState() => _FollowMigratePageState();
}

class _FollowMigratePageState extends State<FollowMigratePage> {
  late final List<Site> _sites = Sites.supportSites;
  late Site? _site =
      _sites.firstWhereOrNull((e) => e.id != widget.item.siteId) ??
          _sites.firstOrNull;
  late final TextEditingController _keyword =
      TextEditingController(text: widget.item.userName);
  final TextEditingController _link = TextEditingController();
  List<SearchEntry>? _results;
  String? _error;
  bool _searching = false;
  bool _busy = false;

  @override
  void dispose() {
    _keyword.dispose();
    _link.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    var site = _site;
    var keyword = _keyword.text.trim();
    if (site == null || _searching) {
      return;
    }
    if (keyword.isEmpty) {
      SmartDialog.showToast("请输入关键词".t);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      var results = await widget.source.search(site, keyword);
      if (mounted) setState(() => _results = results);
    } catch (e) {
      Log.logPrint(e);
      if (mounted) {
        setState(() {
          _results = null;
          _error = "搜索失败：{e}".tf({"e": e is CoreError ? e.message : e});
        });
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _useLink() async {
    var text = _link.text.trim();
    if (text.isEmpty) {
      SmartDialog.showToast("请先输入链接".t);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    (Site, String)? parsed;
    try {
      parsed = await widget.source.parse(text);
    } on ParseLinkError catch (e) {
      SmartDialog.showToast(e.message);
      return;
    }
    if (parsed == null) {
      SmartDialog.showToast("认不出这个链接".t);
      return;
    }
    await _pick(parsed.$1, parsed.$2);
  }

  Future<void> _pick(Site site, String roomId,
      {String name = "", String face = ""}) async {
    if (_busy) {
      return;
    }
    // 读直播间信息、迁移时显示进度条；确认时不显示
    setState(() => _busy = true);
    FollowUser target;
    try {
      target =
          await widget.source.resolve(site, roomId, name: name, face: face);
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast(
          "迁移失败：{e}".tf({"e": e is CoreError ? e.message : e}));
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (target.id == widget.item.id) {
      SmartDialog.showToast("这就是正在关注的直播间".t);
      return;
    }
    var ok = await Get.dialog<bool>(FollowMigrateConfirmDialog(
      fromName: followShownName(widget.item),
      toName: target.userName.isEmpty ? target.roomId : target.userName,
      siteName: site.name,
    ));
    if (ok != true || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      var migrate =
          widget.onMigrate ?? Get.find<FollowUserController>().migrate;
      await migrate(widget.item, target);
      Get.back();
      SmartDialog.showToast("已迁移到{site}".tf({"site": site.name}));
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast(
          "迁移失败：{e}".tf({"e": e is CoreError ? e.message : e}));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(
          text,
          style: const TextStyle(fontSize: 13, color: Colors.grey),
        ),
      );

  @override
  Widget build(BuildContext context) {
    var item = widget.item;
    var from = Sites.allSites[item.siteId];
    var results = _results;
    return Scaffold(
      appBar: AppBar(title: Text("迁移到其他平台".t)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ListTile(
            leading:
                NetImage(item.face, width: 40, height: 40, borderRadius: 20),
            title: Text(
              followShownName(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Row(
              children: [
                SiteLogo(from, width: 14),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    from?.name ?? Sites.missingSiteText(item.siteId),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          const Divider(height: 1),
          _label("在新平台搜索".t),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (var site in _sites)
                  ChoiceChip(
                    avatar: SiteLogo(site, width: 16),
                    label: Text(site.name),
                    selected: _site?.id == site.id,
                    onSelected: (_) => setState(() {
                      _site = site;
                      _results = null;
                      _error = null;
                    }),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _keyword,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      isDense: true,
                      border: const OutlineInputBorder(),
                      hintText: "主播名字".t,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: "搜索".t,
                  onPressed: _searching ? null : _search,
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ),
          if (_searching)
            const Padding(
              padding: AppStyle.edgeInsetsA24,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Padding(
              padding: AppStyle.edgeInsetsA12,
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            )
          else if (results != null && results.isEmpty)
            Padding(
              padding: AppStyle.edgeInsetsA12,
              child: Text(
                "没有搜到".t,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
            )
          else if (results != null)
            for (var entry in results)
              ListTile(
                key: ValueKey("migrate:${entry.roomId}"),
                enabled: !_busy,
                leading: NetImage(
                  entry.avatar,
                  width: 40,
                  height: 40,
                  borderRadius: 20,
                ),
                title: Text(
                  entry.userName.isEmpty ? entry.roomId : entry.userName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  [
                    "房间号 {roomId}".tf({"roomId": entry.roomId}),
                    entry.live ? "直播中".t : "未开播".t,
                  ].join(" · "),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _pick(
                  _site!,
                  entry.roomId,
                  name: entry.userName,
                  face: entry.avatar,
                ),
              ),
          const Divider(height: 24),
          _label("或者粘贴新直播间的链接".t),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _link,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _useLink(),
                    decoration: InputDecoration(
                      isDense: true,
                      border: const OutlineInputBorder(),
                      hintText: "直播间链接".t,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                TextButton(
                  onPressed: _busy ? null : _useLink,
                  child: Text("使用链接".t),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
