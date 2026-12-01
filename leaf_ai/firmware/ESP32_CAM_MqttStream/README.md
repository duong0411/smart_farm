# ESP32-CAM — Snap / sparse MQTT JPEG

**Không stream liên tục.** Camera chỉ đẩy frame khi app gửi `SNAP`, hoặc khi bật `STREAM ON` với interval thưa (mặc định 5s) cho nhận diện sâu bọ.

## SoftAP / Broker

- SoftAP: `ESP32-CAM-MQTT`
- Broker: `wss://mqtt.duynguyen.io.vn:443/mqtt`
- Chip mặc định: `123` (trùng app)

## Topics

| Topic | Payload |
|-------|---------|
| `tele/{chip}_cam/status` | `online` / `offline` |
| `tele/{chip}_cam/frame` | **binary** `SFC1` + w/h + iv + AES ciphertext |
| `cmnd/{chip}_cam/STREAM` | `ON` / `OFF` (sparse; mặc định OFF) |
| `cmnd/{chip}_cam/SNAP` | chụp ngay 1 frame |

## Packet `SFC1`

```
magic[4] = 'S','F','C','1'
width    u16 LE
height   u16 LE
iv[16]
ciphertext  AES-128-CBC PKCS7(JPEG)
```

## Nén / tốc độ

- QQVGA 160×120, `jpeg_quality ≈ 28–32` (~1–3 KB JPEG, fits MQTT 4KB)
- Dual PSRAM framebuffers when available (avoids `cam_hal: FB-OVF`)
- Interval sparse mặc định **5000 ms** (chỉ khi STREAM ON)
- 1 MQTT message / frame (không chia chunk)
- `tele/{chip}_cam/status` **retained** `online` / LWT `offline`

## Flash / power

Board **AI Thinker ESP32-CAM** · WiFiManager, WebSockets, MQTTPubSubClient

Power the board from a **stable 5V** supply on the 5V pin (not FTDI alone). Weak USB/FTDI power commonly shows as `sccb-ng` / `Camera probe failed` even when WiFi+MQTT are fine. Reseat the OV2640 ribbon if SCCB keeps failing.
