// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fluffychat/utils/attachment_compression/compress_attachment.dart';
import 'package:fluffychat/utils/attachment_compression/shrink_animated_gif.dart';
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

Uint8List _gif(int width, int height, {int frames = 6, int duration = 10}) {
  final encoder = img.GifEncoder(dither: img.DitherKernel.none);
  for (var i = 0; i < frames; i++) {
    encoder.addFrame(_noise(width, height, i), duration: duration);
  }
  return encoder.finish()!;
}

int _duration(Uint8List gif) => (img.GifDecoder().startDecode(
  gif,
))!.frames.fold(0, (sum, frame) => sum + frame.duration);

void main() {
  test('a large GIF gets smaller and stays animated', () {
    final gif = _gif(600, 400);
    final shrunk = shrinkAnimatedGif(gif, maxDimension: 1600, maxSize: 500000)!;
    expect(shrunk.bytes.length, lessThan(gif.length));
    final decoded = img.decodeGif(shrunk.bytes)!;
    expect(decoded.numFrames, 6);
    expect([decoded.width, decoded.height], [shrunk.width, shrunk.height]);
    expect(shrunk.width / shrunk.height, closeTo(1.5, 0.02));
    expect(_duration(shrunk.bytes), _duration(gif));
  });

  test('dropping frames keeps the length of the animation', () {
    final gif = _gif(300, 200, frames: 12, duration: 3);
    final shrunk = shrinkAnimatedGif(gif, maxDimension: 1600, maxSize: 1000)!;
    expect(img.decodeGif(shrunk.bytes)!.numFrames, 4);
    expect(_duration(shrunk.bytes), 36);
  });

  test('left out pixels show the frame before', () {
    img.Image frame(int x) {
      final image = img.Image(width: 400, height: 300);
      img.fill(image, color: img.ColorRgb8(20, 40, 200));
      return img.fillRect(
        image,
        x1: x,
        y1: 100,
        x2: x + 80,
        y2: 180,
        color: img.ColorRgb8(240, 220, 10),
      );
    }

    final encoder = img.GifEncoder();
    for (final x in [20, 120, 220]) {
      encoder.addFrame(frame(x), duration: 10);
    }
    final gif = encoder.finish()!;
    final shrunk = shrinkAnimatedGif(gif, maxDimension: 200)!;
    final frames = img.decodeGif(shrunk.bytes)!.frames;
    for (final (i, x) in [20, 120, 220].indexed) {
      final box = frames[i].getPixel((x + 40) ~/ 2, 70);
      expect([box.r, box.b], [closeTo(240, 15), closeTo(10, 15)]);
      for (final other in [20, 120, 220].where((o) => o != x)) {
        final background = frames[i].getPixel((other + 40) ~/ 2, 70);
        expect(
          [background.r, background.b],
          [closeTo(20, 15), closeTo(200, 15)],
        );
      }
    }
  });

  test('small GIFs and other images are left alone', () {
    expect(shrinkAnimatedGif(_gif(60, 40), maxDimension: 1600), isNull);
    expect(
      shrinkAnimatedGif(
        img.encodePng(_noise(60, 40, 1)),
        maxDimension: 1600,
        maxSize: 10,
      ),
      isNull,
    );
  });

  group('compressAttachment', () {
    late Client client;
    setUpAll(() async => client = await prepareTestClient(loggedIn: true));
    tearDownAll(() => client.dispose(closeDatabase: true));

    Future<CompressedAttachment> compress(Uint8List bytes, String name) =>
        compressAttachment(MatrixImageFile(bytes: bytes, name: name), client);

    test('makes a photo smaller', () async {
      final photo = img.encodeJpg(_noise(2000, 1000, 1));
      final (:file, :thumbnail) = await compress(photo, 'p.jpg');
      final sent = img.decodeJpg(file.bytes)!;
      expect([sent.width, sent.height], [1600, 800]);
      expect([file.info['w'], file.info['h']], [1600, 800]);
      expect(file.size, lessThan(photo.length));
    });

    test('keeps a photo that would get larger', () async {
      final photo = img.encodeJpg(_noise(200, 100, 1), quality: 10);
      expect((await compress(photo, 'p.jpg')).file.bytes, photo);
    });

    test('keeps the transparency of a PNG', () async {
      final png = img.encodePng(
        img.Image(width: 2000, height: 1000, numChannels: 4),
      );
      final sent = img.decodePng((await compress(png, 'a.png')).file.bytes)!;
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
      expect((await compress(clear, 'a.png')).file.bytes, clear);
      expect((await compress(opaque, 'a.png')).file.mimeType, 'image/jpeg');
    });

    test('gives a GIF a still thumbnail', () async {
      final gif = _gif(300, 200);
      final (:file, :thumbnail) = await compress(gif, 'a.gif');
      expect(file.bytes, gif);
      expect(file.mimeType, 'image/gif');
      expect([file.info['w'], file.info['h']], [300, 200]);
      expect(thumbnail!.mimeType, 'image/jpeg');
      expect(img.decodeJpg(thumbnail.bytes)!.width, 300);
    });

    test('leaves broken images and other files alone', () async {
      final broken = Uint8List.fromList(utf8.encode('GIF89a not really'));
      expect((await compress(broken, 'a.gif')).file.bytes, broken);
      final text = MatrixFile(bytes: broken, name: 'a.txt');
      expect((await compressAttachment(text, client)).file, same(text));
    });
  });
}
