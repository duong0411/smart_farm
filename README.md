# Smart Farm

Firmware ESP32 + app Flutter cho nhà kính thông minh: cảm biến, bơm / đèn / quạt qua MQTT, **phát hiện sâu bệnh lá** (ESP32-CAM → AI server).

## Cấu trúc

| Thư mục | Mô tả |
|---------|--------|
| `SmartFarm_ESP32.ino` | Firmware ESP32 nhà kính (AUTO/MANUAL, MQTT WSS) |
| `SmartFarm_ESP8266/` | Firmware ESP8266: WiFi portal, OLED 0.96, đất A0, relay D5 active-LOW |
| `mobile/` | App Flutter (Android + iOS) |
| `leaf_ai/` | Server AI sâu bệnh + firmware ESP32-CAM Capture |
| `server/xiaozhi_mcp_bridge/` | Bridge Docker Xiaozhi MCP → MQTT Smart Farm (`CHIP_ID=123`) |
| `server/pest_mqtt_counter/` | YOLO bestsau trên frame CAM MQTT → `tele/{chip}_pest/status` |
| `docker-compose.yml` | **Stack đầy đủ**: Leaf AI + Xiaozhi MCP + pest counter |
| `.github/workflows/release.yml` | Build APK + IPA và tạo GitHub Release |

## Docker — chạy cả stack server

```bat
cd D:\duongpv\smart_farm
copy .env.example .env
REM dán XIAOZHI_URL (wss://…?token=…) vào .env — không commit JWT
REM cần bestsau.onnx ở root repo (gitignored) cho pest-mqtt-counter

docker compose up -d --build
```

| Service | Port | URL / ghi chú |
|---------|------|----------------|
| `leaf-ai` | 3090 | http://127.0.0.1:3090/health |
| `xiaozhi-mcp-smartfarm` | 8791 | http://127.0.0.1:8791/health · `/pest` |
| `pest-mqtt-counter` | — | MQTT WSS outbound only |

Chi tiết: [`DOCKER.md`](DOCKER.md). Stack **không** đẩy mặc định AUTO nước lên board.

## MQTT (khớp firmware)

- Broker: `wss://mqtt.duynguyen.io.vn:443/mqtt`
- Chip ID mặc định firmware nhà kính / CAM: `123`
- Chip ESP8266 đất / DoAm: `8266`
- Telemetry: `tele/{chipId}_vitals/status`, `tele/{chipId}_pump/status`, …
- Điều khiển: `cmnd/{chipId}_pump/POWER` → `ON` \| `OFF` (chỉ khi **MANUAL**)
- Mode: `cmnd/{chipId}_mode/POWER` → `AUTO` \| `MANUAL`

## Xiaozhi MCP (trợ lý giọng nói “Miền Trung”)

```bat
cd server\xiaozhi_mcp_bridge
copy .env.example .env
REM dán XIAOZHI_URL (wss://api.xiaozhi.me/mcp/?token=...) vào .env
docker compose up -d --build
```

- Health: http://127.0.0.1:8791/health
- Prompt agent: `server/xiaozhi_mcp_bridge/XIAOZHI_SMART_FARM_PROMPT.md`
- Chi tiết: `server/xiaozhi_mcp_bridge/README.md`

## Phát hiện sâu bệnh (Leaf AI)

```
ESP32-CAM  →  POST /api/leaf/predict  →  https://api.duynguyen.io.vn
                                              ↓
                                    Docker leaf-ai :3090
                                    (MobileNetV2 ~91% acc)
```

### Chạy server AI (Docker)

```bash
cd leaf_ai
docker compose up -d --build
```

- Local: `http://127.0.0.1:3090/health`
- Public: `https://api.duynguyen.io.vn` (Cloudflare Tunnel → `:3090`)
- Ngưỡng cảnh báo: `GET/POST /api/leaf/settings` (`alert_threshold`)
- Lịch sử + ảnh viz: `GET /api/leaf/detections`, `/api/leaf/alerts`

### App mobile — nhận diện sâu bọ on-device (ncnn)

Tab **Camera & Sâu bọ** hỗ trợ 2 nguồn đầu vào trực tiếp trên app (không cần ESP32-CAM):

- **Camera điện thoại**: xem trực tiếp từ camera sau/trước, bật đèn flash, chụp 1 ảnh phân tích
- **Link RTSP**: nhập URL `rtsp://...` (có tùy chọn RTSP over TCP), phát và bắt frame trực tiếp qua `media_kit`
- Infer YOLOv8 **trên máy** (plugin `pest_ncnn`) → khung + nhãn tiếng Việt realtime
- 5 lớp: Cảm biến nhiệt độ, Cây, Hoa, Ống vòi, **Sâu bọ**
- Khi kết nối MQTT sẽ đồng bộ số lượng sâu lên `tele/{chip}_pest/status` cho Xiaozhi MCP

**Nguồn model (máy DESKTOP-ADN7I0K):** `D:\duongpv\smart_farm\bestsau.onnx`  
(Ultralytics 8.4.216, dataset `nhandiensau-1`, input `1×3×640×640`, output `1×9×8400`)

Xuất lại ncnn:

```bash
python tools/export_pest_ncnn.py
# → mobile/assets/models/pest.{param,bin,labels.json}
```

Chip cam firmware mặc định: `123` (`leaf_ai/firmware/ESP32_CAM_MqttStream`).

### Firmware camera

| Sketch | Mô tả |
|--------|--------|
| `leaf_ai/firmware/ESP32_CAM_Capture` | SoftAP `ESP32-CAM`, POST ảnh → `https://api.duynguyen.io.vn` (Leaf AI) |
| `leaf_ai/firmware/ESP32_CAM_MqttStream` | SoftAP `ESP32-CAM-MQTT`, AES-128 + MQTT WSS → mobile (broker Duy Nguyen) |

## App Flutter

### Tính năng

- Đăng ký / đăng nhập / quên mật khẩu (lưu local)
- Nhập **Chip ID** → MQTT (cam dùng `{chip}_cam`)
- Cảm biến + điều khiển bơm / đèn / quạt / AUTO·MANUAL
- **Camera + sâu bọ** on-device ncnn (overlay realtime)

### Chạy local

```bash
cd mobile
flutter pub get
flutter run
# Android release APK:
flutter build apk --release --split-per-abi
```

## GitHub Actions — APK & IPA Release

Tag `v1.3.0` hoặc Actions → *Build & Release* → *Run workflow* (version `1.3.0`).
