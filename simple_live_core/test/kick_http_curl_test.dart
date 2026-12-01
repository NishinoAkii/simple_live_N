import 'dart:convert';
import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

// 电脑上 Kick 的请求交给系统的 curl 发：请求头（里面有登录令牌）和请求体不能出现在
// 命令行参数里（别的进程读得到），改从标准输入交给 curl。
// 这里对着本机的假服务器真的发一遍，看请求头、请求体原样送到没有。
// 没有装 curl 的机器上 KickHttp 自己改用 dart:io，测试照样能过。

void main() {
  late HttpServer server;
  late List<({String method, Map<String, String> headers, String body})> got;

  setUp(() async {
    got = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      var headers = <String, String>{};
      request.headers.forEach((name, values) {
        headers[name] = values.join(", ");
      });
      var body = await utf8.decoder.bind(request).join();
      got.add((method: request.method, headers: headers, body: body));
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"ok":true}');
      await request.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  Uri url(String path) => Uri.parse("http://127.0.0.1:${server.port}$path");

  test("命令行参数里没有请求头和请求体，只说从标准输入读配置", () {
    var args = KickHttp.curlArgs("POST", url("/x?a=1"));
    expect(args.last, "http://127.0.0.1:${server.port}/x?a=1");
    expect(args, containsAllInOrder(["-X", "POST"]));
    expect(args, containsAllInOrder(["--config", "-"]));
    expect(args, isNot(contains("-H")));
    expect(args.any((e) => e.startsWith("--data")), isFalse);
  });

  test("配置：每个请求头一行，请求体一行；反斜杠、引号、换行转义", () {
    expect(
      KickHttp.curlConfig({
        "Authorization": "Bearer t0k",
        "X-Odd": r'a"b\c',
      }, "line1\nline2\t\"q\"\r"),
      'header = "Authorization: Bearer t0k"\n'
      'header = "X-Odd: a\\"b\\\\c"\n'
      'data-raw = "line1\\nline2\\t\\"q\\"\\r"\n',
    );
    expect(KickHttp.curlConfig(const {}, null), "");
    expect(KickHttp.curlConfig(const {}, ""), 'data-raw = ""\n');
  });

  /// 记下实际交给 curl 的命令行（程序名和参数），照常启动
  List<List<String>> spyOnCurl() {
    var started = <List<String>>[];
    var original = KickHttp.startCurl;
    addTearDown(() => KickHttp.startCurl = original);
    KickHttp.startCurl = (executable, arguments) {
      started.add([executable, ...arguments]);
      return original(executable, arguments);
    };
    return started;
  }

  test("真的启动 curl 时：登录令牌、请求头和请求体都不在命令行里，照样送到", () async {
    var started = spyOnCurl();
    var body = jsonEncode({"content": "secret-body"});
    var response = await KickHttp.sendDefault(
      "POST",
      url("/send"),
      headers: {
        "Authorization": "Bearer secret-token",
        "Cookie": "session_token=secret-cookie",
      },
      body: body,
    );
    expect(response.statusCode, 200);
    // 电脑上走的就是 curl（没装 curl 时启动失败、退回 dart:io，要用的命令行照样记下了）
    expect(started, hasLength(1));
    var line = started.single.join(" ");
    for (var secret in [
      "secret-token",
      "secret-cookie",
      "secret-body",
      "Authorization",
      "Cookie",
    ]) {
      expect(line, isNot(contains(secret)), reason: secret);
    }
    expect(started.single, containsAllInOrder(["--config", "-"]));
    expect(started.single.last, url("/send").toString());
    expect(got.single.headers["authorization"], "Bearer secret-token");
    expect(got.single.headers["cookie"], "session_token=secret-cookie");
    expect(got.single.body, body);
  });

  test("请求里有 curl 的配置带不了的字符（NUL、Ctrl-Z）：不发，报错", () async {
    var started = spyOnCurl();
    for (var body in ["a\u0000b", "a\u001ab"]) {
      await expectLater(
        KickHttp.sendDefault("POST", url("/send"), body: body),
        throwsA(isA<CoreError>()),
        reason: body.codeUnits.toString(),
      );
    }
    await expectLater(
      KickHttp.sendDefault("GET", url("/api"), headers: {"X-Odd": "a\u0000b"}),
      throwsA(isA<CoreError>()),
    );
    expect(started, isEmpty);
    expect(got, isEmpty);
    expect(KickHttp.curlCanCarry('data-raw = "{\\"a\\":1}"\n'), isTrue);
  });

  test("很大的请求体：curl 不收这么长的一行时报 CoreError，不抛别的错；收下了就原样送到", () async {
    var big = "x" * (12 * 1024 * 1024);
    try {
      var response = await KickHttp.sendDefault("POST", url("/big"), body: big);
      expect(response.statusCode, 200);
      expect(got.single.body.length, big.length);
    } on CoreError {
      expect(got, isEmpty);
    }
  });

  test("响应没收全（比 Content-Length 少就断开了）：报 CoreError，不把半截内容当成结果", () async {
    // 假服务器：说有 100 个字节，给了 8 个就断开
    var raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(raw.close);
    raw.listen((socket) async {
      socket.listen((_) {}, onError: (_) {});
      socket.write(
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
        "Content-Length: 100\r\n\r\n{\"ok\":tr",
      );
      await socket.flush();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      socket.destroy();
    });
    await expectLater(
      KickHttp.sendDefault(
        "GET",
        Uri.parse("http://127.0.0.1:${raw.port}/api"),
      ),
      throwsA(isA<CoreError>()),
    );
  });

  test("curl 的退出码：没有状态码的都算失败；有状态码时，没收全（18）、超时（28）也算", () {
    expect(KickHttp.curlFailed(0, 200), isFalse);
    expect(KickHttp.curlFailed(0, 500), isFalse);
    expect(KickHttp.curlFailed(7, 0), isTrue);
    expect(KickHttp.curlFailed(26, 0), isTrue);
    expect(KickHttp.curlFailed(18, 200), isTrue);
    expect(KickHttp.curlFailed(28, 200), isTrue);
    // 别的退出码照旧按状态码处理
    expect(KickHttp.curlFailed(56, 200), isFalse);
  });

  test("带登录令牌的 GET：请求头原样送到", () async {
    var response = await KickHttp.sendDefault("GET", url("/api"), headers: {
      "Authorization": "Bearer fake-token",
      "Cookie": "session_token=fake-token",
      "User-Agent": "Mozilla/5.0 (Test) \"quoted\"",
      "Accept": "application/json",
    });
    expect(response.statusCode, 200);
    expect(response.body, '{"ok":true}');
    var request = got.single;
    expect(request.method, "GET");
    expect(request.headers["authorization"], "Bearer fake-token");
    expect(request.headers["cookie"], "session_token=fake-token");
    expect(request.headers["user-agent"], "Mozilla/5.0 (Test) \"quoted\"");
    expect(request.body, "");
  });

  test("POST：请求体原样送到（引号、反斜杠、换行、中文、以 @ 开头的都不变样）", () async {
    for (var body in [
      jsonEncode({"content": "第一行\n第二行\t\"引号\" \\ 反斜杠", "type": "message"}),
      "@not-a-file.txt",
      "a=1&b=%E4%B8%AD",
      "",
    ]) {
      got.clear();
      var response = await KickHttp.sendDefault(
        "POST",
        url("/send"),
        headers: {
          "Authorization": "Bearer fake-token",
          "Content-Type": "application/json",
        },
        body: body,
      );
      expect(response.statusCode, 200, reason: body);
      var request = got.single;
      expect(request.method, "POST");
      expect(request.body, body);
      expect(request.headers["authorization"], "Bearer fake-token");
      expect(request.headers["content-type"], startsWith("application/json"));
    }
  });
}
