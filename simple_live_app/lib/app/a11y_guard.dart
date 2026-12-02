import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:simple_live_app/app/log.dart';

/// Windows：Flutter 3.50 的无障碍命中测试少一个空指针检查。引擎没能应用某次语义更新以后，
/// 别的程序（读屏、输入法、翻译、截图工具……）在点击时问“这个位置是什么”，App 就闪退。
/// windows/runner/a11y_guard.cpp 把这个检查补上了，状态写在本进程的环境变量里
/// （"found=1 handler=1 hits=0"）。这里把它记进日志：启动时记有没有装上，之后拦下的次数
/// 一增加就记一行，因为每拦下一次都说明引擎里的无障碍树已经和界面对不上了
class A11yGuard {
  static const String kVariable = "SIMPLE_LIVE_A11Y_GUARD";

  /// 环境变量的内容 → 装上没有、拦下了几次；认不出时为 null
  @visibleForTesting
  static ({bool installed, int hits})? parse(String? state) {
    if (state == null) {
      return null;
    }
    var found = RegExp(r"\bfound=(\d+)").firstMatch(state);
    var handler = RegExp(r"\bhandler=(\d+)").firstMatch(state);
    var hits = RegExp(r"\bhits=(\d+)").firstMatch(state);
    if (found == null || handler == null || hits == null) {
      return null;
    }
    return (
      installed: found.group(1) == "1" && handler.group(1) == "1",
      hits: int.parse(hits.group(1)!),
    );
  }

  /// 启动时记的一行。[state] 是环境变量的内容
  @visibleForTesting
  static (bool ok, String text) startupLine(String? state) {
    var parsed = parse(state);
    var shown = state ?? "没有记录";
    return parsed != null && parsed.installed
        ? (true, "无障碍命中测试保护已开启（$shown）")
        : (false, "无障碍命中测试保护没有开启（$shown）");
  }

  /// 拦下的次数从 [before] 变成 [state] 里的数：增加了就返回要记的一行，否则为 null
  @visibleForTesting
  static String? hitLine(int before, String? state) {
    var parsed = parse(state);
    if (parsed == null || parsed.hits <= before) {
      return null;
    }
    return "无障碍命中测试保护拦下了 ${parsed.hits - before} 次空指针（共 ${parsed.hits} 次）："
        "引擎的无障碍树和界面不一致";
  }

  static int _hits = 0;
  static Timer? _timer;

  /// 启动时调用一次：记一行状态，之后每分钟看一次拦下的次数
  static void start() {
    if (!Platform.isWindows) {
      return;
    }
    // Platform.environment 是进程启动时的一份拷贝，这个变量是启动以后写的：直接问系统
    var (ok, text) = startupLine(_read());
    if (ok) {
      Log.i(text);
    } else {
      Log.w(text);
    }
    _timer ??= Timer.periodic(const Duration(minutes: 1), (_) => check());
  }

  /// 看一次拦下的次数，增加了就记一行
  static void check() {
    if (!Platform.isWindows) {
      return;
    }
    var state = _read();
    var line = hitLine(_hits, state);
    if (line != null) {
      _hits = parse(state)!.hits;
      Log.w(line);
    }
  }

  /// 环境变量现在的内容（只在 Windows 上能读）
  @visibleForTesting
  static String? readLive() => _WindowsEnvironment.read(kVariable);

  static String? _read() {
    try {
      return _WindowsEnvironment.read(kVariable);
    } catch (e) {
      Log.logPrint(e);
      return null;
    }
  }
}

/// 读本进程当前的环境变量，只用 dart:ffi
class _WindowsEnvironment {
  static final DynamicLibrary _kernel32 = DynamicLibrary.open("kernel32.dll");
  static final Pointer<Void> Function(int, int) _localAlloc = _kernel32
      .lookupFunction<Pointer<Void> Function(Uint32, IntPtr),
          Pointer<Void> Function(int, int)>("LocalAlloc");
  static final Pointer<Void> Function(Pointer<Void>) _localFree = _kernel32
      .lookupFunction<Pointer<Void> Function(Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>)>("LocalFree");
  static final int Function(Pointer<Uint16>, Pointer<Uint16>, int) _get =
      _kernel32.lookupFunction<
          Uint32 Function(Pointer<Uint16>, Pointer<Uint16>, Uint32),
          int Function(
              Pointer<Uint16>, Pointer<Uint16>, int)>("GetEnvironmentVariableW");

  static const int _capacity = 256;

  static String? read(String name) {
    var units = name.codeUnits;
    // LPTR：清零，名字后面自带结尾的 0
    var key = _localAlloc(0x40, (units.length + 1) * 2).cast<Uint16>();
    var value = _localAlloc(0x40, _capacity * 2).cast<Uint16>();
    try {
      key.asTypedList(units.length).setAll(0, units);
      var length = _get(key, value, _capacity);
      if (length <= 0 || length >= _capacity) {
        return null;
      }
      return String.fromCharCodes(value.asTypedList(length));
    } finally {
      _localFree(key.cast());
      _localFree(value.cast());
    }
  }
}
