import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// YouTube 直播的一路自适应格式（player 回答里 streamingData.adaptiveFormats 的一项）。
///
/// 1080p 以上的直播 YouTube 不放进 HLS 主播放列表，只在这里给：VP9 视频（WebM）和
/// 单独的 AAC 音频（分片 MP4），都是按分段号请求的 5 秒一段（`<地址>&sq=<分段号>`）。
/// 由 YouTubeAdaptiveRelay 拼成连续的两路流交给播放器
class YouTubeAdaptiveFormat {
  final int itag;

  /// 如 `video/webm; codecs="vp9"`、`audio/mp4; codecs="mp4a.40.2"`
  final String mimeType;
  final String url;
  final int width;
  final int height;
  final int fps;
  final int bitrate;

  /// 每段的时长（秒）。没写时按 5 秒
  final int targetDuration;

  YouTubeAdaptiveFormat({
    required this.itag,
    required this.mimeType,
    required this.url,
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.bitrate = 0,
    this.targetDuration = 5,
  });

  bool get isVideo => mimeType.startsWith("video/");
  bool get isAudio => mimeType.startsWith("audio/");
  bool get isWebm => mimeType.contains("/webm");

  String get codecs =>
      RegExp(r'codecs="([^"]*)"').firstMatch(mimeType)?.group(1) ?? "";

  bool get isVp9 => codecs.startsWith("vp9") || codecs.startsWith("vp09");

  /// 短边像素（竖屏 2160x3840 为 2160）
  int get shortSide => min(width, height);

  /// 清晰度名字，和 HLS 的几档同一种写法：短边加帧率（高于 30 时），如 2160p60、1440p
  String get name => fps > 30 ? "${shortSide}p$fps" : "${shortSide}p";

  /// 清晰度标识（[LivePlayQuality.data]）
  String get id => "$kYouTubeAdaptiveIdPrefix$itag";

  /// 读出有地址的各路格式；回答里没有时为空
  static List<YouTubeAdaptiveFormat> parse(dynamic streamingData) {
    var list = streamingData is Map ? streamingData["adaptiveFormats"] : null;
    if (list is! List) {
      return [];
    }
    int number(dynamic value) => int.tryParse("${value ?? ""}") ?? 0;
    var result = <YouTubeAdaptiveFormat>[];
    for (var item in list) {
      if (item is! Map) {
        continue;
      }
      var url = item["url"]?.toString() ?? "";
      var itag = number(item["itag"]);
      if (url.isEmpty || itag <= 0) {
        continue;
      }
      var target = number(item["targetDurationSec"]);
      result.add(
        YouTubeAdaptiveFormat(
          itag: itag,
          mimeType: item["mimeType"]?.toString() ?? "",
          url: url,
          width: number(item["width"]),
          height: number(item["height"]),
          fps: number(item["fps"]),
          bitrate: number(item["bitrate"]),
          targetDuration: target > 0 ? target : 5,
        ),
      );
    }
    return result;
  }
}

/// 自适应格式那几档的清晰度标识前缀（HLS 的几档用分辨率做标识）
const String kYouTubeAdaptiveIdPrefix = "itag:";

/// 清晰度标识里的 itag；不是自适应格式的一档时为 null
int? youtubeAdaptiveItag(dynamic data) {
  if (data is! String || !data.startsWith(kYouTubeAdaptiveIdPrefix)) {
    return null;
  }
  return int.tryParse(data.substring(kYouTubeAdaptiveIdPrefix.length));
}

/// 配这些视频用的音频：AAC（分片 MP4）里码率最高的，没有时用别的音频
YouTubeAdaptiveFormat? youtubeAdaptiveAudio(
  List<YouTubeAdaptiveFormat> formats,
) {
  var audio = formats.where((e) => e.isAudio).toList()
    ..sort((a, b) {
      if (a.isWebm != b.isWebm) {
        return a.isWebm ? 1 : -1;
      }
      return b.bitrate.compareTo(a.bitrate);
    });
  return audio.firstOrNull;
}

/// 要另外列出来的几档：短边比 HLS 最高一档（[above]）还高的 VP9 视频，
/// 同样的短边和帧率只留码率最高的一路，从高到低排。没有可配的音频时为空
List<YouTubeAdaptiveFormat> youtubeAdaptiveTiers(
  List<YouTubeAdaptiveFormat> formats, {
  required int above,
}) {
  if (youtubeAdaptiveAudio(formats) == null) {
    return [];
  }
  var best = <String, YouTubeAdaptiveFormat>{};
  for (var f in formats) {
    if (!f.isVideo || !f.isWebm || !f.isVp9 || f.shortSide <= above) {
      continue;
    }
    var old = best[f.name];
    if (old == null || f.bitrate > old.bitrate) {
      best[f.name] = f;
    }
  }
  return best.values.toList()..sort((a, b) {
    if (a.shortSide != b.shortSide) {
      return b.shortSide.compareTo(a.shortSide);
    }
    if (a.fps != b.fps) {
      return b.fps.compareTo(a.fps);
    }
    return b.bitrate.compareTo(a.bitrate);
  });
}

/// 接在前一段后面时要去掉的文件头：每个分段都是一个完整的文件，时间戳是连续的绝对时间，
/// 所以第一段原样给，后面的只要媒体数据。WebM 从第一个 Cluster 起；分片 MP4 去掉开头的
/// ftyp、moov。认不出来时原样返回（播放器遇到重复的文件头会自己跳过去）
Uint8List stripAdaptiveHeader(Uint8List body, {required bool webm}) {
  if (webm) {
    var at = _firstCluster(body);
    return at <= 0 ? body : Uint8List.sublistView(body, at);
  }
  var pos = 0;
  while (pos + 8 <= body.length) {
    var size =
        (body[pos] << 24) |
        (body[pos + 1] << 16) |
        (body[pos + 2] << 8) |
        body[pos + 3];
    var type = String.fromCharCodes(body, pos + 4, pos + 8);
    if (type != "ftyp" && type != "moov") {
      return pos == 0 ? body : Uint8List.sublistView(body, pos);
    }
    // size 1 是 64 位长度、0 是到文件末尾：文件头不会这样写，认不出来就不动
    if (size < 8) {
      return body;
    }
    pos += size;
  }
  return body;
}

/// WebM 里第一个 Cluster 的位置。按元素一个一个走（EBML 头、Segment 里的各项），不在字节里
/// 搜 Cluster 的标识：SeekHead、CodecPrivate 里可能出现同样的四个字节。走不通时返回 -1
int _firstCluster(Uint8List body) {
  const cluster = 0x1F43B675;
  const segment = 0x18538067;
  var pos = 0;
  for (var guard = 0; guard < 64 && pos < body.length; guard++) {
    var id = _ebmlNumber(body, pos, keepMarker: true, maxLength: 4);
    if (id == null) {
      return -1;
    }
    var size = _ebmlNumber(body, pos + id.length, keepMarker: false, maxLength: 8);
    if (size == null) {
      return -1;
    }
    if (id.value == cluster) {
      return pos;
    }
    var content = pos + id.length + size.length;
    if (id.value == segment) {
      // 进到 Segment 里面接着走
      pos = content;
      continue;
    }
    if (size.unknown) {
      // 别的元素没写长度：跳不过去
      return -1;
    }
    pos = content + size.value;
  }
  return -1;
}

/// EBML 的变长数：第一个字节前导 0 的个数决定长度。标识保留长度标记位，长度去掉；
/// 长度的值全是 1 表示“未知长度”
({int value, int length, bool unknown})? _ebmlNumber(
  Uint8List body,
  int pos, {
  required bool keepMarker,
  required int maxLength,
}) {
  if (pos >= body.length) {
    return null;
  }
  var first = body[pos];
  var length = 1;
  var mask = 0x80;
  while (length <= maxLength && first & mask == 0) {
    mask >>= 1;
    length++;
  }
  if (length > maxLength || pos + length > body.length) {
    return null;
  }
  var value = keepMarker ? first : first & (mask - 1);
  var allOnes = (first & (mask - 1)) == mask - 1;
  for (var i = 1; i < length; i++) {
    var byte = body[pos + i];
    value = (value << 8) | byte;
    allOnes = allOnes && byte == 0xFF;
  }
  return (value: value, length: length, unknown: !keepMarker && allOnes);
}

/// 把视频、音频两路连续的流合成一个播放地址（mpv 的 EDL）。两路各算一条轨道，
/// `!no_clip` 表示不按时长截断（直播没有时长）；`%N%` 是后面地址的字节长度
String youtubeAdaptiveEdl(String videoUrl, String audioUrl) {
  String entry(String url) => "%${utf8.encode(url).length}%$url";
  return "edl://!new_stream;!no_clip;!no_chapters;${entry(videoUrl)};"
      "!new_stream;!no_clip;!no_chapters;${entry(audioUrl)}";
}
