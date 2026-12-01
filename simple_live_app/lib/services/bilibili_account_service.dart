import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/account/bilibili_user_info_page.dart';
import 'package:simple_live_app/requests/http_client.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class BiliBiliAccountService extends GetxService {
  static BiliBiliAccountService get instance =>
      Get.find<BiliBiliAccountService>();

  var logined = false.obs;

  var cookie = "";
  var uid = 0;
  var name = "未登录".obs;

  /// 账号管理里显示的名字：登录了而账号信息还没读到（名字还是“未登录”）时显示“已登录”
  String get displayName =>
      logined.value && name.value == "未登录" ? "已登录" : name.value;

  @override
  void onInit() {
    cookie = LocalStorageService.instance
        .getValue(LocalStorageService.kBilibiliCookie, "");
    logined.value = cookie.isNotEmpty;
    // 没登录时也带上（网页端游客同样有这个 Cookie）
    _setLiveBuvid(_site);
    // 存着的登录先交给站点：第一个直播间就带着登录取清晰度，不等联网读到账号信息
    _handOver();
    loadUserInfo();
    super.onInit();
  }

  /// 把现在的登录交给站点，不等联网读到账号信息（网络不通、读不到时也照样带着）。
  /// uid 用 Cookie 里的（DedeUserID），读到账号信息后再校正。Cookie 里没有 uid 时
  /// （手动粘贴的不完整 Cookie）还不知道是谁的登录：站点先按没登录算，
  /// 读到账号信息以后再交（[loadUserInfo]）
  void _handOver() {
    var fromCookie = biliCookieUid(cookie);
    if (cookie.isNotEmpty && fromCookie > 0) {
      uid = fromCookie;
      setSite();
      return;
    }
    uid = 0;
    _site
      ..userId = 0
      ..cookie = "";
  }

  /// 提示一句（测试里换掉）
  @visibleForTesting
  void Function(String text) toast = SmartDialog.showToast;

  Future loadUserInfo() async {
    if (cookie.isEmpty) {
      return;
    }
    // 校验的是这一份登录：等的时候换了登录（扫码、同步）或退出了，结果不用，
    // 不能拿旧登录的失效结果把新登录退出
    var checked = cookie;
    try {
      var result = await HttpClient.instance.getJson(
        "https://api.bilibili.com/x/member/web/account",
        header: {
          "Cookie": checked,
        },
      );
      if (cookie != checked) {
        return;
      }
      if (result["code"] == 0) {
        var info = BiliBiliUserInfoModel.fromJson(result["data"]);
        name.value = info.uname ?? "未登录";
        uid = info.mid ?? 0;
        setSite();
      } else if (result["code"] == -101) {
        // -101：账号未登录，登录已失效
        toast("哔哩哔哩登录已失效，请重新登录".t);
        logout();
      } else {
        // 别的错误码（如风控的 -412、-352）说明不了登录失效：不退出，站点照常带着这份登录
        Log.w("哔哩哔哩账号校验没成功：code ${result["code"]}");
        toast("没读到哔哩哔哩账号信息，可到账号管理重试".t);
      }
    } catch (e) {
      if (cookie != checked) {
        return;
      }
      toast("没读到哔哩哔哩账号信息，可到账号管理重试".t);
    }
  }

  BiliBiliSite get _site =>
      Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite;

  /// 网页端的 LIVE_BUVID：平台发的优先，还没有时用自己生成的
  void _setLiveBuvid(BiliBiliSite site) {
    var issued = LocalStorageService.instance
        .getValue(LocalStorageService.kBiliLiveBuvidCookie, "");
    site.liveBuvidIssued = issued.isNotEmpty;
    site.savedLiveBuvid = issued.isNotEmpty ? issued : _liveBuvid;
    site.onLiveBuvidIssued = (value) => LocalStorageService.instance
        .setValue(LocalStorageService.kBiliLiveBuvidCookie, value);
  }

  /// 自己生成的 LIVE_BUVID：没有时生成一个存下，之后一直沿用
  String get _liveBuvid {
    var saved = LocalStorageService.instance
        .getValue(LocalStorageService.kBiliLiveBuvid, "");
    if (saved.isEmpty) {
      saved = BiliWatchHeart.newLiveBuvid();
      LocalStorageService.instance
          .setValue(LocalStorageService.kBiliLiveBuvid, saved);
    }
    return saved;
  }

  void setSite() {
    var site = _site;
    site.userId = uid;
    site.cookie = cookie;
    _setLiveBuvid(site);
  }

  void setCookie(String cookie) {
    var changed = cookie != this.cookie;
    this.cookie = cookie;
    LocalStorageService.instance
        .setValue(LocalStorageService.kBilibiliCookie, cookie);
    logined.value = cookie.isNotEmpty;
    if (!changed) {
      return;
    }
    // 换了登录：名字是上一个账号的。还是同一个账号（Cookie 里的 uid 没变，续期、
    // 同步来的新 Cookie）就留着；换了账号、认不出是谁的、退出了都清掉，读到账号信息再填
    if (uid <= 0 || biliCookieUid(cookie) != uid) {
      name.value = "未登录";
    }
    // 新的登录马上交给站点，Cookie 清空时站点上的也清掉
    _handOver();
  }

  void logout() async {
    cookie = "";
    uid = 0;
    name.value = "未登录";
    setSite();
    LocalStorageService.instance
        .setValue(LocalStorageService.kBilibiliCookie, "");
    logined.value = false;

    if (Platform.isAndroid || Platform.isIOS) {
      CookieManager cookieManager = CookieManager.instance();
      await cookieManager.deleteAllCookies();
    }
  }
}
