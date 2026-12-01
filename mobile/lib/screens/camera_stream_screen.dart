import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../pest_ncnn/jpeg_to_rgba.dart';
import '../pest_ncnn/pest_ncnn_ffi.dart';
import '../services/cam_crypto.dart';
import '../services/cam_stream_service.dart';
import '../services/mqtt_service.dart';
import '../theme/app_theme.dart';

class CameraStreamScreen extends StatefulWidget {
  const CameraStreamScreen({super.key});

  @override
  State<CameraStreamScreen> createState() => _CameraStreamScreenState();
}

class _CameraStreamScreenState extends State<CameraStreamScreen> {
  List<PestDetection> _dets = const [];
  String? _aiError;
  bool _aiReady = false;
  bool _busy = false;
  bool _detectOn = true;
  int _lastInferFrame = -1;
  DateTime? _lastPestPub;
  Timer? _timer;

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
    _bootstrapAi();
    _timer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      _maybeInfer();
    });
  }

  Future<void> _bootstrapAi() async {
    try {
      await PestNcnn.instance.ensureLoaded();
      if (mounted) setState(() => _aiReady = true);
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    }
  }

  Future<void> _maybeInfer() async {
    if (!_detectOn || !_aiReady || _busy) return;
    final cam = context.read<CamStreamService>();
    if (!cam.hasFrame) return;
    if (cam.framesReceived == _lastInferFrame) return;
    _lastInferFrame = cam.framesReceived;
    _busy = true;
    try {
      final jpeg = cam.jpeg!;
      final converted = jpegToRgba(jpeg);
      if (converted == null) {
        setState(() => _aiError = 'Không giải mã JPEG');
        return;
      }
      final dets = PestNcnn.instance.detect(
        converted.rgba,
        converted.width,
        converted.height,
      );
      if (!mounted) return;
      setState(() {
        _dets = dets ?? const [];
        _aiError = dets == null ? PestNcnn.instance.lastError : null;
      });
      if (dets != null) {
        _publishPestCounts(context.read<MqttService>(), dets);
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    } finally {
      _busy = false;
    }
  }


  /// Publish đếm class `sau` → tele/{chip}_pest/status cho Xiaozhi MCP.
  void _publishPestCounts(MqttService mqtt, List<PestDetection> dets) {
    if (!mqtt.isConnected || mqtt.chipId.isEmpty) return;
    final now = DateTime.now();
    if (_lastPestPub != null &&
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
      'source': 'mobile-ncnn',
      'model': 'bestsau→pest.ncnn',
      'chip': mqtt.chipId,
      'ts': now.toUtc().toIso8601String(),
    });
    mqtt.publish('tele/${mqtt.chipId}_pest/status', payload);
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
    final pestCount = _dets.where((d) => d.label == 'sau').length;

    return Scaffold(
      backgroundColor: AppColors.cream,
      appBar: AppBar(
        title: const Text('Camera & Sâu bọ'),
        actions: [
          IconButton(
            tooltip: 'Cấu hình AES',
            onPressed: () => _showAesDialog(context, cam),
            icon: const Icon(Icons.vpn_key_outlined),
          ),
          IconButton(
            tooltip: 'Chụp 1 frame',
            onPressed: mqtt.isConnected ? cam.snap : null,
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
              _chip(cam.streamOn ? 'Stream ON' : 'Stream OFF', cam.streamOn),
              _chip(_aiReady ? 'AI sẵn sàng' : 'AI…', _aiReady),
              if (pestCount > 0)
                _chip('Sâu bọ: $pestCount', false),
            ],
          ),
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Stream liên tục'),
            subtitle: Text(
              mqtt.chipId.isEmpty
                  ? 'Chưa có Chip ID'
                  : 'tele/${mqtt.chipId}_cam/frame · JPEG liên tục',
              style: const TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            value: cam.streamOn,
            activeTrackColor: AppColors.mint,
            onChanged: mqtt.isConnected ? cam.setStream : null,
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Nhận diện sâu bọ (on-device)'),
            subtitle: const Text(
              'YOLOv8 ncnn · khung + nhãn tiếng Việt',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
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
          const SizedBox(height: 8),
          AspectRatio(
            aspectRatio: cam.width > 0 && cam.height > 0
                ? cam.width / cam.height
                : 4 / 3,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFF0B1610),
                borderRadius: BorderRadius.circular(16),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: cam.hasFrame
                    ? Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(
                            cam.jpeg!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            filterQuality: FilterQuality.medium,
                          ),
                          if (_detectOn && _dets.isNotEmpty)
                            CustomPaint(
                              painter: _DetPainter(
                                dets: _dets,
                                imageW: cam.width.toDouble(),
                                imageH: cam.height.toDouble(),
                                palette: _palette,
                              ),
                            ),
                        ],
                      )
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            mqtt.isConnected
                                ? 'Chờ stream từ ESP32-CAM\n(Chip ID trùng firmware, mặc định 123)'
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
          if (cam.hasFrame)
            Text(
              '${cam.width}×${cam.height} · frame #${cam.framesReceived}'
              '${cam.lastFrameAt != null ? ' · ${timeFmt.format(cam.lastFrameAt!)}' : ''}'
              '${_dets.isNotEmpty ? ' · ${_dets.length} đối tượng' : ''}',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
          if (_dets.isNotEmpty) ...[
            const SizedBox(height: 12),
            ..._dets.take(8).map((d) {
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
            'Firmware SoftAP ESP32-CAM-MQTT · broker mqtt.duynguyen.io.vn\n'
            'AES mặc định: SmartFarmCamKey! · Chip cam mặc định: 123\n'
            'Model: bestsau.onnx → ncnn (5 lớp: cảm biến, cây, hoa, ống vòi, sâu)',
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

      final label =
          '${d.viLabel} ${(d.score * 100).toStringAsFixed(0)}%';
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
        oldDelegate.imageH != imageH;
  }
}
