// 虎牙登录：存的是网页登录后的整串 Cookie，账号管理里能登录、退出；登录后交给虎牙站点，
// 用来获取登录用户可看的清晰度。这串 Cookie 算账号（日志里不留、导出时加密、
// 只在勾选同步账号时同步）。不访问网络
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/sync_compat.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'fakes/memory_storage.dart';

/// 编的登录 Cookie（不是任何人的真实 Cookie）
const String cookieA = "guid=fake-guid-a; yyuid=1001; udb_passport=fake-a; "
    "nickname=%E8%99%8E%E7%89%99%E7%94%B2";
const String cookieB = "guid=fake-guid-b; yyuid=2002; username=newhy_2002";

void main() {
  late MemoryStorage storage;
  late HuyaAccountService service;
  var toasts = <String>[];

  HuyaSite site() => Sites.allSites[Constant.kHuya]!.liveSite as HuyaSite;

  setUp(() {
    Get.testMode = true;
    toasts.clear();
    HuyaAccountService.toast = toasts.add;
    storage = MemoryStorage.install();
    site().cookie = "";
    service = Get.put(HuyaAccountService());
  });

  tearDown(() {
    site().cookie = "";
    Get.reset();
  });

  group("虎牙账号", () {
    test("没登录：看直播照常，站点上没有 Cookie", () {
      expect(service.logined.value, isFalse);
      expect(service.name.value, "未登录");
      expect(site().cookie, "");
      expect(site().loginUid, 0);
    });

    test("粘贴的内容：去掉开头的“Cookie:”和换行；有 yyuid 才算登录后的", () {
      expect(
        HuyaAccountService.cleanCookie(" Cookie: a=1;\r\n yyuid=5 "),
        "a=1;  yyuid=5",
      );
      expect(HuyaAccountService.isLoginCookie(cookieA), isTrue);
      expect(
          HuyaAccountService.isLoginCookie("guid=abc; __yamid_new=x"), isFalse);
      expect(HuyaAccountService.isLoginCookie("yyuid=0"), isFalse);
      expect(HuyaAccountService.isLoginCookie(""), isFalse);
    });

    test("登录：存下整串 Cookie，交给虎牙站点；名字是 Cookie 里的昵称", () async {
      expect(await service.login("Cookie: $cookieA"), isTrue);
      expect(service.logined.value, isTrue);
      expect(service.name.value, "虎牙甲");
      expect(storage.values[LocalStorageService.kHuyaCookie], cookieA);
      expect(site().cookie, cookieA);
      expect(site().loginUid, 1001);

      // Cookie 里没有昵称：用用户名
      expect(await service.login(cookieB), isTrue);
      expect(service.name.value, "newhy_2002");
      expect(toasts, ["虎牙登录成功：虎牙甲", "虎牙登录成功：newhy_2002"]);
    });

    test("访客的 Cookie 登录不了，原来的登录不动", () async {
      await service.login(cookieA);
      toasts.clear();
      // 网页登录时每两秒看一次，还没登录完不提示
      expect(await service.login("guid=abc", quiet: true), isFalse);
      expect(toasts, isEmpty);
      expect(await service.login(""), isFalse);
      expect(toasts.single, contains("yyuid"));
      expect(service.cookie, cookieA);
      expect(site().loginUid, 1001);
    });

    test("退出；同步恢复设置后重新读", () async {
      await service.login(cookieA);
      service.logout();
      expect(service.logined.value, isFalse);
      expect(service.name.value, "未登录");
      expect(storage.values[LocalStorageService.kHuyaCookie], "");
      expect(site().cookie, "");

      storage.values[LocalStorageService.kHuyaCookie] = cookieB;
      service.reload();
      expect(service.logined.value, isTrue);
      expect(site().loginUid, 2002);
    });

    test("启动时读存着的登录", () {
      Get.reset();
      storage = MemoryStorage.install();
      storage.values[LocalStorageService.kHuyaCookie] = cookieA;
      service = Get.put(HuyaAccountService());
      expect(service.logined.value, isTrue);
      expect(service.name.value, "虎牙甲");
      expect(site().cookie, cookieA);
    });
  });

  group("这串 Cookie 算账号", () {
    test("日志里不留、导出时加密；不发给官方版，勾选同步账号时才同步", () {
      expect(
        LocalStorageService.accountKeys,
        contains(LocalStorageService.kHuyaCookie),
      );
      expect(LocalStorageService.isAccountKey(LocalStorageService.kHuyaCookie),
          isTrue);
      expect(
          SyncCompat.extSettingKeys, contains(LocalStorageService.kHuyaCookie));
      expect(SyncCompat.isExtSetting(LocalStorageService.kHuyaCookie), isTrue);
      expect(SyncCompat.autoAccountKeys,
          contains(LocalStorageService.kHuyaCookie));
      expect(
        SyncCompat.isLocalOnlySetting(LocalStorageService.kHuyaCookie),
        isFalse,
      );
    });
  });
}
