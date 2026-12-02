import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Decode JPEG bytes (baking EXIF orientation) → RGBA8888 + size for ncnn.
({Uint8List rgba, int width, int height})? jpegToRgba(
  Uint8List jpeg, {
  int maxSide = 640,
}) {
  final decoded = img.decodeJpg(jpeg);
  if (decoded == null) return null;
  var oriented = img.bakeOrientation(decoded);
  final longSide = oriented.width > oriented.height
      ? oriented.width
      : oriented.height;
  if (longSide > maxSide) {
    if (oriented.width >= oriented.height) {
      oriented = img.copyResize(oriented, width: maxSide);
    } else {
      oriented = img.copyResize(oriented, height: maxSide);
    }
  }
  final rgbaImg = oriented.convert(numChannels: 4);
  return (
    rgba: Uint8List.fromList(rgbaImg.toUint8List()),
    width: rgbaImg.width,
    height: rgbaImg.height,
  );
}
