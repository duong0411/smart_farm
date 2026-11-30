import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../services/mqtt_service.dart';
import '../theme/app_theme.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final TextEditingController _chip;
  late double _on;
  late double _off;
  bool _slidersReady = false;

  @override
  void initState() {
    super.initState();
    final mqtt = context.read<MqttService>();
    _chip = TextEditingController(text: mqtt.chipId);
    _on = mqtt.state.soilOnPct.toDouble();
    _off = mqtt.state.soilOffPct.toDouble();
    _slidersReady = true;
  }

  @override
  void dispose() {
    _chip.dispose();
    super.dispose();
  }

  Future<void> _applyChip() async {
    await context.read<MqttService>().setChipId(_chip.text.trim());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Đang kết nối Chip ${_chip.text.trim()}…')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mqtt = context.watch<MqttService>();
    final s = mqtt.state;
    if (_slidersReady) {
      // sync from device when rules update
      if ((s.soilOnPct - _on.round()).abs() > 0 &&
          ModalRoute.of(context)?.isCurrent == true) {
        // keep local while user drags; only soft-sync if far from saved
      }
    }
    final time = s.lastUpdate == null
        ? '—'
        : DateFormat('HH:mm:ss').format(s.lastUpdate!);

    return Scaffold(
      appBar: AppBar(
        title: const Text('SmartFarm Đất'),
        actions: [
          IconButton(
            tooltip: 'Kết nối lại',
            onPressed: mqtt.connecting ? null : () => mqtt.reconnect(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => mqtt.reconnect(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            _StatusCard(
              online: s.online,
              mqtt: s.mqttConnected,
              connecting: mqtt.connecting,
              error: mqtt.error,
              mode: s.mode,
              time: time,
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _chip,
              decoration: const InputDecoration(
                labelText: 'Chip ID',
                hintText: '8266',
                prefixIcon: Icon(Icons.memory),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(14)),
                ),
              ),
              onSubmitted: (_) => _applyChip(),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: mqtt.connecting ? null : _applyChip,
              child: const Text('Kết nối thiết bị'),
            ),
            const SizedBox(height: 18),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppColors.soil, AppColors.mint],
                ),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Column(
                children: [
                  Text(
                    'Độ ẩm đất',
                    style: GoogleFonts.dmSans(
                      color: Colors.white70,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${s.soilPct}%',
                    style: GoogleFonts.fraunces(
                      color: Colors.white,
                      fontSize: 64,
                      fontWeight: FontWeight.w700,
                      height: 1,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.pump ? 'Bơm đang BẬT' : 'Bơm đang TẮT',
                    style: const TextStyle(color: Colors.white, fontSize: 15),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'Điều khiển',
              style: GoogleFonts.fraunces(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppColors.soil,
              ),
            ),
            const SizedBox(height: 10),
            _Card(
              child: SwitchListTile(
                title: const Text('Chế độ AUTO',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(s.isManual
                    ? 'MANUAL — điều khiển tay'
                    : 'AUTO — theo ngưỡng %'),
                value: !s.isManual,
                activeThumbColor: AppColors.leaf,
                onChanged: mqtt.isConnected
                    ? (auto) => mqtt.setMode(auto)
                    : null,
              ),
            ),
            _Card(
              child: SwitchListTile(
                title: const Text('Bơm nước',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(s.pump ? 'Đang chạy' : 'Tắt'),
                value: s.pump,
                activeThumbColor: AppColors.water,
                onChanged: mqtt.isConnected && s.isManual
                    ? (v) => mqtt.setPump(v)
                    : null,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Ngưỡng % ẩm → bơm',
              style: GoogleFonts.fraunces(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppColors.soil,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Bật khi ẩm < ${_on.round()}% · Tắt khi ẩm ≥ ${_off.round()}%',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            const SizedBox(height: 8),
            _Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Bật bơm < ${_on.round()}%'),
                    Slider(
                      value: _on,
                      min: 0,
                      max: 100,
                      divisions: 100,
                      label: '${_on.round()}%',
                      activeColor: AppColors.water,
                      onChanged: mqtt.isConnected
                          ? (v) => setState(() {
                                _on = v;
                                if (_on > _off) _off = _on;
                              })
                          : null,
                    ),
                    Text('Tắt bơm ≥ ${_off.round()}%'),
                    Slider(
                      value: _off,
                      min: 0,
                      max: 100,
                      divisions: 100,
                      label: '${_off.round()}%',
                      activeColor: AppColors.mint,
                      onChanged: mqtt.isConnected
                          ? (v) => setState(() {
                                _off = v;
                                if (_off < _on) _on = _off;
                              })
                          : null,
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: mqtt.isConnected
                            ? () {
                                mqtt.setSoilThresholds(
                                  onPct: _on.round(),
                                  offPct: _off.round(),
                                );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Đã lưu: bật < ${_on.round()}%, tắt ≥ ${_off.round()}%',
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
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'ESP8266: portal WiFi AP SmartFarm → 192.168.4.1\n'
              'Chip ID mặc định: 8266',
              style: TextStyle(color: AppColors.muted, fontSize: 12, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  final bool online;
  final bool mqtt;
  final bool connecting;
  final String? error;
  final String mode;
  final String time;

  const _StatusCard({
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
        color: AppColors.soil,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _pill(connecting ? 'Đang kết nối…' : (mqtt ? 'MQTT OK' : 'MQTT mất'),
                  mqtt && !connecting),
              const SizedBox(width: 8),
              _pill(online ? 'Online' : 'Offline', online),
              const SizedBox(width: 8),
              _pill(mode, true),
            ],
          ),
          const SizedBox(height: 10),
          Text('Cập nhật: $time',
              style: const TextStyle(color: Colors.white70, fontSize: 13)),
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
      child: Text(text,
          style: const TextStyle(color: Colors.white, fontSize: 12)),
    );
  }
}

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFDCE8DA)),
      ),
      child: child,
    );
  }
}
