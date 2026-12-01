import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

typedef _InitNative = Int32 Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitDart = int Function(Pointer<Utf8>, Pointer<Utf8>);

typedef _DetectNative = Int32 Function(
    Pointer<Uint8>, Int32, Int32, Pointer<Float>, Int32, Float);
typedef _DetectDart = int Function(
    Pointer<Uint8>, int, int, Pointer<Float>, int, double);

typedef _ReleaseNative = Void Function();
typedef _ReleaseDart = void Function();

typedef _InputSizeNative = Int32 Function();
typedef _InputSizeDart = int Function();

class PestDetection {
  PestDetection({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.score,
    required this.classIndex,
    required this.label,
    required this.viLabel,
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final double score;
  final int classIndex;
  final String label;
  final String viLabel;
}

class PestNcnn {
  PestNcnn._();
  static final PestNcnn instance = PestNcnn._();

  static const labels = [
    'cam_bien_nhiet_do',
    'cay',
    'hoa',
    'ong_voi',
    'sau',
  ];

  static const viLabels = {
    'cam_bien_nhiet_do': 'Cảm biến nhiệt độ',
    'cay': 'Cây',
    'hoa': 'Hoa',
    'ong_voi': 'Ống vòi',
    'sau': 'Sâu bọ',
  };

  DynamicLibrary? _lib;
  _InitDart? _init;
  _DetectDart? _detect;
  _ReleaseDart? _release;
  _InputSizeDart? _inputSize;
  bool ready = false;
  String? lastError;

  Future<void> ensureLoaded() async {
    if (ready) return;
    try {
      _lib = _openLib();
      _init = _lib!.lookupFunction<_InitNative, _InitDart>('pest_ncnn_init');
      _detect =
          _lib!.lookupFunction<_DetectNative, _DetectDart>('pest_ncnn_detect');
      _release =
          _lib!.lookupFunction<_ReleaseNative, _ReleaseDart>('pest_ncnn_release');
      _inputSize = _lib!
          .lookupFunction<_InputSizeNative, _InputSizeDart>('pest_ncnn_input_size');
    } catch (e) {
      lastError =
          'Không mở được pest_ncnn ($e). Cần build APK/IPA có native plugin.';
      throw StateError(lastError!);
    }

    final dir = await _prepareModels();
    final param = p.join(dir, 'pest.param');
    final bin = p.join(dir, 'pest.bin');
    final a = param.toNativeUtf8();
    final b = bin.toNativeUtf8();
    try {
      final code = _init!(a, b);
      if (code != 0) {
        lastError = 'pest_ncnn_init failed: $code';
        throw StateError(lastError!);
      }
      ready = true;
      lastError = null;
      debugPrint('[PestNcnn] ready input=${_inputSize?.call()}');
    } finally {
      calloc.free(a);
      calloc.free(b);
    }
  }

  DynamicLibrary _openLib() {
    if (Platform.isAndroid) return DynamicLibrary.open('libpest_ncnn.so');
    if (Platform.isIOS) return DynamicLibrary.process();
    if (Platform.isWindows) return DynamicLibrary.open('pest_ncnn.dll');
    if (Platform.isMacOS) return DynamicLibrary.open('libpest_ncnn.dylib');
    throw UnsupportedError('Unsupported platform');
  }

  Future<String> _prepareModels() async {
    final docs = await getApplicationSupportDirectory();
    final out = Directory(p.join(docs.path, 'pest_ncnn_models_v1'));
    if (!out.existsSync()) out.createSync(recursive: true);
    const files = ['pest.param', 'pest.bin', 'pest_labels.json'];
    for (final f in files) {
      final dest = File(p.join(out.path, f));
      final data = await rootBundle.load('assets/models/$f');
      final bytes = data.buffer.asUint8List();
      if (dest.existsSync() && dest.lengthSync() == bytes.length) continue;
      await dest.writeAsBytes(bytes, flush: true);
    }
    return out.path;
  }

  /// RGBA8888 → detections (boxes in original pixel coords).
  List<PestDetection>? detect(
    Uint8List rgba,
    int width,
    int height, {
    double conf = 0.25,
    int maxDets = 64,
  }) {
    if (!ready || _detect == null) return null;
    final img = calloc<Uint8>(rgba.length);
    final out = calloc<Float>(maxDets * 6);
    try {
      img.asTypedList(rgba.length).setAll(0, rgba);
      final n = _detect!(img, width, height, out, maxDets, conf);
      if (n < 0) {
        lastError = 'detect error $n';
        return null;
      }
      final list = <PestDetection>[];
      for (var i = 0; i < n; i++) {
        final o = i * 6;
        final cls = out[o + 5].round().clamp(0, labels.length - 1);
        final label = labels[cls];
        list.add(
          PestDetection(
            x1: out[o],
            y1: out[o + 1],
            x2: out[o + 2],
            y2: out[o + 3],
            score: out[o + 4],
            classIndex: cls,
            label: label,
            viLabel: viLabels[label] ?? label,
          ),
        );
      }
      return list;
    } finally {
      calloc.free(img);
      calloc.free(out);
    }
  }

  void dispose() {
    _release?.call();
    ready = false;
  }
}
