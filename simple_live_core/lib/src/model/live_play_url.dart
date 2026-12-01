import 'dart:convert';

class LivePlayUrl {
  /// 播放地址
  final List<String> urls;

  /// 请求头
  final Map<String, String>? headers;

  /// 平台实际给的那一档清晰度的名字。和请求的不是同一档时才有（没登录、没有权限、
  /// 这一档暂时没有，平台改给了别的）；给的就是请求的、或者平台不说给了哪一档时为 null
  final String? servedQuality;

  /// 没给请求的那一档的原因，给用户看的一句话。不知道原因时为 null
  final String? servedNote;

  LivePlayUrl({
    required this.urls,
    this.headers,
    this.servedQuality,
    this.servedNote,
  });

  @override
  String toString() {
    return json.encode({
      "urls": urls,
      "headers": headers.toString(),
    });
  }
}
