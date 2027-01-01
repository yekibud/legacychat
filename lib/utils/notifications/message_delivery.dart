// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:flutter/foundation.dart';

/// How new messages reach an Android phone while LegacyChat is not open.
enum MessageDelivery {
  automatic('Automatic', 'UnifiedPush if you have an app for it, else Google'),
  google('Google push', 'Uses the least battery'),
  unifiedPush('UnifiedPush', 'Through an app you choose, such as ntfy'),
  stayConnected(
    'Stay connected',
    'Straight from your server, without Google or another app. Uses more '
        'battery, and a notification stays visible.',
  );

  final String title, description;
  const MessageDelivery(this.title, this.description);

  static MessageDelivery get current => PlatformInfos.isAndroid
      ? values.asNameMap()[AppSettings.messageDelivery.value] ?? automatic
      : automatic;

  /// Tells the settings page when this changes from somewhere else.
  static final changed = ValueNotifier(current);

  Future<void> choose() async {
    await AppSettings.messageDelivery.setItem(name);
    changed.value = this;
  }

  bool get allowsUnifiedPush => this == automatic || this == unifiedPush;
}
