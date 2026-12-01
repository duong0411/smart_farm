#!/usr/bin/env python3
"""YOLO pest counter on ESP32-CAM MQTT frames → tele/{chip}_pest/status."""
from __future__ import annotations

import json
import os
import ssl
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

import cv2
import numpy as np
import paho.mqtt.client as mqtt
from Crypto.Cipher import AES
from ultralytics import YOLO

# Host: .../smart_farm/server/pest_mqtt_counter/pest_counter.py → parents[2]=repo root
# Docker: /app/pest_counter.py → no parents[2]; use PEST_ONNX env (/models/bestsau.onnx)
_FILE = Path(__file__).resolve()
try:
    ROOT = _FILE.parents[2]
except IndexError:
    ROOT = _FILE.parent
DEFAULT_ONNX = ROOT / "bestsau.onnx"

MQTT_HOST = os.environ.get("MQTT_HOST", "mqtt.duynguyen.io.vn")
MQTT_PORT = int(os.environ.get("MQTT_PORT", "443"))
MQTT_PATH = os.environ.get("MQTT_PATH", "/mqtt")
CHIP_ID = os.environ.get("CAM_CHIP_ID") or os.environ.get("CHIP_ID") or "123"
AES_KEY_HEX = os.environ.get("CAM_AES_KEY_HEX", "536d6172744661726d43616d4b657921")
ONNX_PATH = Path(os.environ.get("PEST_ONNX", str(DEFAULT_ONNX)))
CONF = float(os.environ.get("PEST_CONF", "0.25"))
IOU = float(os.environ.get("PEST_IOU", "0.45"))
MIN_INTERVAL_S = float(os.environ.get("PEST_INTERVAL_S", "2.0"))
LABELS = ["cam_bien_nhiet_do", "cay", "hoa", "ong_voi", "sau"]
VI = {
    "cam_bien_nhiet_do": "Cảm biến nhiệt độ",
    "cay": "Cây",
    "hoa": "Hoa",
    "ong_voi": "Ống vòi",
    "sau": "Sâu bọ",
}
MAGIC = b"SFC1"


def aes_key() -> bytes:
    hx = AES_KEY_HEX.replace(" ", "")
    if len(hx) != 32:
        raise SystemExit("CAM_AES_KEY_HEX must be 32 hex chars")
    return bytes.fromhex(hx)


def decode_sfc1(packet: bytes, key: bytes) -> bytes | None:
    if len(packet) < 24 or packet[:4] != MAGIC:
        return None
    iv = packet[8:24]
    cipher = packet[24:]
    if not cipher or len(cipher) % 16:
        return None
    plain = AES.new(key, AES.MODE_CBC, iv).decrypt(cipher)
    pad = plain[-1]
    if pad < 1 or pad > 16 or plain[-pad:] != bytes([pad]) * pad:
        return None
    jpeg = plain[:-pad]
    if len(jpeg) < 2 or jpeg[0] != 0xFF or jpeg[1] != 0xD8:
        return None
    return jpeg


class PestCounter:
    def __init__(self) -> None:
        if not ONNX_PATH.is_file():
            raise SystemExit(f"Missing model: {ONNX_PATH}")
        print(f"[pest] loading {ONNX_PATH}", flush=True)
        self.model = YOLO(str(ONNX_PATH))
        self.key = aes_key()
        self.last_infer = 0.0
        self.lock = threading.Lock()
        self.frames = 0

    def on_connect(self, client, userdata, flags, reason_code, properties=None):
        rc = int(getattr(reason_code, "value", reason_code))
        print(f"[pest] MQTT connected rc={rc} chip={CHIP_ID}", flush=True)
        client.subscribe(f"tele/{CHIP_ID}_cam/frame", qos=0)
        client.subscribe(f"tele/{CHIP_ID}_cam/status", qos=0)
        client.publish(f"cmnd/{CHIP_ID}_cam/SNAP", "1", qos=0)

    def on_message(self, client, userdata, msg):
        if msg.topic.endswith("_cam/status"):
            print(f"[pest] cam status: {msg.payload[:80]!r}", flush=True)
            return
        if not msg.topic.endswith("_cam/frame"):
            return
        now = time.time()
        if now - self.last_infer < MIN_INTERVAL_S:
            return
        if not self.lock.acquire(blocking=False):
            return
        try:
            self.last_infer = now
            self.frames += 1
            jpeg = decode_sfc1(msg.payload, self.key)
            if jpeg is None:
                print("[pest] skip: bad SFC1/AES frame", flush=True)
                return
            arr = np.frombuffer(jpeg, dtype=np.uint8)
            img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
            if img is None:
                print("[pest] skip: jpeg decode fail", flush=True)
                return
            results = self.model.predict(source=img, conf=CONF, iou=IOU, verbose=False)
            by_class = {k: 0 for k in LABELS}
            sau = 0
            total = 0
            boxes = []
            if results:
                r0 = results[0]
                names = r0.names or {i: LABELS[i] for i in range(len(LABELS))}
                if r0.boxes is not None:
                    for b in r0.boxes:
                        cls_id = int(b.cls.item())
                        conf = float(b.conf.item())
                        label = names.get(
                            cls_id, LABELS[cls_id] if cls_id < len(LABELS) else str(cls_id)
                        )
                        by_class[label] = by_class.get(label, 0) + 1
                        total += 1
                        if label == "sau":
                            sau += 1
                        boxes.append(
                            {"label": label, "label_vi": VI.get(label, label), "conf": round(conf, 3)}
                        )
            payload = {
                "sau": sau,
                "sau_vi": "Sâu bọ",
                "total_objects": total,
                "by_class": by_class,
                "by_class_vi": {VI.get(k, k): v for k, v in by_class.items()},
                "top": boxes[:12],
                "source": "bestsau-onnx-mqtt-cam",
                "model": str(ONNX_PATH.name),
                "chip": CHIP_ID,
                "frame_w": int(img.shape[1]),
                "frame_h": int(img.shape[0]),
                "ts": datetime.now(timezone.utc).isoformat(),
                "infer_frames": self.frames,
            }
            topic = f"tele/{CHIP_ID}_pest/status"
            client.publish(topic, json.dumps(payload, ensure_ascii=False), qos=0)
            print(f"[pest] → {topic} sau={sau} total={total}", flush=True)
        except Exception as e:
            print(f"[pest] infer error: {e}", file=sys.stderr, flush=True)
        finally:
            self.lock.release()

    def run(self) -> None:
        client = mqtt.Client(
            mqtt.CallbackAPIVersion.VERSION2,
            client_id=f"pest-counter-{CHIP_ID}-{int(time.time()) % 100000}",
            transport="websockets",
        )
        client.tls_set(cert_reqs=ssl.CERT_REQUIRED)
        client.ws_set_options(path=MQTT_PATH)
        client.on_connect = self.on_connect
        client.on_message = self.on_message
        print(
            f"[pest] connect wss://{MQTT_HOST}:{MQTT_PORT}{MQTT_PATH} cam={CHIP_ID}",
            flush=True,
        )
        client.connect(MQTT_HOST, MQTT_PORT, keepalive=60)
        client.loop_forever()


if __name__ == "__main__":
    PestCounter().run()
