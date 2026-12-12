import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/open_link.dart';
import 'package:simple_live_app/modules/mine/parse/parse_controller.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/open_link_service.dart';
import 'package:simple_live_app/services/sync_compat.dart';

/// 本 App 的 URL Scheme
const _s = OpenLink.scheme;

/// 短链接按表里的地址“跳转”，不联网（b23.tv、v.douyin.com 都不碰）
class _FakeRedirects extends ParseController {
  _FakeRedirects(this.redirects);

  final Map<String, String> redirects;
  final List<String> asked = [];

  @override
  Future<String> getLocation(String url) async {
    asked.add(url);
    return redirects[url] ?? "";
  }
}

const _douyinShare = "8- #在抖音，记录美好生活#【某主播】正在直播，来和我一起支持Ta吧。"
    "复制下方链接，打开【抖音】，直接观看直播！ https://v.douyin.com/iRNBho6u/ 4@3.com :8pm";
const _douyinVideoStyle = "长按复制此条消息，打开抖音搜索，查看TA的更多作品。"
    "https://v.douyin.com/iABCdEf/复制此链接，打开Dou音搜索，直接观看视频！";
const _biliShare = "【某某的直播间】哔哩哔哩直播，二次元弹幕直播平台 https://b23.tv/AbCdEfG";
const _biliLive = "https://live.bilibili.com/21452505?broadcast_type=0"
    "&is_room_feed=1&live_from=86001";
const _huyaShare = "【虎牙直播】某某正在直播《英雄联盟》，快来一起看吧~"
    "https://m.huya.com/kpl?shareid=123&shareUid=456";
const _douyuShare =
    "我正在斗鱼看【某某】的直播，快来一起看吧！https://www.douyu.com/9999?dyshid=0-abc";
const _twitchShare = "Check out xQc on Twitch! https://www.twitch.tv/xqc.";
const _youtubeShare = "看直播 https://youtube.com/live/jfKfPfyJRdk?si=AbC_dEf 快来";

void main() {
  group("从分享文字里找链接", () {
    test("each platform's share text", () {
      expect(OpenLink.findLink(_douyinShare), "https://v.douyin.com/iRNBho6u/");
      expect(OpenLink.findLink(_douyinVideoStyle),
          "https://v.douyin.com/iABCdEf/");
      expect(OpenLink.findLink(_biliShare), "https://b23.tv/AbCdEfG");
      expect(OpenLink.findLink("看这个 $_biliLive 。"), _biliLive);
      expect(OpenLink.findLink(_huyaShare),
          "https://m.huya.com/kpl?shareid=123&shareUid=456");
      expect(OpenLink.findLink(_douyuShare),
          "https://www.douyu.com/9999?dyshid=0-abc");
      expect(OpenLink.findLink(_twitchShare), "https://www.twitch.tv/xqc");
      expect(OpenLink.findLink(_youtubeShare),
          "https://youtube.com/live/jfKfPfyJRdk?si=AbC_dEf");
      expect(OpenLink.findLink("youtu.be/x（https://youtu.be/jfKfPfyJRdk）"),
          "https://youtu.be/jfKfPfyJRdk");
    });

    test("trailing punctuation and brackets", () {
      expect(OpenLink.findLink("(see https://www.youtube.com/@LofiGirl/live)"),
          "https://www.youtube.com/@LofiGirl/live");
      expect(OpenLink.findLink("https://zh.wikipedia.org/wiki/A_(B)."),
          "https://zh.wikipedia.org/wiki/A_(B)");
      expect(OpenLink.findLink("\"https://www.douyu.com/1\","),
          "https://www.douyu.com/1");
    });

    test("the first link wins, scheme letters are case-insensitive", () {
      expect(
        OpenLink.findLink("a HTTPS://www.huya.com/1 b https://www.douyu.com/2"),
        "HTTPS://www.huya.com/1",
      );
    });

    test("no link", () {
      expect(OpenLink.findLink(""), isNull);
      expect(OpenLink.findLink("英雄联盟"), isNull);
      expect(OpenLink.findLink("https:// 空的"), isNull);
      expect(OpenLink.findLink("mail@example.com"), isNull);
    });

    test("resolve keeps single words for the parser and drops sentences", () {
      expect(OpenLink.resolve(_douyinShare),
          const OpenLinkTarget.link("https://v.douyin.com/iRNBho6u/"));
      expect(OpenLink.resolve("  @LofiGirl "),
          const OpenLinkTarget.link("@LofiGirl"));
      expect(OpenLink.resolve("live.bilibili.com/123"),
          const OpenLinkTarget.link("live.bilibili.com/123"));
      expect(OpenLink.resolve("随便 说 几句"), isNull);
      expect(OpenLink.resolve("   "), isNull);
      expect(OpenLink.resolve("x" * (OpenLink.maxText + 1)), isNull);
    });
  });

  group("本 App 的链接", () {
    String open(String text) =>
        "${OpenLink.scheme}://open?url=${Uri.encodeComponent(text)}";

    test("open with an encoded link or share text", () {
      expect(
        OpenLink.parseScheme(open("https://live.bilibili.com/21452505")),
        const OpenLinkTarget.link("https://live.bilibili.com/21452505"),
      );
      expect(OpenLink.parseScheme(open(_biliShare)),
          const OpenLinkTarget.link("https://b23.tv/AbCdEfG"));
      expect(
          OpenLink.parseScheme(open(_huyaShare)),
          const OpenLinkTarget.link(
              "https://m.huya.com/kpl?shareid=123&shareUid=456"));
      expect(OpenLink.parseScheme(open("@LofiGirl")),
          const OpenLinkTarget.link("@LofiGirl"));
      // 编码后的链接后面还有别的参数
      expect(
        OpenLink.parseScheme(
            "${open("https://www.douyu.com/9999?a=1&b=2")}&from=shortcut"),
        const OpenLinkTarget.link("https://www.douyu.com/9999?a=1&b=2"),
      );
    });

    test("open with a link that was not encoded", () {
      expect(
        OpenLink.parseScheme("$_s://open?url=https://www.huya.com/kpl?a=1&b=2"),
        const OpenLinkTarget.link("https://www.huya.com/kpl?a=1&b=2"),
      );
      expect(
        OpenLink.parseScheme(
            "${_s.toUpperCase()}://OPEN/?url=https://www.twitch.tv/xqc"),
        const OpenLinkTarget.link("https://www.twitch.tv/xqc"),
      );
    });

    test("room", () {
      expect(OpenLink.parseScheme("$_s://room?site=douyu&id=9999"),
          const OpenLinkTarget.room("douyu", "9999"));
      expect(
          OpenLink.parseScheme(
              "$_s://room?site=youtube&roomId=UCSJ4gkVC6NrvII8umztf0Ow"),
          const OpenLinkTarget.room("youtube", "UCSJ4gkVC6NrvII8umztf0Ow"));
      expect(
          OpenLink.parseScheme(
              "$_s://room?site=huya&id=${Uri.encodeComponent("中文 名")}"),
          const OpenLinkTarget.room("huya", "中文 名"));
    });

    test("wrong or incomplete links", () {
      for (var link in [
        "$_s://open",
        "$_s://open?url=",
        "$_s://open?url=${Uri.encodeComponent("随便 说 几句")}",
        // url 里不能再套本 App 的链接
        open("$_s://room?site=douyu&id=1"),
        "$_s://open?url=$_s://open?url=x",
        "$_s://room?site=douyu",
        "$_s://room?id=1",
        "$_s://room?site=douyu&id=%E4%",
        "$_s://room?site=douyu&id=${"1" * (OpenLink.maxId + 1)}",
        "$_s://other?site=douyu&id=1",
        "other://room?site=douyu&id=1",
        "https://www.douyu.com/1",
      ]) {
        expect(OpenLink.parseScheme(link), isNull, reason: link);
      }
    });

    test("resolve finds the app link inside text", () {
      expect(OpenLink.resolve("打开 $_s://room?site=huya&id=kpl 看看"),
          const OpenLinkTarget.room("huya", "kpl"));
      expect(OpenLink.resolve("$_s://room?site=huya"), isNull);
    });

    test("Windows launch arguments", () {
      var link = open("https://www.douyu.com/9999");
      expect(OpenLinkService.launchText([link]), link);
      expect(OpenLinkService.launchText(["https://www.huya.com/kpl"]),
          "https://www.huya.com/kpl");
      expect(OpenLinkService.launchText([]), isNull);
      expect(OpenLinkService.launchText(["--verbose"]), isNull);
      expect(OpenLinkService.launchText(["hello"]), isNull);
    });
  });

  group("启动时排着的链接", () {
    test("waits for the main page, keeps the newest three, keeps the order",
        () async {
      var seen = <String>[];
      var queue = OpenLinkQueue((text) async => seen.add(text));
      for (var text in ["a", "b", " ", "c", "d"]) {
        queue.add(text);
      }
      await Future<void>.delayed(Duration.zero);
      expect(seen, isEmpty);
      expect(queue.pending, ["b", "c", "d"]);
      queue.markReady();
      await queue.idle;
      expect(seen, ["b", "c", "d"]);
      expect(queue.pending, isEmpty);
      queue.add("e");
      queue.markReady();
      await queue.idle;
      expect(seen, ["b", "c", "d", "e"]);
    });

    test("one at a time; a failure does not stop the rest", () async {
      var seen = <String>[];
      var first = Completer<void>();
      var queue = OpenLinkQueue((text) async {
        seen.add("start $text");
        if (text == "a") {
          await first.future;
        }
        if (text == "b") {
          throw StateError("b");
        }
        seen.add("end $text");
      })
        ..markReady();
      queue.add("a");
      queue.add("b");
      queue.add("c");
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(seen, ["start a"]);
      first.complete();
      await queue.idle;
      expect(seen, ["start a", "end a", "start b", "start c", "end c"]);
    });
  });

  group("打开链接", () {
    var service = OpenLinkService.instance;
    late List<String> toasts;
    late List<String> entered;
    late _FakeRedirects parser;

    setUp(() {
      toasts = [];
      entered = [];
      parser = _FakeRedirects({
        "https://b23.tv/AbCdEfG":
            "https://live.bilibili.com/21452505?broadcast_type=0",
        "https://v.douyin.com/iRNBho6u/":
            "https://webcast.amemv.com/douyin/webcast/reflow/7412345678901234567?u_code=x",
      });
      service.parser = () => parser;
      service.toast = toasts.add;
      service.enter = (site, roomId) => entered.add("${site.id} $roomId");
    });

    test("share texts open their rooms without going online", () async {
      for (var text in [
        _biliShare,
        _douyinShare,
        _biliLive,
        _huyaShare,
        _douyuShare,
        _twitchShare,
        "$_s://room?site=douyu&id=9999",
        "$_s://open?url=${Uri.encodeComponent(_biliShare)}",
      ]) {
        await service.open(text);
      }
      expect(entered, [
        "bilibili 21452505",
        "douyin 7412345678901234567",
        "bilibili 21452505",
        "huya kpl",
        "douyu 9999",
        "twitch xqc",
        "douyu 9999",
        "bilibili 21452505",
      ]);
      expect(toasts, isEmpty);
      expect(parser.asked, [
        "https://b23.tv/AbCdEfG",
        "https://v.douyin.com/iRNBho6u/",
        "https://b23.tv/AbCdEfG",
      ]);
    });

    test("unknown links and sites are reported", () async {
      await service.open("随便 说 几句");
      await service.open("https://example.com/abc");
      await service.open("$_s://room?site=nowhere&id=1");
      await service.open("https://b23.tv/Unknown");
      expect(entered, isEmpty);
      expect(toasts, [
        "认不出这个链接",
        "认不出这个链接",
        "找不到平台：nowhere",
        "认不出这个链接",
      ]);
    });

    test("a douyin short link without the trailing slash", () async {
      parser = _FakeRedirects({
        "https://v.douyin.com/iRNBho6u":
            "https://live.douyin.com/123456789?from=share",
      });
      await service.open("https://v.douyin.com/iRNBho6u");
      expect(entered, ["douyin 123456789"]);
    });
  });

  test("ParseLinkError messages are shown as they are", () async {
    var toasts = <String>[];
    var service = OpenLinkService.instance;
    service.toast = toasts.add;
    service.parser = () => _Failing();
    await service.open("https://www.youtube.com/@nobody");
    expect(toasts, ["找不到"]);
  });

  group("正在看直播时收到链接", () {
    test("开着“直接切换”：直接换，不问", () async {
      var asked = 0;
      Future<bool> ask() async {
        asked++;
        return false;
      }

      expect(
          await OpenLinkService.switchesRoom(direct: true, ask: ask), isTrue);
      expect(asked, 0);
    });

    test("关着：先问，按回答换或不换", () async {
      expect(
        await OpenLinkService.switchesRoom(
            direct: false, ask: () async => true),
        isTrue,
      );
      expect(
        await OpenLinkService.switchesRoom(
            direct: false, ask: () async => false),
        isFalse,
      );
    });

    test("设置默认开着，随同步走（不是只在本机）", () {
      expect(SyncCompat.forkSettingKeys,
          contains(LocalStorageService.kOpenLinkSwitchRoom));
      expect(
          SyncCompat.isLocalOnlySetting(
              LocalStorageService.kOpenLinkSwitchRoom),
          isFalse);
      expect(AppSettingsController().openLinkSwitchRoom.value, isTrue);
    });
  });
}

class _Failing extends ParseController {
  @override
  Future<List> parse(String url) async => throw ParseLinkError("找不到");
}
