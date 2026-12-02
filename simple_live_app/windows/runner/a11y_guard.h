#ifndef RUNNER_A11Y_GUARD_H_
#define RUNNER_A11Y_GUARD_H_

// Keeps an accessibility hit test from crashing the app when Flutter's
// accessibility tree has a node without its delegate. Call once at startup.
// The reason and the way it works are described in a11y_guard.cpp.
void InstallA11yGuard();

#endif  // RUNNER_A11Y_GUARD_H_
