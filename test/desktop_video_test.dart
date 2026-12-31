// SPDX-FileCopyrightText: 2026-Present Contributors to LegacyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:fluffychat/utils/attachment_compression/desktop_video.dart';
import 'package:fluffychat/utils/resize_video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Future<void> main() async {
  final skip = await DesktopVideo.isAvailable ? null : 'needs ffmpeg';
  late Directory folder;
  setUpAll(() async => folder = await Directory.systemTemp.createTemp('lc'));
  tearDownAll(() => folder.delete(recursive: true));

  Future<String> make(String name, List<String> arguments) async {
    final path = '${folder.path}/$name';
    final result = await Process.run('ffmpeg', [
      '-nostdin', '-v', 'error', '-y', //
      ...arguments,
      path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return path;
  }

  Future<String> makeLarge(String name) => make(name, [
    '-f', 'lavfi', '-i', 'testsrc2=s=1920x1080:r=30:d=2', //
    '-f', 'lavfi', '-i', 'sine=d=2',
    '-metadata', 'location=+45.3735-121.6959/',
    '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '5',
  ]);

  test('makes a video smaller and drops where it was taken', () async {
    final path = await makeLarge('large.mov');
    final video = await XFile(path).getVideoInfo();
    expect(video.size, lessThan(await File(path).length()));
    expect([video.name, video.mimeType], ['large.mp4', 'video/mp4']);
    expect([video.width, video.height], [1280, 720]);
    expect(video.duration, closeTo(2000, 100));

    final sent = await File(
      '${folder.path}/sent.mp4',
    ).writeAsBytes(video.bytes);
    final probe = await Process.run('ffprobe', [
      '-v', 'error', '-show_entries', 'stream=codec_name:format_tags', //
      sent.path,
    ]);
    expect(probe.stdout, contains('codec_name=h264'));
    expect(probe.stdout, contains('codec_name=aac'));
    expect(probe.stdout, isNot(contains('45.3735')));
  }, skip: skip);

  test('sends the original without Compress', () async {
    final path = await makeLarge('original.mp4');
    final video = await XFile(path).getVideoInfo(compress: false);
    expect(video.bytes, await File(path).readAsBytes());
    expect([video.width, video.height], [1920, 1080]);
  }, skip: skip);

  test('sends the original if it would get larger', () async {
    final path = await make('small.mp4', [
      '-f', 'lavfi', '-i', 'testsrc2=s=320x240:r=30:d=2', //
      '-c:v', 'libx264', '-crf', '45',
    ]);
    final video = await XFile(path).getVideoInfo();
    expect(video.bytes, await File(path).readAsBytes());
    expect(video.name, 'small.mp4');
  }, skip: skip);

  test('knows which way up a phone video is', () async {
    final flat = await makeLarge('flat.mp4');
    final path = await make('upright.mp4', [
      '-display_rotation', '90', '-i', flat, '-c', 'copy', //
    ]);
    final info = await DesktopVideo.probe(path);
    expect([info.width, info.height], [1080, 1920]);
    final video = await XFile(path).getVideoInfo();
    expect([video.width, video.height], [720, 1280]);
  }, skip: skip);

  test('makes a preview', () async {
    final path = await makeLarge('preview.mp4');
    final thumbnail = (await XFile(path).getVideoThumbnail())!;
    final image = img.decodeJpg(thumbnail.bytes)!;
    expect([image.width, image.height], [800, 450]);
    expect([thumbnail.width, thumbnail.height], [800, 450]);
    expect(thumbnail.blurhash, isNotNull);
  }, skip: skip);

  test('sends a broken video as it is', () async {
    final file = File('${folder.path}/broken.mp4');
    await file.writeAsString('not a video');
    final video = await XFile(file.path).getVideoInfo();
    expect(video.bytes, await file.readAsBytes());
    expect(await XFile(file.path).getVideoThumbnail(), isNull);
  }, skip: skip);
}
