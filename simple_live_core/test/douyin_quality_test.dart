import 'dart:convert';
import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

/// 抖音清晰度列表：网页里 stream_data 的引用、没有 stream_data 时按名称取地址、
/// 单项数据有问题时跳过、画中画改用别的一档。全部用固定数据，不联网。
///
/// fixtures/douyin_room_page.html：按真实直播间网页的结构精简（直播流编号、
/// 签名参数、会话编号、主播信息已换成占位符），五档（含原画）。
/// fixtures/douyin_stream_url_4tier.json：接口返回的四档直播间 stream_url（同样处理过）
void main() {
  CoreLog.enableLog = false;
  var site = DouyinSite();

  LiveRoomDetail detailOf(dynamic data) => LiveRoomDetail(
    roomId: '0',
    title: '',
    cover: '',
    userName: '',
    userAvatar: '',
    online: 0,
    status: true,
    url: '',
    data: data,
  );

  String fileOf(dynamic url) {
    var path = Uri.parse(url.toString()).path;
    return path.substring(path.lastIndexOf('/') + 1);
  }

  /// 有画面的几档：名称 → 地址的文件名（仅音频另外测）
  Future<Map<String, List<String>>> qualitiesOf(dynamic data) async {
    var list = await site.getPlayQualites(detail: detailOf(data));
    return {
      for (var q in list)
        if (!q.audioOnly)
          q.quality: [for (var url in q.data as List) fileOf(url)],
    };
  }

  Map streamUrlOf(Map state) =>
      state['roomStore']['roomInfo']['room']['stream_url'] as Map;

  Map pageStreamUrl() => streamUrlOf(
    douyinRoomPageState(
      File('test/fixtures/douyin_room_page.html').readAsStringSync(),
    ),
  );

  Map pullDataOf(Map streamUrl) =>
      streamUrl['live_core_sdk_data']['pull_data'] as Map;

  Map stream4() => json.decode(
    File('test/fixtures/douyin_stream_url_4tier.json').readAsStringSync(),
  );

  const s = 'stream-1000000000000000001';

  group('douyinPageTextChunk', () {
    String push(String text) =>
        '<script>self.__pace_f.push([1,${json.encode(text)}])</script>';

    test('counts UTF-8 bytes and stops at the next row', () {
      var text = '{"name":"原画"}';
      var size = utf8.encode(text).length.toRadixString(16);
      var html =
          push('12:I{"id":"1"}\n13:T$size,') +
          push('$text\n14:I{"id":"2"}\n');
      expect(douyinPageTextChunk(html, '13'), text);
    });

    test('text split over several pushes', () {
      var text = '{"a":"${'x' * 40}"}';
      var size = text.length.toRadixString(16);
      var html =
          push('13:T$size,${text.substring(0, 10)}') +
          push(text.substring(10, 30)) +
          push('${text.substring(30)}\n');
      expect(douyinPageTextChunk(html, '13'), text);
    });

    test('a chunk right after another text chunk (no newline)', () {
      // 真实网页里 14 以后的文本块都紧跟上一个文本块的原文，中间没有换行
      var text = '{"a":1}';
      var size = text.length.toRadixString(16);
      var html = push('11:I{}\n12:T6,原画13:T$size,${text}14:I{}\n');
      expect(douyinPageTextChunk(html, '12'), '原画');
      expect(douyinPageTextChunk(html, '13'), text);
      expect(douyinPageTextChunk(html, '14'), isNull);
      // 原文里像行头的内容不算
      var inner = '\n13:T2,{}';
      var innerSize = utf8.encode(inner).length.toRadixString(16);
      var html2 = push('12:T$innerSize,${inner}13:T$size,$text');
      expect(douyinPageTextChunk(html2, '13'), text);
    });

    test('missing or cut chunk gives null', () {
      expect(douyinPageTextChunk(push('12:I{}\n'), '13'), isNull);
      expect(douyinPageTextChunk(push('13:T40,{"a":1}'), '13'), isNull);
      // 13 不能匹配到 113
      expect(douyinPageTextChunk(push('113:T2,{}'), '13'), isNull);
      expect(douyinPageTextChunk('<html></html>', '13'), isNull);
    });
  });

  group('room page', () {
    test('stream_data reference is replaced by the chunk JSON', () {
      var streamUrl = pageStreamUrl();
      var streamData = pullDataOf(streamUrl)['stream_data'] as String;
      expect(streamData, startsWith('{'));
      expect((json.decode(streamData)['data'] as Map).keys, contains('origin'));
    });

    test('page qualities map by sdk_key, 原画 included', () async {
      var streamUrl = pageStreamUrl();
      expect(await qualitiesOf(streamUrl), {
        '原画': ['${s}_or4.flv', '${s}_or4.m3u8'],
        '蓝光': ['${s}_uhd.flv', '${s}_uhd.m3u8'],
        '超清': ['${s}_hd.flv', '${s}_hd.m3u8'],
        '高清': ['${s}_sd.flv', '${s}_sd.m3u8'],
        '标清': ['${s}_ld.flv', '${s}_ld.m3u8'],
      });
    });

    test('reference to a chunk that follows another text chunk', () async {
      var html = File(
        'test/fixtures/douyin_room_page.html',
      ).readAsStringSync().replaceFirst(r'\n13:T', r'\n11:T6,原画13:T');
      expect(html, contains('原画13:T'));
      var streamUrl = streamUrlOf(douyinRoomPageState(html));
      expect(pullDataOf(streamUrl)['stream_data'], startsWith('{'));
      expect((await qualitiesOf(streamUrl))['原画'], [
        '${s}_or4.flv',
        '${s}_or4.m3u8',
      ]);
    });

    test('unresolved reference: maps by name, 原画 from hls_pull_url', () async {
      var html = File('test/fixtures/douyin_room_page.html')
          .readAsStringSync()
          .replaceFirst('13:T', '99:T');
      var streamUrl = streamUrlOf(douyinRoomPageState(html));
      expect(pullDataOf(streamUrl)['stream_data'], r'$13');
      // 表里的顺序是 FULL_HD1、HD1、SD1、SD2，和等级无关
      expect(await qualitiesOf(streamUrl), {
        '原画': ['${s}_or4.m3u8'],
        '蓝光': ['${s}_uhd.flv', '${s}_uhd.m3u8'],
        '超清': ['${s}_hd.flv', '${s}_hd.m3u8'],
        '高清': ['${s}_sd.flv', '${s}_sd.m3u8'],
        '标清': ['${s}_ld.flv', '${s}_ld.m3u8'],
      });
      expect(
        parseDouyinHlsUrls(streamUrl, quality: '高清', level: 2).map(fileOf),
        ['${s}_sd.m3u8'],
      );
      expect(
        parseDouyinHlsUrls(streamUrl, quality: '原画', level: 5).map(fileOf),
        ['${s}_or4.m3u8'],
      );
    });
  });

  group('without stream_data json', () {
    test('4-tier room: 蓝光 is FULL_HD1 (the source)', () async {
      var data = stream4();
      expect((await qualitiesOf(data))['高清'], ['${s}_sd.flv', '${s}_sd.m3u8']);
      pullDataOf(data)['stream_data'] = '';
      expect(await qualitiesOf(data), {
        '蓝光': ['${s}_or4.flv', '${s}_or4.m3u8'],
        '超清': ['${s}_hd.flv', '${s}_hd.m3u8'],
        '高清': ['${s}_sd.flv', '${s}_sd.m3u8'],
        '标清': ['${s}_ld.flv', '${s}_ld.m3u8'],
      });
    });

    test('broken stream_data json also maps by name', () async {
      var data = stream4();
      pullDataOf(data)['stream_data'] = '{"data":';
      expect((await qualitiesOf(data))['标清'], ['${s}_ld.flv', '${s}_ld.m3u8']);
    });

    test('resolution_name wins over the built-in names', () async {
      var data = stream4();
      pullDataOf(data)['stream_data'] = '';
      data['resolution_name'] = {'SD1': '流畅', 'SD2': '标清'};
      var qualities = pullDataOf(data)['options']['qualities'] as List;
      qualities.add({'name': '流畅', 'sdk_key': 'x', 'level': 0});
      var result = await qualitiesOf(data);
      expect(result['流畅'], ['${s}_ld.flv', '${s}_ld.m3u8']);
      expect(result['标清'], ['${s}_sd.flv', '${s}_sd.m3u8']);
    });

    test('top-level address of a listed tier is not used for 原画', () {
      // reflow 接口里 hls_pull_url 是默认档（HD1），rtmp_pull_url 才是源流
      var data = {
        'flv_pull_url': {'FULL_HD1': 'http://a/${s}_uhd.flv'},
        'hls_pull_url_map': {
          'FULL_HD1': 'http://a/${s}_uhd.m3u8',
          'HD1': 'http://a/${s}_hd.m3u8?x=1',
        },
        'hls_pull_url': 'http://a/${s}_hd.m3u8?x=2',
        'rtmp_pull_url': 'http://a/${s}_or4.flv',
      };
      expect(douyinLegacyPlayUrls(data, '原画').map(fileOf), ['${s}_or4.flv']);
      expect(douyinLegacyPlayUrls(data, '杜比'), isEmpty);
    });

    // 顶层地址的文件名；纯音频带 only_audio=1
    Map topLevel(String flv, String hls, {String query = 'expire=1'}) => {
      'flv_pull_url': {'FULL_HD1': 'http://a/${s}_uhd.flv'},
      'hls_pull_url_map': {'FULL_HD1': 'http://a/${s}_uhd.m3u8'},
      'rtmp_pull_url': 'http://a/$flv?$query',
      'hls_pull_url': 'http://a/$hls?$query',
    };

    test('top-level transcode or audio-only address is not 原画', () {
      // 保存的回答里：md 是 _md，纯音频（ao）没有后缀、带 only_audio=1，
      // 源流是 _or4；HLS 也有 stream-…_or4/playlist.m3u8 的写法
      Map dataOf(String flv, String hls) => topLevel(flv, hls);
      expect(
        douyinLegacyPlayUrls(dataOf('${s}_md.flv', '${s}_md.m3u8'), '原画'),
        isEmpty,
      );
      expect(
        douyinLegacyPlayUrls(
          topLevel(
            '$s.flv',
            '$s/playlist.m3u8',
            query: 'expire=1&only_audio=1',
          ),
          '原画',
        ),
        isEmpty,
      );
      expect(
        douyinLegacyPlayUrls(dataOf('${s}_ld.flv', '${s}_sd.m3u8'), '原画'),
        isEmpty,
      );
      var source = douyinLegacyPlayUrls(
        dataOf('${s}_or4.flv', '${s}_or4/playlist.m3u8'),
        '原画',
      );
      expect(source.map((e) => Uri.parse(e).path), [
        '/${s}_or4.flv',
        '/${s}_or4/playlist.m3u8',
      ]);
    });

    test('audio only is decided by only_audio, not by a missing suffix', () {
      // 别的推流方式的源流可能没有后缀（stream-….flv）
      var plain = douyinLegacyPlayUrls(
        topLevel('$s.flv', '$s/playlist.m3u8'),
        '原画',
      );
      expect(plain.map((e) => Uri.parse(e).path), [
        '/$s.flv',
        '/$s/playlist.m3u8',
      ]);
      expect(
        douyinLegacyPlayUrls(
          topLevel('$s.flv', '$s.m3u8', query: 'only_audio=0&expire=1'),
          '原画',
        ).map(fileOf),
        ['$s.flv', '$s.m3u8'],
      );
      // only_audio=1 时带源流后缀也不算
      expect(
        douyinLegacyPlayUrls(
          topLevel(
            '${s}_or4.flv',
            '${s}_or4.m3u8',
            query: 'only_audio=1&expire=1',
          ),
          '原画',
        ),
        isEmpty,
      );
    });

    test('missing address tables give an empty list', () async {
      var data = stream4();
      pullDataOf(data)['stream_data'] = '';
      data['flv_pull_url'] = 'oops';
      data.remove('hls_pull_url_map');
      expect(await qualitiesOf(data), isEmpty);
    });
  });

  group('audio only (stream_data ao)', () {
    test('ao becomes 仅音频, last, audioOnly; no PiP address', () async {
      var data = stream4();
      var list = await site.getPlayQualites(detail: detailOf(data));
      var audio = list.last;
      expect(audio.quality, '仅音频');
      expect(audio.audioOnly, isTrue);
      expect(audio.sort, lessThan(list[list.length - 2].sort));
      expect([for (var url in audio.data as List) fileOf(url)], ['$s.flv']);
      expect(list.where((e) => e.audioOnly), hasLength(1));
      var urls = await site.getPlayUrls(detail: detailOf(data), quality: audio);
      expect(urls.urls.map(fileOf), ['$s.flv']);
      expect(
        await site.getAvPlayerUrls(detail: detailOf(data), quality: audio),
        isNull,
      );
    });

    test('room page: ao listed after 标清', () async {
      var list = await site.getPlayQualites(detail: detailOf(pageStreamUrl()));
      expect(list.map((e) => e.quality).last, '仅音频');
    });

    test('flv and hls both kept; empty or missing ao gives nothing', () {
      expect(
        douyinAudioOnlyUrls({
          'ao': {
            'main': {'flv': 'http://a/x.flv', 'hls': 'http://a/x.m3u8'},
          },
        }),
        ['http://a/x.flv', 'http://a/x.m3u8'],
      );
      expect(
        douyinAudioOnlyUrls({
          'ao': {
            'main': {'flv': '', 'hls': ''},
          },
        }),
        isNull,
      );
      expect(douyinAudioOnlyUrls({'ao': 'oops'}), isNull);
      expect(douyinAudioOnlyUrls({}), isNull);
      expect(douyinAudioOnlyUrls(null), isNull);
    });

    test('without stream_data json (by name) there is no 仅音频', () async {
      var data = stream4();
      pullDataOf(data)['stream_data'] = '';
      var list = await site.getPlayQualites(detail: detailOf(data));
      expect(list.any((e) => e.audioOnly), isFalse);
    });

    test('no video tiers: no 仅音频 either', () async {
      var data = stream4();
      pullDataOf(data)['options'] = {'qualities': []};
      expect(await site.getPlayQualites(detail: detailOf(data)), isEmpty);
    });
  });

  group('malformed entries', () {
    test('one bad entry is skipped, the rest stay', () async {
      var data = stream4();
      var qualities = pullDataOf(data)['options']['qualities'] as List;
      // 列表是从低到高排的，坏的一项后面是更高的档
      qualities.insert(1, {'name': null, 'sdk_key': 'sd', 'level': 2});
      qualities.insert(2, 'oops');
      qualities.insert(3, {'name': '', 'sdk_key': 'sd', 'level': 2});
      (qualities.last as Map)['level'] = '4';
      var list = await site.getPlayQualites(detail: detailOf(data));
      expect(list.map((e) => '${e.quality}${e.sort}'), [
        '蓝光4',
        '超清3',
        '高清2',
        '标清1',
        '仅音频-1',
      ]);
    });

    test('a non-map stream entry skips only that tier', () async {
      var data = stream4();
      var streamData = json.decode(pullDataOf(data)['stream_data']) as Map;
      streamData['data']['hd'] = 'oops';
      pullDataOf(data)['stream_data'] = json.encode(streamData);
      expect((await qualitiesOf(data)).keys, ['蓝光', '高清', '标清']);
    });

    test('no qualities list gives an empty list', () async {
      var data = stream4();
      pullDataOf(data)['options'] = {'qualities': 'oops'};
      expect(await qualitiesOf(data), isEmpty);
      expect(await qualitiesOf({}), isEmpty);
    });
  });

  group('getAvPlayerUrls', () {
    test('same tier: no servedQuality', () async {
      var data = stream4();
      var list = await site.getPlayQualites(detail: detailOf(data));
      var result = await site.getAvPlayerUrls(
        detail: detailOf(data),
        quality: list.firstWhere((e) => e.quality == '高清'),
      );
      expect(result!.urls.map(fileOf), ['${s}_sd.m3u8']);
      expect(result.servedQuality, isNull);
      expect(result.servedNote, isNull);
    });

    test('HEVC tier: reports the H.264 tier really used', () async {
      var data = stream4();
      var qualities = pullDataOf(data)['options']['qualities'] as List;
      (qualities[1] as Map)['v_codec'] = '265';
      var list = await site.getPlayQualites(detail: detailOf(data));
      var result = await site.getAvPlayerUrls(
        detail: detailOf(data),
        quality: list.firstWhere((e) => e.quality == '高清'),
      );
      expect(result!.urls.map(fileOf), ['${s}_or4.m3u8']);
      expect(result.servedQuality, '蓝光');
      expect(result.servedNote, '画中画不支持 HEVC 编码，已改用 H.264 编码的一档');
    });

    test('H.264 tier without HLS: the note does not say HEVC', () async {
      var data = stream4();
      var list = await site.getPlayQualites(detail: detailOf(data));
      var streamData = json.decode(pullDataOf(data)['stream_data']) as Map;
      (streamData['data']['sd']['main'] as Map)['hls'] = '';
      pullDataOf(data)['stream_data'] = json.encode(streamData);
      var result = await site.getAvPlayerUrls(
        detail: detailOf(data),
        quality: list.firstWhere((e) => e.quality == '高清'),
      );
      expect(result!.urls.map(fileOf), ['${s}_or4.m3u8']);
      expect(result.servedQuality, '蓝光');
      expect(result.servedNote, '所选清晰度没有可用于画中画的地址');
    });

    test('HEVC tier without stream_data json: H.264 tier by name', () async {
      var data = stream4();
      var qualities = pullDataOf(data)['options']['qualities'] as List;
      // 列表从低到高：标清、高清、超清、蓝光
      (qualities.last as Map)['v_codec'] = '265';
      pullDataOf(data)['stream_data'] = r'$13';
      var list = await site.getPlayQualites(detail: detailOf(data));
      var result = await site.getAvPlayerUrls(
        detail: detailOf(data),
        quality: list.firstWhere((e) => e.quality == '蓝光'),
      );
      expect(result!.urls.map(fileOf), ['${s}_hd.m3u8']);
      expect(result.servedQuality, '超清');
      expect(result.servedNote, '画中画不支持 HEVC 编码，已改用 H.264 编码的一档');
    });

    test('all tiers HEVC: null, the HEVC m3u8 is not handed over', () async {
      // 没有 H.264 的一档可改用：返回 null，App 改用 mpv 画中画
      for (var streamData in [null, r'$13']) {
        var data = stream4();
        if (streamData != null) {
          pullDataOf(data)['stream_data'] = streamData;
        }
        for (var q in pullDataOf(data)['options']['qualities'] as List) {
          (q as Map)['v_codec'] = '265';
        }
        // 仅音频（有 stream_data 时有这一档）另外测
        var list = [
          for (var q in await site.getPlayQualites(detail: detailOf(data)))
            if (!q.audioOnly) q,
        ];
        expect(list.map((e) => e.quality), ['蓝光', '超清', '高清', '标清']);
        for (var quality in list) {
          expect(
            (quality.data as List).where((e) => '$e'.contains('.m3u8')),
            isNotEmpty,
          );
          var result = await site.getAvPlayerUrls(
            detail: detailOf(data),
            quality: quality,
          );
          expect(result, isNull, reason: '${quality.quality} $streamData');
        }
      }
    });

    test('H.264 tier without room data: list m3u8 is still used', () async {
      // 不是 HEVC 时照旧退回清晰度列表里的 m3u8
      var data = stream4();
      var list = await site.getPlayQualites(detail: detailOf(data));
      var quality = list.firstWhere((e) => e.quality == '高清');
      var result = await site.getAvPlayerUrls(
        detail: detailOf({}),
        quality: quality,
      );
      expect(result!.urls.map(fileOf), ['${s}_sd.m3u8']);
      expect(result.servedQuality, isNull);
    });
  });
}
