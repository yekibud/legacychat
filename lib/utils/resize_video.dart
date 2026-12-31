// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:cross_file/cross_file.dart';
import 'package:fluffychat/utils/attachment_compression/desktop_video.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:light_compressor_v2/light_compressor_v2.dart';
import 'package:matrix/matrix.dart';
import 'package:mime/mime.dart';

extension ResizeImage on XFile {
  Future<MatrixVideoFile> getVideoInfo({bool compress = true}) async {
    if (await DesktopVideo.isAvailable) {
      return _getDesktopVideoInfo(compress: compress);
    }
    MediaInfo? mediaInfo;
    String? destinationPath;
    try {
      if (PlatformInfos.isMobile || PlatformInfos.isMacOS) {
        if (compress) {
          final result = await LightCompressor().compressVideo(
            path: path,
            videoQuality: VideoQuality.medium,
            android: AndroidConfig(isSharedStorage: false),
            ios: IOSConfig(saveInGallery: false),
            video: Video(videoName: name, targetSizeMb: 5),
          );
          if (result is OnFailure) {
            Logs().e('Failed to compress video!', result);
          }
          if (result is OnSuccess) {
            destinationPath = result.destinationPath;
          }
        }
        mediaInfo = await LightCompressor().getMediaInfo(
          destinationPath ?? path,
        );
      }
    } catch (e, s) {
      Logs().w('Error while fetching video media info', e, s);
    }

    return MatrixVideoFile(
      bytes: destinationPath != null
          ? await XFile(destinationPath).readAsBytes()
          : await readAsBytes(),
      name: name,
      mimeType: destinationPath != null
          ? lookupMimeType(destinationPath)
          : mimeType,
      width: mediaInfo?.width,
      height: mediaInfo?.height,
      duration: mediaInfo?.duration?.inMilliseconds,
    );
  }

  Future<MatrixVideoFile> _getDesktopVideoInfo({required bool compress}) async {
    final compressed = compress ? await DesktopVideo.compress(path) : null;
    if (compressed != null) {
      final dot = name.lastIndexOf('.');
      return MatrixVideoFile(
        bytes: compressed.bytes,
        name: '${dot > 0 ? name.substring(0, dot) : name}.mp4',
        mimeType: 'video/mp4',
        width: compressed.info.width,
        height: compressed.info.height,
        duration: compressed.info.duration,
      );
    }
    VideoInfo? info;
    try {
      info = await DesktopVideo.probe(path);
    } catch (e, s) {
      Logs().w('Error while fetching video media info', e, s);
    }
    return MatrixVideoFile(
      bytes: await readAsBytes(),
      name: name,
      mimeType: mimeType,
      width: info?.width,
      height: info?.height,
      duration: info?.duration,
    );
  }

  Future<MatrixImageFile?> getVideoThumbnail() async {
    if (await DesktopVideo.isAvailable) {
      final bytes = await DesktopVideo.thumbnail(path);
      if (bytes == null) return null;
      return MatrixImageFile.create(
        bytes: bytes,
        name: 'thumbnail.jpg',
        mimeType: 'image/jpeg',
        nativeImplementations: ClientManager.nativeImplementations,
      );
    }
    if (!PlatformInfos.isMobile) return null;

    try {
      final thumbnailPath = await LightCompressor().getVideoThumbnail(path);
      final bytes = await XFile(thumbnailPath).readAsBytes();
      return MatrixImageFile(bytes: bytes, name: name);
    } catch (e, s) {
      Logs().w('Error while compressing video', e, s);
    }
    return null;
  }
}
