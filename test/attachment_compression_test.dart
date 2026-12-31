// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fluffychat/utils/attachment_compression/compress_attachment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:matrix/matrix.dart';

import 'utils/test_client.dart';

/// Noise hardly compresses, so this is large for its dimensions.
img.Image _noise(int width, int height, int seed) {
  final random = Random(seed);
  final image = img.Image(width: width, height: height);
  for (final p in image) {
    p.setRgb(random.nextInt(256), random.nextInt(256), random.nextInt(256));
  }
  return image;
}

void main() {
  group('compressAttachment', () {
    late Client client;
    setUpAll(() async => client = await prepareTestClient(loggedIn: true));
    tearDownAll(() => client.dispose(closeDatabase: true));

    Future<MatrixFile> compress(Uint8List bytes, String name) =>
        compressAttachment(MatrixImageFile(bytes: bytes, name: name), client);

    test('makes a photo smaller', () async {
      final photo = img.encodeJpg(_noise(2000, 1000, 1));
      final file = await compress(photo, 'p.jpg');
      final sent = img.decodeJpg(file.bytes)!;
      expect([sent.width, sent.height], [1600, 800]);
      expect([file.info['w'], file.info['h']], [1600, 800]);
      expect(file.size, lessThan(photo.length));
    });

    test('keeps a photo that would get larger', () async {
      final photo = img.encodeJpg(_noise(200, 100, 1), quality: 10);
      expect((await compress(photo, 'p.jpg')).bytes, photo);
    });

    test('keeps the transparency of a PNG', () async {
      final png = img.encodePng(
        img.Image(width: 2000, height: 1000, numChannels: 4),
      );
      final sent = img.decodePng((await compress(png, 'a.png')).bytes)!;
      expect(sent.width, 1600);
      expect(sent.getPixel(5, 5).a, 0);
    });

    test('does not turn a transparent PNG into a JPEG on phones', () async {
      client.customImageResizer = (_) async => MatrixImageFileResizedResponse(
        bytes: Uint8List(1),
        width: 1,
        height: 1,
        mimeType: 'image/jpeg',
      );
      addTearDown(() => client.customImageResizer = null);
      final clear = img.encodePng(
        img.Image(width: 20, height: 10, numChannels: 4),
      );
      final opaque = img.encodePng(img.Image(width: 20, height: 10));
      expect((await compress(clear, 'a.png')).bytes, clear);
      expect((await compress(opaque, 'a.png')).mimeType, 'image/jpeg');
    });

    test('leaves broken images and other files alone', () async {
      final broken = Uint8List.fromList(utf8.encode('GIF89a not really'));
      expect((await compress(broken, 'a.gif')).bytes, broken);
      final text = MatrixFile(bytes: broken, name: 'a.txt');
      expect(await compressAttachment(text, client), same(text));
    });
  });
}
