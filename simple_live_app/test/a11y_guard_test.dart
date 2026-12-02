// The Dart side of the accessibility hit-test guard (windows/runner/a11y_guard.cpp): what it reads
// from the status the runner writes, and when it adds a line to the log.
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/app/a11y_guard.dart';

void main() {
  test('the status the runner writes is read', () {
    expect(A11yGuard.parse("found=1 handler=1 hits=0"),
        (installed: true, hits: 0));
    expect(A11yGuard.parse("found=1 handler=1 hits=37"),
        (installed: true, hits: 37));
    // the code was not found, or was found twice: nothing is installed
    expect(A11yGuard.parse("found=0 handler=0 hits=0"),
        (installed: false, hits: 0));
    expect(A11yGuard.parse("found=2 handler=0 hits=0"),
        (installed: false, hits: 0));
    // found, but the handler could not be added
    expect(A11yGuard.parse("found=1 handler=0 hits=0"),
        (installed: false, hits: 0));
    // "found=11" is not "found=1"
    expect(A11yGuard.parse("found=11 handler=1 hits=0")!.installed, isFalse);
  });

  test('anything else is not a status', () {
    expect(A11yGuard.parse(null), isNull);
    expect(A11yGuard.parse(""), isNull);
    expect(A11yGuard.parse("hook=1 devices=1 protected=1"), isNull);
    expect(A11yGuard.parse("found=1 handler=1"), isNull);
    expect(A11yGuard.parse("found=x handler=1 hits=0"), isNull);
  });

  test('startup: one line, a warning when the guard is not installed', () {
    expect(A11yGuard.startupLine("found=1 handler=1 hits=0"),
        (true, "无障碍命中测试保护已开启（found=1 handler=1 hits=0）"));
    expect(A11yGuard.startupLine("found=0 handler=0 hits=0"),
        (false, "无障碍命中测试保护没有开启（found=0 handler=0 hits=0）"));
    expect(A11yGuard.startupLine(null), (false, "无障碍命中测试保护没有开启（没有记录）"));
  });

  test('the status is read from the process environment as it is now', () {
    // The runner writes the variable after the process started, so Platform.environment
    // (a copy made at startup) never has it. Written here the way the runner does.
    var kernel32 = DynamicLibrary.open("kernel32.dll");
    var alloc = kernel32.lookupFunction<Pointer<Void> Function(Uint32, IntPtr),
        Pointer<Void> Function(int, int)>("LocalAlloc");
    var free = kernel32.lookupFunction<Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)>("LocalFree");
    var set = kernel32.lookupFunction<
        Int32 Function(Pointer<Uint16>, Pointer<Uint16>),
        int Function(Pointer<Uint16>, Pointer<Uint16>)>("SetEnvironmentVariableW");
    Pointer<Uint16> wide(String text) {
      var memory = alloc(0x40, (text.length + 1) * 2).cast<Uint16>();
      memory.asTypedList(text.length).setAll(0, text.codeUnits);
      return memory;
    }

    void write(String? value) {
      var name = wide(A11yGuard.kVariable);
      var text = value == null ? nullptr : wide(value);
      expect(set(name, text), isNot(0));
      free(name.cast());
      if (value != null) {
        free(text.cast());
      }
    }

    write(null);
    expect(A11yGuard.readLive(), isNull);
    write("found=1 handler=1 hits=0");
    expect(A11yGuard.readLive(), "found=1 handler=1 hits=0");
    expect(Platform.environment[A11yGuard.kVariable], isNull);
    write("found=1 handler=1 hits=360");
    expect(A11yGuard.parse(A11yGuard.readLive()), (installed: true, hits: 360));
    write(null);
  }, testOn: "windows");

  test('later: a line only when the count went up', () {
    expect(A11yGuard.hitLine(0, "found=1 handler=1 hits=0"), isNull);
    expect(A11yGuard.hitLine(0, "found=1 handler=1 hits=3"),
        "无障碍命中测试保护拦下了 3 次空指针（共 3 次）：引擎的无障碍树和界面不一致");
    expect(A11yGuard.hitLine(3, "found=1 handler=1 hits=3"), isNull);
    expect(A11yGuard.hitLine(3, "found=1 handler=1 hits=10"),
        "无障碍命中测试保护拦下了 7 次空指针（共 10 次）：引擎的无障碍树和界面不一致");
    expect(A11yGuard.hitLine(3, null), isNull);
    expect(A11yGuard.hitLine(3, "garbage"), isNull);
  });
}
