import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Decode JPEG bytes → RGBA8888 + size for ncnn.
({Uint8List rgba, int width, int height})? jpegToRgba(Uint8List jpeg) {
  final decoded = img.decodeJpg(jpeg);
  if (decoded == null) return null;
  final rgbaImg = decoded.convert(numChannels: 4);
  return (
    rgba: Uint8List.fromList(rgbaImg.toUint8List()),
    width: rgbaImg.width,
    height: rgbaImg.height,
  );
}
