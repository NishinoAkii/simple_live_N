// 多开窗口时每个窗口是一个进程，各自保存直播源的 cookies.json、storage.json。
// 保存前先和文件里的合并：别的窗口里登录的账号、写的数据不会被这个窗口的保存冲掉，
// 别的窗口退出登录以后也不会被这个窗口再写回去。
//   dart test test/live_source_shared_files_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:simple_live_core/src/script/script_cookie_jar.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  final site = Uri.parse("https://live.example.com/");

  setUp(() => dir = Directory.systemTemp.createTempSync("shared_files_"));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 让两次写文件的修改时间一定不一样
  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 20));

  test("Cookie：另一个窗口登录了，这个窗口保存自己的改动时不把登录冲掉", () async {
    var file = File("${dir.path}/cookies.json");
    var main = LiveSourceCookieJar(file);
    var second = LiveSourceCookieJar(file);
    // 两个窗口都已经读过文件（这时还没有登录）
    expect(main.header(site), "");
    expect(second.header(site), "");
    main.setFromHeader(site, "login=abc");
    await main.flush();
    await tick();
    // 第二个窗口只是收到了服务器下发的设备 Cookie
    second.storeResponse(site, ["did=web_1; Path=/"]);
    await second.flush();
    var saved = file.readAsStringSync();
    expect(saved, contains('"login"'));
    expect(saved, contains('"did"'));
    // 第二个窗口这时也带上了登录
    expect(second.header(site), contains("login=abc"));
    await tick();
    // 主窗口再保存：第二个窗口写的也留着
    main.storeResponse(site, ["seen=1; Path=/"]);
    await main.flush();
    expect(main.header(site), contains("did=web_1"));
    expect(file.readAsStringSync(), contains('"did"'));
  });

  test("Cookie：一个窗口退出登录，另一个窗口之后保存不会把登录写回去", () async {
    var file = File("${dir.path}/cookies.json");
    var main = LiveSourceCookieJar(file);
    main.setFromHeader(site, "login=abc; keep=1");
    await main.flush();
    var second = LiveSourceCookieJar(file);
    expect(second.header(site), contains("login=abc"));
    await tick();
    expect(main.removeFor(site), 2);
    await main.flush();
    await tick();
    second.storeResponse(site, ["did=web_2; Path=/"]);
    await second.flush();
    expect(file.readAsStringSync(), isNot(contains('"login"')));
    expect(second.header(site), "did=web_2");
  });

  test("Cookie：两个窗口改了同一个，各自改过的照自己的；文件没被别人动过时不用合并", () async {
    var file = File("${dir.path}/cookies.json");
    var a = LiveSourceCookieJar(file);
    var b = LiveSourceCookieJar(file);
    a.setFromHeader(site, "x=1");
    await a.flush();
    await tick();
    b.setFromHeader(site, "x=2");
    await b.flush();
    expect(b.header(site), "x=2");
    await tick();
    // a 没再改过 x：照文件里的
    a.setFromHeader(site, "y=1");
    await a.flush();
    expect(a.header(site), allOf(contains("x=2"), contains("y=1")));
    // 只有一个窗口时和原来一样
    var alone = LiveSourceCookieJar(File("${dir.path}/alone.json"));
    alone.setFromHeader(site, "a=1");
    await alone.flush();
    alone.clear();
    await alone.flush();
    expect(jsonDecode(File("${dir.path}/alone.json").readAsStringSync()), isEmpty);
  });

  test("Storage：两个窗口各写各的键都留着；一边删掉的键另一边不会写回去", () async {
    var file = File("${dir.path}/storage.json");
    var main = LiveSourceJsonStore(file);
    var second = LiveSourceJsonStore(file);
    expect(await main.get("a"), isNull);
    expect(await second.get("a"), isNull);
    await main.set("a", 1);
    await main.flush();
    await tick();
    await second.set("b", 2);
    await second.flush();
    expect(jsonDecode(file.readAsStringSync()), {"a": 1, "b": 2});
    expect(await second.get("a"), 1);
    await tick();
    await main.remove("a");
    await main.flush();
    expect(jsonDecode(file.readAsStringSync()), {"b": 2});
    await tick();
    await second.set("c", 3);
    await second.flush();
    expect(jsonDecode(file.readAsStringSync()), {"b": 2, "c": 3});
    expect(await second.get("a"), isNull);
  });
}
