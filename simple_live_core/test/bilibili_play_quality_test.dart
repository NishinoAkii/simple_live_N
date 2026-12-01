import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

// getRoomPlayInfo 的清晰度（parseBiliQualities 读的是返回里的 data）：
// 结构不全（直播间换流、刚下播）时是空列表，不抛错

void main() {
  test('清晰度名字按 g_qn_desc，没有名字的是未知清晰度加 qn', () {
    var list = parseBiliQualities({
      'playurl_info': {
        'playurl': {
          'g_qn_desc': [
            {'qn': 10000, 'desc': '原画'},
            {'qn': '400', 'desc': '蓝光'},
          ],
          'stream': [
            {
              'format': [
                {
                  'codec': [
                    {
                      'accept_qn': [10000, 400, 250],
                    },
                  ],
                },
              ],
            },
          ],
        },
      },
    });
    expect(list.map((e) => e.quality), ['原画', '蓝光', '未知清晰度（250）']);
    expect(list.map((e) => e.data), [10000, 400, 250]);
  });

  test('结构不全时是空列表', () {
    expect(parseBiliQualities(null), isEmpty);
    expect(parseBiliQualities(const {}), isEmpty);
    expect(parseBiliQualities({'playurl_info': null}), isEmpty);
    expect(
      parseBiliQualities({
        'playurl_info': {
          'playurl': {'g_qn_desc': null, 'stream': []},
        },
      }),
      isEmpty,
    );
    expect(
      parseBiliQualities({
        'playurl_info': {
          'playurl': {
            'stream': [
              {'format': null},
              {
                'format': [
                  {'codec': 'x'},
                ],
              },
            ],
          },
        },
      }),
      isEmpty,
    );
    expect(parseBiliQualities('<html>'), isEmpty);
  });
}
