# Smart Farm — Docker stack

Một lệnh đưa lên **toàn bộ** server pieces hiện có trong repo.

| Service | Container | Host port | Vai trò |
|---------|-----------|-----------|---------|
| `leaf-ai` | `leaf-ai` | **3090** | Bệnh lá TFLite (`/api/leaf/*`) |
| `xiaozhi-mcp-smartfarm` | `xiaozhi-mcp-smartfarm` | **8791** | Xiaozhi MCP ↔ MQTT (`/health`, `/pest`) |

Compose: `D:\duongpv\smart_farm\docker-compose.yml`  
Env mẫu: `D:\duongpv\smart_farm\.env.example`

## Chạy

```bat
cd D:\duongpv\smart_farm
copy .env.example .env
REM dán XIAOZHI_URL đầy đủ token vào .env — KHÔNG commit .env

docker compose up -d --build
docker compose ps
docker compose logs -f
```

Health checks:

- Leaf AI: http://127.0.0.1:3090/health  
- Xiaozhi bridge: http://127.0.0.1:8791/health  
- Số sâu bọ từ app điện thoại (bridge): http://127.0.0.1:8791/pest  

Đếm sâu bọ: mở tab **Camera** trong app Smart Farm (camera điện thoại hoặc RTSP) → app nhận diện bằng ncnn và publish `tele/{chipId}_pest/status` → bridge đọc cho Xiaozhi. Không còn ESP32-CAM hay service `pest-mqtt-counter`. Biến `PEST_CHIP_ID` (tuỳ chọn) và `PEST_STALE_SEC` (mặc định 60 giây) cấu hình trong `.env`.

Dừng: `docker compose down`

## Secrets

- Chỉ để JWT trong `.env` local (đã gitignore).  
- Không bake `XIAOZHI_URL` token vào image / git.  
- Stack **không** đẩy mặc định rule AUTO nước lên firmware.

## Compose con (tùy chọn)

Vẫn chạy riêng được:

- `leaf_ai/docker-compose.yml` — chỉ Leaf AI  
- `server/xiaozhi_mcp_bridge/docker-compose.yml` — chỉ bridge (LEAF_AI_URL mặc định `host.docker.internal:3090`)

Root stack gắn bridge → `http://leaf-ai:3090` qua mạng `smartfarm`.

## Không có MQTT broker trong stack

Broker public: `wss://mqtt.duynguyen.io.vn/mqtt` (đã dùng firmware + mobile). Containers chỉ outbound WSS.
