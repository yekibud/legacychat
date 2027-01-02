// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:fluffychat/utils/notifications/stay_connected.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' hide Client;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';

import 'utils/test_client.dart';

const _roomId = '!room:example.com';

Map<String, Object?> _message(String id) => {
  'next_batch': 'after_$id',
  'rooms': {
    'join': {
      _roomId: {
        'unread_notifications': {'notification_count': 1},
        'timeline': {
          'events': [
            {
              'type': 'm.room.message',
              'event_id': id,
              'sender': '@alice:example.com',
              'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
              'content': {'msgtype': 'm.text', 'body': 'Hi'},
            },
          ],
        },
      },
    },
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(
    'io.github.ljlongwing.legacychat/stay_connected',
  );
  late Client client;
  late StayConnected stayConnected;
  late List<String> calls;
  late List<Event> messages;

  /// Requests waiting at the "server", with how long they are willing to wait.
  late List<(String? timeout, Completer<Response> answer)> waiting;

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  void answer(Map<String, Object?> body) =>
      waiting.last.$2.complete(Response(jsonEncode(body), 200));

  Future<void> tell(String event) => TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(event)),
        (_) {},
      );

  setUp(() async {
    calls = [];
    messages = [];
    waiting = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(
            call.arguments == null
                ? call.method
                : '${call.method} ${call.arguments}',
          );
          return null;
        });
    client = await prepareTestClient(loggedIn: true);
    await client.abortSync();
    client.httpClient = MockClient((request) {
      if (!request.url.path.endsWith('/sync')) {
        return Future.value(Response('{}', 200));
      }
      final answer = Completer<Response>();
      waiting.add((request.url.queryParameters['timeout'], answer));
      return answer.future;
    });
    stayConnected = StayConnected(
      clients: () => [client],
      onMessage: (event) async => messages.add(event),
    );
    await stayConnected.start();
  });

  tearDown(() async {
    await stayConnected.stop();
    await client.dispose(closeDatabase: true);
  });

  test('waits long while off screen and again after each answer', () async {
    stayConnected.offScreen();
    await until(() => waiting.length == 1);
    expect(waiting.single.$1, '240000');
    answer({'next_batch': 'nothing_new'});
    await until(() => waiting.length == 2);
    expect(waiting.last.$1, '240000');
  });

  test('hands over a new message and lets the phone sleep again', () async {
    stayConnected.offScreen();
    await until(() => waiting.length == 1);
    answer(_message(r'$first'));
    await until(() => messages.length == 1);
    expect(messages.single.eventId, r'$first');
    await until(() => calls.last == 'awake false');
    expect(calls, containsAllInOrder(['start', 'awake true', 'awake false']));
  });

  test('stops waiting when the app is opened', () async {
    stayConnected.offScreen();
    await until(() => waiting.length == 1);
    stayConnected.onScreen();
    answer({'next_batch': 'nothing_new'});
    await Future.delayed(const Duration(milliseconds: 200));
    expect(waiting.length, 1);
    expect(stayConnected.isWaiting, isFalse);
  });

  test('connects again when the phone changes networks', () async {
    stayConnected.offScreen();
    await until(() => waiting.length == 1);
    await tell('networkChanged');
    await until(() => waiting.length == 2);
    // The old request does not start a second loop.
    waiting.first.$2.complete(Response('{"next_batch": "late"}', 200));
    await Future.delayed(const Duration(milliseconds: 200));
    expect(waiting.length, 2);
  });

  test('leaves a healthy connection alone when checking', () async {
    stayConnected.offScreen();
    await until(() => waiting.length == 1);
    await tell('check');
    await Future.delayed(const Duration(milliseconds: 200));
    expect(waiting.length, 1);
  });

  test('waits less long once requests keep being cut off', () {
    const cutOffAfter = Duration(seconds: 60);
    stayConnected.adaptWait(const Duration(seconds: 2)); // no connection
    stayConnected.adaptWait(cutOffAfter);
    expect(stayConnected.wait, StayConnected.longestWait);
    stayConnected.adaptWait(cutOffAfter);
    expect(stayConnected.wait, const Duration(seconds: 48));
    stayConnected.adaptWait(const Duration(seconds: 31));
    stayConnected.adaptWait(const Duration(seconds: 31));
    expect(stayConnected.wait, StayConnected.shortestWait);
  });
}
