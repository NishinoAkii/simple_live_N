#include "a11y_guard.h"

#include <windows.h>

#include <cstring>
#include <cwchar>

// Why
//
// As soon as any program asks the window for accessibility objects, Flutter
// mirrors its semantics tree into an accessibility tree. Screen readers ask,
// but so does everything that wants to know "what is under this point":
// input methods, translation and screenshot tools, Windows itself. Many of
// them ask at every mouse click.
//
// When the engine cannot apply one semantics update, Flutter 3.50 only logs
// "Failed to update ui::AXTree" and goes on with a tree in which some nodes
// have no delegate. FlutterPlatformNodeDelegateWindows::HitTestSync walks the
// children of a node and uses each child's delegate unchecked (the check is a
// debug-only assertion). The next hit test over such a node reads through a
// null pointer. After a page with a Slider had been opened, the app was lost
// this way at the next click: 0xC0000005 in flutter_windows.dll,
// HitTestSync+0xd4.
//
// How
//
// The missing check is supplied from outside. The loop is found by its
// machine code, not by a fixed address. A vectored exception handler looks
// for one thing only: an access violation at the instruction that reads
// through the delegate, with a null pointer in the register it reads through.
// It then continues the loop with the next child, which is what the check
// would have done. The hit test answers with a sibling or the parent.
//
// If a later Flutter compiles this loop differently, the code is not found,
// nothing is installed and nothing else changes. The outcome is written to
// the environment variable SIMPLE_LIVE_A11Y_GUARD of this process
// ("found=1 handler=1 hits=0"); the Dart side logs it at startup and logs
// again when hits goes up, because every hit means the tree is out of step.

namespace {

// How many places matched (1 is the only good value), whether the handler is
// installed, how many null delegates were skipped.
LONG g_found = 0;
LONG g_handler = 0;
volatile LONG g_hits = 0;

void Report() {
  wchar_t text[80];
  ::swprintf_s(text, L"found=%ld handler=%ld hits=%ld", g_found, g_handler,
               g_hits);
  ::SetEnvironmentVariableW(L"SIMPLE_LIVE_A11Y_GUARD", text);
}

#if defined(_M_X64)

// The loop over the children in HitTestSync, Flutter 3.50.0:
//
//   loop: cmp  r14, r12                 ; no children left?
//         je   done
//         mov  rax, [r14]               ; child
//         mov  r8d, [rax+48h]           ; child->id()
//         mov  rcx, r15                 ; bridge
//         lea  rdx, [rsp+38h]
//         call GetFlutterPlatformNodeDelegateFromID   ; weak_ptr at [rsp+38h]
//         mov  rcx, [rsp+40h]           ; its control block, null when not found
//         mov  eax, [rcx+8]             ; <- reads through null
//         test eax, eax
//         ...
//   next: add  r14, 8
//         jmp  loop
//
// 0 in the mask: the byte is an address and is not compared.
const BYTE kLoop[] = {0x4D, 0x39, 0xE6, 0x0F, 0x84, 0,    0,    0,    0,
                      0x49, 0x8B, 0x06, 0x44, 0x8B, 0x40, 0x48, 0x4C, 0x89,
                      0xF9, 0x48, 0x8D, 0x54, 0x24, 0x38, 0xE8, 0,    0,
                      0,    0,    0x48, 0x8B, 0x4C, 0x24, 0x40, 0x8B, 0x41,
                      0x08, 0x85, 0xC0};
const BYTE kLoopMask[] = {1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1,
                          1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0,
                          0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
// Where "mov eax, [rcx+8]" starts within kLoop.
const size_t kFaultOffset = 34;
// "next": add r14, 8 ; jmp rel32.
const BYTE kNext[] = {0x49, 0x83, 0xC6, 0x08, 0xE9};
// "next" comes after the loop body, well within this many bytes.
const size_t kNextWindow = 0x200;

const BYTE* g_fault = nullptr;
const BYTE* g_next = nullptr;

bool Matches(const BYTE* at) {
  for (size_t i = 0; i < sizeof(kLoop); ++i) {
    if (kLoopMask[i] != 0 && at[i] != kLoop[i]) {
      return false;
    }
  }
  return true;
}

// The "next child" place of the loop that starts at [loop]: the first
// "add r14, 8 ; jmp" after it that jumps back to [loop].
const BYTE* FindNext(const BYTE* loop, const BYTE* end) {
  const BYTE* from = loop + sizeof(kLoop);
  const BYTE* to = from + kNextWindow;
  if (to > end) {
    to = end;
  }
  for (const BYTE* at = from; at + sizeof(kNext) + 4 <= to; ++at) {
    if (std::memcmp(at, kNext, sizeof(kNext)) != 0) {
      continue;
    }
    INT32 distance = 0;
    std::memcpy(&distance, at + sizeof(kNext), sizeof(distance));
    if (at + sizeof(kNext) + 4 + distance == loop) {
      return at;
    }
  }
  return nullptr;
}

void Locate(HMODULE module) {
  const auto base = reinterpret_cast<const BYTE*>(module);
  const auto dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
  const auto nt =
      reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
  const IMAGE_SECTION_HEADER* section = IMAGE_FIRST_SECTION(nt);
  for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i, ++section) {
    if ((section->Characteristics & IMAGE_SCN_MEM_EXECUTE) == 0 ||
        section->Misc.VirtualSize < sizeof(kLoop)) {
      continue;
    }
    const BYTE* begin = base + section->VirtualAddress;
    const BYTE* end = begin + section->Misc.VirtualSize;
    const BYTE* last = end - sizeof(kLoop);
    for (const BYTE* at = begin; at <= last; ++at) {
      at = static_cast<const BYTE*>(
          std::memchr(at, kLoop[0], static_cast<size_t>(last - at) + 1));
      if (at == nullptr) {
        break;
      }
      if (!Matches(at)) {
        continue;
      }
      ++g_found;
      const BYTE* next = FindNext(at, end);
      if (next != nullptr) {
        g_fault = at + kFaultOffset;
        g_next = next;
      }
    }
  }
  // Two matches would mean the pattern is not specific to this loop any
  // more: do not guess.
  if (g_found != 1) {
    g_fault = nullptr;
    g_next = nullptr;
  }
}

LONG CALLBACK OnException(EXCEPTION_POINTERS* info) {
  if (info->ExceptionRecord->ExceptionCode == EXCEPTION_ACCESS_VIOLATION &&
      info->ExceptionRecord->ExceptionAddress == g_fault &&
      info->ContextRecord->Rcx == 0) {
    // Nothing to undo: the weak_ptr on the stack is empty, and every register
    // the loop needs is as the call left it.
    info->ContextRecord->Rip = reinterpret_cast<DWORD64>(g_next);
    ::InterlockedIncrement(&g_hits);
    Report();
    return EXCEPTION_CONTINUE_EXECUTION;
  }
  return EXCEPTION_CONTINUE_SEARCH;
}

void Install() {
  const HMODULE flutter = ::GetModuleHandleW(L"flutter_windows.dll");
  if (flutter == nullptr || g_handler != 0) {
    return;
  }
  Locate(flutter);
  if (g_fault != nullptr &&
      ::AddVectoredExceptionHandler(1, &OnException) != nullptr) {
    g_handler = 1;
  }
}

#else

void Install() {}

#endif  // defined(_M_X64)

}  // namespace

void InstallA11yGuard() {
  Install();
  // Also when nothing was installed: a child window process must not keep the
  // value it inherited from the main window's process.
  Report();
}
