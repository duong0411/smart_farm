FROM python:3.12-slim-bookworm

WORKDIR /app

RUN apt-get update \
    && apt-get install -y --no-install-recommends libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .

# CPU-only torch — avoid multi-GB CUDA wheels for MQTT YOLO counter
RUN pip install --no-cache-dir \
      --index-url https://download.pytorch.org/whl/cpu \
      torch \
    && pip install --no-cache-dir -r requirements.txt

COPY pest_counter.py .

ENV PEST_ONNX=/models/bestsau.onnx \
    CHIP_ID=123 \
    CAM_CHIP_ID=123 \
    MQTT_HOST=mqtt.duynguyen.io.vn \
    MQTT_PORT=443 \
    MQTT_PATH=/mqtt \
    PEST_CONF=0.25 \
    PEST_IOU=0.45 \
    PEST_INTERVAL_S=2.0 \
    PYTHONUNBUFFERED=1 \
    TORCH_HOME=/tmp/torch

# Mount host bestsau.onnx at /models/bestsau.onnx (file is gitignored)
VOLUME ["/models"]

CMD ["python", "pest_counter.py"]
