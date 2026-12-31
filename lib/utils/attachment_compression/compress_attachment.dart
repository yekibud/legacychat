// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:math';
import 'dart:ui' as ui;

import 'package:blurhash_dart/blurhash_dart.dart';
import 'package:fluffychat/utils/attachment_compression/shrink_animated_gif.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:matrix/matrix.dart';

const int _maxDimension = 1600;
const int _jpegQuality = 75;

/// A file that is ready for [Room.sendFileEvent], which must not be asked to
/// shrink it again. Without a [thumbnail] the SDK makes one.
typedef CompressedAttachment = ({MatrixFile file, MatrixImageFile? thumbnail});

/// Makes photos and GIFs smaller. Other files are returned as they are; videos
/// are compressed while they are read, see resize_video.dart.
Future<CompressedAttachment> compressAttachment(
  MatrixFile file,
  Client client,
) async {
  if (file is! MatrixImageFile) return (file: file, thumbnail: null);
  try {
    if (isAnimatedGif(file.bytes)) {
      return await compute(_compressGif, (bytes: file.bytes, name: file.name));
    }
    return (file: await _compressPhoto(file, client), thumbnail: null);
  } catch (e, s) {
    Logs().w('Unable to compress image, sending the original', e, s);
    return (file: file, thumbnail: null);
  }
}

Future<MatrixImageFile> _compressPhoto(
  MatrixImageFile file,
  Client client,
) async {
  final platformResizer = client.customImageResizer;
  // The platform resizer always makes JPEGs, which have no transparency.
  if (platformResizer != null &&
      file.mimeType != 'image/jpeg' &&
      await _hasTransparency(file.bytes)) {
    return file;
  }
  final compressed = await MatrixImageFile.shrink(
    bytes: file.bytes,
    name: file.name,
    mimeType: file.mimeType,
    maxDimension: _maxDimension,
    customImageResizer:
        platformResizer ?? (arguments) => compute(_resizePhoto, arguments),
  );
  return platformResizer == null && compressed.size >= file.size
      ? file
      : compressed;
}

Future<bool> _hasTransparency(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final pixels = await frame.image.toByteData();
  frame.image.dispose();
  codec.dispose();
  if (pixels == null) return false;
  for (var i = 3; i < pixels.lengthInBytes; i += 4) {
    if (pixels.getUint8(i) < 255) return true;
  }
  return false;
}

/// The SDK's own resizer saves JPEGs at quality 100, which can make a photo
/// larger than it was.
MatrixImageFileResizedResponse? _resizePhoto(
  MatrixImageFileResizeArguments arguments,
) {
  if (!img.JpegDecoder().isValidFile(arguments.bytes)) {
    return MatrixImageFile.resizeImplementation(arguments);
  }
  final original = img.decodeJpg(arguments.bytes)!;
  final resized = _fit(original, arguments.maxDimension);
  return MatrixImageFileResizedResponse(
    bytes: img.encodeJpg(resized, quality: _jpegQuality),
    width: resized.width,
    height: resized.height,
    originalWidth: original.width,
    originalHeight: original.height,
    mimeType: 'image/jpeg',
    blurhash: _blurhash(resized),
  );
}

CompressedAttachment _compressGif(({Uint8List bytes, String name}) gif) {
  final decoder = img.GifDecoder();
  final info = decoder.startDecode(gif.bytes)!;
  final firstFrame = decoder.decodeFrame(0)!.convert(numChannels: 3);
  final shrunk = shrinkAnimatedGif(gif.bytes, maxDimension: _maxDimension);
  final still = _fit(firstFrame, Client.defaultThumbnailSize);
  final blurhash = _blurhash(still);
  return (
    file: MatrixImageFile(
      bytes: shrunk?.bytes ?? gif.bytes,
      name: gif.name,
      mimeType: 'image/gif',
      width: shrunk?.width ?? info.width,
      height: shrunk?.height ?? info.height,
      blurhash: blurhash,
    ),
    // The SDK would upload the whole GIF a second time as its thumbnail.
    thumbnail: MatrixImageFile(
      bytes: img.encodeJpg(still, quality: _jpegQuality),
      name: 'thumbnail.jpg',
      mimeType: 'image/jpeg',
      width: still.width,
      height: still.height,
      blurhash: blurhash,
    ),
  );
}

img.Image _fit(img.Image image, int maxDimension) {
  if (max(image.width, image.height) <= maxDimension) return image;
  return image.width >= image.height
      ? img.copyResize(image, width: maxDimension)
      : img.copyResize(image, height: maxDimension);
}

String _blurhash(img.Image image) => BlurHash.encode(
  img.copyResize(image, width: 64),
  numCompX: 4,
  numCompY: 3,
).hash;
