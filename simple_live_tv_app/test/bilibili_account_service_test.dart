// 电视端保存的哔哩哔哩登录：启动时、扫码或同步后立即交给 BiliBiliSite，
// 不等在线账号校验；校验失败也不清掉。不联网：账号接口用 AccountFollowHttp 的假传输。
//   flutter test --no-pub test/bilibili_account_service_test.dart
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/services/bilibili_account_service.dart';
import 'package:simple_live_tv_app/services/local_storage_service.dart';

/// 测试用的 Cookie（不是真的）
const _saved = "SESSDATA=test-sessdata; bili_jct=test-jct; DedeUserID=41";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  var calls = <(Uri, Map<String, String>)>[];
  Completer<AccountFollowHttpResponse>? pending;

  BiliBiliSite site() =>
      Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite;

  Future<void> start(String saved) async {
    tmp = Directory.systemTemp.createTempSync("tv_bili_account_");
    Hive.init(tmp.path);
    await Get.put(LocalStorageService()).init();
    await LocalStorageService.instance.setValue(
      LocalStorageService.kBilibiliCookie,
      saved,
    );
  }

  setUp(() {
    calls.clear();
    pending = Completer<AccountFollowHttpResponse>();
    AccountFollowHttp.transport = (channel, method, url, headers, body) {
      calls.add((url, headers));
      return pending!.future;
    };
    site()
      ..cookie = ""
      ..userId = 0;
  });

  tearDown(() async {
    AccountFollowHttp.transport = null;
    Get.reset();
    await Hive.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test("保存的登录在账号校验返回之前就交给站点", () async {
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    // 校验还没返回：第一个直播间的请求已经带上登录
    expect(site().cookie, _saved);
    // uid 先取 Cookie 里的 DedeUserID，校验返回后以接口为准
    expect(site().userId, 41);
    expect(service.logined.value, isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.$1.host, "api.bilibili.com");
    expect(calls.single.$2["Cookie"], _saved);
    pending!.complete(
      const AccountFollowHttpResponse(
        200,
        '{"code":0,"data":{"mid":42,"uname":"tester"}}',
      ),
    );
    await pumpEventQueue();
    expect(site().userId, 42);
    expect(site().cookie, _saved);
    expect(service.name.value, "tester");
  });

  test("没有保存登录：站点不带 Cookie，不请求账号接口", () async {
    await start("");
    var service = Get.put(BiliBiliAccountService());
    expect(site().cookie, "");
    expect(service.logined.value, isFalse);
    expect(calls, isEmpty);
  });

  test("校验失败（网络未就绪）：不退出登录，站点照常带着 Cookie", () async {
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    AccountFollowHttp.transport = (channel, method, url, headers, body) async {
      calls.add((url, headers));
      throw AccountFollowNetworkError("offline");
    };
    // 出错提示要用界面，测试里可能抛错，只看登录状态
    await service.loadUserInfo().catchError((_) {});
    expect(site().cookie, _saved);
    expect(service.logined.value, isTrue);
  });

  test("扫码、同步写入的登录立即交给站点", () async {
    await start("");
    var service = Get.put(BiliBiliAccountService());
    service.setCookie("SESSDATA=other");
    expect(site().cookie, "SESSDATA=other");
    expect(site().userId, 0);
    expect(service.logined.value, isTrue);
  });

  test("Cookie 里的 uid", () {
    expect(BiliBiliAccountService.cookieUid("a=1; DedeUserID=123; b=2"), 123);
    expect(BiliBiliAccountService.cookieUid("DedeUserID=7"), 7);
    expect(BiliBiliAccountService.cookieUid("DedeUserID__ckMd5=ab"), 0);
    expect(BiliBiliAccountService.cookieUid(""), 0);
  });

  test("校验没回来时扫码换了登录：旧登录的失效结果不退出新登录", () async {
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    // 开机时校验旧登录，还没回来；这时扫码登录了新账号
    service.setCookie("SESSDATA=new; DedeUserID=77");
    pending!.complete(
      const AccountFollowHttpResponse(200, '{"code":-101,"message":"未登录"}'),
    );
    await pumpEventQueue();
    expect(service.logined.value, isTrue);
    expect(site().cookie, "SESSDATA=new; DedeUserID=77");
    expect(site().userId, 77);
    expect(
      LocalStorageService.instance
          .getValue(LocalStorageService.kBilibiliCookie, ""),
      "SESSDATA=new; DedeUserID=77",
    );
  });

  test("校验没回来时换了登录：旧登录的用户信息不用", () async {
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    service.setCookie("SESSDATA=new; DedeUserID=77");
    pending!.complete(
      const AccountFollowHttpResponse(
        200,
        '{"code":0,"data":{"mid":41,"uname":"old"}}',
      ),
    );
    await pumpEventQueue();
    expect(site().userId, 77);
    expect(service.name.value, isNot("old"));
  });

  test("校验返回风控等其他错误：不退出登录", () async {
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    pending!.complete(
      const AccountFollowHttpResponse(200, '{"code":-412,"message":"拦截"}'),
    );
    // 出错提示要用界面，测试里可能抛错，只看登录状态
    await pumpEventQueue();
    expect(service.logined.value, isTrue);
    expect(site().cookie, _saved);
    expect(
      LocalStorageService.instance
          .getValue(LocalStorageService.kBilibiliCookie, ""),
      _saved,
    );
  });

  test("校验返回 -101（登录已失效）：退出登录，站点按游客", () async {
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    pending!.complete(
      const AccountFollowHttpResponse(200, '{"code":-101,"message":"未登录"}'),
    );
    await pumpEventQueue();
    expect(service.logined.value, isFalse);
    expect(site().cookie, "");
    expect(site().userId, 0);
    expect(
      LocalStorageService.instance
          .getValue(LocalStorageService.kBilibiliCookie, "x"),
      "",
    );
  });

  test("播放登录开关关闭：账号照常交给站点（弹幕、关注要用），由核心库在取流时不带",
      () async {
    PlayLogin.enabled = false;
    addTearDown(() => PlayLogin.enabled = true);
    await start(_saved);
    var service = Get.put(BiliBiliAccountService());
    expect(site().cookie, _saved);
    service.setCookie("SESSDATA=other");
    expect(site().cookie, "SESSDATA=other");
    expect(service.logined.value, isTrue);
  });
}
