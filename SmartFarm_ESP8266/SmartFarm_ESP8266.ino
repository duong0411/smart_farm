/*
 * SmartFarm ESP8266 — Portal WiFi + MQTT app (AUTO/MANUAL + ngưỡng %)
 *
 * PINOUT:
 *  OLED 0.96" SSD1306: SDA=D2, SCL=D1
 *  Cảm biến đất AO → A0
 *  Relay 1 kênh → D5, jumper LOW (active-LOW: LOW=ON, HIGH=OFF)
 *
 * Boot: relay luôn OFF (không kêu). Chỉ điều khiển bơm sau khi WiFi OK.
 *
 * AUTO: ẩm < soilOnPct → bật; ẩm >= soilOffPct → tắt (set trên app)
 * MANUAL: bật/tắt bơm từ app
 *
 * Portal: AP "SmartFarm" → http://192.168.4.1 | FLASH giữ 5s
 * MQTT Chip ID: 8266
 *
 * Thư viện: Adafruit GFX, Adafruit SSD1306, WebSockets, MQTTPubSubClient
 */

#include <ESP8266WiFi.h>
#include <ESP8266WebServer.h>
#include <DNSServer.h>
#include <EEPROM.h>
#include <Wire.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>
#include <WebSocketsClient.h>
#include <MQTTPubSubClient.h>

using MqttClient512 = arduino::mqtt::PubSubClient<512>;

#define PIN_SDA        D2
#define PIN_SCL        D1
#define PIN_SOIL       A0
#define PIN_RELAY      D5
#define PIN_FLASH      0
#define BOOT_HOLD_MS   5000UL

// Jumper LOW: LOW = bơm ON, HIGH = bơm OFF (im lặng lúc boot)
#define RELAY_ON       LOW
#define RELAY_OFF      HIGH

#define OLED_W         128
#define OLED_H         64
#define OLED_ADDR      0x3C

#define AP_SSID        "SmartFarm"
#define AP_PASSWORD    ""
IPAddress apIP(192, 168, 4, 1);
const byte DNS_PORT = 53;

#define MQTT_HOST      "mqtt.duynguyen.io.vn"
#define MQTT_PORT      443
#define MQTT_PATH      "/mqtt"
#define CHIP_ID        "8266"

#define DEV_SOIL       "8266_soil_greenhouse"
#define DEV_PUMP       "8266_pump"
#define DEV_MODE       "8266_mode"
#define DEV_RULES      "8266_rules"
#define DEV_VITALS     "8266_vitals"

#define EEPROM_SIZE    256
#define MAX_WIFI       3
#define RULES_ADDR     160
#define RULES_MAGIC    0xB2

#define CAL_DRY_ADC    900
#define CAL_WET_ADC    350

#define SENSOR_MS      500
#define UI_MS          400
#define TELEMETRY_MS   4000
#define HEARTBEAT_MS   30000
#define RECONNECT_MS   10000
#define BOOT_LOCK_MS   8000UL   // sau khi WiFi OK, chờ thêm trước khi AUTO bật bơm

Adafruit_SSD1306 oled(OLED_W, OLED_H, &Wire, -1);
ESP8266WebServer webServer(80);
DNSServer dnsServer;
WebSocketsClient wsClient;
MqttClient512 mqttClient;

struct WifiEntry { char ssid[32]; char pass[32]; };
WifiEntry wifiList[MAX_WIFI];
int wifiCount = 0;

enum ControlMode : uint8_t { MODE_MANUAL = 0, MODE_AUTO = 1 };

struct Rules {
  uint8_t  magic;
  uint8_t  mode;
  uint8_t  soilOnPct;    // ẩm < → bật bơm
  uint8_t  soilOffPct;   // ẩm >= → tắt bơm
  uint16_t calDryAdc;
  uint16_t calWetAdc;
};
Rules rules;

bool portalActive = false;
bool oledOk = false;
bool pumpOn = false;
bool portalUiDirty = true;
bool controlReady = false;      // false = khóa bơm (boot / portal)
unsigned long controlReadyAt = 0;

int lastSoilRaw = 0;
int lastSoilPct = 0;

unsigned long lastSensor = 0;
unsigned long lastUi = 0;
unsigned long lastTelemetry = 0;
unsigned long lastHeartbeat = 0;
unsigned long lastReconnect = 0;
unsigned long flashPressStart = 0;
bool flashHoldDone = false;
int wifiRetries = 0;
bool webStarted = false;

void pubPump();
void pubMode();
void pubRules();
void pubVitals();
void pubSoil();
void applyAutoLogic();

// ─── Relay: luôn ghi OFF trước khi OUTPUT để tránh click boot ─
void relayForceOff() {
  digitalWrite(PIN_RELAY, RELAY_OFF);  // HIGH trước
  pinMode(PIN_RELAY, OUTPUT);
  digitalWrite(PIN_RELAY, RELAY_OFF);
  pumpOn = false;
}

void setPump(bool on) {
  if (!controlReady && on) {
    // Chưa sẵn sàng — không cho bật (tránh kêu lúc boot/portal)
    digitalWrite(PIN_RELAY, RELAY_OFF);
    pumpOn = false;
    return;
  }
  digitalWrite(PIN_RELAY, on ? RELAY_ON : RELAY_OFF);
  pumpOn = on;
}

void lockControl() {
  controlReady = false;
  controlReadyAt = 0;
  relayForceOff();
}

void unlockControlSoon() {
  controlReadyAt = millis() + BOOT_LOCK_MS;
}

bool isControlUnlocked() {
  if (!controlReady) {
    if (controlReadyAt != 0 && (long)(millis() - controlReadyAt) >= 0) {
      controlReady = true;
      Serial.println(F("Control READY — AUTO/MANUAL cho phep bom"));
    }
  }
  return controlReady;
}

// ─── Soil ────────────────────────────────────────────────────
int readSoilRaw() {
  long sum = 0;
  for (int i = 0; i < 8; i++) {
    sum += analogRead(PIN_SOIL);
    delay(2);
  }
  return (int)(sum / 8);
}

int soilToPercent(int raw) {
  int dry = (int)rules.calDryAdc;
  int wet = (int)rules.calWetAdc;
  if (dry == wet) { dry = CAL_DRY_ADC; wet = CAL_WET_ADC; }
  int lo = min(dry, wet);
  int hi = max(dry, wet);
  raw = constrain(raw, lo, hi);
  long pct = map(raw, dry, wet, 0, 100);
  return (int)constrain(pct, 0L, 100L);
}

void applyAutoLogic() {
  if (!isControlUnlocked()) return;
  if (rules.mode != MODE_AUTO) return;

  uint8_t onThr = rules.soilOnPct;
  uint8_t offThr = rules.soilOffPct;
  if (onThr > offThr) {
    uint8_t t = onThr; onThr = offThr; offThr = t;
  }

  bool want;
  if (pumpOn) {
    want = (lastSoilPct < (int)offThr);   // tắt khi đủ ẩm (>= offThr)
  } else {
    want = (lastSoilPct < (int)onThr);    // bật khi khô
  }

  if (want != pumpOn) {
    setPump(want);
    pubPump();
    Serial.printf("AUTO bom => %s (am=%d%% on<%u off>=%u)\n",
                  want ? "ON" : "OFF", lastSoilPct, onThr, offThr);
  }
}

// ─── EEPROM ──────────────────────────────────────────────────
void defaultRules() {
  rules.magic = RULES_MAGIC;
  rules.mode = MODE_AUTO;
  rules.soilOnPct = 40;
  rules.soilOffPct = 55;
  rules.calDryAdc = CAL_DRY_ADC;
  rules.calWetAdc = CAL_WET_ADC;
}

void saveRules() {
  rules.magic = RULES_MAGIC;
  EEPROM.put(RULES_ADDR, rules);
  EEPROM.commit();
}

void loadRules() {
  EEPROM.get(RULES_ADDR, rules);
  if (rules.magic != RULES_MAGIC) {
    defaultRules();
    saveRules();
  }
  if (rules.soilOnPct > 100) rules.soilOnPct = 40;
  if (rules.soilOffPct > 100) rules.soilOffPct = 55;
  if (rules.soilOnPct > rules.soilOffPct) {
    uint8_t t = rules.soilOnPct;
    rules.soilOnPct = rules.soilOffPct;
    rules.soilOffPct = t;
  }
  if (rules.mode > 1) rules.mode = MODE_AUTO;
  if (rules.calDryAdc > 1023 || rules.calWetAdc > 1023 ||
      rules.calDryAdc == rules.calWetAdc) {
    rules.calDryAdc = CAL_DRY_ADC;
    rules.calWetAdc = CAL_WET_ADC;
  }
}

void normalizePctRules() {
  if (rules.soilOnPct > 100) rules.soilOnPct = 100;
  if (rules.soilOffPct > 100) rules.soilOffPct = 100;
  if (rules.soilOnPct > rules.soilOffPct) {
    uint8_t t = rules.soilOnPct;
    rules.soilOnPct = rules.soilOffPct;
    rules.soilOffPct = t;
  }
}

void saveWifiList() {
  EEPROM.put(0, wifiCount);
  int addr = sizeof(wifiCount);
  for (int i = 0; i < MAX_WIFI; i++) {
    EEPROM.put(addr, wifiList[i]);
    addr += sizeof(WifiEntry);
  }
  EEPROM.commit();
}

void loadWifiList() {
  EEPROM.get(0, wifiCount);
  if (wifiCount < 0 || wifiCount > MAX_WIFI) wifiCount = 0;
  int addr = sizeof(wifiCount);
  for (int i = 0; i < MAX_WIFI; i++) {
    EEPROM.get(addr, wifiList[i]);
    addr += sizeof(WifiEntry);
  }
}

void addOrUpdateWifi(String ssid, String pass) {
  for (int i = 0; i < wifiCount; i++) {
    if (String(wifiList[i].ssid) == ssid) {
      pass.toCharArray(wifiList[i].pass, 32);
      saveWifiList();
      return;
    }
  }
  if (wifiCount >= MAX_WIFI) {
    for (int i = 0; i < MAX_WIFI - 1; i++) wifiList[i] = wifiList[i + 1];
    wifiCount = MAX_WIFI - 1;
  }
  ssid.toCharArray(wifiList[wifiCount].ssid, 32);
  pass.toCharArray(wifiList[wifiCount].pass, 32);
  wifiCount++;
  saveWifiList();
}

bool connectBestWifi() {
  if (wifiCount <= 0) return false;
  WiFi.persistent(false);
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.disconnect(false);
  delay(100);

  int n = WiFi.scanNetworks();
  int bestIdx = -1, bestRSSI = -999;
  if (n > 0) {
    for (int i = 0; i < n; i++) {
      String scanned = WiFi.SSID(i);
      int rssi = WiFi.RSSI(i);
      for (int w = 0; w < wifiCount; w++) {
        if (String(wifiList[w].ssid) == scanned && rssi > bestRSSI) {
          bestRSSI = rssi;
          bestIdx = w;
        }
      }
    }
    WiFi.scanDelete();
  }
  if (bestIdx < 0) bestIdx = wifiCount - 1;

  Serial.printf("WiFi join %s ...\n", wifiList[bestIdx].ssid);
  WiFi.begin(wifiList[bestIdx].ssid, wifiList[bestIdx].pass);
  for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) {
    delay(250);
    yield();
    relayForceOff();  // giữ im trong lúc chờ WiFi
  }
  if (WiFi.status() == WL_CONNECTED) {
    Serial.println("WiFi OK " + WiFi.localIP().toString());
    return true;
  }
  Serial.println(F("WiFi fail"));
  return false;
}

bool connectWifiQuick() {
  if (wifiCount <= 0) return false;
  WiFi.mode(WIFI_STA);
  WiFi.begin(wifiList[wifiCount - 1].ssid, wifiList[wifiCount - 1].pass);
  for (int i = 0; i < 20 && WiFi.status() != WL_CONNECTED; i++) {
    delay(250);
    yield();
    relayForceOff();
  }
  return WiFi.status() == WL_CONNECTED;
}

// ─── OLED ────────────────────────────────────────────────────
void uiDrawPortal() {
  if (!oledOk) return;
  oled.clearDisplay();
  oled.setTextColor(SSD1306_WHITE);
  oled.setTextSize(1);
  oled.setCursor(0, 0);
  oled.println(F("WiFi PORTAL"));
  oled.println();
  oled.println(F("SSID: SmartFarm"));
  oled.println(F("IP: 192.168.4.1"));
  oled.println();
  oled.println(F("Ket noi AP roi"));
  oled.println(F("mo trinh duyet"));
  oled.display();
}

void uiDrawHome() {
  if (!oledOk) return;
  oled.clearDisplay();
  oled.setTextColor(SSD1306_WHITE);

  oled.setTextSize(1);
  oled.setCursor(0, 0);
  oled.print(F("Am dat "));
  oled.print(rules.mode == MODE_AUTO ? F("AUTO") : F("MAN"));
  oled.print(WiFi.status() == WL_CONNECTED ? F(" W") : F(" -"));
  oled.print(mqttClient.isConnected() ? F("M") : F("-"));

  oled.setTextSize(3);
  char pctBuf[8];
  snprintf(pctBuf, sizeof(pctBuf), "%d%%", lastSoilPct);
  int16_t x1, y1;
  uint16_t tw, th;
  oled.getTextBounds(pctBuf, 0, 0, &x1, &y1, &tw, &th);
  oled.setCursor((OLED_W - (int)tw) / 2, 14);
  oled.print(pctBuf);

  oled.setTextSize(1);
  oled.setCursor(0, 44);
  oled.print(F("Bom:"));
  oled.print(pumpOn ? F("ON ") : F("OFF"));
  oled.print(F(" <"));
  oled.print(rules.soilOnPct);
  oled.print('/');
  oled.print(rules.soilOffPct);
  oled.print('%');

  oled.setCursor(0, 56);
  if (!controlReady) {
    oled.print(F("Cho san sang..."));
  } else if (WiFi.status() == WL_CONNECTED) {
    oled.print(WiFi.localIP());
  } else {
    oled.print(F("A0:"));
    oled.print(lastSoilRaw);
  }
  oled.display();
}

void uiDraw() {
  if (!oledOk) return;
  if (millis() - lastUi < UI_MS) return;
  lastUi = millis();
  if (portalActive) {
    if (portalUiDirty) {
      uiDrawPortal();
      portalUiDirty = false;
    }
    return;
  }
  uiDrawHome();
}

// ─── MQTT ────────────────────────────────────────────────────
void mqttPub(const char* device, const String& payload) {
  if (!mqttClient.isConnected()) return;
  mqttClient.publish(String("tele/") + device + "/status", payload, false, 0);
}

void pubOnline() { mqttPub(CHIP_ID, "online"); }
void pubSoil() {
  mqttPub(DEV_SOIL, String("{\"value\":") + lastSoilPct +
                    ",\"adc\":" + lastSoilRaw + "}");
}
void pubPump() {
  mqttPub(DEV_PUMP, String("{\"value\":\"") + (pumpOn ? "ON" : "OFF") + "\"}");
}
void pubMode() {
  mqttPub(DEV_MODE, rules.mode == MODE_AUTO
                        ? F("{\"value\":\"AUTO\"}")
                        : F("{\"value\":\"MANUAL\"}"));
}
void pubRules() {
  String j = "{";
  j += "\"mode\":\"" + String(rules.mode == MODE_AUTO ? "AUTO" : "MANUAL") + "\",";
  j += "\"soilOnPct\":" + String(rules.soilOnPct) + ",";
  j += "\"soilOffPct\":" + String(rules.soilOffPct);
  j += "}";
  mqttPub(DEV_RULES, j);
}
void pubVitals() {
  String j = "{";
  j += "\"soil\":" + String(lastSoilPct) + ",";
  j += "\"soilAdc\":" + String(lastSoilRaw) + ",";
  j += "\"soilOnPct\":" + String(rules.soilOnPct) + ",";
  j += "\"soilOffPct\":" + String(rules.soilOffPct) + ",";
  j += "\"pump\":\"" + String(pumpOn ? "ON" : "OFF") + "\",";
  j += "\"mode\":\"" + String(rules.mode == MODE_AUTO ? "AUTO" : "MANUAL") + "\",";
  j += "\"temp\":0,\"humi\":0,\"water\":0,\"waterEmpty\":0,";
  j += "\"co2Raw\":0,\"co2Ppm\":0,\"dark\":0,";
  j += "\"light\":\"OFF\",\"fan1\":\"OFF\",\"fan2\":\"OFF\"";
  j += "}";
  mqttPub(DEV_VITALS, j);
}

String jsonValueToken(const String& s, const char* key) {
  String k = String("\"") + key + "\"";
  int i = s.indexOf(k);
  if (i < 0) return "";
  int c = s.indexOf(':', i + k.length());
  if (c < 0) return "";
  int p = c + 1;
  while (p < (int)s.length() && (s[p] == ' ' || s[p] == '\t')) p++;
  int end = p;
  while (end < (int)s.length()) {
    char ch = s[end];
    if (ch == ',' || ch == '}' || ch == ']' || ch == ' ') break;
    end++;
  }
  return s.substring(p, end);
}

bool jsonHasKey(const String& s, const char* key) {
  return s.indexOf(String("\"") + key + "\"") >= 0;
}

int jsonInt(const String& s, const char* key, int defv) {
  String tok = jsonValueToken(s, key);
  if (tok.length() == 0) return defv;
  return tok.toInt();
}

void handleModePayload(String cmd) {
  cmd.trim();
  cmd.toUpperCase();
  if (cmd.indexOf("AUTO") >= 0 || cmd == "ON" || cmd == "1") rules.mode = MODE_AUTO;
  else if (cmd.indexOf("MAN") >= 0 || cmd == "OFF" || cmd == "0") rules.mode = MODE_MANUAL;
  else return;
  saveRules();
  if (rules.mode == MODE_MANUAL) {
    setPump(false);
  }
  pubMode();
  pubRules();
  pubPump();
  pubVitals();
  if (rules.mode == MODE_AUTO) applyAutoLogic();
  Serial.printf("Mode => %s\n", rules.mode == MODE_AUTO ? "AUTO" : "MANUAL");
}

void handleRulesPayload(String cmd) {
  cmd.trim();
  if (cmd.length() < 2) return;

  if (jsonHasKey(cmd, "mode")) {
    String m = jsonValueToken(cmd, "mode");
    m.replace("\"", "");
    m.toUpperCase();
    if (m.indexOf("AUTO") >= 0) rules.mode = MODE_AUTO;
    else if (m.indexOf("MAN") >= 0) rules.mode = MODE_MANUAL;
  }
  if (jsonHasKey(cmd, "soilOnPct")) {
    rules.soilOnPct = (uint8_t)constrain(jsonInt(cmd, "soilOnPct", rules.soilOnPct), 0, 100);
  }
  if (jsonHasKey(cmd, "soilOffPct")) {
    rules.soilOffPct = (uint8_t)constrain(jsonInt(cmd, "soilOffPct", rules.soilOffPct), 0, 100);
  }
  normalizePctRules();
  saveRules();
  lastSoilPct = soilToPercent(lastSoilRaw);
  pubRules();
  pubMode();
  pubVitals();
  if (rules.mode == MODE_AUTO) applyAutoLogic();
  Serial.printf("Rules: on<%u off>=%u mode=%s\n",
                rules.soilOnPct, rules.soilOffPct,
                rules.mode == MODE_AUTO ? "AUTO" : "MANUAL");
}

bool parseOnOff(const String& cmd, bool& outOn) {
  String up = cmd;
  up.trim();
  up.toUpperCase();
  if (up == "ON" || up == "1" || up == "TRUE") { outOn = true; return true; }
  if (up == "OFF" || up == "0" || up == "FALSE") { outOn = false; return true; }
  if (up.startsWith("{") && jsonHasKey(up, "value")) {
    String v = jsonValueToken(up, "value");
    v.replace("\"", "");
    v.toUpperCase();
    if (v == "ON" || v == "1") { outOn = true; return true; }
    if (v == "OFF" || v == "0") { outOn = false; return true; }
  }
  return false;
}

void mqttCallback(const String& topic, const String& payload) {
  String cmd = payload;
  cmd.trim();
  Serial.printf("MQTT %s <= %s\n", topic.c_str(), cmd.c_str());

  if (topic.indexOf(DEV_MODE) >= 0) {
    handleModePayload(cmd);
  } else if (topic.indexOf(DEV_RULES) >= 0) {
    if (topic.indexOf("/GET") >= 0 || cmd.equalsIgnoreCase("GET") ||
        cmd.equalsIgnoreCase("STATUS")) {
      pubRules();
      pubMode();
    } else {
      handleRulesPayload(cmd);
    }
  } else if (topic.indexOf(DEV_PUMP) >= 0) {
    if (rules.mode != MODE_MANUAL) {
      Serial.println(F("Bo qua pump: dang AUTO"));
      return;
    }
    if (!isControlUnlocked()) return;
    bool on;
    if (parseOnOff(cmd, on)) {
      setPump(on);
      pubPump();
      pubVitals();
    }
  }
}

void reconnectMQTT() {
  if (mqttClient.isConnected()) return;
  Serial.print(F("MQTT WSS ... "));
  String clientId = "ESP8266-" + String(ESP.getChipId(), HEX);
  mqttClient.setWill(String("tele/") + CHIP_ID + "/status", "offline", true, 1);
  if (!mqttClient.connect(clientId, "", "")) {
    Serial.println(F("fail"));
    return;
  }
  Serial.println(F("OK"));
  pubOnline();

  auto sub = [](const String& topic) {
    mqttClient.subscribe(topic, [topic](const char* p, unsigned int n) {
      String cmd;
      for (unsigned int i = 0; i < n; i++) cmd += p[i];
      mqttCallback(topic, cmd);
    });
    wsClient.loop();
    delay(10);
    yield();
  };

  sub(String("cmnd/") + DEV_PUMP + "/POWER");
  sub(String("cmnd/") + DEV_MODE + "/POWER");
  sub(String("cmnd/") + DEV_RULES + "/SET");
  sub(String("cmnd/") + DEV_RULES + "/POWER");
  sub(String("cmnd/") + DEV_RULES + "/GET");

  pubMode();
  pubRules();
  pubVitals();
  pubPump();
  pubSoil();
}

// ─── Portal ──────────────────────────────────────────────────
void sendPortalPage() {
  String html = F(
    "<!DOCTYPE html><html><head><meta charset=UTF-8>"
    "<meta name=viewport content=\"width=device-width,initial-scale=1\">"
    "<title>SmartFarm</title>"
    "<style>"
    "body{font-family:sans-serif;background:#0a0e1a;color:#e2e8f0;padding:16px}"
    ".c{max-width:420px;margin:0 auto}"
    "label{display:block;margin:10px 0 4px;color:#94a3b8;font-size:13px}"
    "input{width:100%;padding:10px;border:none;border-radius:6px;box-sizing:border-box}"
    "button{width:100%;padding:12px;margin-top:10px;border:none;border-radius:6px;"
    "background:#0ea5e9;color:#fff;font-weight:bold}"
    ".sec{background:#1e293b;padding:14px;border-radius:10px;margin:14px 0}"
    "#nets div{padding:8px;background:#0f172a;margin:4px 0;border-radius:6px}"
    ".big{font-size:40px;font-weight:bold;text-align:center}"
    ".ok{color:#4ade80}.err{color:#f87171}"
    "</style></head><body><div class=c>"
    "<h2>SmartFarm WiFi</h2>"
    "<p style=color:#94a3b8>Chip ID app: <b>8266</b> · Relay im luc boot</p>"
  );
  html += F("<div class=sec><div style=text-align:center;color:#94a3b8>Do am dat</div><div class=big>");
  html += String(lastSoilPct);
  html += F("%</div></div>");
  html += F(
    "<div class=sec><b>Ket noi WiFi</b>"
    "<button type=button onclick=scan() style=background:#6366f1>Quet mang</button>"
    "<div id=nets></div>"
    "<label>Ten WiFi</label><input id=ssid>"
    "<label>Mat khau</label><input id=pass type=password>"
    "<button type=button onclick=connWifi()>Luu & ket noi</button>"
    "<div id=wst></div></div>"
    "<p style=font-size:12px;color:#64748b>Sau khi WiFi OK → app Chip 8266 · AUTO/MANUAL + nguong %</p>"
    "</div><script>"
    "function scan(){document.getElementById('nets').innerHTML='Dang quet...';"
    "fetch('/scan').then(r=>r.json()).then(l=>{"
    "document.getElementById('nets').innerHTML=l.map(n=>"
    "`<div onclick=\"document.getElementById('ssid').value='${n.ssid}'\">${n.ssid} (${n.rssi})</div>`"
    ").join('')}).catch(()=>document.getElementById('nets').innerHTML='Loi')}"
    "function connWifi(){const s=document.getElementById('ssid').value,p=document.getElementById('pass').value;"
    "if(!s)return alert('Nhap WiFi');const st=document.getElementById('wst');"
    "st.className='';st.textContent='Dang ket noi (co the mat 15s)...';"
    "fetch('/connect',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},"
    "body:'ssid='+encodeURIComponent(s)+'&pass='+encodeURIComponent(p)})"
    ".then(r=>r.json()).then(d=>{st.className=d.ok?'ok':'err';"
    "st.textContent=d.ok?'OK — restart...':('Loi: '+(d.message||'fail'))})"
    ".catch(()=>{st.className='err';st.textContent='Loi mang'})}"
    "</script></body></html>"
  );
  webServer.send(200, "text/html", html);
}

void handleNotFound() {
  if (portalActive) {
    webServer.sendHeader(F("Location"), F("http://192.168.4.1/"), true);
    webServer.send(302, F("text/plain"), F(""));
  } else {
    webServer.send(404, F("text/plain"), F("Not found"));
  }
}

void handleScan() {
  // Giữ AP khi scan
  int n = WiFi.scanNetworks(false, true);
  String json = "[";
  for (int i = 0; i < n; i++) {
    if (i) json += ',';
    String ssid = WiFi.SSID(i);
    ssid.replace("\"", "");
    json += "{\"ssid\":\"" + ssid + "\",\"rssi\":" + String(WiFi.RSSI(i)) + "}";
  }
  json += "]";
  WiFi.scanDelete();
  webServer.send(200, "application/json", json);
}

void handleConnect() {
  String ssid = webServer.arg("ssid");
  String pass = webServer.arg("pass");
  if (!ssid.length()) {
    webServer.send(200, F("application/json"), F("{\"ok\":false,\"message\":\"empty\"}"));
    return;
  }

  relayForceOff();
  WiFi.persistent(false);
  WiFi.mode(WIFI_AP_STA);
  WiFi.begin(ssid.c_str(), pass.c_str());

  for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) {
    delay(500);
    yield();
    dnsServer.processNextRequest();
    webServer.handleClient();
    relayForceOff();
  }

  if (WiFi.status() == WL_CONNECTED) {
    addOrUpdateWifi(ssid, pass);
    webServer.send(200, F("application/json"), F("{\"ok\":true}"));
    Serial.println("Portal WiFi OK " + WiFi.localIP().toString());
    delay(1200);
    ESP.restart();
  }

  WiFi.disconnect(false);
  webServer.send(200, F("application/json"), F("{\"ok\":false,\"message\":\"sai mat khau hoac ngoai pham vi\"}"));
}

void setupWebRoutes() {
  webServer.on("/", HTTP_GET, sendPortalPage);
  webServer.on("/generate_204", HTTP_GET, []() { webServer.send(204); });
  webServer.on("/fwlink", HTTP_GET, []() {
    webServer.sendHeader(F("Location"), F("http://192.168.4.1/"), true);
    webServer.send(302, F("text/plain"), F(""));
  });
  webServer.on("/scan", HTTP_GET, handleScan);
  webServer.on("/connect", HTTP_POST, handleConnect);
  webServer.onNotFound(handleNotFound);
}

void startPortal() {
  portalActive = true;
  portalUiDirty = true;
  lockControl();  // portal: relay OFF, không AUTO

  WiFi.persistent(false);
  WiFi.disconnect(true);
  delay(100);
  WiFi.mode(WIFI_AP);
  delay(100);
  WiFi.softAPConfig(apIP, apIP, IPAddress(255, 255, 255, 0));
  bool ok = WiFi.softAP(AP_SSID, AP_PASSWORD);
  delay(100);

  dnsServer.setErrorReplyCode(DNSReplyCode::NoError);
  dnsServer.start(DNS_PORT, "*", apIP);
  setupWebRoutes();
  webServer.begin();
  webStarted = true;

  Serial.printf("PORTAL %s SSID=SmartFarm http://192.168.4.1\n", ok ? "OK" : "FAIL");
  uiDrawPortal();
  portalUiDirty = false;
}

void startStationMode() {
  portalActive = false;
  if (!webStarted) {
    setupWebRoutes();
    webServer.begin();
    webStarted = true;
  }
  unlockControlSoon();
  Serial.println("STA ready — unlock bom sau " + String(BOOT_LOCK_MS / 1000) + "s");
}

void checkFlashHoldForPortal() {
  if (digitalRead(PIN_FLASH) == LOW) {
    if (flashPressStart == 0) {
      flashPressStart = millis();
      flashHoldDone = false;
    } else if (!flashHoldDone && (millis() - flashPressStart >= BOOT_HOLD_MS)) {
      flashHoldDone = true;
      wifiCount = 0;
      saveWifiList();
      if (!portalActive) startPortal();
    }
  } else {
    flashPressStart = 0;
    flashHoldDone = false;
  }
}

void setup() {
  // 1) Relay OFF ngay — trước mọi thứ (không kêu)
  relayForceOff();
  lockControl();
  pinMode(PIN_FLASH, INPUT_PULLUP);

  Serial.begin(115200);
  delay(100);
  Serial.println(F("\n=== SmartFarm ESP8266 ==="));
  Serial.println(F("Relay D5 active-LOW OFF=HIGH | boot silent"));
  Serial.println(F("Chip ID=8266 | FLASH 5s=portal"));

  EEPROM.begin(EEPROM_SIZE);
  loadRules();
  loadWifiList();
  relayForceOff();

  Wire.begin(PIN_SDA, PIN_SCL);
  oledOk = oled.begin(SSD1306_SWITCHCAPVCC, OLED_ADDR);
  if (oledOk) {
    oled.clearDisplay();
    oled.setTextSize(1);
    oled.setTextColor(SSD1306_WHITE);
    oled.setCursor(0, 16);
    oled.println(F("SmartFarm 8266"));
    oled.println(F("Relay OFF..."));
    oled.display();
  }

  wsClient.beginSSL(MQTT_HOST, MQTT_PORT, MQTT_PATH);
  wsClient.setExtraHeaders("Sec-WebSocket-Protocol: mqtt");
  mqttClient.begin(wsClient);

  lastSoilRaw = readSoilRaw();
  lastSoilPct = soilToPercent(lastSoilRaw);
  // KHÔNG applyAutoLogic lúc boot

  if (wifiCount > 0 && connectBestWifi()) {
    startStationMode();
  } else {
    startPortal();
  }
  relayForceOff();
}

void loop() {
  checkFlashHoldForPortal();

  static bool lastReady = false;
  bool ready = isControlUnlocked();
  if (!ready) {
    digitalWrite(PIN_RELAY, RELAY_OFF);
    pumpOn = false;
  } else if (!lastReady) {
    Serial.println(F("Bat dau dieu khien bom"));
  }
  lastReady = ready;

  unsigned long now = millis();

  if (now - lastSensor >= SENSOR_MS) {
    lastSensor = now;
    lastSoilRaw = readSoilRaw();
    lastSoilPct = soilToPercent(lastSoilRaw);
    if (ready) applyAutoLogic();
  }

  if (portalActive) {
    dnsServer.processNextRequest();
    webServer.handleClient();
    uiDraw();
    return;
  }

  if (webStarted) webServer.handleClient();
  uiDraw();

  if (now - lastTelemetry >= TELEMETRY_MS) {
    lastTelemetry = now;
    if (WiFi.status() == WL_CONNECTED && mqttClient.isConnected()) {
      pubSoil();
      pubVitals();
      pubPump();
    }
  }

  if (WiFi.status() != WL_CONNECTED) {
    lockControl();
    if (now - lastReconnect >= RECONNECT_MS) {
      lastReconnect = now;
      if (connectWifiQuick() || connectBestWifi()) {
        wifiRetries = 0;
        startStationMode();
      } else if (++wifiRetries >= 5) {
        startPortal();
        wifiRetries = 0;
      }
    }
    return;
  }

  wifiRetries = 0;
  if (!controlReady && controlReadyAt == 0) unlockControlSoon();

  wsClient.loop();
  mqttClient.update();
  if (!mqttClient.isConnected() && now - lastReconnect >= 5000) {
    lastReconnect = now;
    reconnectMQTT();
  }

  if (now - lastHeartbeat >= HEARTBEAT_MS) {
    lastHeartbeat = now;
    pubOnline();
    pubMode();
  }
}
