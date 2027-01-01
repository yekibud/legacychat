// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:math';

import 'package:fluffychat/utils/notifications/message_delivery.dart';
import 'package:flutter/services.dart';
import 'package:matrix/matrix.dart';

/// LJ fork: gets new messages without any push service. StayConnected.kt keeps
/// the app running; while it is off screen, this keeps one request per account
/// waiting at the server, which answers as soon as there is something new.
class StayConnected {
  StayConnected({required this.clients, required this.onMessage}) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'networkChanged':
          // The old connection is dead, but nothing says so.
          _restart();
        case 'check':
          _restartIfStuck();
      }
    });
  }

  final List<Client> Function() clients;
  final Future<void> Function(Event event) onMessage;

  static const _channel = MethodChannel(
    'io.github.ljlongwing.legacychat/stay_connected',
  );

  static bool get isChosen =>
      MessageDelivery.current == MessageDelivery.stayConnected;

  static const longestWait = Duration(minutes: 4);
  static const shortestWait = Duration(seconds: 30);

  /// How long the server holds a request when nothing happens. Gets shorter if
  /// something on the way cuts waiting requests off.
  Duration wait = longestWait;
  int _cutOff = 0;
  int _handling = 0;

  /// Each start of waiting gets a number, so that older loops end.
  int _round = 0;
  bool _waiting = false;
  bool get isWaiting => _waiting;
  final _lastAnswer = <String, DateTime>{};
  final _subscriptions = <Client, StreamSubscription<Event>>{};

  Future<void> start() async {
    for (final client in clients()) {
      _subscriptions[client] ??= client.onNotification.stream.listen(
        (event) => _handle(client, event),
      );
    }
    await _channel.invokeMethod('start');
  }

  Future<void> stop() async {
    onScreen();
    for (final subscription in _subscriptions.values) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _channel.invokeMethod('stop');
  }

  Future<void> askBatteryExemption() =>
      _channel.invokeMethod('askBatteryExemption');

  /// The app's normal sync loop takes over.
  void onScreen() {
    _waiting = false;
    _round++;
  }

  void offScreen() {
    if (_waiting) return;
    _waiting = true;
    _startRound();
  }

  void _startRound() {
    final round = ++_round;
    for (final client in clients()) {
      client.backgroundSync = false;
      _lastAnswer[client.clientName] = DateTime.now();
      unawaited(_waitForMessages(client, round));
    }
  }

  Future<void> _restart() async {
    if (!_waiting) return;
    _round++;
    await Future.wait(clients().map((client) => client.abortSync()));
    if (_waiting) _startRound();
  }

  void _restartIfStuck() {
    final latest = DateTime.now().subtract(wait + const Duration(minutes: 1));
    if (_lastAnswer.values.any((answer) => answer.isBefore(latest))) {
      Logs().i('[Stay connected] No answer for too long, connecting again');
      _restart();
    }
  }

  Future<void> _waitForMessages(Client client, int round) async {
    var failures = 0;
    while (round == _round && client.isLogged()) {
      final watch = Stopwatch()..start();
      await client.oneShotSync(timeout: wait);
      if (round != _round) return;
      if (client.onSyncStatus.value?.status != SyncStatus.error) {
        _lastAnswer[client.clientName] = DateTime.now();
        failures = 0;
        if (watch.elapsed >= wait) _cutOff = 0;
        continue;
      }
      adaptWait(watch.elapsed);
      failures++;
      await Future.delayed(
        Duration(seconds: min(300, 5 * pow(2, min(failures, 6)).toInt())),
      );
    }
  }

  /// A request that waited a while and then failed was probably cut off on the
  /// way. Twice in a row: wait less long from now on.
  void adaptWait(Duration failedAfter) {
    if (failedAfter < shortestWait || failedAfter > wait) return;
    if (++_cutOff < 2) return;
    _cutOff = 0;
    final shorter = failedAfter * 0.8;
    wait = shorter < shortestWait ? shortestWait : shorter;
    Logs().i('[Stay connected] Waiting $wait per request from now on');
  }

  Future<void> _handle(Client client, Event event) async {
    // The event is sent out before the sync that brought it is stored.
    final stored = client.onSyncStatus.stream
        .firstWhere(
          (update) =>
              update.status == SyncStatus.finished ||
              update.status == SyncStatus.error,
        )
        .timeout(const Duration(seconds: 10));
    _handling++;
    try {
      await (_channel.invokeMethod('awake', true), stored).wait;
      await onMessage(event);
    } catch (e, s) {
      Logs().w('[Stay connected] Unable to notify', e, s);
    } finally {
      if (--_handling == 0) await _channel.invokeMethod('awake', false);
    }
  }
}
