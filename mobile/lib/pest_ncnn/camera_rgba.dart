import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class RgbaFrame {
  RgbaFrame(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width;
  final int height;
}

int _deviceOrientationDegrees(DeviceOrientation orientation) {
  switch (orientation) {
    case DeviceOrientation.portraitUp:
      return 0;
    case DeviceOrientation.landscapeLeft:
      return 90;
    case DeviceOrientation.portraitDown:
      return 180;
    case DeviceOrientation.landscapeRight:
      return 270;
  }
}

/// Compute clockwise rotation needed to make [CameraImage] upright for UI/NCNN.
int cameraRotationDegrees(
  CameraDescription description,
  DeviceOrientation deviceOrientation,
) {
  // iOS AVCaptureVideoDataOutput already delivers upright buffers for portrait.
  if (Platform.isIOS) return 0;

  final sensor = description.sensorOrientation;
  final device = _deviceOrientationDegrees(deviceOrientation);
  if (description.lensDirection == CameraLensDirection.front) {
    return (sensor + device) % 360;
  }
  return (sensor - device + 360) % 360;
}

/// Convert [CameraImage] (YUV420 / BGRA8888) → upright RGBA8888, downscaled to ≤ [maxSide].
RgbaFrame? cameraImageToRgba(
  CameraImage image, {
  int maxSide = 640,
  int rotationDegrees = 0,
  bool mirrorHorizontal = false,
}) {
  if (image.width <= 0 || image.height <= 0 || image.planes.isEmpty) {
    return null;
  }

  final srcW = image.width;
  final srcH = image.height;
  final longSide = srcW > srcH ? srcW : srcH;
  final scale = longSide <= maxSide ? 1.0 : maxSide / longSide;
  final sw = (srcW * scale).round().clamp(1, srcW);
  final sh = (srcH * scale).round().clamp(1, srcH);

  final rot = ((rotationDegrees % 360) + 360) % 360;
  final rotated90or270 = rot == 90 || rot == 270;
  final outW = rotated90or270 ? sh : sw;
  final outH = rotated90or270 ? sw : sh;
  final out = Uint8List(outW * outH * 4);

  final format = image.format.group;
  try {
    if (format == ImageFormatGroup.bgra8888 ||
        (image.planes.length == 1 && image.planes[0].bytesPerPixel == 4)) {
      _fillFromBgra(
        image,
        sw,
        sh,
        out,
        outW,
        outH,
        rot,
        mirrorHorizontal,
      );
    } else if (format == ImageFormatGroup.yuv420 || image.planes.length >= 2) {
      _fillFromYuv420(
        image,
        sw,
        sh,
        out,
        outW,
        outH,
        rot,
        mirrorHorizontal,
      );
    } else {
      debugPrint(
        '[camera_rgba] unsupported format: $format planes=${image.planes.length}',
      );
      return null;
    }
  } catch (e) {
    debugPrint('[camera_rgba] convert failed: $e');
    return null;
  }

  return RgbaFrame(out, outW, outH);
}

/// Convert raw BGRA8888 pixel buffer (e.g. from media_kit screenshot-raw) → RGBA8888.
RgbaFrame? bgraBufferToRgba(
  Uint8List bgra,
  int srcW,
  int srcH, {
  int maxSide = 640,
}) {
  if (srcW <= 0 || srcH <= 0 || bgra.isEmpty) return null;
  if (bgra.length < srcW * srcH * 4) return null;

  final rowStride = bgra.length ~/ srcH;
  if (rowStride < srcW * 4) return null;

  final longSide = srcW > srcH ? srcW : srcH;
  final scale = longSide <= maxSide ? 1.0 : maxSide / longSide;
  final outW = (srcW * scale).round().clamp(1, srcW);
  final outH = (srcH * scale).round().clamp(1, srcH);
  final out = Uint8List(outW * outH * 4);

  var di = 0;
  for (var y = 0; y < outH; y++) {
    final sy = (y * srcH / outH).floor().clamp(0, srcH - 1);
    final row = sy * rowStride;
    for (var x = 0; x < outW; x++) {
      final sx = (x * srcW / outW).floor().clamp(0, srcW - 1);
      final si = row + sx * 4;
      if (si + 3 >= bgra.length) break;
      out[di] = bgra[si + 2]; // R
      out[di + 1] = bgra[si + 1]; // G
      out[di + 2] = bgra[si]; // B
      out[di + 3] = bgra[si + 3]; // A
      di += 4;
    }
  }
  return RgbaFrame(out, outW, outH);
}

@pragma('vm:prefer-inline')
int _destIndex(
  int sx,
  int sy,
  int sw,
  int sh,
  int outW,
  int outH,
  int rot,
  bool mirrorHorizontal,
) {
  int dx;
  int dy;
  switch (rot) {
    case 90:
      dx = sh - 1 - sy;
      dy = sx;
      break;
    case 180:
      dx = sw - 1 - sx;
      dy = sh - 1 - sy;
      break;
    case 270:
      dx = sy;
      dy = sw - 1 - sx;
      break;
    default:
      dx = sx;
      dy = sy;
      break;
  }
  if (mirrorHorizontal) {
    dx = outW - 1 - dx;
  }
  return (dy * outW + dx) * 4;
}

void _fillFromBgra(
  CameraImage image,
  int sw,
  int sh,
  Uint8List out,
  int outW,
  int outH,
  int rot,
  bool mirrorHorizontal,
) {
  final plane = image.planes[0];
  final srcW = image.width;
  final srcH = image.height;
  final rowStride = plane.bytesPerRow;
  final src = plane.bytes;

  for (var y = 0; y < sh; y++) {
    final sy = (y * srcH / sh).floor().clamp(0, srcH - 1);
    final row = sy * rowStride;
    for (var x = 0; x < sw; x++) {
      final sx = (x * srcW / sw).floor().clamp(0, srcW - 1);
      final si = row + sx * 4;
      if (si + 3 >= src.length) continue;
      final di = _destIndex(x, y, sw, sh, outW, outH, rot, mirrorHorizontal);
      out[di] = src[si + 2]; // R
      out[di + 1] = src[si + 1]; // G
      out[di + 2] = src[si]; // B
      out[di + 3] = src[si + 3]; // A
    }
  }
}

void _fillFromYuv420(
  CameraImage image,
  int sw,
  int sh,
  Uint8List out,
  int outW,
  int outH,
  int rot,
  bool mirrorHorizontal,
) {
  final srcW = image.width;
  final srcH = image.height;
  final yPlane = image.planes[0];
  final uPlane = image.planes.length > 1 ? image.planes[1] : yPlane;
  final vPlane = image.planes.length > 2 ? image.planes[2] : uPlane;

  final yBytes = yPlane.bytes;
  final uBytes = uPlane.bytes;
  final vBytes = vPlane.bytes;
  final yRow = yPlane.bytesPerRow;
  final uvRow = uPlane.bytesPerRow;
  final uvPix = uPlane.bytesPerPixel ?? 1;
  final nv21 = image.planes.length == 2;

  for (var y = 0; y < sh; y++) {
    final sy = (y * srcH / sh).floor().clamp(0, srcH - 1);
    final uvy = sy >> 1;
    final yRowOffset = sy * yRow;
    final uvRowOffset = uvy * uvRow;

    for (var x = 0; x < sw; x++) {
      final sx = (x * srcW / sw).floor().clamp(0, srcW - 1);
      final yi = yRowOffset + sx;
      final Y = yBytes[yi];

      final uvx = sx >> 1;
      int U;
      int V;
      if (nv21) {
        final uvi = uvRowOffset + uvx * 2;
        V = uBytes[uvi.clamp(0, uBytes.length - 1)];
        U = uBytes[(uvi + 1).clamp(0, uBytes.length - 1)];
      } else {
        final uvi = uvRowOffset + uvx * uvPix;
        U = uBytes[uvi.clamp(0, uBytes.length - 1)];
        V = vBytes[uvi.clamp(0, vBytes.length - 1)];
      }

      final c = Y - 16;
      final d = U - 128;
      final e = V - 128;
      final r = ((298 * c + 409 * e + 128) >> 8).clamp(0, 255);
      final g = ((298 * c - 100 * d - 208 * e + 128) >> 8).clamp(0, 255);
      final b = ((298 * c + 516 * d + 128) >> 8).clamp(0, 255);

      final di = _destIndex(x, y, sw, sh, outW, outH, rot, mirrorHorizontal);
      out[di] = r;
      out[di + 1] = g;
      out[di + 2] = b;
      out[di + 3] = 255;
    }
  }
}
