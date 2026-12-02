import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../pest_ncnn/camera_rgba.dart';
import '../pest_ncnn/jpeg_to_rgba.dart';
import '../pest_ncnn/pest_ncnn_ffi.dart';
import '../services/mqtt_service.dart';
import '../theme/app_theme.dart';

enum _VideoSource { phoneCamera, rtsp }

class CameraStreamScreen extends StatefulWidget {
  const CameraStreamScreen({super.key, this.active = true});

  final bool active;

  @override
  State<CameraStreamScreen> createState() => _CameraStreamScreenState();
}

class _CameraStreamScreenState extends State<CameraStreamScreen>
    with WidgetsBindingObserver {
  static const _minInferGap = Duration(milliseconds: 300);
  static const _rtspInferGap = Duration(milliseconds: 450);
  static const _prefSource = 'sf_video_source';
  static const _prefRtspUrl = 'sf_rtsp_url';
  static const _prefRtspTcp = 'sf_rtsp_tcp';

  _VideoSource _source = _VideoSource.phoneCamera;

  // Phone camera state
  List<CameraDescription> _cameras = const [];
  CameraController? _cam;
  int _camIndex = 0;
  int _camEpoch = 0;
  bool _initializingCam = false;
  bool _streamingCam = false;
  bool _torchOn = false;
  String? _camError;

  // RTSP player state
  final _rtspUrlCtrl = TextEditingController();
  Player? _rtspPlayer;
  VideoController? _rtspCtrl;
  StreamSubscription<bool>? _rtspPlaySub;
  StreamSubscription<bool>? _rtspBufSub;
  StreamSubscription<String>? _rtspErrSub;
  StreamSubscription<int?>? _rtspWSub;
  StreamSubscription<int?>? _rtspHSub;
  Timer? _rtspTimer;
  bool _rtspTcp = true;
  bool _rtspConnecting = false;
  bool _rtspPlaying = false;
  bool _rtspBuffering = false;
  bool _rtspUserStarted = false;
  int _rtspVideoW = 0;
  int _rtspVideoH = 0;
  String? _rtspError;

  // Shared NCNN inference state
  List<PestDetection> _dets = const [];
  String? _aiError;
  bool _aiReady = false;
  bool _processing = false;
  bool _detectOn = true;
  double _conf = 0.25;

  Uint8List? _frozenJpeg;
  int _frameW = 0;
  int _frameH = 0;
  int _framesProcessed = 0;
  int _lastInferMs = 0;
  DateTime? _lastInferAt;
  DateTime _lastStreamSample = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastPestPub;

  static const _palette = <Color>[
    Color(0xFFE8A838), // cảm biến
    Color(0xFF3D8B6E), // cây
    Color(0xFFD46A8C), // hoa
    Color(0xFF4A90D9), // ống vòi
    Color(0xFFC44536), // sâu bọ
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      _bootstrapAi(),
      _loadPrefs(),
    ]);
    if (!mounted || !widget.active) return;
    if (_source == _VideoSource.phoneCamera) {
      await _initCamera();
    } else if (_rtspUrlCtrl.text.trim().isNotEmpty && _rtspUserStarted) {
      await _connectRtsp();
    }
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final savedSrc = prefs.getString(_prefSource);
    final savedUrl = prefs.getString(_prefRtspUrl) ?? '';
    final savedTcp = prefs.getBool(_prefRtspTcp) ?? true;
    if (!mounted) return;
    setState(() {
      _source = savedSrc == 'rtsp'
          ? _VideoSource.rtsp
          : _VideoSource.phoneCamera;
      _rtspUrlCtrl.text = savedUrl;
      _rtspTcp = savedTcp;
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefSource,
      _source == _VideoSource.rtsp ? 'rtsp' : 'phone',
    );
    await prefs.setString(_prefRtspUrl, _rtspUrlCtrl.text.trim());
    await prefs.setBool(_prefRtspTcp, _rtspTcp);
  }

  @override
  void didUpdateWidget(covariant CameraStreamScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active) return;
    if (widget.active) {
      if (_source == _VideoSource.phoneCamera && _frozenJpeg == null) {
        _initCamera();
      } else if (_source == _VideoSource.rtsp &&
          _rtspUserStarted &&
          _frozenJpeg == null &&
          _rtspUrlCtrl.text.trim().isNotEmpty) {
        _connectRtsp();
      }
    } else {
      _disposeCamera();
      _stopRtsp(keepUserIntent: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _disposeCamera();
      _stopRtsp(keepUserIntent: true);
    } else if (state == AppLifecycleState.resumed &&
        widget.active &&
        _frozenJpeg == null) {
      if (_source == _VideoSource.phoneCamera) {
        _initCamera();
      } else if (_source == _VideoSource.rtsp &&
          _rtspUserStarted &&
          _rtspUrlCtrl.text.trim().isNotEmpty) {
        _connectRtsp();
      }
    }
  }

  Future<void> _bootstrapAi() async {
    try {
      await PestNcnn.instance.ensureLoaded();
      if (mounted) {
        setState(() {
          _aiReady = true;
          _aiError = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    }
  }

  Future<void> _switchSource(_VideoSource next) async {
    if (_source == next) return;
    setState(() {
      _source = next;
      _frozenJpeg = null;
      _dets = const [];
      _frameW = 0;
      _frameH = 0;
      _aiError = null;
    });
    await _savePrefs();
    if (next == _VideoSource.phoneCamera) {
      await _stopRtsp(keepUserIntent: false);
      if (widget.active) await _initCamera();
    } else {
      await _disposeCamera();
      if (widget.active && _rtspUrlCtrl.text.trim().isNotEmpty) {
        await _connectRtsp();
      }
    }
  }

  // -------------------- PHONE CAMERA --------------------

  Future<void> _initCamera({int? preferredIndex}) async {
    if (_initializingCam || _source != _VideoSource.phoneCamera) return;
    _initializingCam = true;
    final epoch = ++_camEpoch;
    try {
      if (mounted) setState(() => _camError = null);
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
      }
      if (!mounted ||
          epoch != _camEpoch ||
          _source != _VideoSource.phoneCamera) {
        return;
      }
      if (_cameras.isEmpty) {
        setState(() => _camError = 'Không tìm thấy camera trên điện thoại');
        return;
      }

      if (preferredIndex != null) {
        _camIndex = preferredIndex % _cameras.length;
      } else {
        final backIdx = _cameras.indexWhere(
          (c) => c.lensDirection == CameraLensDirection.back,
        );
        if (backIdx >= 0) _camIndex = backIdx;
      }

      final desc = _cameras[_camIndex];
      final formats = Platform.isIOS
          ? const [ImageFormatGroup.bgra8888, ImageFormatGroup.yuv420]
          : const [ImageFormatGroup.yuv420, ImageFormatGroup.bgra8888];

      CameraController? ctrl;
      Object? lastErr;
      for (final fmt in formats) {
        final c = CameraController(
          desc,
          ResolutionPreset.medium,
          enableAudio: false,
          imageFormatGroup: fmt,
        );
        try {
          await c.initialize();
          ctrl = c;
          break;
        } catch (e) {
          lastErr = e;
          await c.dispose();
        }
      }

      if (ctrl == null) {
        throw lastErr ?? StateError('Không thể khởi tạo camera');
      }
      if (!mounted ||
          epoch != _camEpoch ||
          !widget.active ||
          _source != _VideoSource.phoneCamera) {
        await ctrl.dispose();
        return;
      }

      final prev = _cam;
      _cam = ctrl;
      _torchOn = false;
      if (prev != null) {
        await _stopCamStreamOn(prev);
        await prev.dispose();
      }

      if (mounted) setState(() => _camError = null);
      if (_frozenJpeg == null) {
        await _startCamStream();
      }
    } catch (e) {
      if (mounted && epoch == _camEpoch) {
        setState(() => _camError = 'Lỗi camera điện thoại: $e');
      }
    } finally {
      _initializingCam = false;
    }
  }

  Future<void> _disposeCamera() async {
    _camEpoch++;
    final cam = _cam;
    _cam = null;
    _streamingCam = false;
    _torchOn = false;
    if (cam != null) {
      await _stopCamStreamOn(cam);
      try {
        await cam.dispose();
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _startCamStream() async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized || _streamingCam) return;
    try {
      await cam.startImageStream(_onCameraFrame);
      _streamingCam = true;
    } catch (e) {
      if (mounted) {
        setState(() => _camError = 'Không đọc được stream camera: $e');
      }
    }
  }

  Future<void> _stopCamStreamOn(CameraController cam) async {
    try {
      if (cam.value.isStreamingImages) {
        await cam.stopImageStream();
      }
    } catch (_) {}
  }

  Future<void> _stopCamStream() async {
    final cam = _cam;
    _streamingCam = false;
    if (cam != null) {
      await _stopCamStreamOn(cam);
    }
  }

  void _onCameraFrame(CameraImage image) {
    if (!mounted ||
        _source != _VideoSource.phoneCamera ||
        !_detectOn ||
        !_aiReady ||
        _processing ||
        _frozenJpeg != null) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastStreamSample) < _minInferGap) return;
    _lastStreamSample = now;
    _processing = true;
    _processPhoneFrame(image).whenComplete(() => _processing = false);
  }

  Future<void> _processPhoneFrame(CameraImage image) async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized) return;

    try {
      final rot = cameraRotationDegrees(
        cam.description,
        cam.value.deviceOrientation,
      );
      final isFront = cam.description.lensDirection == CameraLensDirection.front;
      final frame = cameraImageToRgba(
        image,
        maxSide: 640,
        rotationDegrees: rot,
        mirrorHorizontal: isFront,
      );
      if (frame == null) return;

      final sw = Stopwatch()..start();
      final dets = PestNcnn.instance.detect(
        frame.bytes,
        frame.width,
        frame.height,
        conf: _conf < 0.01 ? 0.01 : _conf,
      );
      sw.stop();

      if (!mounted ||
          _frozenJpeg != null ||
          _source != _VideoSource.phoneCamera) {
        return;
      }
      setState(() {
        _frameW = frame.width;
        _frameH = frame.height;
        _framesProcessed++;
        _lastInferMs = sw.elapsedMilliseconds;
        _lastInferAt = DateTime.now();
        _dets = dets ?? const [];
        _aiError = dets == null ? PestNcnn.instance.lastError : null;
      });
      if (dets != null) {
        _publishPestCounts(
          context.read<MqttService>(),
          dets,
          sourceTag: 'phone-camera-ncnn',
        );
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    }
  }

  Future<void> _switchPhoneLens() async {
    if (_cameras.length < 2 || _initializingCam) return;
    final next = (_camIndex + 1) % _cameras.length;
    setState(() {
      _frozenJpeg = null;
      _dets = const [];
    });
    await _disposeCamera();
    await _initCamera(preferredIndex: next);
  }

  Future<void> _toggleTorch() async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized) return;
    if (cam.description.lensDirection == CameraLensDirection.front) return;
    final next = !_torchOn;
    try {
      await cam.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchOn = next);
    } catch (e) {
      if (mounted) setState(() => _camError = 'Đèn flash không khả dụng: $e');
    }
  }

  // -------------------- RTSP STREAM --------------------

  void _ensureRtspPlayer() {
    if (_rtspPlayer != null) return;
    final player = Player(
      configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
    );
    final ctrl = VideoController(player);

    _rtspPlaySub = player.stream.playing.listen((playing) {
      if (!mounted) return;
      setState(() {
        _rtspPlaying = playing;
        if (playing) _rtspConnecting = false;
      });
    });
    _rtspBufSub = player.stream.buffering.listen((buf) {
      if (!mounted) return;
      setState(() => _rtspBuffering = buf);
    });
    _rtspWSub = player.stream.width.listen((w) {
      if (!mounted || w == null || w <= 0) return;
      setState(() => _rtspVideoW = w);
    });
    _rtspHSub = player.stream.height.listen((h) {
      if (!mounted || h == null || h <= 0) return;
      setState(() => _rtspVideoH = h);
    });
    _rtspErrSub = player.stream.error.listen((err) {
      if (!mounted || err.trim().isEmpty) return;
      setState(() {
        _rtspError = 'RTSP lỗi: $err';
        _rtspConnecting = false;
      });
    });

    _rtspPlayer = player;
    _rtspCtrl = ctrl;
  }

  Future<void> _connectRtsp() async {
    final url = _rtspUrlCtrl.text.trim();
    if (url.isEmpty) {
      setState(() => _rtspError = 'Vui lòng nhập link RTSP (vd: rtsp://...)');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      setState(() => _rtspError = 'Link RTSP không hợp lệ');
      return;
    }

    FocusScope.of(context).unfocus();
    await _savePrefs();
    _ensureRtspPlayer();

    final player = _rtspPlayer!;
    setState(() {
      _rtspUserStarted = true;
      _rtspConnecting = true;
      _rtspError = null;
      _frozenJpeg = null;
      _dets = const [];
    });

    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty('cache', 'no');
        await platform.setProperty('audio', 'no');
        await platform.setProperty('network-timeout', '8');
        await platform.setProperty(
          'demuxer-lavf-o',
          _rtspTcp ? 'rtsp_transport=tcp' : 'rtsp_transport=udp,tcp',
        );
      }
      await player.open(Media(url), play: true);
      _startRtspTimer();
    } catch (e) {
      if (mounted) {
        setState(() {
          _rtspConnecting = false;
          _rtspError = 'Không mở được RTSP: $e';
        });
      }
    }
  }

  void _startRtspTimer() {
    _rtspTimer?.cancel();
    _rtspTimer = Timer.periodic(_rtspInferGap, (_) {
      _inferRtspFrame();
    });
  }

  Future<void> _stopRtsp({required bool keepUserIntent}) async {
    _rtspTimer?.cancel();
    _rtspTimer = null;
    if (!keepUserIntent) _rtspUserStarted = false;
    _rtspConnecting = false;
    _rtspPlaying = false;
    _rtspBuffering = false;
    try {
      await _rtspPlayer?.stop();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _disposeRtspCompletely() async {
    _rtspTimer?.cancel();
    _rtspTimer = null;
    await _rtspPlaySub?.cancel();
    await _rtspBufSub?.cancel();
    await _rtspErrSub?.cancel();
    await _rtspWSub?.cancel();
    await _rtspHSub?.cancel();
    try {
      await _rtspPlayer?.dispose();
    } catch (_) {}
    _rtspPlayer = null;
    _rtspCtrl = null;
  }

  Future<void> _inferRtspFrame() async {
    if (!mounted ||
        _source != _VideoSource.rtsp ||
        !_detectOn ||
        !_aiReady ||
        _processing ||
        _frozenJpeg != null) {
      return;
    }
    final player = _rtspPlayer;
    if (player == null || !_rtspPlaying) return;

    _processing = true;
    try {
      RgbaFrame? frame;
      final w = player.state.width ?? _rtspVideoW;
      final h = player.state.height ?? _rtspVideoH;

      if (w > 0 && h > 0) {
        final rawBgra = await player.screenshot(format: null);
        if (rawBgra != null) {
          frame = bgraBufferToRgba(rawBgra, w, h, maxSide: 640);
        }
      }
      if (frame == null) {
        final jpg = await player.screenshot(format: 'image/jpeg');
        if (jpg != null) {
          final decoded = jpegToRgba(jpg, maxSide: 640);
          if (decoded != null) {
            frame = RgbaFrame(decoded.rgba, decoded.width, decoded.height);
          }
        }
      }
      if (frame == null) return;

      final sw = Stopwatch()..start();
      final dets = PestNcnn.instance.detect(
        frame.bytes,
        frame.width,
        frame.height,
        conf: _conf < 0.01 ? 0.01 : _conf,
      );
      sw.stop();

      if (!mounted || _frozenJpeg != null || _source != _VideoSource.rtsp) {
        return;
      }
      setState(() {
        _frameW = frame!.width;
        _frameH = frame.height;
        _framesProcessed++;
        _lastInferMs = sw.elapsedMilliseconds;
        _lastInferAt = DateTime.now();
        _dets = dets ?? const [];
        _aiError = dets == null ? PestNcnn.instance.lastError : null;
      });
      if (dets != null) {
        _publishPestCounts(
          context.read<MqttService>(),
          dets,
          sourceTag: 'rtsp-ncnn',
        );
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    } finally {
      _processing = false;
    }
  }

  // -------------------- SNAP / RESUME (SHARED) --------------------

  Future<void> _snapAndDetect() async {
    if (_processing) return;
    _processing = true;
    try {
      Uint8List? jpegBytes;
      String sourceTag;

      if (_source == _VideoSource.phoneCamera) {
        final cam = _cam;
        if (cam == null || !cam.value.isInitialized) return;
        await _stopCamStream();
        final xfile = await cam.takePicture();
        jpegBytes = await xfile.readAsBytes();
        sourceTag = 'phone-camera-ncnn';
      } else {
        final player = _rtspPlayer;
        if (player == null || !_rtspPlaying) return;
        jpegBytes = await player.screenshot(format: 'image/jpeg');
        sourceTag = 'rtsp-ncnn';
      }

      if (jpegBytes == null) {
        if (mounted) setState(() => _aiError = 'Không chụp được frame hiện tại');
        return;
      }
      final decoded = jpegToRgba(jpegBytes, maxSide: 640);
      if (decoded == null) {
        if (mounted) setState(() => _aiError = 'Không giải mã được ảnh chụp');
        return;
      }

      List<PestDetection> dets = const [];
      var inferMs = 0;
      if (_aiReady) {
        final sw = Stopwatch()..start();
        final res = PestNcnn.instance.detect(
          decoded.rgba,
          decoded.width,
          decoded.height,
          conf: _conf < 0.01 ? 0.01 : _conf,
        );
        sw.stop();
        inferMs = sw.elapsedMilliseconds;
        if (res != null) {
          dets = res;
        } else if (mounted) {
          setState(() => _aiError = PestNcnn.instance.lastError);
        }
      }

      if (!mounted) return;
      setState(() {
        _frozenJpeg = jpegBytes;
        _frameW = decoded.width;
        _frameH = decoded.height;
        _framesProcessed++;
        _lastInferMs = inferMs;
        _lastInferAt = DateTime.now();
        _dets = dets;
        _aiError = null;
      });
      if (_aiReady) {
        _publishPestCounts(
          context.read<MqttService>(),
          dets,
          sourceTag: sourceTag,
          force: true,
        );
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = 'Chụp ảnh lỗi: $e');
    } finally {
      _processing = false;
    }
  }

  Future<void> _resumeLive() async {
    if (!mounted) return;
    setState(() {
      _frozenJpeg = null;
      _dets = const [];
    });
    if (_source == _VideoSource.phoneCamera) {
      if (_cam == null || !_cam!.value.isInitialized) {
        await _initCamera(preferredIndex: _camIndex);
      } else {
        await _startCamStream();
      }
    } else {
      if (!_rtspPlaying && _rtspUrlCtrl.text.trim().isNotEmpty) {
        await _connectRtsp();
      } else {
        _startRtspTimer();
      }
    }
  }

  /// Publish đếm class `sau` → tele/{chip}_pest/status cho Xiaozhi MCP.
  void _publishPestCounts(
    MqttService mqtt,
    List<PestDetection> dets, {
    required String sourceTag,
    bool force = false,
  }) {
    if (!mqtt.isConnected || mqtt.chipId.isEmpty) return;
    final now = DateTime.now();
    if (!force &&
        _lastPestPub != null &&
        now.difference(_lastPestPub!) < const Duration(seconds: 2)) {
      return;
    }
    _lastPestPub = now;
    final byClass = <String, int>{
      for (final lab in PestNcnn.labels) lab: 0,
    };
    for (final d in dets) {
      byClass[d.label] = (byClass[d.label] ?? 0) + 1;
    }
    final sau = byClass['sau'] ?? 0;
    final payload = jsonEncode({
      'sau': sau,
      'sau_vi': 'Sâu bọ',
      'total_objects': dets.length,
      'by_class': byClass,
      'by_class_vi': {
        for (final e in byClass.entries)
          (PestNcnn.viLabels[e.key] ?? e.key): e.value,
      },
      'source': sourceTag,
      'model': 'bestsau→pest.ncnn',
      'chip': mqtt.chipId,
      'ts': now.toUtc().toIso8601String(),
    });
    mqtt.publish('tele/${mqtt.chipId}_pest/status', payload);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rtspUrlCtrl.dispose();
    _disposeCamera();
    _disposeRtspCompletely();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mqtt = context.watch<MqttService>();
    final cam = _cam;
    final camReady = cam != null && cam.value.isInitialized;
    final isBack = !camReady ||
        cam.description.lensDirection == CameraLensDirection.back;
    final isPhone = _source == _VideoSource.phoneCamera;
    final canSnap = isPhone ? camReady : _rtspPlaying;
    final timeFmt = DateFormat('HH:mm:ss');
    final pestCount = _dets.where((d) => d.label == 'sau').length;

    final isPortrait =
        MediaQuery.of(context).orientation == Orientation.portrait;
    double previewAspect = isPhone ? 3 / 4 : 16 / 9;
    if (_frozenJpeg != null && _frameW > 0 && _frameH > 0) {
      previewAspect = _frameW / _frameH;
    } else if (isPhone && camReady && cam.value.aspectRatio > 0) {
      previewAspect =
          isPortrait ? (1 / cam.value.aspectRatio) : cam.value.aspectRatio;
    } else if (!isPhone && _rtspVideoW > 0 && _rtspVideoH > 0) {
      previewAspect = _rtspVideoW / _rtspVideoH;
    }

    return Scaffold(
      backgroundColor: AppColors.cream,
      appBar: AppBar(
        title: const Text('Camera'),
        actions: [
          if (isPhone && camReady && isBack)
            IconButton(
              tooltip: _torchOn ? 'Tắt đèn flash' : 'Bật đèn flash',
              onPressed: _toggleTorch,
              icon: Icon(
                _torchOn ? Icons.flash_on : Icons.flash_off_outlined,
              ),
            ),
          if (isPhone && _cameras.length > 1)
            IconButton(
              tooltip: 'Đổi camera trước/sau',
              onPressed: _initializingCam ? null : _switchPhoneLens,
              icon: const Icon(Icons.cameraswitch_outlined),
            ),
          if (_frozenJpeg == null)
            IconButton(
              tooltip: 'Chụp ảnh phân tích',
              onPressed: canSnap ? _snapAndDetect : null,
              icon: const Icon(Icons.camera_alt_outlined),
            )
          else
            IconButton(
              tooltip: 'Quay trực tiếp',
              onPressed: _resumeLive,
              icon: const Icon(Icons.play_arrow_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          SegmentedButton<_VideoSource>(
            segments: const [
              ButtonSegment(
                value: _VideoSource.phoneCamera,
                icon: Icon(Icons.smartphone_outlined),
                label: Text('Camera điện thoại'),
              ),
              ButtonSegment(
                value: _VideoSource.rtsp,
                icon: Icon(Icons.cast_connected_outlined),
                label: Text('Link RTSP'),
              ),
            ],
            selected: {_source},
            onSelectionChanged: (sel) => _switchSource(sel.first),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip(mqtt.isConnected ? 'MQTT OK' : 'MQTT mất', mqtt.isConnected),
              if (isPhone)
                _chip(
                  camReady ? 'Camera ĐT sẵn sàng' : 'Đang mở camera…',
                  camReady,
                )
              else
                _chip(
                  _rtspPlaying
                      ? (_rtspBuffering ? 'RTSP đang đệm…' : 'RTSP đang phát')
                      : (_rtspConnecting ? 'Đang kết nối RTSP…' : 'RTSP chưa phát'),
                  _rtspPlaying,
                ),
              _chip(_aiReady ? 'NCNN AI sẵn sàng' : 'Đang nạp NCNN…', _aiReady),
              if (_frozenJpeg != null) _chip('Ảnh chụp', true),
              if (pestCount > 0) _chip('Sâu bọ: $pestCount', false),
            ],
          ),
          if (!isPhone) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _rtspUrlCtrl,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _connectRtsp(),
                    decoration: const InputDecoration(
                      labelText: 'Link RTSP',
                      hintText: 'rtsp://user:pass@192.168.1.50:554/stream1',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _rtspPlaying || _rtspConnecting
                      ? () => _stopRtsp(keepUserIntent: false)
                      : _connectRtsp,
                  child: Text(
                    _rtspPlaying || _rtspConnecting ? 'Dừng' : 'Phát',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                FilterChip(
                  label: const Text('RTSP over TCP (khuyên dùng Wi-Fi)'),
                  selected: _rtspTcp,
                  onSelected: (v) async {
                    setState(() => _rtspTcp = v);
                    await _savePrefs();
                  },
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Nhận diện sâu bọ (NCNN on-device)'),
            subtitle: Text(
              isPhone
                  ? 'YOLOv8 ncnn trực tiếp trên camera điện thoại'
                  : 'YOLOv8 ncnn trực tiếp trên luồng RTSP',
              style: const TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            value: _detectOn,
            activeTrackColor: AppColors.mint,
            onChanged: _aiReady
                ? (v) => setState(() {
                      _detectOn = v;
                      if (!v) _dets = const [];
                    })
                : null,
          ),
          Row(
            children: [
              Text(
                'Ngưỡng tin cậy: ${(_conf * 100).round()}%',
                style: const TextStyle(fontSize: 13, color: AppColors.muted),
              ),
              Expanded(
                child: Slider(
                  value: _conf,
                  min: 0.0,
                  max: 1.0,
                  divisions: 100,
                  activeColor: AppColors.mint,
                  label: '${(_conf * 100).round()}%',
                  onChanged: (v) => setState(() => _conf = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          AspectRatio(
            aspectRatio: previewAspect,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFF0B1610),
                borderRadius: BorderRadius.circular(16),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: _buildViewport(isPhone, cam, camReady),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _frozenJpeg == null
                      ? (canSnap ? _snapAndDetect : null)
                      : _resumeLive,
                  icon: Icon(
                    _frozenJpeg == null
                        ? Icons.camera_alt_outlined
                        : Icons.videocam_outlined,
                  ),
                  label: Text(
                    _frozenJpeg == null
                        ? 'Chụp 1 ảnh phân tích'
                        : 'Tiếp tục xem trực tiếp',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (isPhone && _camError != null)
            Text(
              _camError!,
              style: const TextStyle(color: AppColors.alert, fontSize: 13),
            ),
          if (!isPhone && _rtspError != null)
            Text(
              _rtspError!,
              style: const TextStyle(color: AppColors.alert, fontSize: 13),
            ),
          if (_aiError != null)
            Text(
              _aiError!,
              style: const TextStyle(color: AppColors.alert, fontSize: 13),
            ),
          if (_frameW > 0 && _frameH > 0)
            Text(
              '$_frameW×$_frameH · ${_lastInferMs}ms · frame #$_framesProcessed'
              '${_lastInferAt != null ? ' · ${timeFmt.format(_lastInferAt!)}' : ''}'
              '${_dets.isNotEmpty ? ' · ${_dets.length} đối tượng' : ''}',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
          if (_dets.isNotEmpty) ...[
            const SizedBox(height: 12),
            ..._dets.take(10).map((d) {
              final color = _palette[d.classIndex % _palette.length];
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${d.viLabel} · ${(d.score * 100).toStringAsFixed(0)}%',
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          const SizedBox(height: 16),
          Text(
            'Camera điện thoại hoặc Link RTSP → YOLOv8 NCNN on-device (pest.param / pest.bin)\n'
            '5 lớp: Cảm biến nhiệt độ, Cây, Hoa, Ống vòi, Sâu bọ\n'
            'Khi có MQTT sẽ đồng bộ đếm sâu lên tele/${mqtt.chipId.isEmpty ? "{chip}" : mqtt.chipId}_pest/status',
            style: TextStyle(
              color: AppColors.muted.withValues(alpha: 0.9),
              fontSize: 12,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewport(bool isPhone, CameraController? cam, bool camReady) {
    if (_frozenJpeg != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            _frozenJpeg!,
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
          if (_detectOn && _dets.isNotEmpty && _frameW > 0)
            CustomPaint(
              painter: _DetPainter(
                dets: _dets,
                imageW: _frameW.toDouble(),
                imageH: _frameH.toDouble(),
                palette: _palette,
              ),
            ),
        ],
      );
    }

    if (isPhone) {
      if (camReady && cam != null) {
        return Stack(
          fit: StackFit.expand,
          children: [
            CameraPreview(cam),
            if (_detectOn && _dets.isNotEmpty && _frameW > 0)
              CustomPaint(
                painter: _DetPainter(
                  dets: _dets,
                  imageW: _frameW.toDouble(),
                  imageH: _frameH.toDouble(),
                  palette: _palette,
                ),
              ),
          ],
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_camError == null)
                const CircularProgressIndicator(color: AppColors.mint),
              const SizedBox(height: 12),
              Text(
                _camError ?? 'Đang khởi tạo camera điện thoại…',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF9BB5A4),
                  height: 1.4,
                ),
              ),
              if (_camError != null) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => _initCamera(preferredIndex: _camIndex),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Thử lại'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    // RTSP viewport
    if (_rtspCtrl != null && (_rtspPlaying || _rtspConnecting)) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Video(
            controller: _rtspCtrl!,
            controls: NoVideoControls,
            fit: BoxFit.contain,
          ),
          if (_rtspConnecting && !_rtspPlaying)
            const Center(
              child: CircularProgressIndicator(color: AppColors.mint),
            ),
          if (_detectOn && _dets.isNotEmpty && _frameW > 0)
            IgnorePointer(
              child: CustomPaint(
                painter: _DetPainter(
                  dets: _dets,
                  imageW: _frameW.toDouble(),
                  imageH: _frameH.toDouble(),
                  palette: _palette,
                ),
              ),
            ),
        ],
      );
    }

    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Nhập link RTSP ở trên rồi nhấn "Phát"\n'
          'Ví dụ: rtsp://admin:123456@192.168.1.50:554/stream1',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Color(0xFF9BB5A4),
            height: 1.45,
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, bool ok) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: ok ? const Color(0xFFE2F3E8) : const Color(0xFFF3E4E2),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: ok ? AppColors.leaf : AppColors.alert,
        ),
      ),
    );
  }
}

class _DetPainter extends CustomPainter {
  _DetPainter({
    required this.dets,
    required this.imageW,
    required this.imageH,
    required this.palette,
  });

  final List<PestDetection> dets;
  final double imageW;
  final double imageH;
  final List<Color> palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (imageW <= 0 || imageH <= 0) return;
    final fitted = applyBoxFit(BoxFit.contain, Size(imageW, imageH), size);
    final dest = Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    final sx = dest.width / imageW;
    final sy = dest.height / imageH;

    final textPainter = TextPainter(textDirection: ui.TextDirection.ltr);

    for (final d in dets) {
      final color = palette[d.classIndex % palette.length];
      final rect = Rect.fromLTRB(
        dest.left + d.x1 * sx,
        dest.top + d.y1 * sy,
        dest.left + d.x2 * sx,
        dest.top + d.y2 * sy,
      );
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = d.label == 'sau' ? 3 : 2
        ..color = color;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(4)),
        paint,
      );

      final label = '${d.viLabel} ${(d.score * 100).toStringAsFixed(0)}%';
      textPainter.text = TextSpan(
        text: label,
        style: TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          backgroundColor: color.withValues(alpha: 0.85),
        ),
      );
      textPainter.layout(maxWidth: dest.width);
      final ty =
          (rect.top - textPainter.height - 2).clamp(dest.top, dest.bottom);
      textPainter.paint(canvas, Offset(rect.left, ty));
    }
  }

  @override
  bool shouldRepaint(covariant _DetPainter oldDelegate) {
    return oldDelegate.dets != dets ||
        oldDelegate.imageW != imageW ||
        oldDelegate.imageH != imageH;
  }
}
