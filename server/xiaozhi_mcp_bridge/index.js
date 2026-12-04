/**
 * Xiaozhi MCP ↔ MQTT Smart Farm ESP32
 *
 * Kết nối wss://api.xiaozhi.me/mcp/?token=... rồi ánh xạ tools → MQTT
 * cmnd/123_* (firmware SmartFarm_ESP32.ino, DEFAULT_CHIP=123).
 * ESP8266 đất/bơm phụ: chip 8266 (SOIL_CHIP_ID) — chỉ đọc/điều khiển khi bật.
 *
 * Env: XIAOZHI_URL, MQTT_URL, CHIP_ID=123, SOIL_CHIP_ID=8266, LEAF_AI_URL, PORT=8791
 *
 * Không đẩy mặc định rule AUTO về nước — chỉ gửi field người dùng/LLM chỉ định.
 */
'use strict';

const http = require('http');
const mqtt = require('mqtt');
const WebSocket = require('ws');

const XIAOZHI_URL = process.env.XIAOZHI_URL || '';
const MQTT_URL = process.env.MQTT_URL || 'wss://mqtt.duynguyen.io.vn/mqtt';
const CHIP_ID = process.env.CHIP_ID || '123';
const SOIL_CHIP_ID = process.env.SOIL_CHIP_ID || '8266';
const PEST_CHIP_ID = process.env.PEST_CHIP_ID || '';
const PEST_STALE_SEC = Number(process.env.PEST_STALE_SEC || 60);
// App điện thoại publish tele/{chipId nhập trong app}_pest/status — nghe cả chip nhà kính, chip đất và PEST_CHIP_ID.
const PEST_CHIPS = [...new Set([PEST_CHIP_ID, CHIP_ID, SOIL_CHIP_ID].filter(Boolean))];
const LEAF_AI_URL = (process.env.LEAF_AI_URL || 'http://127.0.0.1:3090').replace(/\/$/, '');
const PORT = Number(process.env.PORT || 8791);

function devices(chip) {
  return {
    light: `${chip}_light`,
    pump: `${chip}_pump`,
    fan1: `${chip}_fan1`,
    fan2: `${chip}_fan2`,
    mode: `${chip}_mode`,
    rules: `${chip}_rules`,
    vitals: `${chip}_vitals`,
    temp: `${chip}_temp_greenhouse`,
    humi: `${chip}_humi_greenhouse`,
    soil: `${chip}_soil_greenhouse`,
    co2: `${chip}_co2_greenhouse`,
    ldr: `${chip}_ldr_greenhouse`,
    water: `${chip}_water_tank`,
  };
}

const DEV = devices(CHIP_ID);
const SOIL_DEV = {
  soil: `${SOIL_CHIP_ID}_soil_greenhouse`,
  pump: `${SOIL_CHIP_ID}_pump`,
  mode: `${SOIL_CHIP_ID}_mode`,
  rules: `${SOIL_CHIP_ID}_rules`,
  vitals: `${SOIL_CHIP_ID}_vitals`,
};

const cache = {
  mode: 'MANUAL',
  temp: null,
  humi: null,
  soil: null, // ESP32: ADC raw; ESP8266: %
  soilPct8266: null,
  co2Ppm: null,
  co2Raw: null,
  dark: false,
  light: 'OFF',
  pump: 'OFF',
  fan1: 'OFF',
  fan2: 'OFF',
  water: null,
  waterEmpty: false,
  rules: {},
  soil8266: {
    soil: null,
    pump: 'OFF',
    mode: null,
    soilOnPct: null,
    soilOffPct: null,
  },
  pest: null,
  pestChip: null,
  pestUpdatedAt: 0,
  updatedAt: 0,
};

let mqttClient = null;
let ws = null;
let reconnectTimer = null;
let pingTimer = null;
let startedAt = Date.now();

function pub(device, payload, suffix = 'POWER') {
  if (!mqttClient || !mqttClient.connected) {
    console.warn('[MQTT] chưa sẵn sàng:', device, payload);
    return false;
  }
  const topic = `cmnd/${device}/${suffix}`;
  const msg = typeof payload === 'string' ? payload : JSON.stringify(payload);
  mqttClient.publish(topic, msg);
  console.log(`[MCP→MQTT] ${topic} = ${msg}`);
  return true;
}

function pubRules(deviceRules, body) {
  if (!mqttClient || !mqttClient.connected) {
    console.warn('[MQTT] chưa sẵn sàng rules');
    return false;
  }
  const topic = `cmnd/${deviceRules}/SET`;
  const msg = JSON.stringify(body);
  mqttClient.publish(topic, msg);
  console.log(`[MCP→MQTT] ${topic} = ${msg}`);
  return true;
}

function parsePestLoose(raw) {
  // App cũ publish Latin-1 bị cắt byte (đ → 0x11...) nên JSON.parse lỗi; làm sạch ký tự điều khiển rồi thử lại.
  try {
    return JSON.parse(raw.replace(/[\u0000-\u001f]/g, ' '));
  } catch (_) {
    /* fallback regex */
  }
  const sau = /"sau"\s*:\s*(\d+)/.exec(raw);
  if (!sau) return null;
  const total = /"total_objects"\s*:\s*(\d+)/.exec(raw);
  const src = /"source"\s*:\s*"([^"]*)"/.exec(raw);
  const ts = /"ts"\s*:\s*"([^"]*)"/.exec(raw);
  return {
    sau: Number(sau[1]),
    total_objects: total ? Number(total[1]) : null,
    source: src ? src[1] : 'phone-camera-ncnn',
    ts: ts ? ts[1] : null,
  };
}
function connectMqtt() {
  console.log('[MQTT] connecting', MQTT_URL, 'chip=', CHIP_ID);
  mqttClient = mqtt.connect(MQTT_URL, {
    protocolVersion: 4,
    reconnectPeriod: 3000,
    connectTimeout: 15000,
  });

  mqttClient.on('connect', () => {
    console.log('[MQTT] connected');
    const subs = [
      `tele/${DEV.vitals}/status`,
      `tele/${DEV.mode}/status`,
      `tele/${DEV.rules}/status`,
      `tele/${DEV.light}/status`,
      `tele/${DEV.pump}/status`,
      `tele/${DEV.fan1}/status`,
      `tele/${DEV.fan2}/status`,
      `tele/${DEV.temp}/status`,
      `tele/${DEV.humi}/status`,
      `tele/${DEV.soil}/status`,
      `tele/${DEV.co2}/status`,
      `tele/${DEV.ldr}/status`,
      `tele/${DEV.water}/status`,
      `tele/${CHIP_ID}/status`,
      ...PEST_CHIPS.map((c) => `tele/${c}_pest/status`),
      `tele/${SOIL_DEV.vitals}/status`,
      `tele/${SOIL_DEV.soil}/status`,
      `tele/${SOIL_DEV.pump}/status`,
      `tele/${SOIL_DEV.mode}/status`,
      `tele/${SOIL_DEV.rules}/status`,
      `tele/${SOIL_CHIP_ID}/status`,
    ];
    mqttClient.subscribe(subs, (err) => {
      if (err) console.error('[MQTT] subscribe error', err.message);
      else console.log('[MQTT] subscribed', subs.length, 'topics');
    });
    // Xin vitals/rules hiện tại (không ghi đè rule)
    pub(DEV.rules, 'GET', 'GET');
    if (SOIL_CHIP_ID && SOIL_CHIP_ID !== CHIP_ID) {
      pub(SOIL_DEV.rules, 'GET', 'GET');
    }
  });

  mqttClient.on('message', (topic, buf) => {
    const raw = buf.toString();
    cache.updatedAt = Date.now();
    let json = null;
    try {
      if (raw.startsWith('{')) json = JSON.parse(raw);
    } catch (_) {
      /* plain */
    }

    const pestMatch = /^tele\/(.+)_pest\/status$/.exec(topic);
    if (pestMatch) {
      if (!json) json = parsePestLoose(raw);
      if (json) {
        cache.pest = json;
        cache.pestChip = pestMatch[1];
        cache.pestUpdatedAt = Date.now();
        console.log(
          `[MQTT] pest (điện thoại) chip=${pestMatch[1]} sau=${json.sau ?? json.count_sau ?? '?'} source=${json.source || '?'}`,
        );
      }
      return;
    }

    if (topic.includes(`tele/${SOIL_CHIP_ID}`) || topic.includes(`/${SOIL_CHIP_ID}_`)) {
      if (topic.includes('_vitals/')) {
        if (!json) return;
        if (json.soil != null) cache.soil8266.soil = Number(json.soil);
        if (json.soilOnPct != null) cache.soil8266.soilOnPct = Number(json.soilOnPct);
        if (json.soilOffPct != null) cache.soil8266.soilOffPct = Number(json.soilOffPct);
        if (json.pump) cache.soil8266.pump = String(json.pump).toUpperCase();
        if (json.mode) cache.soil8266.mode = String(json.mode).toUpperCase();
        return;
      }
      if (topic.includes('_soil_')) {
        const v = Number(json?.value ?? raw);
        if (Number.isFinite(v)) {
          cache.soil8266.soil = v;
          cache.soilPct8266 = v;
        }
        return;
      }
      if (topic.includes('_pump/')) {
        cache.soil8266.pump = String(json?.value || raw).replace(/"/g, '').toUpperCase();
        return;
      }
      if (topic.includes('_mode/')) {
        cache.soil8266.mode = String(json?.value || json?.mode || raw)
          .replace(/"/g, '')
          .toUpperCase();
        return;
      }
      if (topic.includes('_rules/') && json) {
        if (json.soilOnPct != null) cache.soil8266.soilOnPct = Number(json.soilOnPct);
        if (json.soilOffPct != null) cache.soil8266.soilOffPct = Number(json.soilOffPct);
        return;
      }
    }

    if (topic.includes('_vitals/')) {
      if (!json) return;
      if (json.temp != null) cache.temp = Number(json.temp);
      if (json.humi != null) cache.humi = Number(json.humi);
      if (json.soil != null) cache.soil = Number(json.soil);
      if (json.water != null) cache.water = Number(json.water);
      cache.waterEmpty = json.waterEmpty == 1 || json.waterEmpty === true;
      if (json.co2Ppm != null) cache.co2Ppm = Number(json.co2Ppm);
      if (json.co2Raw != null) cache.co2Raw = Number(json.co2Raw);
      cache.dark = json.dark == 1 || json.dark === true;
      if (json.light) cache.light = String(json.light).toUpperCase();
      if (json.pump) cache.pump = String(json.pump).toUpperCase();
      if (json.fan1) cache.fan1 = String(json.fan1).toUpperCase();
      if (json.fan2) cache.fan2 = String(json.fan2).toUpperCase();
      if (json.mode) cache.mode = String(json.mode).toUpperCase();
      return;
    }

    if (topic.includes('_mode/')) {
      const m = json?.value || json?.mode || raw;
      cache.mode = String(m).replace(/"/g, '').toUpperCase();
      return;
    }

    if (topic.includes('_rules/')) {
      if (json) {
        cache.rules = { ...cache.rules, ...json };
        if (json.mode) cache.mode = String(json.mode).toUpperCase();
      }
      return;
    }

    if (topic.includes('_light/')) {
      cache.light = String(json?.value || raw).replace(/"/g, '').toUpperCase();
      return;
    }
    if (topic.includes('_pump/')) {
      cache.pump = String(json?.value || raw).replace(/"/g, '').toUpperCase();
      return;
    }
    if (topic.includes('_fan1/')) {
      cache.fan1 = String(json?.value || raw).replace(/"/g, '').toUpperCase();
      return;
    }
    if (topic.includes('_fan2/')) {
      cache.fan2 = String(json?.value || raw).replace(/"/g, '').toUpperCase();
      return;
    }
    if (topic.includes('_temp_')) {
      cache.temp = Number(json?.value ?? raw);
      return;
    }
    if (topic.includes('_humi_')) {
      cache.humi = Number(json?.value ?? raw);
      return;
    }
    if (topic.includes('_soil_')) {
      if (json?.value != null) cache.soil = Number(json.value);
      return;
    }
    if (topic.includes('_co2_')) {
      if (json?.ppm != null) cache.co2Ppm = Number(json.ppm);
      else if (json?.co2Ppm != null) cache.co2Ppm = Number(json.co2Ppm);
      else if (json?.value != null) cache.co2Raw = Number(json.value);
      if (json?.raw != null) cache.co2Raw = Number(json.raw);
      return;
    }
    if (topic.includes('_water')) {
      if (json?.value != null) cache.water = Number(json.value);
      if (json?.waterEmpty != null) cache.waterEmpty = json.waterEmpty == 1;
      return;
    }
    if (topic.includes('_ldr_')) {
      const v = String(json?.value || raw).toUpperCase();
      cache.dark = v.includes('DARK');
    }
  });

  mqttClient.on('error', (err) => console.error('[MQTT]', err.message));
  mqttClient.on('close', () => console.warn('[MQTT] disconnected'));
}

function tools() {
  return [
    {
      name: 'set_control_mode',
      description:
        'Chuyển chế độ nhà kính Smart Farm: MANUAL (điều khiển tay qua giọng nói) hoặc AUTO (theo rule cảm biến sẵn có trên board). Không tự ghi đè ngưỡng nước.',
      inputSchema: {
        type: 'object',
        properties: {
          mode: { type: 'string', enum: ['MANUAL', 'AUTO'], description: 'MANUAL hoặc AUTO' },
          target: {
            type: 'string',
            enum: ['greenhouse', 'soil8266', 'both'],
            description: 'greenhouse=chip 123 (mặc định), soil8266=chip 8266, both=cả hai',
          },
        },
        required: ['mode'],
      },
    },
    {
      name: 'control_light',
      description: 'Bật hoặc tắt đèn nhà kính (cmnd/{chip}_light/POWER). Nên MANUAL trước khi điều khiển tay.',
      inputSchema: {
        type: 'object',
        properties: {
          state: { type: 'string', enum: ['ON', 'OFF'] },
        },
        required: ['state'],
      },
    },
    {
      name: 'control_pump',
      description:
        'Bật hoặc tắt bơm tưới. target=greenhouse (chip 123) hoặc soil8266 (chip 8266 độ ẩm đất).',
      inputSchema: {
        type: 'object',
        properties: {
          state: { type: 'string', enum: ['ON', 'OFF'] },
          target: {
            type: 'string',
            enum: ['greenhouse', 'soil8266', 'both'],
            description: 'Mặc định greenhouse',
          },
        },
        required: ['state'],
      },
    },
    {
      name: 'control_fan',
      description: 'Bật hoặc tắt quạt nhà kính (fan1 + fan2 cùng kênh L298).',
      inputSchema: {
        type: 'object',
        properties: {
          state: { type: 'string', enum: ['ON', 'OFF'] },
        },
        required: ['state'],
      },
    },
    {
      name: 'control_all_devices',
      description: 'Bật hoặc tắt cùng lúc đèn + bơm + quạt nhà kính (chip greenhouse).',
      inputSchema: {
        type: 'object',
        properties: {
          state: { type: 'string', enum: ['ON', 'OFF'] },
        },
        required: ['state'],
      },
    },
    {
      name: 'set_auto_rules',
      description:
        'Cập nhật rule AUTO chỉ với các field được chỉ định (không tự đẩy mặc định mực nước). Ví dụ soilDryOn/soilWetOff (ADC), co2FanOn/co2FanOff, darkLightOn.',
      inputSchema: {
        type: 'object',
        properties: {
          soilDryOn: { type: 'number', description: 'ESP32: ADC đất >= → bật bơm (khô)' },
          soilWetOff: { type: 'number', description: 'ESP32: ADC đất <= → tắt bơm' },
          co2FanOn: { type: 'number', description: 'CO2 ppm >= → bật quạt' },
          co2FanOff: { type: 'number', description: 'CO2 ppm <= → tắt quạt' },
          darkLightOn: { type: 'boolean', description: 'Tối → bật đèn' },
          buzzerOnEmpty: { type: 'boolean', description: 'Hết nước → còi' },
          pumpLockOnEmpty: { type: 'boolean', description: 'Hết nước → khóa bơm' },
          waterEmptyThr: {
            type: 'number',
            description: 'Chỉ gửi khi người dùng yêu cầu rõ ngưỡng nước (ADC)',
          },
          soilOnPct: { type: 'number', description: 'ESP8266: ẩm % < → bật bơm' },
          soilOffPct: { type: 'number', description: 'ESP8266: ẩm % >= → tắt bơm' },
          target: {
            type: 'string',
            enum: ['greenhouse', 'soil8266'],
            description: 'Mặc định greenhouse',
          },
        },
      },
    },
    {
      name: 'read_farm_status',
      description:
        'Đọc toàn bộ trạng thái nhà kính: chế độ, nhiệt độ, độ ẩm KK, đất, CO2, nước, đèn, bơm, quạt, số sâu bọ từ app điện thoại. Dùng khi hỏi nhà kính thế nào.',
      inputSchema: { type: 'object', properties: {} },
    },
    {
      name: 'read_temperature',
      description: 'Đọc nhiệt độ nhà kính (°C, DHT11).',
      inputSchema: { type: 'object', properties: {} },
    },
    {
      name: 'read_humidity',
      description: 'Đọc độ ẩm không khí và độ ẩm đất (ESP32 ADC + ESP8266 % nếu có).',
      inputSchema: { type: 'object', properties: {} },
    },
    {
      name: 'read_co2',
      description: 'Đọc nồng độ CO2 (MQ135, ppm ước lượng) và raw ADC.',
      inputSchema: { type: 'object', properties: {} },
    },
    {
      name: 'read_pest_count',
      description:
        'Đếm sâu bọ (class sau / Sâu bọ) do app Smart Farm trên điện thoại nhận diện (camera điện thoại hoặc link RTSP, model ncnn) và publish qua MQTT tele/{chip}_pest/status. Cần mở tab Camera trong app. Dùng khi hỏi “có bao nhiêu sâu”.',
      inputSchema: { type: 'object', properties: {} },
    },
    {
      name: 'read_pest_alerts',
      description:
        'Tổng hợp: (1) số sâu bọ class sau từ app điện thoại nếu có; (2) cảnh báo bệnh lá Leaf AI :3090 (KHÔNG phải đếm sâu). Hỏi sâu bọ ưu tiên read_pest_count.',
      inputSchema: {
        type: 'object',
        properties: {
          limit: { type: 'integer', description: 'Số bản ghi bệnh lá Leaf AI (1-20), mặc định 5' },
        },
      },
    },
  ];
}

function bool01(v) {
  if (v === undefined || v === null) return undefined;
  return v ? 1 : 0;
}

function ageSec() {
  return cache.updatedAt ? Math.round((Date.now() - cache.updatedAt) / 1000) : null;
}


function pestAgeSec() {
  return cache.pestUpdatedAt ? Math.round((Date.now() - cache.pestUpdatedAt) / 1000) : null;
}

function pestTopicHint() {
  return PEST_CHIPS.map((c) => `tele/${c}_pest/status`).join(' hoặc ');
}

function readPestCountPayload() {
  const p = cache.pest;
  if (!p) {
    return {
      so_sau_bo: null,
      class: 'sau',
      label_vi: 'Sâu bọ',
      nguon: 'app_dien_thoai',
      loi: 'Chưa nhận được số sâu bọ từ app điện thoại (' + pestTopicHint() + ')',
      goi_y:
        'Mở app Smart Farm → tab Camera, bật camera điện thoại hoặc link RTSP và bật nhận diện sâu bọ, rồi hỏi lại. App phải kết nối MQTT cùng Chip ID.',
    };
  }
  const sau = Number(p.sau ?? p.count_sau ?? p.sau_count ?? 0);
  const age = pestAgeSec();
  const stale = age != null && age > PEST_STALE_SEC;
  return {
    so_sau_bo: stale ? null : sau,
    so_sau_bo_lan_cuoi: sau,
    class: 'sau',
    label_vi: 'Sâu bọ',
    nguon: 'app_dien_thoai',
    by_class: p.by_class || null,
    by_class_vi: p.by_class_vi || null,
    total_objects: p.total_objects ?? null,
    source: p.source || 'app-phone',
    model: p.model || null,
    chip: cache.pestChip || p.chip || null,
    ts: p.ts || null,
    du_lieu_cu_giay: age,
    du_lieu_cu: stale,
    topic: cache.pestChip ? `tele/${cache.pestChip}_pest/status` : pestTopicHint(),
    tra_loi_goi_y: stale
      ? `Số liệu sâu bọ đã cũ (${age} giây) — app điện thoại có vẻ đã tắt camera. Nhờ mở lại tab Camera trong app (lần cuối thấy ${sau} sâu bọ).`
      : sau > 0
        ? `App điện thoại đang thấy khoảng ${sau} sâu bọ (class sau). Nên ra ngoài kiểm tra mắt thường.`
        : 'App điện thoại chưa thấy sâu bọ (class sau) trên khung hình gần nhất.',
  };
}

async function fetchLeafAlerts(limit) {
  const n = Math.max(1, Math.min(Number(limit) || 5, 20));
  const url = `${LEAF_AI_URL}/api/leaf/alerts?limit=${n}`;
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 8000);
  try {
    const res = await fetch(url, { signal: ctrl.signal });
    if (!res.ok) {
      return { loi: `Leaf AI HTTP ${res.status}`, url };
    }
    const data = await res.json();
    const items = (data.items || []).slice(0, n).map((it) => ({
      id: it.id,
      label: it.label || it.class_name || it.pred_label,
      confidence: it.confidence ?? it.score,
      alert: !!it.alert,
      time: it.ts || it.created_at || it.time,
    }));
    return {
      loai: 'benh_la_leaf_ai',
      ghi_chu_phan_biet:
        'Leaf AI phân loại bệnh lá (dom_la_goc / gi_sat_la / khoe_manh), KHÔNG đếm sâu bọ class sau từ bestsau/ncnn.',
      nguon: url,
      enabled: data.enabled,
      threshold: data.threshold,
      count: data.count ?? items.length,
      latest: items[0] || data.latest || null,
      items,
      ghi_chu:
        'Kết quả gợi ý từ model AI — nông dân nên kiểm tra thực tế ngoài ruộng/nhà kính trước khi phun thuốc.',
    };
  } catch (e) {
    return {
      loi: `Không gọi được Leaf AI: ${e.message}`,
      url,
      goi_y: 'Kiểm tra container leaf-ai :3090 hoặc LEAF_AI_URL trong .env',
    };
  } finally {
    clearTimeout(t);
  }
}

async function handleTool(name, args) {
  if (name === 'set_control_mode') {
    const mode = String(args.mode || '').toUpperCase() === 'AUTO' ? 'AUTO' : 'MANUAL';
    const target = args.target || 'greenhouse';
    const parts = [];
    if (target === 'greenhouse' || target === 'both') {
      pub(DEV.mode, mode);
      cache.mode = mode;
      parts.push(`nhà kính(${CHIP_ID})`);
    }
    if (target === 'soil8266' || target === 'both') {
      pub(SOIL_DEV.mode, mode);
      cache.soil8266.mode = mode;
      parts.push(`đất(${SOIL_CHIP_ID})`);
    }
    return `Đã chuyển ${parts.join(' + ')} sang ${mode === 'AUTO' ? 'TỰ ĐỘNG' : 'THỦ CÔNG'}.`;
  }

  if (name === 'control_light') {
    const state = args.state === 'ON' ? 'ON' : 'OFF';
    if (cache.mode === 'AUTO') {
      pub(DEV.mode, 'MANUAL');
      cache.mode = 'MANUAL';
    }
    const ok = pub(DEV.light, state);
    cache.light = state;
    if (!ok) return 'Chưa gửi được lệnh đèn — MQTT bridge chưa kết nối.';
    return `Đã ${state === 'ON' ? 'bật' : 'tắt'} đèn nhà kính.`;
  }

  if (name === 'control_pump') {
    const state = args.state === 'ON' ? 'ON' : 'OFF';
    const target = args.target || 'greenhouse';
    const parts = [];
    if (target === 'greenhouse' || target === 'both') {
      if (cache.mode === 'AUTO') {
        pub(DEV.mode, 'MANUAL');
        cache.mode = 'MANUAL';
      }
      pub(DEV.pump, state);
      cache.pump = state;
      parts.push(`nhà kính(${CHIP_ID})`);
    }
    if (target === 'soil8266' || target === 'both') {
      if (cache.soil8266.mode === 'AUTO') {
        pub(SOIL_DEV.mode, 'MANUAL');
        cache.soil8266.mode = 'MANUAL';
      }
      pub(SOIL_DEV.pump, state);
      cache.soil8266.pump = state;
      parts.push(`đất(${SOIL_CHIP_ID})`);
    }
    return `Đã ${state === 'ON' ? 'bật' : 'tắt'} bơm: ${parts.join(' + ')}.`;
  }

  if (name === 'control_fan') {
    const state = args.state === 'ON' ? 'ON' : 'OFF';
    if (cache.mode === 'AUTO') {
      pub(DEV.mode, 'MANUAL');
      cache.mode = 'MANUAL';
    }
    pub(DEV.fan1, state);
    pub(DEV.fan2, state);
    cache.fan1 = cache.fan2 = state;
    return `Đã ${state === 'ON' ? 'bật' : 'tắt'} quạt nhà kính.`;
  }

  if (name === 'control_all_devices') {
    const state = args.state === 'ON' ? 'ON' : 'OFF';
    if (cache.mode === 'AUTO') {
      pub(DEV.mode, 'MANUAL');
      cache.mode = 'MANUAL';
    }
    pub(DEV.light, state);
    pub(DEV.pump, state);
    pub(DEV.fan1, state);
    pub(DEV.fan2, state);
    cache.light = cache.pump = cache.fan1 = cache.fan2 = state;
    return `Đã gửi ${state} cho đèn, bơm và quạt nhà kính.`;
  }

  if (name === 'set_auto_rules') {
    const target = args.target || 'greenhouse';
    // Chỉ field được chỉ định — KHÔNG đẩy mặc định water/AUTO
    const body = {};
    const mapGh = [
      ['soilDryOn', 'number'],
      ['soilWetOff', 'number'],
      ['co2FanOn', 'number'],
      ['co2FanOff', 'number'],
      ['waterEmptyThr', 'number'],
    ];
    for (const [k] of mapGh) {
      if (args[k] !== undefined && args[k] !== null) body[k] = Number(args[k]);
    }
    for (const k of ['darkLightOn', 'buzzerOnEmpty', 'pumpLockOnEmpty']) {
      const b = bool01(args[k]);
      if (b !== undefined) body[k] = b;
    }
    if (target === 'soil8266') {
      const soilBody = {};
      if (args.soilOnPct != null) soilBody.soilOnPct = Number(args.soilOnPct);
      if (args.soilOffPct != null) soilBody.soilOffPct = Number(args.soilOffPct);
      if (Object.keys(soilBody).length === 0) {
        return 'Chưa có field rule cho ESP8266 (cần soilOnPct / soilOffPct). Không gửi mặc định.';
      }
      pubRules(SOIL_DEV.rules, soilBody);
      return `Đã cập nhật rule đất chip ${SOIL_CHIP_ID}: ${JSON.stringify(soilBody)}`;
    }
    if (Object.keys(body).length === 0) {
      return 'Không có field nào được chỉ định — không gửi rule (tránh đẩy mặc định nước/AUTO).';
    }
    pubRules(DEV.rules, body);
    cache.rules = { ...cache.rules, ...body };
    return `Đã cập nhật rule nhà kính (chỉ field chỉ định): ${JSON.stringify(body)}`;
  }

  if (name === 'read_temperature') {
    if (cache.temp == null || Number.isNaN(cache.temp)) {
      return JSON.stringify({
        loi: 'Chưa có nhiệt độ từ ESP32 (MQTT tele). Kiểm tra WiFi/MQTT board và DHT11.',
        du_lieu_cu_giay: ageSec(),
        chip: CHIP_ID,
      });
    }
    return JSON.stringify(
      {
        nhiet_do_C: cache.temp,
        do_am_khong_khi_pct: cache.humi,
        du_lieu_cu_giay: ageSec(),
        nguon: `tele/${DEV.vitals} hoặc tele/${DEV.temp}`,
      },
      null,
      2,
    );
  }

  if (name === 'read_humidity') {
    return JSON.stringify(
      {
        do_am_khong_khi_pct: cache.humi,
        nhiet_do_C: cache.temp,
        do_am_dat_esp32_adc: cache.soil,
        ghi_chu_dat_esp32: 'SmartFarm ESP32 (chip 123) gửi ADC thô — số cao thường = đất khô hơn.',
        do_am_dat_esp8266_pct: cache.soil8266.soil ?? cache.soilPct8266,
        chip_dat: SOIL_CHIP_ID,
        bom_nha_kinh: cache.pump,
        bom_dat_8266: cache.soil8266.pump,
        goi_y:
          cache.soil8266.soil != null && cache.soil8266.soil < 40
            ? 'Đất ESP8266 đang khô (<40%). Có thể bật bơm target=soil8266 nếu MANUAL.'
            : 'Theo dõi thêm; nếu tưới tay hãy dùng control_pump.',
        du_lieu_cu_giay: ageSec(),
      },
      null,
      2,
    );
  }

  if (name === 'read_co2') {
    return JSON.stringify(
      {
        co2_ppm: cache.co2Ppm,
        co2_raw: cache.co2Raw,
        quat: cache.fan1,
        du_lieu_cu_giay: ageSec(),
        nguon: `tele/${DEV.co2} / vitals`,
        goi_y:
          cache.co2Ppm != null && cache.co2Ppm >= 1000
            ? 'CO2 khá cao — có thể bật quạt thông gió.'
            : 'CO2 trong ngưỡng thường gặp nhà kính (nếu đã calibrate MQ135).',
      },
      null,
      2,
    );
  }

  if (name === 'read_farm_status') {
    return JSON.stringify(
      {
        chip_nha_kinh: CHIP_ID,
        chip_dat: SOIL_CHIP_ID,
        che_do: cache.mode,
        nhiet_do_C: cache.temp,
        do_am_khong_khi_pct: cache.humi,
        do_am_dat_esp32_adc: cache.soil,
        do_am_dat_esp8266_pct: cache.soil8266.soil ?? cache.soilPct8266,
        co2_ppm: cache.co2Ppm,
        muc_nuoc_adc: cache.water,
        het_nuoc: cache.waterEmpty ? 'Có' : 'Không',
        anh_sang: cache.dark ? 'Tối' : 'Sáng',
        den: cache.light,
        bom: cache.pump,
        quat: cache.fan1,
        so_sau_bo: readPestCountPayload().so_sau_bo,
        pest_source: cache.pest?.source || null,
        pest_age_sec: pestAgeSec(),
        bom_8266: cache.soil8266.pump,
        mode_8266: cache.soil8266.mode,
        rule: cache.rules,
        du_lieu_cu_giay: ageSec(),
      },
      null,
      2,
    );
  }

  if (name === 'read_pest_count') {
    return readPestCountPayload();
  }

  if (name === 'read_pest_alerts') {
    const leaf = await fetchLeafAlerts(args.limit);
    return {
      dem_sau_bo_dien_thoai: readPestCountPayload(),
      benh_la_leaf_ai: leaf,
      huong_dan:
        'Hỏi “có bao nhiêu sâu” → dùng số ở dem_sau_bo_dien_thoai.so_sau_bo (class sau, từ app điện thoại). Bệnh lá Leaf AI là nguồn khác.',
    };
  }

  return 'Tool không tồn tại.';
}

function send(msgObj) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(msgObj));
  }
}

async function handleJsonRpc(messageStr) {
  let doc;
  try {
    doc = JSON.parse(messageStr);
  } catch (_) {
    return;
  }

  if (doc.method === 'ping') {
    send({ jsonrpc: '2.0', id: doc.id, result: {} });
    return;
  }

  if (doc.method === 'initialize') {
    send({
      jsonrpc: '2.0',
      id: doc.id,
      result: {
        protocolVersion: '2024-11-05',
        capabilities: {
          experimental: {},
          prompts: { listChanged: false },
          resources: { subscribe: false, listChanged: false },
          tools: { listChanged: false },
        },
        serverInfo: { name: 'SmartFarm-ESP32-Xiaozhi', version: '1.0.0' },
      },
    });
    send({ jsonrpc: '2.0', method: 'notifications/initialized' });
    console.log('[XiaoZhi] initialize OK — Smart Farm tools ready chip=', CHIP_ID);
    return;
  }

  if (doc.method === 'tools/list') {
    send({ jsonrpc: '2.0', id: doc.id, result: { tools: tools() } });
    console.log('[XiaoZhi] tools/list →', tools().length, 'tools');
    return;
  }

  if (doc.method === 'tools/call') {
    const toolName = doc.params?.name;
    const args = doc.params?.arguments || {};
    console.log('[XiaoZhi] tools/call', toolName, args);
    let text = 'Lỗi xử lý tool';
    let isError = false;
    try {
      const out = await handleTool(toolName, args);
      text = typeof out === 'string' ? out : JSON.stringify(out, null, 2);
    } catch (e) {
      text = `Lỗi: ${e.message}`;
      isError = true;
    }
    send({
      jsonrpc: '2.0',
      id: doc.id,
      result: {
        content: [{ type: 'text', text }],
        isError,
      },
    });
  }
}

function connectXiaozhi() {
  if (!XIAOZHI_URL || !XIAOZHI_URL.includes('token=')) {
    console.error('❌ Thiếu XIAOZHI_URL (wss://api.xiaozhi.me/mcp/?token=...) trong .env');
    return;
  }
  const safeLog = XIAOZHI_URL.replace(/token=[^&]+/, 'token=***');
  console.log('[XiaoZhi] connecting MCP...', safeLog);
  ws = new WebSocket(XIAOZHI_URL);

  ws.on('open', () => {
    console.log('[XiaoZhi] MCP connected');
    if (pingTimer) clearInterval(pingTimer);
    pingTimer = setInterval(() => {
      if (ws && ws.readyState === WebSocket.OPEN) ws.ping();
    }, 25000);
  });

  ws.on('message', (data) => {
    handleJsonRpc(data.toString()).catch((e) => console.error('[XiaoZhi] rpc', e.message));
  });

  ws.on('close', () => {
    if (pingTimer) clearInterval(pingTimer);
    console.warn('[XiaoZhi] disconnected — retry 5s');
    if (reconnectTimer) clearTimeout(reconnectTimer);
    reconnectTimer = setTimeout(connectXiaozhi, 5000);
  });

  ws.on('error', (err) => console.error('[XiaoZhi]', err.message));
}

function startHealthServer() {
  const server = http.createServer((req, res) => {
    if (req.url === '/health' || req.url === '/') {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(
        JSON.stringify({
          ok: true,
          service: 'xiaozhi-mcp-smartfarm',
          chipId: CHIP_ID,
          soilChipId: SOIL_CHIP_ID,
          pestChips: PEST_CHIPS,
          leafAiUrl: LEAF_AI_URL,
          mqtt: !!(mqttClient && mqttClient.connected),
          xiaozhi: !!(ws && ws.readyState === WebSocket.OPEN),
          uptimeSec: Math.round((Date.now() - startedAt) / 1000),
          cacheAgeSec: ageSec(),
          cache: {
            mode: cache.mode,
            temp: cache.temp,
            humi: cache.humi,
            soil: cache.soil,
            co2Ppm: cache.co2Ppm,
            pump: cache.pump,
            light: cache.light,
            fan1: cache.fan1,
            soil8266: cache.soil8266,
            pestSau: cache.pest ? Number(cache.pest.sau ?? 0) : null,
            pestChip: cache.pestChip,
            pestSource: cache.pest?.source || null,
            pestAgeSec: pestAgeSec(),
          },
        }),
      );
      return;
    }
    if (req.url === '/pest' || req.url?.startsWith('/pest?')) {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify(readPestCountPayload(), null, 2));
      return;
    }
    res.writeHead(404);
    res.end('not found');
  });
  server.listen(PORT, () => console.log(`[HTTP] health http://0.0.0.0:${PORT}/health`));
}

connectMqtt();
connectXiaozhi();
startHealthServer();
