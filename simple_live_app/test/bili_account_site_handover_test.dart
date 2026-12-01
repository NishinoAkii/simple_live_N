import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/mine/account/follow/account_follow_page.dart'
    show accountLoginLine;
import 'package:simple_live_app/requests/http_client.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

// 哔哩哔哩的登录什么时候交给站点（取清晰度、播放地址时带不带登录看的是站点上的 Cookie）：
// 存着的登录一启动就交过去，不等联网读到账号信息；读不到时也照样带着。
// 全部离线：读账号信息换成不联网的，Cookie 是占位符

/// 读账号信息时什么都不做（当作网络不通、还没读到）
class _OfflineBili extends BiliBiliAccountService {
  int loads = 0;

  @override
  Future loadUserInfo() async {
    loads++;
  }
}

/// 账号校验照真的代码走，接口换成假的（[_FakeAccountApi]），提示记下来
class _CheckedBili extends BiliBiliAccountService {
  final toasts = <String>[];

  _CheckedBili() {
    toast = toasts.add;
  }
}

/// 假的账号接口（x/member/web/account）：按请求带的 Cookie 回答，可以先卡住
class _FakeAccountApi implements HttpClientAdapter {
  final cookies = <String>[];

  /// 这份 Cookie 的回答；没有的按网络错误处理
  final answers = <String, Map<String, dynamic>>{};

  /// 这份 Cookie 的回答要等它
  final gates = <String, Completer<void>>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.uri.toString(),
        "https://api.bilibili.com/x/member/web/account");
    var cookie = "${options.headers["Cookie"]}";
    cookies.add(cookie);
    await gates[cookie]?.future;
    var answer = answers[cookie];
    if (answer == null) {
      throw DioException.connectionError(
          requestOptions: options, reason: "offline");
    }
    return ResponseBody.fromString(
      jsonEncode(answer),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory temp;
  late LocalStorageService storage;
  BiliBiliSite site() =>
      Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Get.testMode = true;
    temp = await Directory.systemTemp.createTemp('bili_site_handover');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => temp.path,
    );
    Hive.init(temp.path);
    storage = Get.put(LocalStorageService());
    await storage.init();
    site()
      ..cookie = ""
      ..userId = 0;
  });

  tearDown(() async {
    site()
      ..cookie = ""
      ..userId = 0;
    Get.reset();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  test("启动时存着登录：马上交给站点，uid 先用 Cookie 里的", () async {
    await storage.setValue(
      LocalStorageService.kBilibiliCookie,
      "SESSDATA=stub; DedeUserID=42",
    );
    var service = Get.put<BiliBiliAccountService>(_OfflineBili());
    expect(service.logined.value, isTrue);
    // 账号信息还没读到（网络不通时一直读不到）：站点上已经是这份登录
    expect(site().cookie, "SESSDATA=stub; DedeUserID=42");
    expect(site().userId, 42);
    expect((service as _OfflineBili).loads, 1);
  });

  test("启动时没有登录：站点上也没有", () {
    var service = Get.put<BiliBiliAccountService>(_OfflineBili());
    expect(service.logined.value, isFalse);
    expect(site().cookie, "");
    expect(site().userId, 0);
  });

  test("拿到新的登录（扫码、同步）：马上交给站点；清空时站点上的也清掉", () {
    var service = Get.put<BiliBiliAccountService>(_OfflineBili());
    service.setCookie("SESSDATA=one; DedeUserID=7");
    expect(site().cookie, "SESSDATA=one; DedeUserID=7");
    expect(site().userId, 7);
    // 手动粘贴的 Cookie 里没有 DedeUserID：还不知道是谁的登录，站点先按没登录算，
    // 不拿上一个账号的 uid 配新的 Cookie；读到账号信息以后再交
    service.setCookie("SESSDATA=two");
    expect(service.logined.value, isTrue);
    expect(site().cookie, "");
    expect(site().userId, 0);
    service.setCookie("SESSDATA=one; DedeUserID=7");
    expect(site().cookie, "SESSDATA=one; DedeUserID=7");
    service.setCookie("");
    expect(service.logined.value, isFalse);
    expect(site().cookie, "");
    expect(site().userId, 0);
  });

  test("换了登录：名字不带到新的账号上；退出时名字也清掉；同一份登录再设一次不动", () {
    var service = Get.put<BiliBiliAccountService>(_OfflineBili());
    service.setCookie("SESSDATA=one; DedeUserID=7");
    service.name.value = "甲";
    // 同步来的还是同一份登录：不动
    service.setCookie("SESSDATA=one; DedeUserID=7");
    expect(service.name.value, "甲");
    expect(site().cookie, "SESSDATA=one; DedeUserID=7");
    expect(site().userId, 7);
    // 还是这个账号，Cookie 是新的（续期、别的设备同步来的）：名字留着
    service.setCookie("SESSDATA=renewed; DedeUserID=7");
    expect(service.name.value, "甲");
    expect(site().cookie, "SESSDATA=renewed; DedeUserID=7");
    // 换成另一个账号：名字是上一个账号的，清掉，读到账号信息再填
    service.setCookie("SESSDATA=two; DedeUserID=8");
    expect(site().userId, 8);
    expect(service.name.value, "未登录");
    // 认不出是谁的登录（Cookie 里没有 uid）：也清掉
    service
      ..name.value = "乙"
      ..setCookie("SESSDATA=bare");
    expect(service.name.value, "未登录");
    // 上一份登录也认不出是谁的：新的登录不沿用它的名字
    service
      ..name.value = "丙"
      ..setCookie("SESSDATA=other");
    expect(service.name.value, "未登录");
    // 退出
    service.setCookie("SESSDATA=two; DedeUserID=8");
    service.name.value = "乙";
    service.setCookie("");
    expect(site().cookie, "");
    expect(site().userId, 0);
    expect(service.name.value, "未登录");
  });

  test("显示的名字：登录了而账号信息没读到时写“已登录”，不写“未登录”", () {
    var service = Get.put<BiliBiliAccountService>(_OfflineBili());
    expect(service.displayName, "未登录");
    service.setCookie("SESSDATA=one; DedeUserID=7");
    expect(service.name.value, "未登录");
    expect(service.displayName, "已登录");
    service.name.value = "甲";
    expect(service.displayName, "甲");
    service.setCookie("");
    expect(service.displayName, "未登录");
    // 账号关注页里平台的那一行
    expect(accountLoginLine(false, "未登录"), "未登录，请先在账号管理里登录");
    expect(accountLoginLine(true, "未登录"), "已登录");
    expect(accountLoginLine(true, "已登录"), "已登录");
    expect(accountLoginLine(true, ""), "已登录");
    expect(accountLoginLine(true, "甲"), "已登录：甲");
  });

  test("启动时存着的 Cookie 里没有 DedeUserID：站点先按没登录算，读到账号信息以后再交", () async {
    await storage.setValue(LocalStorageService.kBilibiliCookie, "SESSDATA=x");
    var service = Get.put<BiliBiliAccountService>(_OfflineBili());
    expect(service.logined.value, isTrue);
    expect(site().cookie, "");
    expect(site().userId, 0);
  });

  group("联网校验账号", () {
    late _FakeAccountApi api;
    late HttpClientAdapter original;
    const one = "SESSDATA=one; DedeUserID=7";
    const two = "SESSDATA=two; DedeUserID=8";

    setUp(() {
      original = HttpClient.instance.dio.httpClientAdapter;
      api = _FakeAccountApi();
      HttpClient.instance.dio.httpClientAdapter = api;
    });
    tearDown(() => HttpClient.instance.dio.httpClientAdapter = original);

    Future<_CheckedBili> start(String cookie) async {
      await storage.setValue(LocalStorageService.kBilibiliCookie, cookie);
      var service = _CheckedBili();
      Get.put<BiliBiliAccountService>(service);
      return service;
    }

    test("读到了：名字、uid 照接口给的", () async {
      api.answers[one] = {
        "code": 0,
        "data": {"mid": 70, "uname": "甲"},
      };
      var service = await start(one);
      await service.loadUserInfo();
      expect(api.cookies, [one, one]);
      expect(service.name.value, "甲");
      expect(site().userId, 70);
      expect(site().cookie, one);
      expect(service.toasts, isEmpty);
    });

    test("Cookie 里没有 DedeUserID：读到账号信息以后把登录交给站点", () async {
      const bare = "SESSDATA=bare";
      api.answers[bare] = {
        "code": 0,
        "data": {"mid": 90, "uname": "丙"},
      };
      var service = await start(bare);
      expect(site().cookie, "");
      await service.loadUserInfo();
      expect(site().cookie, bare);
      expect(site().userId, 90);
    });

    test("登录失效（-101）：退出登录，站点上的也清掉", () async {
      api.answers[one] = {"code": -101, "message": "账号未登录"};
      var service = await start(one);
      await service.loadUserInfo();
      expect(service.logined.value, isFalse);
      expect(site().cookie, "");
      expect(storage.getValue(LocalStorageService.kBilibiliCookie, "x"), "");
      expect(service.toasts.last, "哔哩哔哩登录已失效，请重新登录");
    });

    test("别的错误码（风控）、网络不通：不退出登录，站点照常带着这份登录", () async {
      api.answers[one] = {"code": -412, "message": "请求被拦截"};
      var service = await start(one);
      await service.loadUserInfo();
      expect(service.logined.value, isTrue);
      expect(site().cookie, one);
      expect(storage.getValue(LocalStorageService.kBilibiliCookie, ""), one);
      expect(service.toasts.last, "没读到哔哩哔哩账号信息，可到账号管理重试");

      api.answers.clear();
      await service.loadUserInfo();
      expect(service.logined.value, isTrue);
      expect(site().cookie, one);
    });

    test("换了账号、新账号的信息没读到（风控）：名字不留上一个账号的", () async {
      api.answers[one] = {
        "code": 0,
        "data": {"mid": 7, "uname": "甲"},
      };
      api.answers[two] = {"code": -412, "message": "请求被拦截"};
      var service = await start(one);
      await service.loadUserInfo();
      expect(service.name.value, "甲");
      // 同步、恢复带来了另一个账号的登录
      service.setCookie(two);
      await service.loadUserInfo();
      expect(service.logined.value, isTrue);
      expect(site().userId, 8);
      expect(service.name.value, "未登录");
      expect(service.displayName, "已登录");
    });

    test("校验没回来时换了登录：旧登录的失效结果不退出新登录，旧登录的名字也不用", () async {
      api.answers[one] = {"code": -101};
      api.answers[two] = {
        "code": 0,
        "data": {"mid": 80, "uname": "乙"},
      };
      api.gates[one] = Completer();
      var service = await start(one);
      // 旧登录的校验还没回来，扫码换成了新的登录
      service.setCookie(two);
      await service.loadUserInfo();
      expect(service.name.value, "乙");
      api.gates[one]!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(service.logined.value, isTrue);
      expect(site().cookie, two);
      expect(site().userId, 80);
      expect(service.name.value, "乙");
      expect(service.toasts, isEmpty);
    });
  });
}
