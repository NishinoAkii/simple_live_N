import 'dart:async';

import 'package:flutter/foundation.dart';

/// 从外部打开直播间要打开的目标：一个交给链接解析的链接，或者平台和房间号
class OpenLinkTarget {
  const OpenLinkTarget.link(String this.link)
      : siteId = null,
        roomId = null;

  const OpenLinkTarget.room(String this.siteId, String this.roomId)
      : link = null;

  /// 交给链接解析（ParseController.parse）的链接或文字
  final String? link;
  final String? siteId;
  final String? roomId;

  @override
  bool operator ==(Object other) =>
      other is OpenLinkTarget &&
      other.link == link &&
      other.siteId == siteId &&
      other.roomId == roomId;

  @override
  int get hashCode => Object.hash(link, siteId, roomId);

  @override
  String toString() => link != null
      ? "OpenLinkTarget($link)"
      : "OpenLinkTarget($siteId, $roomId)";
}

/// 从外部打开直播间：本 App 的链接（[scheme]）、分享文字里的直播间链接。
///
/// - `<scheme>://open?url=<链接>`：url 是编码后的链接，也可以是一段分享文字；
/// - `<scheme>://room?site=<平台>&id=<房间号>`。
class OpenLink {
  OpenLink._();

  /// 本 App 的 URL Scheme，和原版 Simple Live 的不同，两个 App 不抢同一个链接。
  /// 改名时一并修改：android/app/src/main/AndroidManifest.xml、ios/Runner/Info.plist、
  /// ios/Runner/OpenLink.swift、macos/Runner/Info.plist、macos/Runner/AppDelegate.swift、
  /// windows/runner/open_link.cpp
  static const scheme = "simpleliven";

  /// 一次最多看这么长的文字
  static const maxText = 8192;

  /// 平台和房间号最长这么多个字符
  static const maxId = 256;

  /// 链接只由 URL 允许的 ASCII 字符组成，遇到空白、中文就结束
  static final RegExp _link = RegExp(
    "(?:https?|${RegExp.escape(scheme)})://"
    r"[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+",
    caseSensitive: false,
  );

  /// 链接末尾常带着的标点，不算链接
  static final RegExp _tail = RegExp(r"""[.,;:!?'"*]+$""");

  /// 文字里的第一个链接（http、https 或本 App 的链接），没有时为 null
  static String? findLink(String text) {
    if (text.length > maxText) {
      text = text.substring(0, maxText);
    }
    for (var match in _link.allMatches(text)) {
      var link = _trimTail(match.group(0)!);
      var host = link.substring(link.indexOf("://") + 3);
      if (host.isNotEmpty && !host.startsWith("/")) {
        return link;
      }
    }
    return null;
  }

  /// 去掉末尾的标点和没配对的右括号
  static String _trimTail(String link) {
    while (true) {
      var trimmed = link.replaceFirst(_tail, "");
      for (var (open, close) in const [("(", ")"), ("[", "]")]) {
        if (trimmed.endsWith(close) &&
            close.allMatches(trimmed).length >
                open.allMatches(trimmed).length) {
          trimmed = trimmed.substring(0, trimmed.length - 1);
        }
      }
      if (trimmed == link) {
        return link;
      }
      link = trimmed;
    }
  }

  static bool isAppLink(String text) =>
      text.toLowerCase().startsWith("$scheme:");

  /// 一段文字要打开什么：
  /// - 有本 App 的链接时按 [parseScheme]；
  /// - 有网页链接时取第一个；
  /// - 没有链接时，单独一段不含空白的文字（YouTube 的 @名称、频道 ID 等）原样交给链接解析。
  /// 认不出时为 null
  static OpenLinkTarget? resolve(String text) {
    text = text.trim();
    if (text.isEmpty || text.length > maxText) {
      return null;
    }
    var link = findLink(text);
    if (link == null) {
      if (text.length > maxId || RegExp(r"\s").hasMatch(text)) {
        return null;
      }
      return isAppLink(text) ? parseScheme(text) : OpenLinkTarget.link(text);
    }
    return isAppLink(link) ? parseScheme(link) : OpenLinkTarget.link(link);
  }

  /// 解析本 App 的链接，非本 App 的链接或内容不对时为 null
  static OpenLinkTarget? parseScheme(String link) {
    var uri = Uri.tryParse(link.trim());
    if (uri == null || uri.scheme.toLowerCase() != scheme) {
      return null;
    }
    var action =
        (uri.host.isNotEmpty ? uri.host : uri.path).replaceAll("/", "");
    switch (action.toLowerCase()) {
      case "open":
        var text = _openText(uri)?.trim();
        if (text == null || text.isEmpty) {
          return null;
        }
        // url 里不能再套本 App 的链接
        var inner = findLink(text);
        if (inner == null) {
          if (text.length > maxId ||
              RegExp(r"\s").hasMatch(text) ||
              isAppLink(text)) {
            return null;
          }
          return OpenLinkTarget.link(text);
        }
        return isAppLink(inner) ? null : OpenLinkTarget.link(inner);
      case "room":
        var params = _queryParameters(uri);
        var site = params["site"]?.trim() ?? "";
        var id = (params["id"] ?? params["roomId"])?.trim() ?? "";
        if (!_isId(site) || !_isId(id)) {
          return null;
        }
        return OpenLinkTarget.room(site, id);
    }
    return null;
  }

  static bool _isId(String value) =>
      value.isNotEmpty && value.length <= maxId && !value.contains("\n");

  /// open 的 url。调用方没有编码（url= 后面直接是 https://…，里面的 & 会被拆开）时
  /// 取 url= 后面的全部
  static String? _openText(Uri uri) {
    var query = uri.query;
    if (query.startsWith("url=")) {
      var rest = query.substring(4);
      if (rest.contains("://")) {
        return _decode(rest);
      }
    }
    return _queryParameters(uri)["url"];
  }

  static Map<String, String> _queryParameters(Uri uri) {
    try {
      return uri.queryParameters;
    } catch (_) {
      // 百分号编码不对
      return const {};
    }
  }

  static String _decode(String text) {
    try {
      return Uri.decodeComponent(text);
    } catch (_) {
      return text;
    }
  }
}

/// 启动过程中收到的链接先排着，主页出来以后（[markReady]）按收到的顺序交给 [handler]，
/// 一个处理完再处理下一个。排着的最多 [maxPending] 个，多了丢掉最早的
class OpenLinkQueue {
  OpenLinkQueue(this.handler, {this.maxPending = 3});

  final Future<void> Function(String text) handler;
  final int maxPending;

  final List<String> _pending = [];
  bool _ready = false;
  Future<void> _tail = Future.value();

  bool get ready => _ready;

  @visibleForTesting
  List<String> get pending => List.unmodifiable(_pending);

  void add(String text) {
    text = text.trim();
    if (text.isEmpty) {
      return;
    }
    if (!_ready) {
      _pending.add(text);
      while (_pending.length > maxPending) {
        _pending.removeAt(0);
      }
      return;
    }
    _run(text);
  }

  void markReady() {
    if (_ready) {
      return;
    }
    _ready = true;
    var items = List.of(_pending);
    _pending.clear();
    items.forEach(_run);
  }

  /// 排着的和正在处理的都做完时完成（测试用）
  @visibleForTesting
  Future<void> get idle => _tail;

  void _run(String text) {
    _tail = _tail.then((_) => handler(text)).catchError((Object e) {
      debugPrint("打开链接失败：$e");
    });
  }
}
