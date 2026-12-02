import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../services/auth_service.dart';
import '../services/mqtt_service.dart';
import '../theme/app_theme.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mqtt = context.watch<MqttService>();
    final s = mqtt.state;
    final time = s.lastUpdate == null
        ? '—'
        : DateFormat('HH:mm:ss').format(s.lastUpdate!);

    return Scaffold(
      appBar: AppBar(
        title: Text('Chip ${s.chipId}'),
        actions: [
          IconButton(
            tooltip: 'Đổi Chip ID',
            onPressed: () => mqtt.clearChipId(),
            icon: const Icon(Icons.edit),
          ),
          IconButton(
            tooltip: 'Kết nối lại',
            onPressed: mqtt.connecting ? null : () => mqtt.reconnect(),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Đăng xuất',
            onPressed: () async {
              final auth = context.read<AuthService>();
              await mqtt.disconnect();
              await auth.logout();
            },
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => mqtt.reconnect(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            _StatusBanner(
              online: s.online,
              mqtt: s.mqttConnected,
              connecting: mqtt.connecting,
              error: mqtt.error,
              mode: s.mode,
              time: time,
            ),
            if (s.waterEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFEBEE),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.alert.withValues(alpha: 0.4)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: AppColors.alert),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Cảnh báo: bể nước hết / thấp — bơm có thể bị khóa',
                        style: TextStyle(color: AppColors.alert),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            Text(
              'Cảm biến',
              style: GoogleFonts.fraunces(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppColors.soil,
              ),
            ),
            const SizedBox(height: 10),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.35,
              children: [
                _SensorTile(
                  icon: Icons.thermostat,
                  label: 'Nhiệt độ',
                  value: '${s.temp.toStringAsFixed(1)}°C',
                  color: const Color(0xFFE07A3D),
                ),
                _SensorTile(
                  icon: Icons.water_drop_outlined,
                  label: 'Độ ẩm KK',
                  value: '${s.humi.toStringAsFixed(1)}%',
                  color: AppColors.water,
                ),
                _SensorTile(
                  icon: Icons.grass,
                  label: 'Độ ẩm đất',
                  value: '${s.soil}%',
                  color: AppColors.mint,
                ),
                _SensorTile(
                  icon: Icons.opacity,
                  label: 'Mực nước',
                  value: s.waterEmpty ? '${s.water} (hết)' : '${s.water}',
                  color: s.waterEmpty ? AppColors.alert : AppColors.water,
                ),
                _SensorTile(
                  icon: Icons.co2,
                  label: 'CO₂',
                  value: '${s.co2Ppm.toStringAsFixed(0)} ppm',
                  color: AppColors.amber,
                ),
                _SensorTile(
                  icon: Icons.wb_sunny_outlined,
                  label: 'Ánh sáng',
                  value: s.dark ? 'TỐI' : 'SÁNG',
                  color: s.dark ? AppColors.muted : AppColors.amber,
                ),
              ],
            ),
            const SizedBox(height: 22),
            Text(
              'Điều khiển',
              style: GoogleFonts.fraunces(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppColors.soil,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              s.isManual
                  ? 'Chế độ MANUAL — bật/tắt thiết bị thủ công'
                  : 'Chế độ AUTO — chuyển MANUAL để điều khiển tay',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            const SizedBox(height: 10),
            _ControlCard(
              title: 'Chế độ',
              subtitle: s.mode,
              trailing: Switch(
                value: !s.isManual,
                activeThumbColor: AppColors.leaf,
                onChanged: mqtt.isConnected
                    ? (auto) => mqtt.setMode(auto)
                    : null,
              ),
            ),
            _ControlCard(
              title: 'Bơm nước',
              subtitle: s.pump ? 'Đang chạy' : 'Tắt',
              icon: Icons.water,
              trailing: Switch(
                value: s.pump,
                activeThumbColor: AppColors.water,
                onChanged: mqtt.isConnected && s.isManual
                    ? (v) => mqtt.setPump(v)
                    : null,
              ),
            ),
            _SoilThresholdCard(
              onPct: s.soilOnPct,
              offPct: s.soilOffPct,
              soilNow: s.soil,
              enabled: mqtt.isConnected,
              onSave: (onPct, offPct) =>
                  mqtt.setSoilThresholds(onPct: onPct, offPct: offPct),
            ),
            _ControlCard(
              title: 'Đèn',
              subtitle: s.light ? 'Bật' : 'Tắt',
              icon: Icons.lightbulb_outline,
              trailing: Switch(
                value: s.light,
                activeThumbColor: AppColors.amber,
                onChanged: mqtt.isConnected && s.isManual
                    ? (v) => mqtt.setLight(v)
                    : null,
              ),
            ),
            _ControlCard(
              title: 'Quạt',
              subtitle: (s.fan1 || s.fan2) ? 'Bật' : 'Tắt',
              icon: Icons.air,
              trailing: Switch(
                value: s.fan1 || s.fan2,
                activeThumbColor: AppColors.mint,
                onChanged: mqtt.isConnected && s.isManual
                    ? (v) => mqtt.setFans(v)
                    : null,
              ),
            ),
            _Co2ThresholdCard(
              onPpm: s.co2OnPpm,
              offPpm: s.co2OffPpm,
              ppmNow: s.co2Ppm.round(),
              enabled: mqtt.isConnected,
              onSave: (onPpm, offPpm) =>
                  mqtt.setCo2Thresholds(onPpm: onPpm, offPpm: offPpm),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: mqtt.isConnected ? mqtt.calibrateCo2 : null,
              icon: const Icon(Icons.tune),
              label: const Text('Calibrate CO₂ (ngoài trời)'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.leaf,
                minimumSize: const Size.fromHeight(48),
                side: const BorderSide(color: AppColors.mint),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final bool online;
  final bool mqtt;
  final bool connecting;
  final String? error;
  final String mode;
  final String time;

  const _StatusBanner({
    required this.online,
    required this.mqtt,
    required this.connecting,
    required this.error,
    required this.mode,
    required this.time,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.soil, AppColors.leaf],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _pill(online ? 'ESP Online' : 'ESP Offline', online),
              const SizedBox(width: 8),
              _pill(
                connecting
                    ? 'MQTT…'
                    : (mqtt ? 'MQTT OK' : 'MQTT mất'),
                mqtt && !connecting,
              ),
              const Spacer(),
              Text(
                mode,
                style: GoogleFonts.dmSans(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Cập nhật: $time',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          if (error != null) ...[
            const SizedBox(height: 8),
            Text(error!, style: const TextStyle(color: Color(0xFFFFCDD2))),
          ],
        ],
      ),
    );
  }

  Widget _pill(String text, bool ok) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: ok ? Colors.white24 : Colors.black26,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 12),
      ),
    );
  }
}

class _SensorTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _SensorTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFDCE8DA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 22),
          const Spacer(),
          Text(
            label,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: GoogleFonts.dmSans(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _ControlCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget trailing;
  final IconData? icon;

  const _ControlCard({
    required this.title,
    required this.subtitle,
    required this.trailing,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFDCE8DA)),
      ),
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: icon == null
            ? null
            : CircleAvatar(
                backgroundColor: AppColors.sand,
                child: Icon(icon, color: AppColors.leaf),
              ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle),
        trailing: trailing,
      ),
    );
  }
}

class _SoilThresholdCard extends StatefulWidget {
  final int onPct;
  final int offPct;
  final int soilNow;
  final bool enabled;
  final void Function(int onPct, int offPct) onSave;

  const _SoilThresholdCard({
    required this.onPct,
    required this.offPct,
    required this.soilNow,
    required this.enabled,
    required this.onSave,
  });

  @override
  State<_SoilThresholdCard> createState() => _SoilThresholdCardState();
}

class _SoilThresholdCardState extends State<_SoilThresholdCard> {
  late double _on;
  late double _off;

  @override
  void initState() {
    super.initState();
    _on = widget.onPct.toDouble();
    _off = widget.offPct.toDouble();
  }

  @override
  void didUpdateWidget(covariant _SoilThresholdCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onPct != widget.onPct) _on = widget.onPct.toDouble();
    if (oldWidget.offPct != widget.offPct) _off = widget.offPct.toDouble();
  }

  void _clampPair() {
    if (_on > _off) {
      final t = _on;
      _on = _off;
      _off = t;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFDCE8DA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const CircleAvatar(
                backgroundColor: AppColors.sand,
                child: Icon(Icons.percent, color: AppColors.leaf),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Ngưỡng % ẩm đất → bơm',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Hiện ${widget.soilNow}% · Bật < ${_on.round()}% · Tắt ≥ ${_off.round()}%',
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Bật bơm khi ẩm < ${_on.round()}%',
              style: const TextStyle(fontSize: 13)),
          Slider(
            value: _on,
            min: 0,
            max: 100,
            divisions: 100,
            label: '${_on.round()}%',
            activeColor: AppColors.water,
            onChanged: widget.enabled
                ? (v) => setState(() {
                      _on = v;
                      if (_on > _off) _off = _on;
                    })
                : null,
          ),
          Text('Tắt bơm khi ẩm ≥ ${_off.round()}%',
              style: const TextStyle(fontSize: 13)),
          Slider(
            value: _off,
            min: 0,
            max: 100,
            divisions: 100,
            label: '${_off.round()}%',
            activeColor: AppColors.mint,
            onChanged: widget.enabled
                ? (v) => setState(() {
                      _off = v;
                      if (_off < _on) _on = _off;
                    })
                : null,
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: widget.enabled
                  ? () {
                      _clampPair();
                      widget.onSave(_on.round(), _off.round());
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Đã gửi ngưỡng: bật < ${_on.round()}%, tắt ≥ ${_off.round()}%',
                          ),
                        ),
                      );
                    }
                  : null,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('Lưu ngưỡng'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Co2ThresholdCard extends StatefulWidget {
  final int onPpm;
  final int offPpm;
  final int ppmNow;
  final bool enabled;
  final void Function(int onPpm, int offPpm) onSave;

  const _Co2ThresholdCard({
    required this.onPpm,
    required this.offPpm,
    required this.ppmNow,
    required this.enabled,
    required this.onSave,
  });

  @override
  State<_Co2ThresholdCard> createState() => _Co2ThresholdCardState();
}

class _Co2ThresholdCardState extends State<_Co2ThresholdCard> {
  late double _on;
  late double _off;

  @override
  void initState() {
    super.initState();
    _on = widget.onPpm.toDouble().clamp(0, 5000);
    _off = widget.offPpm.toDouble().clamp(0, 5000);
  }

  @override
  void didUpdateWidget(covariant _Co2ThresholdCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onPpm != widget.onPpm) {
      _on = widget.onPpm.toDouble().clamp(0, 5000);
    }
    if (oldWidget.offPpm != widget.offPpm) {
      _off = widget.offPpm.toDouble().clamp(0, 5000);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFDCE8DA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const CircleAvatar(
                backgroundColor: AppColors.sand,
                child: Icon(Icons.co2, color: AppColors.leaf),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Ngưỡng CO₂ (ppm) → quạt',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Hiện ${widget.ppmNow} ppm · Bật ≥ ${_on.round()} · Tắt ≤ ${_off.round()}',
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Bật quạt khi CO₂ ≥ ${_on.round()} ppm',
              style: const TextStyle(fontSize: 13)),
          Slider(
            value: _on,
            min: 0,
            max: 5000,
            divisions: 100,
            label: '${_on.round()} ppm',
            activeColor: AppColors.amber,
            onChanged: widget.enabled
                ? (v) => setState(() {
                      _on = v;
                      if (_off >= _on) _off = (_on - 50).clamp(0, 5000);
                    })
                : null,
          ),
          Text('Tắt quạt khi CO₂ ≤ ${_off.round()} ppm',
              style: const TextStyle(fontSize: 13)),
          Slider(
            value: _off,
            min: 0,
            max: 5000,
            divisions: 100,
            label: '${_off.round()} ppm',
            activeColor: AppColors.mint,
            onChanged: widget.enabled
                ? (v) => setState(() {
                      _off = v;
                      if (_off >= _on) _on = (_off + 50).clamp(0, 5000);
                    })
                : null,
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: widget.enabled
                  ? () {
                      widget.onSave(_on.round(), _off.round());
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Đã gửi ngưỡng: bật ≥ ${_on.round()} ppm, tắt ≤ ${_off.round()} ppm',
                          ),
                        ),
                      );
                    }
                  : null,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('Lưu ngưỡng'),
            ),
          ),
        ],
      ),
    );
  }
}
