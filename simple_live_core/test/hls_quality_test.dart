import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/avplayer_url.dart';
import 'package:simple_live_core/src/common/hls_master.dart';
import 'package:test/test.dart';

/// 一行 EXT-X-STREAM-INF 加地址
String inf(String attrs, String path) => '#EXT-X-STREAM-INF:$attrs\n$path\n';

const avc = 'CODECS="avc1.4D401F,mp4a.40.2"';
const audio = 'CODECS="mp4a.40.2"';

/// Twitch 码流行：IVS-NAME、STABLE-VARIANT-ID 和 IVS-VARIANT-SOURCE
String twitch(
  String name,
  String id,
  int bandwidth,
  String size,
  int fps,
  String mark,
) => inf(
  'BANDWIDTH=$bandwidth,RESOLUTION=$size,$avc,FRAME-RATE=$fps.000,'
      'STABLE-VARIANT-ID="$id",IVS-NAME="$name",IVS-VARIANT-SOURCE="$mark"',
  '$id.m3u8',
);

String twitchAudio([String mark = 'transcode']) => inf(
  'BANDWIDTH=160000,$audio,STABLE-VARIANT-ID="audio_only",'
      'IVS-NAME="audio_only",IVS-VARIANT-SOURCE="$mark"',
  'audio_only.m3u8',
);

/// Kick 码流行：EXT-X-MEDIA 的 NAME 是名字，VIDEO 组是标识
String kick(String group, String name, int bandwidth, String size, int fps) =>
    '#EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="$group",NAME="$name",'
    'AUTOSELECT=YES,DEFAULT=YES\n'
    '${inf('BANDWIDTH=$bandwidth,RESOLUTION=$size,$avc,VIDEO="$group",'
        'FRAME-RATE=$fps.000', '$group.m3u8')}';

/// YouTube 码流行：只有分辨率和帧率
String yt(int bandwidth, String size, String path) => inf(
  'BANDWIDTH=$bandwidth,$avc,RESOLUTION=$size,FRAME-RATE=30',
  path,
);

final base = Uri.parse('https://edge.example.com/master.m3u8');

List<String> names(List<LivePlayQuality> list) =>
    list.map((e) => e.quality).toList();

void main() {
  group('Twitch', () {
    ({List<HlsVariant> variants, List<LivePlayQuality> qualities}) parse(
      String master,
    ) => TwitchSite.hlsQualities(parseHlsMaster('#EXTM3U\n$master', base));

    test('1440p source hidden: top transcode is not called source', () {
      var list = parse(
        twitch('1080p60', '1080p60', 8042999, '1920x1080', 60, 'transcode') +
            twitch('720p60', '720p60', 3322199, '1280x720', 60, 'transcode') +
            twitch('480p30', '480p30', 1327200, '852x480', 30, 'transcode') +
            twitchAudio(),
      );
      expect(names(list.qualities), ['1080p60', '720p60', '480p30', '仅音频']);
      expect(list.variants.first.source, isFalse);
      expect(list.variants.first.sourceMarked, isTrue);
      expect(list.qualities.map((e) => e.audioOnly), [
        false,
        false,
        false,
        true,
      ]);
    });

    test('marked source gets the suffix and comes first', () {
      // 源画声明的带宽低于同高度的转码（rivers_gg、crtlraget 的情况）
      var list = parse(
        twitch('720p', '720p30', 2373000, '1280x720', 30, 'transcode') +
            twitchAudio() +
            twitch('720p', '720p', 2300000, '1280x720', 30, 'source') +
            twitch('480p', '480p30', 1427999, '852x480', 30, 'transcode'),
      );
      expect(names(list.qualities), ['720p(源画)', '720p', '480p', '仅音频']);
      expect(list.qualities.first.data, '720p');
      expect(list.variants.first.width, 1280);
      expect(list.variants.first.height, 720);
    });

    test('transmux channel: source and audio only, audio flagged', () {
      var list = parse(
        twitchAudio() +
            twitch('1080p60', '1080p60', 5010277, '1920x1080', 60, 'source'),
      );
      expect(names(list.qualities), ['1080p60(源画)', '仅音频']);
      expect(list.qualities.last.audioOnly, isTrue);
      expect(list.qualities.first.audioOnly, isFalse);
    });

    test('order: height, then frame rate, then bandwidth', () {
      var list = parse(
        twitch('720p', '720p30', 2373000, '1280x720', 30, 'transcode') +
            twitch('1080p60', '1080p60', 6000000, '1920x1080', 60, 'source') +
            twitch('360p', '360p30', 630000, '640x360', 30, 'transcode') +
            twitch('720p60', '720p60', 2200000, '1280x720', 60, 'transcode'),
      );
      expect(names(list.qualities), [
        '1080p60(源画)',
        '720p60',
        '720p',
        '360p',
      ]);
    });

    test('50 fps channel keeps IVS-NAME', () {
      // STABLE-VARIANT-ID 和 FRAME-RATE 写 60，实际 50 帧
      var list = parse(
        twitch('936p50', '936p50', 4000000, '1664x936', 50, 'source') +
            twitch('720p50', '720p60', 3422999, '1280x720', 60, 'transcode') +
            twitch('480p', '480p30', 1427999, '852x480', 30, 'transcode'),
      );
      expect(names(list.qualities), ['936p50(源画)', '720p50', '480p']);
      expect(hlsLevel(list.variants[1]), (height: 720, fps: 50));
    });

    test('old master without the attribute: chunked is the source', () {
      var list = parse(
        '#EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="chunked",NAME="1080p60 (source)"\n'
        '${inf('BANDWIDTH=3000000,RESOLUTION=1920x1080,$avc,VIDEO="chunked",'
            'FRAME-RATE=60.000,STABLE-VARIANT-ID="1080p60",'
            'IVS-NAME="1080p60"', 'a.m3u8')}'
        '${inf('BANDWIDTH=3422999,RESOLUTION=1280x720,$avc,VIDEO="720p60",'
            'FRAME-RATE=60.000,STABLE-VARIANT-ID="720p60",'
            'IVS-NAME="720p60"', 'b.m3u8')}',
      );
      expect(names(list.qualities), ['1080p60(源画)', '720p60']);
    });

    test('old master without attribute or chunked: first is the source', () {
      var list = parse(
        inf(
              'BANDWIDTH=3422999,RESOLUTION=1280x720,$avc,'
              'STABLE-VARIANT-ID="720p60",IVS-NAME="720p60"',
              'b.m3u8',
            ) +
            inf(
              'BANDWIDTH=6000000,RESOLUTION=1920x1080,$avc,'
              'STABLE-VARIANT-ID="1080p60",IVS-NAME="1080p60"',
              'a.m3u8',
            ),
      );
      expect(names(list.qualities), ['1080p60(源画)', '720p60']);
    });

    test('logged-in 1440p HEVC source: codecs kept, comes first', () {
      var list = parse(
        twitch('1080p60', '1080p60', 8042999, '1920x1080', 60, 'transcode') +
            inf(
              'BANDWIDTH=9811888,RESOLUTION=2560x1440,'
              'CODECS="hev1.1.6.L150.90.0.0.0.0.0,mp4a.40.2",'
              'FRAME-RATE=60.000,STABLE-VARIANT-ID="1440p60",'
              'IVS-NAME="1440p60",IVS-VARIANT-SOURCE="source"',
              'src.m3u8',
            ) +
            twitchAudio(),
      );
      expect(names(list.qualities), ['1440p60(源画)', '1080p60', '仅音频']);
      expect(list.variants.first.codecs, startsWith('hev1.'));
      expect(list.variants.first.hevc, isTrue);
      expect(list.variants[1].codecs, 'avc1.4D401F,mp4a.40.2');
      expect(list.variants[1].hevc, isFalse);
      expect(list.variants.last.hevc, isFalse);
    });
  });

  group('Kick', () {
    ({List<HlsVariant> variants, List<LivePlayQuality> qualities}) parse(
      String master,
    ) => KickSite.hlsQualities(parseHlsMaster('#EXTM3U\n$master', base));

    test('no chunked variant: no entry is called source', () {
      var list = parse(
        kick('720p60', '720p60', 3422999, '1280x720', 60) +
            kick('480p30', '480p', 1427999, '852x480', 30) +
            kick('160p30', '160p', 230000, '284x160', 30),
      );
      expect(names(list.qualities), ['720p60', '480p', '160p']);
      expect(list.variants.any((e) => e.source), isFalse);
      expect(list.variants.first.sourceMarked, isFalse);
    });

    test('low-bitrate chunked source still comes first', () {
      var list = parse(
        kick('720p60', '720p60', 3422999, '1280x720', 60) +
            kick('chunked', '1080p60', 3000000, '1920x1080', 60) +
            kick('480p30', '480p', 1427999, '852x480', 30),
      );
      expect(names(list.qualities), ['1080p60(源画)', '720p60', '480p']);
      expect(list.qualities.first.data, 'chunked');
    });

    test('audio-only entry is flagged and last', () {
      var list = parse(
        inf('BANDWIDTH=160000,$audio', 'audio.m3u8') +
            kick('chunked', '1080p60', 6900000, '1920x1080', 60),
      );
      expect(names(list.qualities), ['1080p60(源画)', '仅音频']);
      expect(list.qualities.map((e) => e.audioOnly), [false, true]);
    });
  });

  group('YouTube', () {
    test('portrait variants are named by the short side and ordered', () {
      var list = YouTubeSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${yt(1200000, '480x848', '94.m3u8')}'
          '${yt(4500000, '1080x1906', '96.m3u8')}',
          base,
        ),
      );
      expect(names(list.qualities), ['1080p', '480p']);
      expect(list.qualities.first.data, '1080x1906');
      expect(list.qualities.any((e) => e.audioOnly), isFalse);
    });
  });

  group('pickHlsVariant', () {
    var twitchList = TwitchSite.hlsQualities(
      parseHlsMaster(
        '#EXTM3U\n'
        '${twitch('1080p60', '1080p60', 6000000, '1920x1080', 60, 'source')}'
        '${twitch('720p50', '720p60', 3422999, '1280x720', 60, 'transcode')}'
        '${twitch('720p', '720p30', 2373000, '1280x720', 30, 'transcode')}'
        '${twitch('480p', '480p30', 1427999, '852x480', 30, 'transcode')}'
        '${twitchAudio()}',
        base,
      ),
    );

    ({HlsVariant variant, String? servedQuality, String? servedNote})? pick(
      String name,
      String id, {
      bool audioOnly = false,
    }) => pickHlsVariant(
      twitchList.variants,
      twitchList.qualities,
      LivePlayQuality(quality: name, data: id, audioOnly: audioOnly),
    );

    test('same id: that variant, nothing reported', () {
      var p = pick('480p', '480p30')!;
      expect(p.variant.id, '480p30');
      expect(p.servedQuality, isNull);
      expect(p.servedNote, isNull);
      // 50 帧频道：名字 720p50、标识 720p60，每次都一样，不算变了
      var p50 = pick('720p50', '720p60')!;
      expect(p50.variant.id, '720p60');
      expect(p50.servedQuality, isNull);
    });

    // 标识还在、名字变了（清晰度列表是旧的，或取列表和取地址之间档位变了）
    test('Twitch: same id, now a transcode: reported', () {
      // 列表是在 1080p60 源画时取的，频道换成 1440p 转码栈后 1080p60 是转码
      const tc = 'transcode';
      var list = TwitchSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${twitch('1080p60', '1080p60', 8042999, '1920x1080', 60, tc)}'
          '${twitch('720p60', '720p60', 3322199, '1280x720', 60, tc)}',
          base,
        ),
      );
      var p = pickHlsVariant(
        list.variants,
        list.qualities,
        LivePlayQuality(quality: '1080p60(源画)', data: '1080p60'),
      )!;
      expect(p.variant.id, '1080p60');
      expect(p.servedQuality, '1080p60');
      expect(p.servedNote, '平台已更改所选清晰度的画质');
    });

    test('Kick: chunked source now 720p: reported', () {
      var list = KickSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${kick('chunked', '720p', 2500000, '1280x720', 30)}'
          '${kick('480p30', '480p', 1427999, '852x480', 30)}',
          base,
        ),
      );
      expect(names(list.qualities), ['720p(源画)', '480p']);
      var p = pickHlsVariant(
        list.variants,
        list.qualities,
        LivePlayQuality(quality: '1080p60(源画)', data: 'chunked'),
      )!;
      expect(p.variant.id, 'chunked');
      expect(p.servedQuality, '720p(源画)');
      expect(p.servedNote, '平台已更改所选清晰度的画质');
    });

    test('YouTube: same resolution, now 60 fps: reported', () {
      String yt60(int bandwidth, String size, String path) => inf(
        'BANDWIDTH=$bandwidth,$avc,RESOLUTION=$size,FRAME-RATE=60',
        path,
      );
      var list = YouTubeSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${yt60(5500000, '1920x1080', '96.m3u8')}'
          '${yt60(2900000, '1280x720', '95.m3u8')}',
          base,
        ),
      );
      var p = pickHlsVariant(
        list.variants,
        list.qualities,
        LivePlayQuality(quality: '1080p', data: '1920x1080'),
      )!;
      expect(p.variant.id, '1920x1080');
      expect(p.servedQuality, '1080p60');
      expect(p.servedNote, '平台已更改所选清晰度的画质');
    });

    test('missing id: nearest height, then frame rate', () {
      var p = pick('720p60', '720p60x')!;
      expect(p.variant.id, '720p60');
      expect(p.servedQuality, '720p50');
      expect(p.servedNote, isNotEmpty);
      // 高度一样接近时取低的
      expect(pick('600p', '600p30')!.variant.id, '480p30');
      expect(pick('160p', '160p30')!.servedQuality, '480p');
      expect(pick('1440p60(源画)', 'chunked')!.servedQuality, '1080p60(源画)');
    });

    test('never falls back to audio only for a video request', () {
      var list = TwitchSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${twitch('1080p60', '1080p60', 5010277, '1920x1080', 60, 'source')}'
          '${twitchAudio()}',
          base,
        ),
      );
      var p = pickHlsVariant(
        list.variants,
        list.qualities,
        LivePlayQuality(quality: '160p', data: '160p30'),
      )!;
      expect(p.variant.id, '1080p60');
      expect(p.servedQuality, '1080p60(源画)');
    });

    test('audio only asked: audio entry, else the lowest video', () {
      expect(
        pick('Audio only', 'x', audioOnly: true)!.variant.audioOnly,
        isTrue,
      );
      var noAudio = TwitchSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${twitch('1080p60', '1080p60', 6000000, '1920x1080', 60, 'source')}'
          '${twitch('480p', '480p30', 1427999, '852x480', 30, 'transcode')}',
          base,
        ),
      );
      var p = pickHlsVariant(
        noAudio.variants,
        noAudio.qualities,
        LivePlayQuality(quality: '仅音频', data: 'audio_only', audioOnly: true),
      )!;
      expect(p.variant.id, '480p30');
      expect(p.servedQuality, '480p');
    });

    test('only audio left for a video request: nothing to play', () {
      var list = TwitchSite.hlsQualities(
        parseHlsMaster('#EXTM3U\n${twitchAudio()}', base),
      );
      expect(
        pickHlsVariant(
          list.variants,
          list.qualities,
          LivePlayQuality(quality: '720p', data: '720p30'),
        ),
        isNull,
      );
    });

    test('YouTube orientation flip keeps the tier, nothing reported', () {
      var list = YouTubeSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${yt(4500000, '1080x1920', '96.m3u8')}'
          '${yt(1200000, '480x854', '94.m3u8')}',
          base,
        ),
      );
      var p = pickHlsVariant(
        list.variants,
        list.qualities,
        LivePlayQuality(quality: '480p', data: '854x480'),
      )!;
      expect(p.variant.id, '480x854');
      expect(p.servedQuality, isNull);
    });

    test('Kick ladder 60 -> 30 fps: 720p60 becomes 720p', () {
      var list = KickSite.hlsQualities(
        parseHlsMaster(
          '#EXTM3U\n'
          '${kick('chunked', '1080p', 5000000, '1920x1080', 30)}'
          '${kick('720p30', '720p', 2373000, '1280x720', 30)}'
          '${kick('480p30', '480p', 1427999, '852x480', 30)}',
          base,
        ),
      );
      var p = pickHlsVariant(
        list.variants,
        list.qualities,
        LivePlayQuality(quality: '720p60', data: '720p60'),
      )!;
      expect(p.variant.id, '720p30');
      expect(p.servedQuality, '720p');
    });
  });

  test('hlsOnlyPlayUrl keeps the served quality', () {
    var play = hlsOnlyPlayUrl(
      LivePlayUrl(
        urls: [
          'https://edge.example.com/a.flv',
          'https://edge.example.com/a.m3u8',
        ],
        headers: {'referer': 'https://example.com/'},
        servedQuality: '720p',
        servedNote: 'note',
      ),
    )!;
    expect(play.urls, ['https://edge.example.com/a.m3u8']);
    expect(play.headers, {'referer': 'https://example.com/'});
    expect(play.servedQuality, '720p');
    expect(play.servedNote, 'note');
  });
}
