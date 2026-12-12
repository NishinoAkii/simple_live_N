import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:simple_live_app/app/link_forward.dart';
import 'package:simple_live_app/app/multi_window/window_args.dart';
import 'package:simple_live_app/app/multi_window/window_server.dart';

/// 只在本机的随机端口上测，不碰真正的同步服务（23234）
void main() {
  late Directory dir;
  late List<String> opened;
  late LinkForwardServer server;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp("sl_link_forward_");
    opened = [];
    server = LinkForwardServer(opened.add, processId: 4242, maxBody: 2048);
    await server.start(dir.path);
  });

  tearDown(() async {
    await server.close();
    await dir.delete(recursive: true);
  });

  Future<(int, String)> send(String method, String path,
      {String? token, String? origin, Object? body}) async {
    var client = HttpClient();
    try {
      var request = await client.openUrl(
          method, Uri.parse("http://127.0.0.1:${server.port}$path"));
      if (token != null) {
        request.headers.set(WindowServer.tokenHeader, token);
      }
      if (origin != null) {
        request.headers.set("origin", origin);
      }
      if (body != null) {
        request.add(body is List<int> ? body : utf8.encode(json.encode(body)));
      }
      var response = await request.close();
      return (response.statusCode, await utf8.decodeStream(response));
    } finally {
      client.close(force: true);
    }
  }

  test("the main window writes where it listens", () async {
    var info = await LinkForwardInfo.read(dir.path);
    expect(info, isNotNull);
    expect(info!.pid, 4242);
    expect(info.port, server.port);
    expect(WindowToken.isWellFormed(info.token), isTrue);
    expect(
        File(p.join(dir.path, "${LinkForwardInfo.fileName}.tmp")).existsSync(),
        isFalse);
  });

  test("a new process hands its link over", () async {
    var allowed = <int>[];
    var sent = await LinkForwardClient.forward(
      dir.path,
      " 看直播 https://www.douyu.com/9999 ",
      beforeSend: allowed.add,
    );
    expect(sent, isTrue);
    expect(allowed, [4242]);
    expect(opened, ["看直播 https://www.douyu.com/9999"]);
  });

  test("requests without the right token, from browsers or elsewhere fail",
      () async {
    var token = (await LinkForwardInfo.read(dir.path))!.token;
    var other = WindowToken.generate();
    expect((await send("POST", "/open", body: {"text": "a"})).$1,
        HttpStatus.unauthorized);
    expect((await send("POST", "/open", token: other, body: {"text": "a"})).$1,
        HttpStatus.unauthorized);
    expect(
        (await send("POST", "/open",
                token: token,
                origin: "https://evil.example",
                body: {"text": "a"}))
            .$1,
        HttpStatus.forbidden);
    expect((await send("GET", "/open", token: token)).$1, HttpStatus.notFound);
    expect((await send("POST", "/ping", token: token)).$1, HttpStatus.notFound);
    expect((await send("POST", "/open", token: token, body: {"text": " "})).$1,
        HttpStatus.badRequest);
    expect((await send("POST", "/open", token: token, body: {"url": "a"})).$1,
        HttpStatus.badRequest);
    expect(
        (await send("POST", "/open", token: token, body: utf8.encode("{x"))).$1,
        HttpStatus.badRequest);
    expect(
        (await send("POST", "/open", token: token, body: {"text": "a" * 4096}))
            .$1,
        HttpStatus.requestEntityTooLarge);
    expect(opened, isEmpty);
    var ok = await send("POST", "/open", token: token, body: {"text": "b"});
    expect(ok.$1, HttpStatus.ok);
    expect(json.decode(ok.$2), {"ok": true, "pid": 4242});
    expect(opened, ["b"]);
  });

  test("a stale or foreign file means no main window", () async {
    var file = File(p.join(dir.path, LinkForwardInfo.fileName));
    var info = (await LinkForwardInfo.read(dir.path))!;
    // 口令不对
    await file.writeAsString(json.encode(LinkForwardInfo(
            pid: info.pid, port: info.port, token: WindowToken.generate())
        .toJson()));
    expect(await LinkForwardClient.forward(dir.path, "a"), isFalse);
    // 内容不对、没有文件
    await file.writeAsString("{\"pid\": 1, \"port\": 0, \"token\": \"x\"}");
    expect(await LinkForwardClient.forward(dir.path, "a"), isFalse);
    await file.writeAsString("not json");
    expect(await LinkForwardClient.forward(dir.path, "a"), isFalse);
    await file.delete();
    expect(await LinkForwardClient.forward(dir.path, "a"), isFalse);
    // 主窗口已经退出：端口没人听
    var closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    var port = closed.port;
    await closed.close();
    await file.writeAsString(json.encode(
        LinkForwardInfo(pid: 1, port: port, token: info.token).toJson()));
    var watch = Stopwatch()..start();
    expect(await LinkForwardClient.forward(dir.path, "a"), isFalse);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(opened, isEmpty);
  });

  test("a fake server on that port must answer like the main window", () async {
    var fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var replies = <Object>[
      {"ok": true},
      {"ok": true, "pid": 1},
      {"ok": true, "pid": 77},
    ];
    var seenTokens = <String?>[];
    var seenBodies = <Object?>[];
    fake.listen((request) async {
      seenTokens.add(request.headers.value(WindowServer.tokenHeader));
      seenBodies.add(json.decode(await utf8.decodeStream(request)));
      request.response.write(json.encode(replies.removeAt(0)));
      await request.response.close();
    });
    addTearDown(() => fake.close(force: true));
    var token = WindowToken.generate();
    await File(p.join(dir.path, LinkForwardInfo.fileName)).writeAsString(
        json.encode(
            LinkForwardInfo(pid: 77, port: fake.port, token: token).toJson()));
    expect(await LinkForwardClient.forward(dir.path, "x"), isFalse);
    expect(await LinkForwardClient.forward(dir.path, "x"), isFalse);
    expect(await LinkForwardClient.forward(dir.path, "x"), isTrue);
    expect(seenTokens, [token, token, token]);
    expect(seenBodies.last, {"text": "x"});
  });

  test("closing removes only its own file", () async {
    var file = File(p.join(dir.path, LinkForwardInfo.fileName));
    await server.close();
    expect(file.existsSync(), isFalse);
    expect(await LinkForwardClient.forward(dir.path, "a"), isFalse);

    // 之后启动的主窗口已经写了自己的：不删
    server = LinkForwardServer(opened.add, processId: 1);
    await server.start(dir.path);
    var mine = (await LinkForwardInfo.read(dir.path))!;
    var newer =
        LinkForwardInfo(pid: 2, port: mine.port, token: WindowToken.generate());
    await file.writeAsString(json.encode(newer.toJson()));
    await server.close();
    expect((await LinkForwardInfo.read(dir.path))?.token, newer.token);
  });
}
