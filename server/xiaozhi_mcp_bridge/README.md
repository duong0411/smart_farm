# Xiaozhi MCP ↔ Smart Farm ESP32

Bridge Docker: Xiaozhi gọi tool MCP → publish MQTT tới firmware Smart Farm.

| Chip | Firmware | Việc |
|------|----------|------|
| `123` | `SmartFarm_ESP32.ino` | Đèn, bơm, quạt, DHT, đất ADC, CO2, nước |
| `8266` | `SmartFarm_ESP8266` / DoAm | Độ ẩm đất %, bơm |

**Không** tự đẩy mặc định rule AUTO về nước — `set_auto_rules` chỉ gửi field được chỉ định.

## Chạy Docker

**Khuyến nghị — full stack** (Leaf AI + bridge + pest counter):

```bat
cd D:\duongpv\smart_farm
copy .env.example .env
REM dán XIAOZHI_URL đầy đủ token vào .env
docker compose up -d --build
```

Chi tiết: `../../DOCKER.md`.

**Chỉ bridge** (standalone):

```bat
cd D:\duongpv\smart_farm\server\xiaozhi_mcp_bridge
copy .env.example .env
REM dán XIAOZHI_URL đầy đủ token vào .env

docker compose up -d --build
docker compose logs -f
```

Health: http://localhost:8791/health  
(Service SmartHome Face AIoT dùng cổng **8790** — farm dùng **8791**.)

## Chạy local (không Docker)

```bat
cd D:\duongpv\smart_farm\server\xiaozhi_mcp_bridge
npm install
npm start
```

## Tools MCP

| Tool | Việc |
|------|------|
| `control_light` | Bật/tắt đèn (`cmnd/123_light/POWER`) |
| `control_pump` | Bật/tắt bơm (`greenhouse` / `soil8266`) |
| `control_fan` | Bật/tắt quạt fan1+fan2 |
| `control_all_devices` | Đèn+bơm+quạt |
| `set_control_mode` | MANUAL / AUTO |
| `set_auto_rules` | Chỉ field chỉ định (không default nước) |
| `read_farm_status` | Toàn bộ trạng thái |
| `read_temperature` | Nhiệt độ °C |
| `read_humidity` | Ẩm KK + đất |
| `read_co2` | CO2 ppm / raw |
| `read_pest_count` | Đếm sâu bọ class `sau` từ `tele/{chip}_pest/status` |
| `read_pest_alerts` | Pest count MQTT + bệnh lá Leaf AI `:3090` |

Debug pest: http://127.0.0.1:8791/pest

Pest publisher: app mobile (tab Camera, camera điện thoại / RTSP, model ncnn) → `tele/{chipId}_pest/status`. Bridge nghe chip `PEST_CHIP_ID`, `CHIP_ID`, `SOIL_CHIP_ID`; quá `PEST_STALE_SEC` giây không có tin mới thì báo số liệu cũ.

## MQTT map (CHIP_ID=123)

- `cmnd/123_light\|pump\|fan1\|fan2/POWER` ON\|OFF
- `cmnd/123_mode/POWER` AUTO\|MANUAL
- `cmnd/123_rules/SET` JSON (partial)
- `tele/123_vitals/status` cache cảm biến
- Cam: `cmnd/123_cam/STREAM\|SNAP`

## Prompt Xiaozhi (agent “Miền Trung”)

Dán nội dung `XIAOZHI_SMART_FARM_PROMPT.md` vào System prompt trên xiaozhi.me.

## Bảo mật

- `.env` chứa JWT — **không commit** (đã có trong `.gitignore` repo).
- Token hết hạn → lấy endpoint mới trên xiaozhi.me, cập nhật `XIAOZHI_URL`, `docker compose up -d`.
