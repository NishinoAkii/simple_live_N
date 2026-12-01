import 'dart:convert';

class LivePlayQuality {
  /// 清晰度
  final String quality;

  /// 清晰度信息
  final dynamic data;

  final int sort;

  /// 只有声音、没有画面的一档（Twitch、Kick、YouTube 的“仅音频”）。
  /// 按默认清晰度自动选、记住的清晰度按位置找的时候都不选它，只有用户自己点才用
  final bool audioOnly;

  /// 码率高、解码重的一档（YouTube 的 1440p、2160p：VP9，十几到二十 Mbps）。
  /// 手机和电视按默认清晰度自动选的时候跳过它，电脑照常选；用户自己点的不受影响
  final bool heavy;

  LivePlayQuality({
    required this.quality,
    required this.data,
    this.sort = 0,
    this.audioOnly = false,
    this.heavy = false,
  });

  @override
  String toString() {
    return json.encode({
      "quality": quality,
      "data": data.toString(),
    });
  }
}
