import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../pest_ncnn/jpeg_to_rgba.dart';
import '../pest_ncnn/pest_ncnn_ffi.dart';
import '../services/cam_crypto.dart';
import '../services/cam_stream_service.dart';
import '../services/mqtt_service.dart';
import '../theme/app_theme.dart';

/// Sâu bọ tab: không live stream / không lịch sử.
/// Chỉ giữ và hiển thị frame có phát hiện class `sau`.
class CameraStreamScreen extends StatefulWidget {
  const CameraStreamScreen({super.key});

  @override
  State<CameraStreamScreen> createState() => _CameraStreamScreenState();
}

class _CameraStreamScreenState extends State<CameraStreamScreen> {
  static const _confPref = 'sf_pest_conf';
  static const _snapInterval = Duration(seconds: 4);

  List<PestDetection> _pestDets = const [];
  Uint8List? _pestJpeg;
  int _pestW = 0;
  int _pestH = 0;
  DateTime? _pestAt;
  String? _aiError;
  bool _aiReady = false;
  bool _busy = false;
  bool _detectOn = true;
  double _conf = 0.35;
  int _lastInferFrame = -1;
  DateTime? _lastSnapAt;
  Timer? _timer;

  static const _pestColor = Color(0xFFC44536);

  @override
  void initState() {
    super.initState();
    _loadConf();
    _bootstrapAi();
    _timer = Timer.periodic(const Duration(milliseconds: 600), (_) {
      _tick();
    });
  }

  Future<void> _loadConf() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getDouble(_confPref);
    if (v != null && mounted) {
      setState(() => _conf = v.clamp(0.05, 0.95));
    }
  }

  Future<void> _saveConf(double v) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_confPref, v);
  }

  Future<void> _bootstrapAi() async {
    try {
      await PestNcnn.instance.ensureLoaded();
      if (mounted) setState(() => _aiReady = true);
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    }
  }

  void _tick() {
    if (!_detectOn || !_aiReady) return;
    final mqtt = context.read<MqttService>();
    final cam = context.read<CamStreamService>();
    if (!mqtt.isConnected) return;

    // Snap-on-demand / sparse: không bật STREAM liên tục
    if (cam.streamOn) cam.setStream(false);
    final now = DateTime.now();
    final due = _lastSnapAt == null ||
        now.difference(_lastSnapAt!) >= _snapInterval;
    if (due && cam.camOnline) {
      _lastSnapAt = now;
      cam.snap();
    }

    _maybeInfer();
  }

  Future<void> _maybeInfer() async {
    if (!_detectOn || !_aiReady || _busy) return;
    final cam = context.read<CamStreamService>();
    if (!cam.hasFrame) return;
    if (cam.framesReceived == _lastInferFrame) return;
    _lastInferFrame = cam.framesReceived;
    _busy = true;
    try {
      final jpeg = Uint8List.fromList(cam.jpeg!);
      final w = cam.width;
      final h = cam.height;
      final converted = jpegToRgba(jpeg);
      if (converted == null) {
        setState(() => _aiError = 'Không giải mã JPEG');
        return;
      }
      final dets = PestNcnn.instance.detect(
        converted.rgba,
        converted.width,
        converted.height,
        conf: _conf,
      );
      if (!mounted) return;
      if (dets == null) {
        setState(() => _aiError = PestNcnn.instance.lastError);
        return;
      }
      final pests = dets.where((d) => d.label == 'sau').toList();
      setState(() {
        _aiError = null;
        if (pests.isNotEmpty) {
          _pestDets = pests;
          _pestJpeg = jpeg;
          _pestW = w;
          _pestH = h;
          _pestAt = DateTime.now();
        }
      });
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mqtt = context.watch<MqttService>();
    final cam = context.watch<CamStreamService>();
    final timeFmt = DateFormat('HH:mm:ss');
    final hasPest = _pestJpeg != null && _pestDets.isNotEmpty;

    return Scaffold(
      backgroundColor: AppColors.cream,
      appBar: AppBar(
        title: const Text('Sâu bọ'),
        actions: [
          IconButton(
            tooltip: 'Cấu hình AES',
            onPressed: () => _showAesDialog(context, cam),
            icon: const Icon(Icons.vpn_key_outlined),
          ),
          IconButton(
            tooltip: 'Chụp / nhận diện ngay',
            onPressed: mqtt.isConnected
                ? () {
                    _lastSnapAt = DateTime.now();
                    cam.snap();
                  }
                : null,
            icon: const Icon(Icons.camera_alt_outlined),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip(mqtt.isConnected ? 'MQTT OK' : 'MQTT mất', mqtt.isConnected),
              _chip(cam.camOnline ? 'CAM online' : 'CAM offline', cam.camOnline),
              _chip(_aiReady ? 'AI sẵn sàng' : 'AI…', _aiReady),
              if (hasPest) _chip('Sâu bọ: ${_pestDets.length}', false),
            ],
          ),
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Nhận diện sâu bọ (on-device)'),
            subtitle: Text(
              mqtt.chipId.isEmpty
                  ? 'Chưa có Chip ID'
                  : 'SNAP mỗi ${_snapInterval.inSeconds}s · tele/${mqtt.chipId}_cam/frame',
              style: const TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            value: _detectOn,
            activeTrackColor: AppColors.mint,
            onChanged: _aiReady
                ? (v) => setState(() {
                      _detectOn = v;
                    })
                : null,
          ),
          const SizedBox(height: 4),
          Text(
            'Ngưỡng tin cậy: ${(_conf * 100).round()}%',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Slider(
            value: _conf,
            min: 0.05,
            max: 0.95,
            divisions: 18,
            label: '${(_conf * 100).round()}%',
            activeColor: AppColors.leaf,
            onChanged: (v) => setState(() => _conf = v),
            onChangeEnd: _saveConf,
          ),
          const Text(
            'Chỉ hiện frame có sâu bọ (bestsau → ncnn). Không live stream.',
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
          const SizedBox(height: 12),
          AspectRatio(
            aspectRatio: hasPest && _pestW > 0 && _pestH > 0
                ? _pestW / _pestH
                : 4 / 3,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFF0B1610),
                borderRadius: BorderRadius.circular(16),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: hasPest
                    ? Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(
                            _pestJpeg!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            filterQuality: FilterQuality.medium,
                          ),
                          CustomPaint(
                            painter: _DetPainter(
                              dets: _pestDets,
                              imageW: _pestW.toDouble(),
                              imageH: _pestH.toDouble(),
                              color: _pestColor,
                            ),
                          ),
                        ],
                      )
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            mqtt.isConnected
                                ? (_detectOn
                                    ? 'Đang chờ frame có sâu bọ…\n(SNAP thưa · Chip mặc định 123)'
                                    : 'Bật nhận diện để chụp và tìm sâu bọ')
                                : 'Chưa kết nối MQTT',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFF9BB5A4),
                              height: 1.4,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (cam.error != null)
            Text(
              cam.error!,
              style: const TextStyle(color: AppColors.alert, fontSize: 13),
            ),
          if (_aiError != null)
            Text(
              _aiError!,
              style: const TextStyle(color: AppColors.alert, fontSize: 13),
            ),
          if (hasPest)
            Text(
              '${_pestW}×${_pestH} · ${_pestDets.length} sâu bọ'
              '${_pestAt != null ? ' · ${timeFmt.format(_pestAt!)}' : ''}'
              ' · conf ≥ ${(_conf * 100).round()}%',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
          const SizedBox(height: 16),
          Text(
            'Firmware SoftAP ESP32-CAM-MQTT · broker mqtt.duynguyen.io.vn\n'
            'AES mặc định: SmartFarmCamKey! · Chip cam mặc định: 123\n'
            'Model: bestsau.onnx → ncnn · chỉ class sâu bọ trên UI',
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

  Future<void> _showAesDialog(
      BuildContext context, CamStreamService cam) async {
    final ctrl = TextEditingController(text: cam.aesKeyHex);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Khóa AES-128'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Hex 32 ký tự',
            hintText: CamCrypto.defaultKeyHex,
          ),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9a-fA-F]')),
            LengthLimitingTextInputFormatter(32),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () async {
              await cam.setAesKeyHex(ctrl.text);
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (ok == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu khóa AES')),
      );
    }
  }
}

class _DetPainter extends CustomPainter {
  _DetPainter({
    required this.dets,
    required this.imageW,
    required this.imageH,
    required this.color,
  });

  final List<PestDetection> dets;
  final double imageW;
  final double imageH;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (imageW <= 0 || imageH <= 0) return;
    final fitted = applyBoxFit(BoxFit.contain, Size(imageW, imageH), size);
    final dest = Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    final sx = dest.width / imageW;
    final sy = dest.height / imageH;

    final textPainter = TextPainter(textDirection: ui.TextDirection.ltr);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = color;

    for (final d in dets) {
      final rect = Rect.fromLTRB(
        dest.left + d.x1 * sx,
        dest.top + d.y1 * sy,
        dest.left + d.x2 * sx,
        dest.top + d.y2 * sy,
      );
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
      final ty = (rect.top - textPainter.height - 2).clamp(dest.top, dest.bottom);
      textPainter.paint(canvas, Offset(rect.left, ty));
    }
  }

  @override
  bool shouldRepaint(covariant _DetPainter oldDelegate) {
    return oldDelegate.dets != dets ||
        oldDelegate.imageW != imageW ||
        oldDelegate.imageH != imageH ||
        oldDelegate.color != color;
  }
}
