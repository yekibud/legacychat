// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/chat/send_file_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' hide Client;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import 'utils/test_client.dart';

void main() {
  late Client client;
  final uploads = <Uint8List>[];
  Map<String, dynamic>? sent;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    client = await prepareTestClient(loggedIn: true);
    client.backgroundSync = false;
    await client.abortSync();
    client.httpClient = MockClient((request) async {
      final path = request.url.path;
      Response json(Object body) => Response(jsonEncode(body), 200);
      if (path.endsWith('/upload')) {
        uploads.add(request.bodyBytes);
        return json({'content_uri': 'mxc://example.com/${uploads.length}'});
      }
      if (path.contains('/send/m.room.message/')) {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return json({'event_id': r'$sent'});
      }
      if (path.endsWith('/members')) return json({'chunk': []});
      if (path.endsWith('/versions')) {
        return json({
          'versions': ['v1.11'],
        });
      }
      return json({});
    });
  });

  Future<void> send(
    WidgetTester tester,
    Uint8List bytes, {
    required bool compress,
  }) async {
    uploads.clear();
    sent = null;
    final room = Room(
      id: RoomId('!unencrypted:example.com'),
      client: client,
      membership: Membership.join,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<bool>(
                context: context,
                builder: (_) => SendFileDialog(
                  room: room,
                  files: [
                    XFile.fromData(
                      bytes,
                      path: 'p.jpg',
                      mimeType: 'image/jpeg',
                    ),
                  ],
                  outerContext: context,
                  threadLastEventId: null,
                  threadRootEventId: null,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (!compress) {
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
    }
    await tester.runAsync(() async {
      await tester.tap(find.text('Send'));
      for (var i = 0; i < 100 && sent == null; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      }
    });
  }

  final photo = img.encodeJpg(
    img.Image(width: 2000, height: 1000),
    quality: 100,
  );

  testWidgets('Compress uploads the smaller photo', (tester) async {
    await send(tester, photo, compress: true);
    final uploaded = img.decodeJpg(uploads.first)!;
    expect([uploaded.width, uploaded.height], [1600, 800]);
    expect(sent!['info']['size'], uploads.first.length);
    expect(sent!['info']['w'], 1600);
  });

  testWidgets('without Compress the original is uploaded', (tester) async {
    await send(tester, photo, compress: false);
    expect(uploads.first, photo);
    expect(sent!['info']['size'], photo.length);
  });
}
