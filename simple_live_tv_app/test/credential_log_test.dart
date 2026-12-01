// 电视端日志不写登录凭据：本地存储读写、HTTP 日志（扫码登录的返回）、账号校验。
// 不联网：HTTP 用假的适配器，账号接口用 AccountFollowHttp 的假传输。
//   flutter test --no-pub test/credential_log_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:logger/logger.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/log.dart';
import 'package:simple_live_tv_app/requests/custom_log_interceptor.dart';
import 'package:simple_live_tv_app/services/bilibili_account_service.dart';
import 'package:simple_live_tv_app/services/local_storage_service.dart';

/// 测试用的凭据（不是真的）
const _sess = "secret-sessdata-123";
const _jct = "secret-jct-456";
const _refresh = "secret-refresh-789";
const _cookie = "SESSDATA=$_sess; bili_jct=$_jct; DedeUserID=41";

class _Capture extends LogOutput {
  final lines = <String>[];
  @override
  void output(OutputEvent event) => lines.addAll(event.lines);
  String get text => lines.join("\n");
}

class _All extends LogFilter {
  @override
  bool shouldLog(LogEvent event) => true;
}

/// 假的 HTTP：按地址回固定内容
class _Adapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.contains("passport-login")) {
      return ResponseBody.fromString(
        jsonEncode({
          "code": 0,
          "data": {
            "code": 0,
            "url": "https://passport.example/crossDomain?SESSDATA=$_sess"
                "&bili_jct=$_jct",
            "refresh_token": _refresh,
          },
        }),
        // denied：出错的返回（走 onError）
        options.uri.path.endsWith("/denied") ? 412 : 200,
        headers: {
          "content-type": ["application/json"],
          "set-cookie": ["SESSDATA=$_sess; Path=/", "bili_jct=$_jct; Path=/"],
        },
      );
    }
    return ResponseBody.fromString(
      '{"code":0,"data":"plain-body"}',
      200,
      headers: {
        "content-type": ["application/json"],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late _Capture capture;
  late Logger saved;

  void expectNoSecret(String text) {
    for (var secret in [_sess, _jct, _refresh]) {
      expect(text, isNot(contains(secret)));
    }
  }

  setUp(() async {
    saved = Log.logger;
    capture = _Capture();
    Log.logger = Logger(
      filter: _All(),
      printer: SimplePrinter(colors: false),
      output: capture,
    );
    tmp = Directory.systemTemp.createTempSync("tv_credential_log_");
    Hive.init(tmp.path);
    await Get.put(LocalStorageService()).init();
  });

  tearDown(() async {
    Log.logger = saved;
    AccountFollowHttp.transport = null;
    Get.reset();
    await Hive.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test("本地存储读写登录 Cookie：日志只写长度", () async {
    var storage = LocalStorageService.instance;
    await storage.setValue(LocalStorageService.kBilibiliCookie, _cookie);
    expect(storage.getValue(LocalStorageService.kBilibiliCookie, ""), _cookie);
    expectNoSecret(capture.text);
    expect(capture.text, contains("已隐藏，${_cookie.length} 个字符"));
    // 其他设置照常写出值
    await storage.setValue(LocalStorageService.kQualityLevel, 2);
    expect(capture.lines.last, contains("2"));
  });

  test("HTTP 日志：Cookie、Set-Cookie 隐藏，扫码登录的返回不记录", () async {
    var dio = Dio()
      ..httpClientAdapter = _Adapter()
      ..interceptors.add(CustomLogInterceptor());
    var response = await dio.get(
      "https://passport.example/x/passport-login/web/qrcode/poll",
      queryParameters: {"qrcode_key": "k"},
      options: Options(headers: {"Cookie": _cookie}),
    );
    // 调用方照常拿到 Set-Cookie
    expect(response.headers["set-cookie"], hasLength(2));
    expectNoSecret(capture.text);
    expect(capture.text, contains("（已隐藏）"));
    expect(capture.text, contains("（登录接口，不记录）"));

    // 其他接口的返回照常记录
    await dio.get("https://api.example/room");
    expect(capture.text, contains("plain-body"));
  });

  test("HTTP 错误日志：Cookie、Set-Cookie 隐藏，登录接口的返回不记录", () async {
    var dio = Dio()
      ..httpClientAdapter = _Adapter()
      ..interceptors.add(CustomLogInterceptor());
    await expectLater(
      dio.get(
        "https://passport.example/x/passport-login/web/denied",
        options: Options(headers: {"Cookie": _cookie}),
      ),
      throwsA(isA<DioException>()),
    );
    expect(capture.text, contains("HTTP请求错误"));
    expect(capture.text, contains("Response Code：412"));
    expectNoSecret(capture.text);
    expect(capture.text, contains("（已隐藏）"));
    expect(capture.text, contains("（登录接口，不记录）"));
  });

  test("账号校验、扫码或同步写入登录：日志不带 Cookie", () async {
    await LocalStorageService.instance
        .setValue(LocalStorageService.kBilibiliCookie, _cookie);
    AccountFollowHttp.transport = (channel, method, url, headers, body) async {
      return const AccountFollowHttpResponse(
        200,
        '{"code":0,"data":{"mid":41,"uname":"tester"}}',
      );
    };
    var service = Get.put(BiliBiliAccountService());
    await pumpEventQueue();
    service.setCookie("SESSDATA=$_sess-2; DedeUserID=42");
    await service.loadUserInfo();
    expectNoSecret(capture.text);
    expect(capture.text, contains("哔哩哔哩账号校验：code 0"));
  });

  test("校验没回来时换了登录，旧登录的校验出错：不记录、不提示", () async {
    await LocalStorageService.instance
        .setValue(LocalStorageService.kBilibiliCookie, _cookie);
    var pending = Completer<AccountFollowHttpResponse>();
    AccountFollowHttp.transport =
        (channel, method, url, headers, body) => pending.future;
    var service = Get.put(BiliBiliAccountService());
    service.setCookie("SESSDATA=$_sess-2; DedeUserID=42");
    // 出错提示要用界面，测试里会抛错：这里不应走到
    pending.completeError(AccountFollowNetworkError("offline"));
    await pumpEventQueue();
    expect(capture.text, isNot(contains("哔哩哔哩账号校验失败")));
    expect(service.logined.value, isTrue);
  });
}
