class FarmState {
  final String chipId;
  final bool online;
  final bool mqttConnected;
  final int soilPct;
  final bool pump;
  final String mode;
  final int soilOnPct;
  final int soilOffPct;
  final DateTime? lastUpdate;

  const FarmState({
    this.chipId = '8266',
    this.online = false,
    this.mqttConnected = false,
    this.soilPct = 0,
    this.pump = false,
    this.mode = 'AUTO',
    this.soilOnPct = 40,
    this.soilOffPct = 55,
    this.lastUpdate,
  });

  bool get isManual => mode.toUpperCase() == 'MANUAL';

  FarmState copyWith({
    String? chipId,
    bool? online,
    bool? mqttConnected,
    int? soilPct,
    bool? pump,
    String? mode,
    int? soilOnPct,
    int? soilOffPct,
    DateTime? lastUpdate,
  }) {
    return FarmState(
      chipId: chipId ?? this.chipId,
      online: online ?? this.online,
      mqttConnected: mqttConnected ?? this.mqttConnected,
      soilPct: soilPct ?? this.soilPct,
      pump: pump ?? this.pump,
      mode: mode ?? this.mode,
      soilOnPct: soilOnPct ?? this.soilOnPct,
      soilOffPct: soilOffPct ?? this.soilOffPct,
      lastUpdate: lastUpdate ?? this.lastUpdate,
    );
  }

  factory FarmState.fromVitals(Map<String, dynamic> j, String chipId) {
    bool onOff(dynamic v) =>
        v?.toString().toUpperCase() == 'ON' || v == true || v == 1;
    return FarmState(
      chipId: chipId,
      online: true,
      soilPct: (j['soil'] as num?)?.toInt() ?? 0,
      pump: onOff(j['pump']),
      mode: (j['mode'] ?? 'AUTO').toString(),
      soilOnPct: (j['soilOnPct'] as num?)?.toInt() ?? 40,
      soilOffPct: (j['soilOffPct'] as num?)?.toInt() ?? 55,
      lastUpdate: DateTime.now(),
    );
  }
}
