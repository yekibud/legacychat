// SPDX-FileCopyrightText: 2027-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/notifications/show_local_notification.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:matrix/matrix.dart';
import 'package:xdg_status_notifier_item/xdg_status_notifier_item.dart';

/// LJ fork: on Linux, LegacyChat goes on without its window, so that it can
/// still notify. The window itself is in linux/my_application.cc.
abstract class LinuxBackground {
  static const _channel = MethodChannel(
    'io.github.ljlongwing.legacychat/window',
  );
  static const _trayService = 'org.kde.StatusNotifierWatcher';

  static DBusClient? _bus;
  static StreamSubscription<DBusNameOwnerChangedEvent>? _trayChanges;
  static DBusClient? _trayBus;

  static Future<void> start() async {
    if (!Platform.isLinux) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'hidden') await _explainOnce();
    });
    LinuxAutostart.refresh();
    await _apply();
  }

  static Future<void> setKeepRunning(bool on) async {
    await AppSettings.keepRunning.setItem(on);
    await _apply();
  }

  static Future<void> show() => _channel.invokeMethod('show');

  static Future<void> quit() => _channel.invokeMethod('quit');

  static Future<void> _apply() async {
    final on = AppSettings.keepRunning.value;
    await _channel.invokeMethod('setKeepRunning', on);
    try {
      await (on ? _followTray() : _leaveTray());
    } catch (e, s) {
      Logs().w('Unable to use the tray', e, s);
    }
  }

  /// Not every desktop has a tray, and GNOME's goes away with the lock screen.
  static Future<void> _followTray() async {
    if (_bus != null) return;
    final bus = _bus = DBusClient.session();
    _trayChanges = bus.nameOwnerChanged
        .where((change) => change.name == _trayService)
        .listen((change) => change.newOwner == null ? null : _addIcon());
    if (await bus.nameHasOwner(_trayService)) await _addIcon();
  }

  static Future<void> _leaveTray() async {
    await _trayChanges?.cancel();
    await _trayBus?.close();
    await _bus?.close();
    _trayChanges = null;
    _trayBus = null;
    _bus = null;
  }

  static Future<void> _addIcon() async {
    await _trayBus?.close();
    final bus = _trayBus = DBusClient.session();
    await StatusNotifierItemClient(
      id: 'legacychat',
      title: 'LegacyChat',
      category: StatusNotifierItemCategory.communications,
      iconName:
          '${File(Platform.resolvedExecutable).parent.path}'
          '/data/flutter_assets/assets/logo/mini/logo_mini.png',
      onActivate: (_, _) => show(),
      menu: DBusMenuItem(
        children: [
          DBusMenuItem(label: 'Open LegacyChat', onClicked: show),
          DBusMenuItem(label: 'Quit', onClicked: quit),
        ],
      ),
      bus: bus,
    ).connect();
  }

  static Future<void> _explainOnce() async {
    if (AppSettings.keepRunningExplained.value) return;
    await AppSettings.keepRunningExplained.setItem(true);
    await FlutterLocalNotificationsPlugin().show(
      id: 'keep_running'.hashCode,
      title: 'LegacyChat is still running',
      body:
          'So you keep getting notifications. Start it again to see your '
          'chats, or press Ctrl+Q there to quit. You can change this in '
          'Settings → Chat.',
      notificationDetails: NotificationDetails(
        linux: LinuxNotificationDetails(customHints: linuxAppHints),
      ),
    );
  }
}

/// Starts LegacyChat at sign-in, with an entry in the user's autostart folder.
abstract class LinuxAutostart {
  static const _hiddenArg = '--hidden';

  static File get _entry {
    final environment = Platform.environment;
    final config =
        environment['XDG_CONFIG_HOME'] ?? '${environment['HOME']}/.config';
    return File('$config/autostart/io.github.ljlongwing.legacychat.desktop');
  }

  static bool get enabled => _entry.existsSync();

  static bool get hidden =>
      !enabled || _entry.readAsStringSync().contains(_hiddenArg);

  static void set({required bool enabled, required bool hidden}) {
    if (!enabled) {
      if (_entry.existsSync()) _entry.deleteSync();
      return;
    }
    _entry.parent.createSync(recursive: true);
    _entry.writeAsStringSync(
      '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=LegacyChat\n'
      'Icon=io.github.ljlongwing.legacychat\n'
      'Exec="${Platform.resolvedExecutable}"${hidden ? ' $_hiddenArg' : ''}\n'
      'X-GNOME-Autostart-enabled=true\n',
    );
  }

  /// Keeps the entry pointing at this program after it was moved.
  static void refresh() {
    try {
      if (enabled) set(enabled: true, hidden: hidden);
    } on IOException catch (e) {
      Logs().w('Unable to refresh the autostart entry', e);
    }
  }
}
