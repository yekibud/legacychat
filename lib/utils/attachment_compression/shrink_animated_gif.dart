// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart';

/// Smaller GIFs are sent as they are; larger ones are brought down to this.
const int maxAnimatedGifSize = 2 * 1024 * 1024;

const int _firstMaxDimension = 480;
const int _minDimension = 240;

/// In 1/100 s, so at most 12.5 frames per second.
const int _minFrameDuration = 8;

/// Per color channel. Pixels that changed less since the last frame are left
/// out of the next one, which is what makes the file small.
const int _unchangedTolerance = 12;

const int _transparent = 255;

typedef ShrunkGif = ({Uint8List bytes, int width, int height});

bool isGif(Uint8List bytes) =>
    bytes.length > 3 &&
    bytes[0] == 0x47 && // G
    bytes[1] == 0x49 && // I
    bytes[2] == 0x46; // F

bool isAnimatedGif(Uint8List bytes) =>
    isGif(bytes) && (GifDecoder().startDecode(bytes)?.numFrames ?? 0) > 1;

/// Shrinks an animated GIF and keeps its animation. Returns null if [bytes]
/// is no animated GIF, is small enough already or does not get smaller.
ShrunkGif? shrinkAnimatedGif(
  Uint8List bytes, {
  required int maxDimension,
  int maxSize = maxAnimatedGifSize,
}) {
  if (!isGif(bytes)) return null;
  final decoder = GifDecoder();
  final info = decoder.startDecode(bytes);
  if (info == null || info.numFrames < 2) return null;

  final originalDimension = max(info.width, info.height);
  final tooLarge = bytes.length > maxSize;
  if (!tooLarge && originalDimension <= maxDimension) return null;

  var dimension = min(originalDimension, maxDimension);
  if (tooLarge) dimension = min(dimension, _firstMaxDimension);
  while (true) {
    final (:gif, :size) = _encode(
      decoder,
      info,
      dimension / originalDimension,
      dimension > _minDimension ? maxSize : null,
    );
    if (gif != null) return size < bytes.length ? gif : null;
    if (size == 0) return null;
    final factor = sqrt(maxSize / size) * 0.95;
    dimension = max(_minDimension, (dimension * factor).floor());
  }
}

/// Works on one frame at a time: all frames of a large GIF at once can take
/// more memory than a phone has to spare.
///
/// Gives up once the result is going to be larger than [maxSize], and returns
/// the expected size instead. A size of 0 means that the GIF is broken.
({ShrunkGif? gif, int size}) _encode(
  GifDecoder decoder,
  GifInfo info,
  double scale,
  int? maxSize,
) {
  final width = max(1, (info.width * scale).round());
  final height = max(1, (info.height * scale).round());
  final canvas = Image(width: info.width, height: info.height, numChannels: 4);
  final shown = Uint8List(width * height * 3);
  final encoder = GifEncoder();
  bool? hasTransparency;
  var duration = 0;

  for (var i = 0; i < info.numFrames; i++) {
    final frame = info.frames[i];
    final image = decoder.decodeFrame(i);
    if (image == null) return (gif: null, size: 0);
    final restore = frame.disposal == 3 ? canvas.clone() : null;
    _draw(image, canvas, frame.x, frame.y);

    // Viewers show frames without a usable duration for 1/10 s.
    duration += frame.duration < 2 ? 10 : frame.duration;
    if (duration >= _minFrameDuration || i == info.numFrames - 1) {
      final transparency = hasTransparency ??= canvas.any((p) => p.a == 0);
      // Leaving out unchanged pixels needs the last frame to stay visible,
      // which a transparent GIF can not have: its old pixels would remain.
      encoder.dispose = transparency ? 2 : 1;
      encoder.addFrame(
        _toPalette(
          copyResize(
            canvas,
            width: width,
            height: height,
            interpolation: transparency
                ? Interpolation.nearest
                : Interpolation.average,
          ),
          transparency || encoder.output == null ? null : shown,
          shown,
        ),
        duration: duration,
      );
      duration = 0;

      final expected = encoder.output!.length * info.numFrames ~/ (i + 1);
      if (maxSize != null &&
          i >= info.numFrames ~/ 8 &&
          expected > maxSize * 1.3) {
        return (gif: null, size: expected);
      }
    }

    if (restore != null) {
      canvas.toUint8List().setAll(0, restore.toUint8List());
    } else if (frame.disposal == 2) {
      _clear(canvas, frame);
    }
  }
  final bytes = encoder.finish()!;
  return (
    gif: maxSize != null && bytes.length > maxSize
        ? null
        : (bytes: bytes, width: width, height: height),
    size: bytes.length,
  );
}

void _draw(Image from, Image canvas, int left, int top) {
  final pixels = canvas.toUint8List();
  final indexes = from.toUint8List();
  final palette = from.palette!;
  final colors = Uint8List(256 * 4);
  for (var i = 0; i < min(palette.numColors, 256); i++) {
    colors[i * 4] = palette.getRed(i).toInt();
    colors[i * 4 + 1] = palette.getGreen(i).toInt();
    colors[i * 4 + 2] = palette.getBlue(i).toInt();
    colors[i * 4 + 3] = palette.getAlpha(i).toInt();
  }
  for (var y = 0, s = 0; y < from.height; y++) {
    var d = ((top + y) * canvas.width + left) * 4;
    for (var x = 0; x < from.width; x++, s++, d += 4) {
      final c = indexes[s] * 4;
      if (colors[c + 3] == 0) continue;
      pixels[d] = colors[c];
      pixels[d + 1] = colors[c + 1];
      pixels[d + 2] = colors[c + 2];
      pixels[d + 3] = 255;
    }
  }
}

void _clear(Image canvas, GifImageDesc frame) {
  final pixels = canvas.toUint8List();
  for (var y = frame.y; y < frame.y + frame.height; y++) {
    final start = (y * canvas.width + frame.x) * 4;
    pixels.fillRange(start, start + frame.width * 4, 0);
  }
}

/// Reduces [image] to 255 colors and one transparent one, which stands for
/// the pixels that look like [previous]. Writes what is then visible to
/// [shown].
Image _toPalette(Image image, Uint8List? previous, Uint8List shown) {
  final quantizer = OctreeQuantizer(image, numberOfColors: _transparent);
  final colors = quantizer.palette;
  final palette = PaletteUint8(256, 4);
  for (var i = 0; i < min(colors.numColors, _transparent); i++) {
    palette.setRgba(
      i,
      colors.getRed(i),
      colors.getGreen(i),
      colors.getBlue(i),
      255,
    );
  }
  for (var i = colors.numColors; i < _transparent; i++) {
    palette.setRgba(i, 0, 0, 0, 255);
  }
  palette.setRgba(_transparent, 0, 0, 0, 0);

  final result = Image(
    width: image.width,
    height: image.height,
    numChannels: 1,
    palette: palette,
  );
  final source = image.toUint8List();
  final indexes = result.toUint8List();
  for (var i = 0, s = 0, d = 0; i < indexes.length; i++, s += 4, d += 3) {
    final r = source[s], g = source[s + 1], b = source[s + 2];
    if (source[s + 3] < 128 ||
        (previous != null &&
            (r - previous[d]).abs() <= _unchangedTolerance &&
            (g - previous[d + 1]).abs() <= _unchangedTolerance &&
            (b - previous[d + 2]).abs() <= _unchangedTolerance)) {
      indexes[i] = _transparent;
      continue;
    }
    final index = quantizer.getColorIndexRgb(r, g, b);
    indexes[i] = index;
    shown[d] = palette.getRed(index).toInt();
    shown[d + 1] = palette.getGreen(index).toInt();
    shown[d + 2] = palette.getBlue(index).toInt();
  }
  return result;
}
