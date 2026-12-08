import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';

/// 补上 EasyRefresh 自动加载更多漏掉的两种情况。
///
/// EasyRefresh 只在底部的“加载更多”露出来、而且列表比一屏长时读下一页。
/// 窗口宽、一页只有二三十个时第一页撑不满一屏，列表滚不动，滚轮也读不到下一页，
/// 只能点“加载更多”。所以：
/// - [fill] 为 true 时，列表撑不满一屏就接着读，直到能滚动；不动列表时最多连读
///   [maxAutoPages] 页，读完没有变长（读失败、没有新的）时停下；
/// - 已经在最底下还往下滚滚轮时读下一页（读失败过、列表撑不满时都管用）。
class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({
    super.key,
    required this.controller,
    required this.child,
    this.fill = true,
  });

  final BasePageController controller;
  final Widget child;
  final bool fill;

  static const int maxAutoPages = 10;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  bool _scheduled = false;

  /// 不动列表时连着自动读了几页
  int _autoPages = 0;

  /// 上次自动读取时列表的长度：还是这个长度时不再自动读
  int _autoAt = -1;

  @override
  Widget build(BuildContext context) {
    _schedule();
    return Listener(
      onPointerSignal: _onPointerSignal,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _schedule();
          return false;
        },
        child: widget.child,
      ),
    );
  }

  /// 这一帧画完以后看看要不要接着读（列表变了、窗口大小变了都会来）
  void _schedule() {
    if (!widget.fill || _scheduled) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) {
        _fill();
      }
    });
  }

  ScrollPosition? get _position {
    var scroll = widget.controller.scrollController;
    if (!scroll.hasClients || scroll.positions.length != 1) {
      return null;
    }
    var position = scroll.position;
    return position.hasContentDimensions ? position : null;
  }

  bool get _canLoad {
    var c = widget.controller;
    return c.canLoadMore.value &&
        !c.loadding &&
        !c.pageLoadding.value &&
        !c.pageError.value &&
        !c.pageEmpty.value &&
        c.list.isNotEmpty;
  }

  void _fill() {
    var length = widget.controller.list.length;
    if (length < _autoAt) {
      // 刷新过
      _autoAt = -1;
      _autoPages = 0;
    }
    var position = _position;
    if (position == null) {
      return;
    }
    if (position.maxScrollExtent > 0) {
      _autoPages = 0;
      return;
    }
    if (!_canLoad ||
        length == _autoAt ||
        _autoPages >= AutoLoadMore.maxAutoPages) {
      return;
    }
    _autoAt = length;
    _autoPages++;
    widget.controller.loadData();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy <= 0) {
      return;
    }
    var position = _position;
    if (position == null || position.extentAfter > 1 || !_canLoad) {
      return;
    }
    _autoPages = 0;
    _autoAt = widget.controller.list.length;
    widget.controller.loadData();
  }
}
