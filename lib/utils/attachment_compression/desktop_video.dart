// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fluffychat/utils/platform_infos.dart';
import 'package:matrix/matrix.dart';

const int _maxDimension = 1280;
const int _thumbnailDimension = 800;

typedef VideoInfo = ({int? width, int? height, int? duration});

/// Video tools for Linux and Windows, where no plugin can compress videos.
/// They use the ffmpeg that is installed on the computer.
abstract class DesktopVideo {
  static Future<bool>? _available;

  /// Whether this is a desktop with an ffmpeg that can make H.264 videos,
  /// which everything can play.
  static Future<bool> get isAvailable => _available ??= _checkAvailable();

  static Future<bool> _checkAvailable() async {
    if (!PlatformInfos.isLinux && !PlatformInfos.isWindows) return false;
    try {
      final encoders = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-encoders',
      ]);
      final probe = await Process.run('ffprobe', ['-version']);
      return probe.exitCode == 0 &&
          encoders.stdout.toString().contains('libx264');
    } on ProcessException {
      return false;
    }
  }

  /// Returns null if the video can't be compressed or would not get smaller.
  static Future<({Uint8List bytes, VideoInfo info})?> compress(String path) =>
      _withOutput('video.mp4', (output) async {
        await _ffmpeg([
          '-i', path,
          '-map', '0:v:0', '-map', '0:a:0?',
          // Phones store where a video was taken.
          '-map_metadata', '-1',
          '-vf', _scaleTo(_maxDimension, evenSides: true),
          '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '26',
          '-pix_fmt', 'yuv420p',
          '-c:a', 'aac', '-b:a', '128k',
          '-movflags', '+faststart',
          output.path,
        ]);
        if (await output.length() >= await File(path).length()) return null;
        return (
          bytes: await output.readAsBytes(),
          info: await probe(output.path),
        );
      });

  static Future<Uint8List?> thumbnail(String path) =>
      _withOutput('thumbnail.jpg', (output) async {
        await _ffmpeg([
          '-i',
          path,
          '-frames:v',
          '1',
          '-vf',
          _scaleTo(_thumbnailDimension),
          '-q:v',
          '4',
          output.path,
        ]);
        return output.readAsBytes();
      });

  static Future<VideoInfo> probe(String path) async {
    final result = await Process.run('ffprobe', [
      '-v',
      'error',
      '-select_streams',
      'v:0',
      '-show_entries',
      'stream=width,height:stream_side_data=rotation:format=duration',
      '-of',
      'json',
      path,
    ]);
    if (result.exitCode != 0) throw Exception('ffprobe: ${result.stderr}');
    final json = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    final stream = (json['streams'] as List).first as Map<String, dynamic>;
    final rotation = (stream['side_data_list'] as List? ?? const [])
        .map((data) => (data as Map)['rotation'])
        .whereType<num>()
        .firstOrNull;
    final isSideways = rotation != null && rotation.abs() % 180 == 90;
    final width = stream['width'] as int?, height = stream['height'] as int?;
    final seconds = double.tryParse('${(json['format'] as Map?)?['duration']}');
    return (
      width: isSideways ? height : width,
      height: isSideways ? width : height,
      duration: seconds == null ? null : (seconds * 1000).round(),
    );
  }

  /// Never enlarges. H.264 needs sides with an even number of pixels.
  static String _scaleTo(int max, {bool evenSides = false}) =>
      "scale='min($max,iw)':'min($max,ih)'"
      ':force_original_aspect_ratio=decrease'
      '${evenSides ? ':force_divisible_by=2' : ''}';

  static Future<void> _ffmpeg(List<String> arguments) async {
    final result = await Process.run('ffmpeg', [
      '-nostdin', '-v', 'error', '-y', //
      ...arguments,
    ]);
    if (result.exitCode != 0) throw Exception('ffmpeg: ${result.stderr}');
  }

  static Future<T?> _withOutput<T>(
    String name,
    Future<T?> Function(File output) run,
  ) async {
    final directory = await Directory.systemTemp.createTemp('legacychat_video');
    try {
      return await run(File('${directory.path}/$name'));
    } catch (e, s) {
      Logs().w('Unable to process video with ffmpeg', e, s);
      return null;
    } finally {
      await directory.delete(recursive: true);
    }
  }
}
