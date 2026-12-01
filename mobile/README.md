# Smart Farm mobile

Flutter app: MQTT nhà kính + **camera ESP32 MQTT stream** + **nhận diện sâu bọ on-device (ncnn)**.

## Model

| Item | Value |
|------|--------|
| Source ONNX | `D:\duongpv\smart_farm\bestsau.onnx` |
| ncnn assets | `assets/models/pest.param`, `pest.bin`, `pest_labels.json` |
| Classes | cam_bien_nhiet_do, cay, hoa, ong_voi, sau |
| UI VI | Cảm biến nhiệt độ, Cây, Hoa, Ống vòi, Sâu bọ |
| Input | 640×640 letterbox, /255 |
| Native | `native/pest_ncnn` (C API `pest_ncnn_*`) |

Re-export:

```bash
python ../tools/export_pest_ncnn.py
```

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

Native Android links via CMake (`android/app/build.gradle.kts` → `native/pest_ncnn`).  
iOS: CocoaPods `pod 'pest_ncnn'` in `ios/Podfile`.
