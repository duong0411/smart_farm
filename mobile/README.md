# Smart Farm mobile

Flutter app: MQTT nhà kính + **snap/sparse ESP32-CAM** + **nhận diện sâu bọ on-device (ncnn)**.

## Model

| Item | Value |
|------|--------|
| Source ONNX | `D:\duongpv\smart_farm\bestsau.onnx` |
| ncnn assets | `assets/models/pest.param`, `pest.bin`, `pest_labels.json` |
| Classes | cam_bien_nhiet_do, cay, hoa, ong_voi, sau |
| UI | Chỉ hiện frame có class `sau` (Sâu bọ) + ngưỡng conf |
| Input | 640×640 letterbox, /255 |
| Native | `native/pest_ncnn` (C API `pest_ncnn_*`) |

## Camera UX

- Không live stream liên tục; app gửi `SNAP` thưa (~4s) khi bật nhận diện
- Không danh sách lịch sử kết quả
- Slider ngưỡng tin cậy (persist `sf_pest_conf`)

## MQTT camera

- Broker: `wss://mqtt.duynguyen.io.vn:443/mqtt`
- Topics: `tele/{chip}_cam/frame|status`, `cmnd/{chip}_cam/STREAM|SNAP`
- Default chip (firmware): `123`
- AES default: `SmartFarmCamKey!`

## Run

```bash
flutter pub get
flutter run
```
