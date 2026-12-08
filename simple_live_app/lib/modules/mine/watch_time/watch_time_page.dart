import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:simple_live_app/routes/app_navigation.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/watch_time/watch_time_data.dart';
import 'package:simple_live_app/services/watch_time/watch_time_service.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/site_logo.dart';

/// 观看时长的写法
class WatchTimeFormat {
  WatchTimeFormat._();

  /// 不到 1 分钟、45 分钟、3 小时、3 小时 5 分钟
  static String duration(int seconds) {
    var minutes = seconds ~/ 60;
    if (minutes < 1) {
      return "不到 1 分钟".t;
    }
    var hours = minutes ~/ 60;
    minutes %= 60;
    if (hours == 0) {
      return "{m} 分钟".tf({"m": minutes});
    }
    if (minutes == 0) {
      return "{h} 小时".tf({"h": hours});
    }
    return "{h} 小时 {m} 分钟".tf({"h": hours, "m": minutes});
  }
}

/// 一行要显示的内容：名字和头像优先用观看记录里的（较新）
class WatchTimeEntry {
  final WatchTimeRoom room;
  final String name;
  final String face;
  final Site? site;

  const WatchTimeEntry(this.room, this.name, this.face, this.site);

  static WatchTimeEntry of(WatchTimeRoom room) {
    var history = Get.isRegistered<DBService>()
        ? DBService.instance.getHistory(room.id)
        : null;
    var name = (history?.userName ?? "").isNotEmpty
        ? history!.userName
        : room.userName.isNotEmpty
            ? room.userName
            : room.roomId;
    var face = (history?.face ?? "").isNotEmpty ? history!.face : room.face;
    return WatchTimeEntry(room, name, face, Sites.allSites[room.siteId]);
  }
}

/// 观看时长：各直播间在本 App 里看直播的时间，按时长排成条形图。
/// 可以按本周、本月、今年或累计统计，可以只看前十名
class WatchTimePage extends StatefulWidget {
  const WatchTimePage({super.key});

  /// 默认只显示这么多个直播间
  static const int topCount = 10;

  /// 选时间范围的按钮（测试里找它用）
  static const Key periodKey = ValueKey("watchTimePeriod");

  @override
  State<WatchTimePage> createState() => _WatchTimePageState();
}

class _WatchTimePageState extends State<WatchTimePage> {
  bool showAll = LocalStorageService.instance
      .getValue(LocalStorageService.kWatchTimeShowAll, false);

  WatchPeriod period = WatchPeriod.parse(LocalStorageService.instance
      .getValue(LocalStorageService.kWatchTimePeriod, WatchPeriod.all.name));

  WatchTimeService? get _service => WatchTimeService.maybeInstance;

  void _setShowAll(bool value) {
    setState(() => showAll = value);
    LocalStorageService.instance
        .setValue(LocalStorageService.kWatchTimeShowAll, value);
  }

  void _setPeriod(WatchPeriod value) {
    setState(() => period = value);
    LocalStorageService.instance
        .setValue(LocalStorageService.kWatchTimePeriod, value.name);
  }

  Future<void> _clearAll() async {
    var service = _service;
    if (service == null) {
      return;
    }
    var ok = await Utils.showAlertDialog(
      "确定清空所有直播间的观看时长吗？同步后，其他设备上的也会清空。".t,
      title: "清空观看时长".t,
    );
    if (ok) {
      await service.remove("");
    }
  }

  Future<void> _remove(WatchTimeEntry entry) async {
    var ok = await Utils.showAlertDialog(
      "确定删除{name}的观看时长吗？同步后，其他设备上的也会删除。".tf({"name": entry.name}),
      title: "删除观看时长".t,
    );
    if (ok) {
      await _service?.remove(entry.room.id);
    }
  }

  void _open(WatchTimeEntry entry) {
    var site = entry.site;
    if (site == null) {
      SmartDialog.showToast("{siteName}，无法打开"
          .tf({"siteName": Sites.missingSiteText(entry.room.siteId)}));
      return;
    }
    AppNavigator.toLiveRoomDetail(site: site, roomId: entry.room.roomId);
  }

  @override
  Widget build(BuildContext context) {
    var service = _service;
    return Scaffold(
      appBar: AppBar(
        title: Text("观看时长".t),
        actions: [
          IconButton(
            tooltip: "清空观看时长".t,
            icon: const Icon(Remix.delete_bin_line),
            onPressed: service == null ? null : _clearAll,
          ),
        ],
      ),
      body: service == null
          ? _buildList(context, const [], 0)
          : Obx(() {
              // 正在看的直播间每 30 秒记一次，这里跟着更新
              service.version.value;
              var all = service.ranking();
              var from = period.start(DateTime.now());
              var rooms = from == 0 ? all : rankWatchTime(all, since: from);
              return _buildList(
                context,
                rooms.map(WatchTimeEntry.of).toList(),
                all.length,
                from: from,
              );
            }),
    );
  }

  /// 选本周、本月、今年、累计
  Widget _periodButton() => SegmentedButton<WatchPeriod>(
        key: WatchTimePage.periodKey,
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: WatchPeriod.week, label: Text("本周".t)),
          ButtonSegment(value: WatchPeriod.month, label: Text("本月".t)),
          ButtonSegment(value: WatchPeriod.year, label: Text("今年".t)),
          ButtonSegment(value: WatchPeriod.all, label: Text("累计".t)),
        ],
        selected: {period},
        onSelectionChanged: (value) => _setPeriod(value.first),
      );

  /// [entries] 是所选时间范围里的排名，[roomCount] 是累计有时长的直播间数，
  /// [from] 是所选时间范围的起点（秒，累计时是 0）
  Widget _buildList(
    BuildContext context,
    List<WatchTimeEntry> entries,
    int roomCount, {
    int from = 0,
  }) {
    var theme = Theme.of(context);
    var note = Text(
      "统计在本 App 里的观看时间：按开着直播间的时间计算（主播在播、没有暂停）。同步时合并各设备的记录，同一时间在两台设备上看同一个直播间只算一次。"
          .t,
      style: theme.textTheme.bodySmall
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
    var secondary = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    var periodButton = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: _periodButton(),
      ),
    );
    // 本周、本月、今年时写出从哪天算起（本周从周一算起）
    Widget? sinceText;
    if (from > 0) {
      var day = DateTime.fromMillisecondsSinceEpoch(from * 1000);
      sinceText = Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Text(
          "自 {m} 月 {d} 日起".tf({"m": day.month, "d": day.day}),
          style: secondary,
        ),
      );
    }
    if (roomCount == 0) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 48),
          Icon(
            Remix.bar_chart_horizontal_line,
            size: 48,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            "还没有观看时长".t,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          note,
        ],
      );
    }
    if (entries.isEmpty) {
      // 有时长，但都不在所选的时间范围里：留着选择按钮，可以换回累计
      return ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          periodButton,
          if (sinceText != null) sinceText,
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 32, 16, 12),
            child: Text(
              "这段时间没有观看时长".t,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: note,
          ),
        ],
      );
    }
    var live = entries.fold<int>(0, (sum, e) => sum + e.room.liveTotal);
    var shown =
        showAll ? entries : entries.take(WatchTimePage.topCount).toList();
    // 所有条里最长的占满
    var longest = entries.fold<int>(
      1,
      (m, e) => math.max(m, e.room.liveTotal),
    );
    var hidden = entries.length - shown.length;
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        periodButton,
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text(
            "{count} 个直播间，共 {time}".tf({
              "count": entries.length,
              "time": WatchTimeFormat.duration(live),
            }),
            style: theme.textTheme.titleMedium,
          ),
        ),
        if (sinceText != null) sinceText,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: note,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: false, label: Text("前十名".t)),
                  ButtonSegment(value: true, label: Text("全部".t)),
                ],
                selected: {showAll},
                onSelectionChanged: (value) => _setShowAll(value.first),
              ),
            ],
          ),
        ),
        for (var i = 0; i < shown.length; i++)
          WatchTimeBar(
            rank: i + 1,
            entry: shown[i],
            scale: longest,
            onTap: () => _open(shown[i]),
            onLongPress: () => _remove(shown[i]),
          ),
        if (hidden > 0)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: () => _setShowAll(true),
                child: Text(
                  "查看全部 {count} 个直播间".tf({"count": entries.length}),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 条的颜色：图表的分类色（蓝），深色模式用另一种
class WatchTimeColors {
  final Color live;
  const WatchTimeColors._(this.live);

  static const light = WatchTimeColors._(Color(0xff257de0));
  static const dark = WatchTimeColors._(Color(0xff338ced));

  static WatchTimeColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}

/// 一个直播间的一行：名次、头像、名字，下面是时长条。
/// 条从同一条线开始，长度和时长成正比（所有条里最长的占满）；点一下进直播间
class WatchTimeBar extends StatelessWidget {
  final int rank;
  final WatchTimeEntry entry;

  /// 占满一条的秒数（所有直播间里最长的）
  final int scale;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const WatchTimeBar({
    required this.rank,
    required this.entry,
    required this.scale,
    required this.onTap,
    required this.onLongPress,
    super.key,
  });

  /// 条的粗细
  static const double thickness = 8;

  /// 时长条（测试里量长度用）
  static const Key fillKey = ValueKey("watchTimeBarFill");

  @override
  Widget build(BuildContext context) {
    var theme = Theme.of(context);
    var secondary = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    var colors = WatchTimeColors.of(context);
    var room = entry.room;
    return Opacity(
      // 平台未安装（已删除的直播源）时灰色显示，不能打开，仍可删除
      opacity: entry.site == null ? 0.5 : 1,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                child: Text(
                  "$rank",
                  textAlign: TextAlign.center,
                  style: secondary,
                ),
              ),
              const SizedBox(width: 8),
              NetImage(
                entry.face,
                width: 40,
                height: 40,
                borderRadius: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) => Row(
                        children: [
                          SiteLogo(entry.site, width: 16),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (room.liveTotal > 0)
                      _series(
                        context,
                        "直播##watchtime".t,
                        room.liveTotal,
                        colors.live,
                        fillKey,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 一种条：上面一行写“直播 3 小时”，下面是条
  Widget _series(
    BuildContext context,
    String label,
    int seconds,
    Color color,
    Key key,
  ) {
    var theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: label,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
                const TextSpan(text: "  "),
                TextSpan(
                  text: WatchTimeFormat.duration(seconds),
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            style: theme.textTheme.bodySmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 3),
          LayoutBuilder(
            builder: (context, constraints) => Align(
              alignment: AlignmentDirectional.centerStart,
              child: Container(
                key: key,
                // 很短的也留一点，看得出有
                width: math.max(
                  2,
                  constraints.maxWidth * (seconds / scale).clamp(0.0, 1.0),
                ),
                height: thickness,
                decoration: BoxDecoration(
                  color: color,
                  // 起点是直的，末端圆角
                  borderRadius: const BorderRadiusDirectional.horizontal(
                    end: Radius.circular(4),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
