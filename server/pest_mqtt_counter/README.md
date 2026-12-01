# Pest MQTT counter (bestsau → tele/{chip}_pest/status)

Đếm class **sau (Sâu bọ)** trên frame ESP32-CAM MQTT bằng bestsau.onnx.

`at
cd D:\\duongpv\\smart_farm\\server\\pest_mqtt_counter
pip install -r requirements.txt
set CHIP_ID=123
python pest_counter.py
`

- In: tele/123_cam/frame (SFC1 AES)
- Out: tele/123_pest/status JSON {sau, by_class, source}
- App mobile ncnn cũng publish cùng topic (source=mobile-ncnn)
- Xiaozhi: read_pest_count / http://127.0.0.1:8791/pest
