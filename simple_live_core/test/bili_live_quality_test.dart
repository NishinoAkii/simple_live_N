import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:test/test.dart';

// 直播间清晰度和播放地址：current_qn 与请求的 qn 对比、线路不混档、只取 H.264、
// 出错时的处理。数据都是编的，地址用占位主机，不访问网络

/// 假的 HTTP：getRoomPlayInfo 返回编好的结果，记录请求，不访问网络
class BiliPlayFakeAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Object? reply;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (!options.uri.path.endsWith('/getRoomPlayInfo')) {
      return ResponseBody.fromString('not found', 404);
    }
    return ResponseBody.fromString(
      jsonEncode(reply),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const _desc = [
  {'qn': 20000, 'desc': '4K'},
  {'qn': 10000, 'desc': '原画'},
  {'qn': 400, 'desc': '蓝光'},
  {'qn': 250, 'desc': '超清'},
  {'qn': 150, 'desc': '高清'},
];

Map _codec(
  String name,
  int? qn,
  String path, {
  List<Object> accept = const [10000, 400, 250, 150],
  List<String> hosts = const ['https://a.example'],
}) => {
  'codec_name': name,
  'current_qn': ?qn,
  'accept_qn': accept,
  'base_url': path,
  'url_info': [
    for (var (i, host) in hosts.indexed) {'host': host, 'extra': 'k=$i'},
  ],
};

Map _format(String name, List<Map> codecs) => {
  'format_name': name,
  'codec': codecs,
};

Map _stream(String protocol, List<Map> formats) => {
  'protocol_name': protocol,
  'format': formats,
};

Map _data(List<Map> streams, {List<Map> desc = _desc}) => {
  'playurl_info': {
    'playurl': {'g_qn_desc': desc, 'stream': streams},
  },
};

/// 常见的网页端结构：FLV、TS、fMP4 各一路，[flv]、[ts]、[fmp4] 是各自给的 qn
Map _room({int? flv = 10000, int? ts = 10000, int? fmp4 = 10000}) => _data([
  _stream('http_stream', [
    _format('flv', [
      _codec(
        'avc',
        flv,
        '/live/1_$flv.flv?',
        hosts: ['https://cn-flv.example', 'https://x1.mcdn.example'],
      ),
    ]),
  ]),
  _stream('http_hls', [
    _format('ts', [
      _codec('avc', ts, '/live/1_${ts}_ts/index.m3u8?'),
      _codec('hevc', ts, '/live/1_${ts}_h265/index.m3u8?'),
    ]),
    _format('fmp4', [
      _codec('hevc', fmp4, '/live/1_${fmp4}_h265/index.m3u8?'),
      _codec('avc', fmp4, '/live/1_$fmp4/index.m3u8?'),
    ]),
  ]),
]);

void main() {
  group('parseBiliQualities', () {
    test('列表取第一个 H.264 编码，不取排在前面的 HEVC', () {
      var data = _data([
        _stream('http_hls', [
          _format('fmp4', [
            _codec('hevc', 10000, '/h', accept: [20000, 10000, 400]),
            _codec('avc', 10000, '/a', accept: [10000, 400]),
          ]),
        ]),
      ]);
      var list = parseBiliQualities(data);
      expect(list.map((e) => e.quality), ['原画', '蓝光']);
      expect(list.map((e) => e.data), [10000, 400]);
    });

    test('H.264 在后面的 stream 里也能找到', () {
      var data = _data([
        _stream('http_stream', [
          _format('flv', [
            _codec('hevc', 10000, '/h', accept: [20000, 10000]),
          ]),
        ]),
        _stream('http_hls', [
          _format('ts', [
            _codec('avc', 10000, '/a', accept: [10000, 250]),
          ]),
        ]),
      ]);
      expect(parseBiliQualities(data).map((e) => e.data), [10000, 250]);
    });

    test('按 qn 从高到低排', () {
      var data = _data([
        _stream('http_stream', [
          _format('flv', [
            _codec('avc', 150, '/a', accept: [150, 250, 400, 10000]),
          ]),
        ]),
      ]);
      expect(parseBiliQualities(data).map((e) => e.quality), [
        '原画',
        '蓝光',
        '超清',
        '高清',
      ]);
    });

    test('两项不会同名：没有名字的带 qn，名字重复的后一项带 qn', () {
      var data = _data(
        [
          _stream('http_stream', [
            _format('flv', [
              _codec('avc', 10000, '/a', accept: [10000, 402, 401, 400, 250]),
            ]),
          ]),
        ],
        desc: [
          {'qn': 10000, 'desc': '原画'},
          {'qn': 400, 'desc': '蓝光'},
          {'qn': 250, 'desc': '蓝光'},
        ],
      );
      var names = parseBiliQualities(data).map((e) => e.quality).toList();
      expect(names, [
        '原画',
        '未知清晰度（402）',
        '未知清晰度（401）',
        '蓝光',
        '蓝光（250）',
      ]);
      expect(names.toSet().length, names.length);
    });

    test('字符串的 qn 统一成 int，名字照样对得上', () {
      var data = _data(
        [
          _stream('http_stream', [
            _format('flv', [
              _codec('avc', 10000, '/a', accept: ['10000', '400', 'x']),
            ]),
          ]),
        ],
        desc: [
          {'qn': '10000', 'desc': '原画'},
          {'qn': 400, 'desc': '蓝光'},
        ],
      );
      var list = parseBiliQualities(data);
      expect(list.map((e) => e.quality), ['原画', '蓝光']);
      expect(list.map((e) => e.data), [10000, 400]);
      expect(list.first.data, isA<int>());
    });

    test('整个返回先经 biliRoomPlayData 取出 data，结果相同', () {
      var data = _room();
      expect(
        parseBiliQualities(
          biliRoomPlayData({'code': 0, 'data': data}),
        ).map((e) => e.quality),
        parseBiliQualities(data).map((e) => e.quality),
      );
    });
  });

  group('parseBiliPlayUrls', () {
    test('只取 FLV 和 fMP4 的 H.264，不要 TS 和 HEVC，mcdn 在后', () {
      expect(parseBiliPlayUrls(_room(), qn: 10000), [
        'https://cn-flv.example/live/1_10000.flv?k=0',
        'https://a.example/live/1_10000/index.m3u8?k=0',
        'https://x1.mcdn.example/live/1_10000.flv?k=1',
      ]);
      // 不给 qn 时取给出的最高一档，同以前
      expect(parseBiliPlayUrls(_room()), parseBiliPlayUrls(_room(), qn: 10000));
    });

    test('FLV 和 fMP4 给的 qn 不同时只留请求的那一档', () {
      var data = _room(flv: 10000, fmp4: 400);
      expect(parseBiliPlayUrls(data, qn: 10000), [
        'https://cn-flv.example/live/1_10000.flv?k=0',
        'https://x1.mcdn.example/live/1_10000.flv?k=1',
      ]);
      expect(parseBiliPlayUrls(data, qn: 400), [
        'https://a.example/live/1_400/index.m3u8?k=0',
      ]);
      expect(biliServedQn(data, 10000), isNull);
      expect(biliServedQn(data, 400), isNull);
    });

    test('都不是请求的那一档时只留给出的最高一档', () {
      var data = _room(flv: 250, fmp4: 400);
      expect(parseBiliPlayUrls(data, qn: 10000), [
        'https://a.example/live/1_400/index.m3u8?k=0',
      ]);
      expect(biliServedQn(data, 10000), 400);
      // 请求的 qn 是字符串也能对上
      expect(biliServedQn(data, '400'), isNull);
    });

    test('TS 的 current_qn 不影响 mpv 的判断', () {
      var data = _room(flv: 10000, ts: 150, fmp4: 10000);
      expect(biliServedQn(data, 10000), isNull);
    });

    test('接口没写 current_qn 时线路全留，不报降档', () {
      var data = _room(flv: null, ts: null, fmp4: null);
      expect(parseBiliPlayUrls(data, qn: 10000), hasLength(3));
      expect(biliServedQn(data, 10000), isNull);
    });

    test('请求的那一档没有地址时用有地址的一档', () {
      for (var empty in [
        _codec('avc', 10000, '/live/1_10000/index.m3u8?', hosts: []),
        _codec('avc', 10000, '', hosts: ['https://a.example']),
      ]) {
        var data = _data([
          _stream('http_stream', [
            _format('flv', [_codec('avc', 150, '/live/1_150.flv?')]),
          ]),
          _stream('http_hls', [
            _format('fmp4', [empty]),
          ]),
        ]);
        expect(parseBiliPlayUrls(data, qn: 10000), [
          'https://a.example/live/1_150.flv?k=0',
        ]);
        expect(biliServedQn(data, 10000), 150);
        var play = parseBiliLivePlayUrl(data, 10000);
        expect(play.urls, hasLength(1));
        expect(play.servedQuality, '高清');
      }
    });

    test('HLS：请求的那一档 fMP4 没有地址时用 TS 的一档', () {
      var data = _data([
        _stream('http_hls', [
          _format('fmp4', [
            _codec('avc', 10000, '/live/1_10000/index.m3u8?', hosts: []),
          ]),
          _format('ts', [_codec('avc', 400, '/live/1_400_ts/index.m3u8?')]),
        ]),
      ]);
      expect(parseBiliLiveHlsUrls(data, qn: 10000), [
        'https://a.example/live/1_400_ts/index.m3u8?k=0',
      ]);
      var play = parseBiliLivePlayUrl(data, 10000, hls: true);
      expect(play.servedQuality, '蓝光');
    });

    test('没有请求的那一档时取最接近的：不高于请求的最高一档', () {
      // 请求高清，FLV 给超清、fMP4 给原画：取超清，FLV 线路留着
      var data = _room(flv: 250, ts: 250, fmp4: 10000);
      expect(parseBiliPlayUrls(data, qn: 150), [
        'https://cn-flv.example/live/1_250.flv?k=0',
        'https://x1.mcdn.example/live/1_250.flv?k=1',
      ]);
      expect(biliServedQn(data, 150), 250);
      var play = parseBiliLivePlayUrl(data, 150);
      expect(play.servedQuality, '超清');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
      // 请求蓝光，给了超清和原画：取不高于蓝光的超清
      expect(biliServedQn(data, 400), 250);
      // 请求原画，只给了高清和超清：取超清
      expect(biliServedQn(_room(flv: 150, fmp4: 250), 10000), 250);
      // 都比请求的高：取最低的一档
      expect(biliServedQn(_room(flv: 400, fmp4: 250), 80), 250);
    });

    test('给的就是请求的那一档时，没写 current_qn 的线路也留着', () {
      var data = _room(flv: null, ts: 10000, fmp4: 10000);
      var urls = parseBiliPlayUrls(data, qn: 10000);
      expect(urls, [
        'https://a.example/live/1_10000/index.m3u8?k=0',
        'https://cn-flv.example/live/1_null.flv?k=0',
        'https://x1.mcdn.example/live/1_null.flv?k=1',
      ]);
      // 交给播放器的顺序仍是 FLV 在前
      var play = parseBiliLivePlayUrl(data, 10000);
      expect(play.urls.first, 'https://cn-flv.example/live/1_null.flv?k=0');
      expect(play.servedQuality, isNull);
      // 换成别的一档时，不知道是哪一档的线路不混进来
      var lower = _room(flv: null, ts: 400, fmp4: 400);
      expect(parseBiliPlayUrls(lower, qn: 10000), [
        'https://a.example/live/1_400/index.m3u8?k=0',
      ]);
      expect(parseBiliLivePlayUrl(lower, 10000).servedQuality, '蓝光');
    });

    test('没有 H.264 时 mpv 用 HEVC 的线路，AVPlayer 仍不要', () {
      var data = _data([
        _stream('http_stream', [
          _format('flv', [_codec('hevc', 10000, '/live/1_h265.flv?')]),
        ]),
        _stream('http_hls', [
          _format('fmp4', [
            _codec('hevc', 10000, '/live/1_h265/index.m3u8?'),
          ]),
        ]),
      ]);
      expect(parseBiliQualities(data).map((e) => e.data), [
        10000,
        400,
        250,
        150,
      ]);
      var play = parseBiliLivePlayUrl(data, 10000);
      expect(play.urls, [
        'https://a.example/live/1_h265.flv?k=0',
        'https://a.example/live/1_h265/index.m3u8?k=0',
      ]);
      expect(play.servedQuality, isNull);
      expect(parseBiliLivePlayUrl(data, 400).servedQuality, '原画');
      expect(parseBiliLiveHlsUrls(data, qn: 10000), isEmpty);
    });

    test('有能播的 H.264 时不混入 HEVC', () {
      var data = _data([
        _stream('http_stream', [
          _format('flv', [
            _codec('hevc', 10000, '/live/1_h265.flv?'),
            _codec('avc', 10000, '/live/1.flv?'),
          ]),
        ]),
      ]);
      expect(parseBiliPlayUrls(data, qn: 10000), [
        'https://a.example/live/1.flv?k=0',
      ]);
    });
  });

  group('biliPlayInfoHasQn（页面里的播放信息能不能直接用）', () {
    test('只看 mpv 要播的线路给的是不是这一档', () {
      expect(biliPlayInfoHasQn(_room(), 10000), isTrue);
      expect(biliPlayInfoHasQn(_room(), '10000'), isTrue);
      expect(biliPlayInfoHasQn(_room(), 400), isFalse);
      // 只有 TS 是原画：mpv 播不到原画，要重新请求
      expect(
        biliPlayInfoHasQn(_room(flv: 400, ts: 10000, fmp4: 400), 10000),
        isFalse,
      );
      // 不知道给的是哪一档时不用
      expect(
        biliPlayInfoHasQn(_room(flv: null, ts: null, fmp4: null), 10000),
        isFalse,
      );
      expect(biliPlayInfoHasQn(const {}, 10000), isFalse);
      expect(biliPlayInfoHasQn(_room(), null), isFalse);
    });
  });

  group('parseBiliLivePlayUrl', () {
    test('给的就是请求的那一档时 servedQuality 为 null', () {
      var play = parseBiliLivePlayUrl(_room(), 10000);
      expect(play.urls, hasLength(3));
      expect(play.servedQuality, isNull);
      expect(play.servedNote, isNull);
    });

    test('请求原画、只给了高清：名字是高清，没登录时提示登录', () {
      var play = parseBiliLivePlayUrl(
        _room(flv: 150, ts: 150, fmp4: 150),
        10000,
        headers: const {'referer': 'r'},
      );
      expect(play.urls.first, 'https://cn-flv.example/live/1_150.flv?k=0');
      expect(play.urls.every((e) => e.contains('_150')), isTrue);
      expect(play.servedQuality, '高清');
      expect(play.servedNote, '哔哩哔哩没有提供所选清晰度，登录后可能可用');
      expect(play.headers, {'referer': 'r'});
    });

    test('已登录时不提示登录', () {
      var play = parseBiliLivePlayUrl(
        _room(flv: 150, ts: 150, fmp4: 150),
        10000,
        loggedIn: true,
      );
      expect(play.servedQuality, '高清');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
    });

    test('登录被拒、照游客读到的低一档：说明登录未生效', () {
      var play = parseBiliLivePlayUrl(
        _room(flv: 400, ts: 400, fmp4: 400),
        10000,
        loggedIn: true,
        loginFailed: true,
      );
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, '哔哩哔哩登录未生效，已按游客播放，可重新登录后再试');
    });

    test('给的比请求的高时也说明，不提示登录', () {
      var play = parseBiliLivePlayUrl(_room(flv: 250, ts: 250, fmp4: 250), 150);
      expect(play.servedQuality, '超清');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
    });

    test('给的 qn 没有名字时是未知清晰度加 qn', () {
      var play = parseBiliLivePlayUrl(_room(flv: 401, ts: 401, fmp4: 401), 400);
      expect(play.servedQuality, '未知清晰度（401）');
    });

    test('servedQuality 与清晰度列表里的写法相同', () {
      var data = _data(
        [
          _stream('http_stream', [
            _format('flv', [
              _codec('avc', 250, '/a.flv?', accept: [10000, 400, 250]),
            ]),
          ]),
        ],
        desc: [
          {'qn': 10000, 'desc': '原画'},
          {'qn': 400, 'desc': '蓝光'},
          {'qn': 250, 'desc': '蓝光'},
        ],
      );
      var play = parseBiliLivePlayUrl(data, 10000);
      expect(play.servedQuality, '蓝光（250）');
      expect(
        parseBiliQualities(data).map((e) => e.quality),
        contains(play.servedQuality),
      );
    });

    test('没有地址时不报降档', () {
      var play = parseBiliLivePlayUrl({'playurl_info': null}, 10000);
      expect(play.urls, isEmpty);
      expect(play.servedQuality, isNull);
    });

    test('HLS（AVPlayer）：fMP4 和 TS 不混档，降档同样说明', () {
      var data = _room(flv: 10000, ts: 400, fmp4: 250);
      expect(parseBiliLiveHlsUrls(data, qn: 250), [
        'https://a.example/live/1_250/index.m3u8?k=0',
      ]);
      var play = parseBiliLivePlayUrl(data, 10000, hls: true);
      expect(play.urls, ['https://a.example/live/1_400_ts/index.m3u8?k=0']);
      expect(play.servedQuality, '蓝光');
      // mpv 那边 FLV 给的就是原画
      expect(parseBiliLivePlayUrl(data, 10000).servedQuality, isNull);
    });
  });

  group('biliRoomPlayData', () {
    test('code 不为 0 时抛 CoreError，用接口的 message', () {
      expect(
        () => biliRoomPlayData({'code': -352, 'message': '风控校验失败'}),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', '风控校验失败'),
        ),
      );
      expect(
        () => biliRoomPlayData({'code': 19002005, 'message': ''}),
        throwsA(
          isA<CoreError>().having(
            (e) => e.message,
            'message',
            '读取播放地址失败(19002005)',
          ),
        ),
      );
    });

    test('message 只是个数字时用“读取播放地址失败(code)”', () {
      for (var message in ['-352', ' -352 ', '412']) {
        expect(
          () => biliRoomPlayData({'code': -352, 'message': message}),
          throwsA(
            isA<CoreError>().having(
              (e) => e.message,
              'message',
              '读取播放地址失败(-352)',
            ),
          ),
        );
      }
      // 有文字的 message 照用
      expect(
        () => biliRoomPlayData({'code': -352, 'message': '-352 风控'}),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', '-352 风控'),
        ),
      );
    });

    test('没有 data 或 playurl_info 时地址为空', () {
      expect(biliRoomPlayData({'code': 0, 'data': null}), isEmpty);
      expect(biliRoomPlayData('<html>'), isEmpty);
      var data = biliRoomPlayData({
        'code': 0,
        'data': {'live_status': 0, 'playurl_info': null},
      });
      expect(parseBiliPlayUrls(data, qn: 10000), isEmpty);
      expect(parseBiliQualities(data), isEmpty);
    });
  });

  group('getPlayUrls / getAvPlayerUrls（假 HTTP）', () {
    late HttpClientAdapter original;
    late BiliPlayFakeAdapter adapter;
    late BiliBiliSite site;
    var detail = LiveRoomDetail(
      roomId: '1',
      title: '',
      cover: '',
      userName: '',
      userAvatar: '',
      online: 0,
      status: true,
      url: '',
      introduction: '',
      notice: '',
      danmakuData: null,
    );
    var origin = LivePlayQuality(quality: '原画', data: 10000);

    setUp(() {
      original = HttpClient.instance.dio.httpClientAdapter;
      adapter = BiliPlayFakeAdapter();
      HttpClient.instance.dio.httpClientAdapter = adapter;
      // 已有 WBI 密钥，不读 nav
      BiliBiliSite.kImgKey = '7cd084941338484aae1ad9425b84077c';
      BiliBiliSite.kSubKey = '4932caff0ff746eab6f01bf08b70ac45';
      site = BiliBiliSite()
        ..buvid3 = 'fake-b3'
        ..buvid4 = 'fake-b4';
    });
    tearDown(() {
      HttpClient.instance.dio.httpClientAdapter = original;
      BiliBiliSite.kImgKey = '';
      BiliBiliSite.kSubKey = '';
    });

    test('降档时返回实际的名字和说明，请求里带所选的 qn', () async {
      adapter.reply = {
        'code': 0,
        'data': _room(flv: 150, ts: 150, fmp4: 150),
      };
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests.single.uri.queryParameters['qn'], '10000');
      expect(adapter.requests.single.uri.queryParameters['w_rid'], isNotEmpty);
      expect(play.urls, hasLength(3));
      expect(play.servedQuality, '高清');
      expect(play.servedNote, isNotNull);

      var av = await site.getAvPlayerUrls(detail: detail, quality: origin);
      expect(av!.urls, [
        'https://a.example/live/1_150/index.m3u8?k=0',
        'https://a.example/live/1_150_ts/index.m3u8?k=0',
      ]);
      expect(av.servedQuality, '高清');
    });

    test('清晰度列表：qn 为 int，从高到低', () async {
      adapter.reply = {'code': 0, 'data': _room()};
      var list = await site.getPlayQualites(detail: detail);
      expect(list.map((e) => e.data), [10000, 400, 250, 150]);
      expect(list.map((e) => e.quality), ['原画', '蓝光', '超清', '高清']);
      // 接着播原画时用这一份，不再请求
      var play = await site.getPlayUrls(detail: detail, quality: list.first);
      expect(adapter.requests, hasLength(1));
      expect(play.servedQuality, isNull);
    });

    test('playurl_info 为空时没有地址，不抛 NoSuchMethodError', () async {
      adapter.reply = {
        'code': 0,
        'data': {'live_status': 1, 'playurl_info': null},
      };
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(play.urls, isEmpty);
      expect(play.servedQuality, isNull);
      expect(
        await site.getAvPlayerUrls(detail: detail, quality: origin),
        isNull,
      );
    });

    test('code 不为 0 时抛 CoreError', () async {
      adapter.reply = {'code': -352, 'message': '风控校验失败', 'data': null};
      await expectLater(
        site.getPlayUrls(detail: detail, quality: origin),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', '风控校验失败'),
        ),
      );
      await expectLater(
        site.getAvPlayerUrls(detail: detail, quality: origin),
        throwsA(isA<CoreError>()),
      );
      await expectLater(
        site.getPlayQualites(detail: detail),
        throwsA(isA<CoreError>()),
      );
    });
  });
}
