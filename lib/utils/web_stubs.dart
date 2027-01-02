// Web build stand-ins for the desktop-only helpers in raise_window.dart,
// user_idle.dart, pop_out_window.dart, windows_autostart.dart and linux_background.dart (they use
// dart:ffi / the Windows registry / D-Bus, which a browser build can't compile). Picked by conditional imports.

import 'package:flutter/foundation.dart';

void raiseAppWindow() {}

final poppedOut = ValueNotifier(false);
void togglePopOut() {}

Duration? systemIdleTime() => null;

abstract class WindowsAutostart {
  static bool get enabled => false;
  static bool get minimized => true;
  static void set({required bool enabled, required bool minimized}) {}
  static void refresh() {}
}

abstract class WindowsCloseToTray {
  static bool get value => true;
  static void set(bool toTray) {}
}

abstract class LinuxBackground {
  static Future<void> start() async {}
  static Future<void> setKeepRunning(bool on) async {}
  static Future<void> show() async {}
  static Future<void> quit() async {}
}

abstract class LinuxAutostart {
  static bool get enabled => false;
  static bool get hidden => true;
  static void set({required bool enabled, required bool hidden}) {}
}
