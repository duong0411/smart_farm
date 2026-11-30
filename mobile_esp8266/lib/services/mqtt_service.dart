import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/farm_state.dart';

class MqttConfig {
  static const wssUrl = 'wss://mqtt.duynguyen.io.vn/mqtt';
  static const port = 443;
  static const defaultChipId = '8266';
}

class MqttService extends ChangeNotifier {
  static const _chipKey = 'sf8266_chip_id';

  MqttServerClient? _client;
  String _chipId = MqttConfig.defaultChipId;
  FarmState _state = const FarmState();
  String? _error;
  bool _connecting = false;

  String get chipId => _chipId;
  FarmState get state => _state;
  String? get error => _error;
  bool get connecting => _connecting;
  bool get isConnected =>
      _client?.connectionStatus?.state == MqttConnectionState.connected;

  Future<void> loadChipId() async {
    final prefs = await SharedPreferences.getInstance();
    _chipId = prefs.getString(_chipKey) ?? MqttConfig.defaultChipId;
    _state = _state.copyWith(chipId: _chipId);
    notifyListeners();
  }

  Future<void> setChipId(String id) async {
    final cleaned = id.trim().isEmpty ? MqttConfig.defaultChipId : id.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_chipKey, cleaned);
    _chipId = cleaned;
    _state = FarmState(chipId: cleaned, mqttConnected: isConnected);
    notifyListeners();
    await reconnect();
  }

  Future<void> connect() async {
    if (_chipId.isEmpty || _connecting) return;
    if (isConnected) return;

    _connecting = true;
    _error = null;
    notifyListeners();

    final clientId =
        's8266${DateTime.now().millisecondsSinceEpoch % 100000000}'
        '${Random().nextInt(900) + 100}';

    final client = MqttServerClient.withPort(
      MqttConfig.wssUrl,
      clientId,
      MqttConfig.port,
    );
    client.useWebSocket = true;
    client.secure = false;
    client.websocketProtocols = MqttClientConstants.protocolsSingleDefault;
    client.setProtocolV311();
    client.logging(on: kDebugMode);
    client.keepAlivePeriod = 60;
    client.connectTimeoutPeriod = 20000;
    client.autoReconnect = true;
    client.resubscribeOnAutoReconnect = true;
    client.onConnected = _onConnected;
    client.onDisconnected = _onDisconnected;
    client.onAutoReconnect = () {
      _connecting = true;
      notifyListeners();
    };
    client.onAutoReconnected = () {
      _onConnected();
      _subscribeAll();
    };

    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(clientId)
        .startClean()
        .withWillTopic('tele/sf8266app/status')
        .withWillMessage('offline')
        .withWillQos(MqttQos.atMostOnce);

    _client = client;

    try {
      await client.connect().timeout(const Duration(seconds: 20));
      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        throw Exception(
          client.connectionStatus?.returnCode.toString() ?? 'fail',
        );
      }
      _subscribeAll();
      client.updates?.listen(_onMessage);
      publish('cmnd/${_chipId}_rules/GET', 'GET');
      _error = null;
    } catch (e) {
      _error = 'Không kết nối MQTT: $e';
      try {
        client.disconnect();
      } catch (_) {}
      _client = null;
      _state = _state.copyWith(mqttConnected: false);
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  Future<void> reconnect() async {
    await disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await connect();
  }

  Future<void> disconnect() async {
    try {
      _client?.disconnect();
    } catch (_) {}
    _client = null;
    _state = _state.copyWith(mqttConnected: false, online: false);
    notifyListeners();
  }

  void _onConnected() {
    _connecting = false;
    _error = null;
    _state = _state.copyWith(mqttConnected: true);
    notifyListeners();
  }

  void _onDisconnected() {
    _state = _state.copyWith(mqttConnected: false);
    notifyListeners();
  }

  void _subscribeAll() {
    final c = _client;
    if (c == null || _chipId.isEmpty) return;
    final id = _chipId;
    for (final t in [
      'tele/$id/status',
      'tele/${id}_vitals/status',
      'tele/${id}_soil_greenhouse/status',
      'tele/${id}_pump/status',
      'tele/${id}_mode/status',
      'tele/${id}_rules/status',
    ]) {
      c.subscribe(t, MqttQos.atMostOnce);
    }
  }

  void _onMessage(List<MqttReceivedMessage<MqttMessage>> events) {
    for (final event in events) {
      final msg = event.payload as MqttPublishMessage;
      final topic = event.topic;
      final payload =
          MqttPublishPayload.bytesToStringAsString(msg.payload.message);
      _handle(topic, payload);
    }
  }

  void _handle(String topic, String payload) {
    final id = _chipId;
    final now = DateTime.now();

    if (topic == 'tele/$id/status') {
      _state = _state.copyWith(
        online: payload.trim().toLowerCase() == 'online',
        lastUpdate: now,
      );
      notifyListeners();
      return;
    }

    Map<String, dynamic>? json;
    try {
      if (payload.trim().startsWith('{')) {
        json = jsonDecode(payload) as Map<String, dynamic>;
      }
    } catch (_) {}
    if (json == null) return;

    if (topic.endsWith('_vitals/status')) {
      final vitals = FarmState.fromVitals(json, id);
      _state = vitals.copyWith(mqttConnected: true, online: true);
      notifyListeners();
      return;
    }

    if (topic.contains('_soil_greenhouse')) {
      _state = _state.copyWith(
        soilPct: (json['value'] as num?)?.toInt() ?? _state.soilPct,
        lastUpdate: now,
        online: true,
      );
    } else if (topic.contains('_pump/status')) {
      _state = _state.copyWith(
        pump: json['value']?.toString().toUpperCase() == 'ON',
        lastUpdate: now,
        online: true,
      );
    } else if (topic.contains('_mode/status')) {
      _state = _state.copyWith(
        mode: json['value']?.toString() ?? _state.mode,
        lastUpdate: now,
        online: true,
      );
    } else if (topic.contains('_rules/status')) {
      _state = _state.copyWith(
        soilOnPct:
            (json['soilOnPct'] as num?)?.toInt() ?? _state.soilOnPct,
        soilOffPct:
            (json['soilOffPct'] as num?)?.toInt() ?? _state.soilOffPct,
        mode: json['mode']?.toString() ?? _state.mode,
        lastUpdate: now,
        online: true,
      );
    }
    notifyListeners();
  }

  void publish(String topic, String payload) {
    final c = _client;
    if (c == null || !isConnected) return;
    final builder = MqttClientPayloadBuilder()..addString(payload);
    c.publishMessage(topic, MqttQos.atMostOnce, builder.payload!);
  }

  void setPump(bool on) {
    if (!_state.isManual) return;
    publish('cmnd/${_chipId}_pump/POWER', on ? 'ON' : 'OFF');
  }

  void setMode(bool auto) {
    publish('cmnd/${_chipId}_mode/POWER', auto ? 'AUTO' : 'MANUAL');
  }

  void setSoilThresholds({required int onPct, required int offPct}) {
    var on = onPct.clamp(0, 100);
    var off = offPct.clamp(0, 100);
    if (on > off) {
      final t = on;
      on = off;
      off = t;
    }
    publish(
      'cmnd/${_chipId}_rules/SET',
      '{"soilOnPct":$on,"soilOffPct":$off,"mode":"${_state.mode}"}',
    );
    _state = _state.copyWith(soilOnPct: on, soilOffPct: off);
    notifyListeners();
  }

  @override
  void dispose() {
    disconnect();
    super.dispose();
  }
}
