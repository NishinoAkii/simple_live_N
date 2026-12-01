import 'dart:math';

import 'package:simple_live_core/src/common/core_text.dart';
import 'package:simple_live_core/src/model/live_play_quality.dart';

/// HLS 多码率主播放列表中的一路码流
class HlsVariant {
  /// 显示名称，如 1080p60、720p
  final String name;

  /// 码流稳定标识，用于重新获取地址后找回同一清晰度
  final String id;

  /// 码流播放列表地址
  final String url;

  /// 带宽（bit/s）
  final int bandwidth;

  /// 是否仅音频
  final bool audioOnly;

  /// 是否源画：这一行带 IVS-VARIANT-SOURCE 时看它是不是 source，
  /// 不带时看 VIDEO 组（或标识）是不是 chunked
  final bool source;

  /// 这份主播放列表里是否有码流行带 IVS-VARIANT-SOURCE
  final bool sourceMarked;

  /// 分辨率（像素），主播放列表没写时为 0
  final int width;
  final int height;

  /// 帧率（FRAME-RATE），没写时为 0
  final double frameRate;

  /// 编码（CODECS，如 hev1.1.6.L150.90.0.0.0.0.0,mp4a.40.2），没写时为空
  final String codecs;

  HlsVariant({
    required this.name,
    required this.id,
    required this.url,
    required this.bandwidth,
    required this.audioOnly,
    this.source = false,
    this.sourceMarked = false,
    this.width = 0,
    this.height = 0,
    this.frameRate = 0,
    this.codecs = '',
  });

  /// 清晰度用的像素数：短边（竖屏直播 1080x1920 记 1080），没有分辨率时为 0
  int get shortSide => width > 0 && height > 0 ? min(width, height) : 0;

  /// 画面是不是 HEVC（hev1 / hvc1）
  bool get hevc => codecs.contains('hev1') || codecs.contains('hvc1');
}

/// 解析 HLS 主播放列表，按带宽从高到低返回各路码流，仅音频排在最后。
/// 直播的清晰度列表再用 [sortHlsVariants] 排序
List<HlsVariant> parseHlsMaster(String text, Uri base) {
  var mediaNames = <String, String>{};
  var variants = <HlsVariant>[];
  var sourceMarked = text.contains('IVS-VARIANT-SOURCE=');
  Map<String, String>? pending;
  for (var raw in text.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.startsWith('#EXT-X-MEDIA:')) {
      var attrs = _parseAttributes(line.substring('#EXT-X-MEDIA:'.length));
      var group = attrs['GROUP-ID'];
      var name = attrs['NAME'];
      if (group != null && name != null && attrs['TYPE'] == 'VIDEO') {
        mediaNames[group] = name;
      }
    } else if (line.startsWith('#EXT-X-STREAM-INF:')) {
      pending = _parseAttributes(line.substring('#EXT-X-STREAM-INF:'.length));
    } else if (!line.startsWith('#') && pending != null) {
      var attrs = pending;
      pending = null;
      var codecs = attrs['CODECS'] ?? '';
      var audioOnly =
          !attrs.containsKey('RESOLUTION') &&
          codecs.isNotEmpty &&
          !codecs.contains('avc') &&
          !codecs.contains('hvc') &&
          !codecs.contains('hev') &&
          !codecs.contains('av01');
      var id =
          attrs['STABLE-VARIANT-ID'] ??
          attrs['IVS-NAME'] ??
          attrs['VIDEO'] ??
          attrs['RESOLUTION'] ??
          attrs['BANDWIDTH'] ??
          line;
      var name =
          attrs['IVS-NAME'] ??
          mediaNames[attrs['VIDEO']] ??
          _nameFromResolution(attrs) ??
          id;
      var mark = attrs['IVS-VARIANT-SOURCE'];
      var source =
          !audioOnly &&
          (mark != null
              ? mark == 'source'
              : attrs['VIDEO'] == 'chunked' || id == 'chunked');
      var size = _size(attrs);
      variants.add(
        HlsVariant(
          name: audioOnly ? 'audio_only' : name,
          id: id,
          url: base.resolve(line).toString(),
          bandwidth: int.tryParse(attrs['BANDWIDTH'] ?? '') ?? 0,
          audioOnly: audioOnly,
          source: source,
          sourceMarked: sourceMarked,
          width: size?.$1 ?? 0,
          height: size?.$2 ?? 0,
          frameRate: double.tryParse(attrs['FRAME-RATE'] ?? '') ?? 0,
          codecs: codecs,
        ),
      );
    }
  }
  variants.sort((a, b) {
    if (a.audioOnly != b.audioOnly) {
      return a.audioOnly ? 1 : -1;
    }
    return b.bandwidth.compareTo(a.bandwidth);
  });
  return variants;
}

/// 按短边命名（竖屏 1080x1906 为 1080p），帧率高于 30 时加上帧率
String? _nameFromResolution(Map<String, String> attrs) {
  var size = _size(attrs);
  if (size == null) {
    return null;
  }
  var height = min(size.$1, size.$2);
  var fps = double.tryParse(attrs['FRAME-RATE'] ?? '')?.round() ?? 0;
  return fps > 30 ? '${height}p$fps' : '${height}p';
}

(int, int)? _size(Map<String, String> attrs) {
  var match = RegExp(r'^(\d+)x(\d+)$').firstMatch(attrs['RESOLUTION'] ?? '');
  if (match == null) {
    return null;
  }
  return (int.parse(match.group(1)!), int.parse(match.group(2)!));
}

/// 清晰度列表的顺序：源画在前，其余按短边、帧率、带宽从高到低，仅音频最后
List<HlsVariant> sortHlsVariants(Iterable<HlsVariant> variants) {
  return variants.toList()..sort((a, b) {
    if (a.audioOnly != b.audioOnly) {
      return a.audioOnly ? 1 : -1;
    }
    if (a.source != b.source) {
      return a.source ? -1 : 1;
    }
    var x = hlsLevel(a);
    var y = hlsLevel(b);
    if (x.height != y.height) {
      return y.height.compareTo(x.height);
    }
    if (x.fps != y.fps) {
      return y.fps.compareTo(x.fps);
    }
    return b.bandwidth.compareTo(a.bandwidth);
  });
}

final RegExp _levelName = RegExp(r'^\s*(\d+)p(\d+)?');

/// 一路码流的高度（短边像素）和帧率。帧率先看名字（720p50 为 50，
/// 720p 为 30）：Twitch 50 帧频道的 FRAME-RATE 写成 60，名字是对的
({int height, int fps}) hlsLevel(HlsVariant variant) {
  var match = _levelName.firstMatch(variant.name);
  var height = variant.shortSide;
  if (height == 0) {
    height = int.tryParse(match?.group(1) ?? '') ?? 0;
  }
  var fps = match == null
      ? variant.frameRate.round()
      : int.tryParse(match.group(2) ?? '') ?? 30;
  return (height: height, fps: fps);
}

/// 从清晰度名字（1080p60、720p(源画)）或标识（1920x1080、720p30）读出高度和帧率
({int height, int fps})? _requestedLevel(LivePlayQuality quality) {
  var match = _levelName.firstMatch(quality.quality);
  if (match != null) {
    return (
      height: int.parse(match.group(1)!),
      fps: int.tryParse(match.group(2) ?? '') ?? 30,
    );
  }
  var id = quality.data?.toString() ?? '';
  var size = _size({'RESOLUTION': id});
  if (size != null) {
    return (height: min(size.$1, size.$2), fps: 30);
  }
  match = _levelName.firstMatch(id);
  if (match != null) {
    return (
      height: int.parse(match.group(1)!),
      fps: int.tryParse(match.group(2) ?? '') ?? 30,
    );
  }
  return null;
}

/// 在 [variants] 里找 [quality] 这一档，[qualities] 是与 [variants] 一一对应的
/// 清晰度列表。按标识找不到（档位变了）时取高度、帧率最接近的一路画面，
/// 一样接近时取低的；请求的不是仅音频时不选仅音频。这时返回实际播放那一档在
/// 清晰度列表里的名字。
///
/// 标识找到了、名字却变了（Kick 的 chunked 换了分辨率，YouTube 同一分辨率换了
/// 帧率，Twitch 同一标识从源画变成转码）时也返回新名字。没有可播的一路时返回 null
({HlsVariant variant, String? servedQuality, String? servedNote})?
pickHlsVariant(
  List<HlsVariant> variants,
  List<LivePlayQuality> qualities,
  LivePlayQuality quality,
) {
  var index = variants.indexWhere((e) => e.id == quality.data);
  if (index >= 0) {
    var name = index < qualities.length ? qualities[index].quality : null;
    if (name == null || name == quality.quality) {
      return (variant: variants[index], servedQuality: null, servedNote: null);
    }
    return (
      variant: variants[index],
      servedQuality: name,
      servedNote: "平台已更改所选清晰度的画质".t,
    );
  }
  var video = [
    for (var i = 0; i < variants.length; i++)
      if (!variants[i].audioOnly) i,
  ];
  ({int height, int fps})? target;
  if (quality.audioOnly || quality.data == 'audio_only') {
    index = variants.indexWhere((e) => e.audioOnly);
    // 没有仅音频时取最低的一路画面
    target = (height: 0, fps: 0);
  } else {
    target = _requestedLevel(quality);
  }
  if (index < 0) {
    if (video.isEmpty) {
      return null;
    }
    index = video.first;
    if (target != null) {
      var t = target;
      List<int> key(int i) {
        var level = hlsLevel(variants[i]);
        var dh = level.height - t.height;
        var df = level.fps - t.fps;
        return [dh.abs(), dh > 0 ? 1 : 0, df.abs(), df > 0 ? 1 : 0];
      }

      int compare(List<int> a, List<int> b) {
        for (var k = 0; k < a.length; k++) {
          if (a[k] != b[k]) {
            return a[k].compareTo(b[k]);
          }
        }
        return 0;
      }

      for (var i in video) {
        var c = compare(key(i), key(index));
        if (c < 0 ||
            c == 0 && variants[i].bandwidth < variants[index].bandwidth) {
          index = i;
        }
      }
    }
  }
  var served = index < qualities.length ? qualities[index].quality : null;
  if (served == null || served == quality.quality) {
    return (variant: variants[index], servedQuality: null, servedNote: null);
  }
  return (
    variant: variants[index],
    servedQuality: served,
    servedNote: "所选清晰度现已不可用，已改为最接近的一档".t,
  );
}

Map<String, String> _parseAttributes(String text) {
  var result = <String, String>{};
  var pattern = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');
  for (var match in pattern.allMatches(text)) {
    var value = match.group(2)!;
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
      value = value.substring(1, value.length - 1);
    }
    result[match.group(1)!] = value;
  }
  return result;
}
