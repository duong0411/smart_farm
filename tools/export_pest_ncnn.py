#!/usr/bin/env python3
"""
Convert bestsau.onnx (Ultralytics YOLOv8 detect) → ncnn for Smart Farm mobile.

Source ONNX (this machine):
  D:\\duongpv\\smart_farm\\bestsau.onnx
  Meta: trained on /content/nhandiensau-1/data.yaml
  Classes: cam_bien_nhiet_do, cay, hoa, ong_voi, sau

Outputs:
  mobile/assets/models/pest.param
  mobile/assets/models/pest.bin
  mobile/assets/models/pest_labels.json
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ONNX = ROOT / "bestsau.onnx"
OUT_DIR = ROOT / "mobile" / "assets" / "models"
WORK = ROOT / "tools" / "_pest_export"
NCNN_TAG = "20250916"

LABELS = [
    "cam_bien_nhiet_do",
    "cay",
    "hoa",
    "ong_voi",
    "sau",
]
VI = {
    "cam_bien_nhiet_do": "Cảm biến nhiệt độ",
    "cay": "Cây",
    "hoa": "Hoa",
    "ong_voi": "Ống vòi",
    "sau": "Sâu bọ",
}


def ensure_onnx2ncnn() -> Path:
    # Prefer local face_alot tools if present
    candidates = [
        Path(r"D:\duongpv\face_alot\tools\ncnn_bin\onnx2ncnn.exe"),
        Path(r"D:\duongpv\face_alot\tools\ncnn_extract\ncnn-20250916-windows-vs2022-shared\x64\bin\onnx2ncnn.exe"),
        WORK / "ncnn_tools" / "onnx2ncnn.exe",
    ]
    for c in candidates:
        if c.exists():
            return c

    tools_dir = WORK / "ncnn_tools"
    exe = tools_dir / "onnx2ncnn.exe"
    url = (
        f"https://github.com/Tencent/ncnn/releases/download/{NCNN_TAG}/"
        f"ncnn-{NCNN_TAG}-windows-vs2022.zip"
    )
    zip_path = WORK / "ncnn-win.zip"
    WORK.mkdir(parents=True, exist_ok=True)
    if not zip_path.exists():
        print("Downloading ncnn windows tools…")
        urllib.request.urlretrieve(url, zip_path)
    tools_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path, "r") as zf:
        members = [m for m in zf.namelist() if m.endswith("onnx2ncnn.exe")]
        if not members:
            raise RuntimeError("onnx2ncnn.exe missing in zip")
        member = members[0]
        base = member.rsplit("/", 1)[0]
        for m in zf.namelist():
            if m == base or not m.startswith(base):
                continue
            name = m.rsplit("/", 1)[-1]
            if name and name.lower().endswith((".dll", ".exe")):
                (tools_dir / name).write_bytes(zf.read(m))
    if not exe.exists():
        raise RuntimeError("failed to extract onnx2ncnn.exe")
    return exe


def main() -> int:
    if not ONNX.exists():
        print("Missing ONNX:", ONNX)
        return 1
    print("=== bestsau.onnx → ncnn ===")
    print("ONNX:", ONNX, ONNX.stat().st_size)

    WORK.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    param = WORK / "pest.param"
    bin_path = WORK / "pest.bin"
    exe = ensure_onnx2ncnn()
    cmd = [str(exe), str(ONNX), str(param), str(bin_path)]
    print("Running:", " ".join(cmd))
    subprocess.check_call(cmd, cwd=str(exe.parent))

    shutil.copy2(param, OUT_DIR / "pest.param")
    shutil.copy2(bin_path, OUT_DIR / "pest.bin")

    labels = {
        "source_onnx": str(ONNX),
        "source_dataset": "/content/nhandiensau-1/data.yaml",
        "ultralytics": "8.4.216",
        "task": "detect",
        "input": 640,
        "mean": [0, 0, 0],
        "std": [255, 255, 255],
        "output": "output0 [1, 9, 8400] = cx,cy,w,h + 5 class scores",
        "labels": LABELS,
        "vi": VI,
        "conf_default": 0.25,
        "nms_iou": 0.45,
    }
    (OUT_DIR / "pest_labels.json").write_text(
        json.dumps(labels, indent=2, ensure_ascii=False), encoding="utf-8"
    )
    print("OK →", OUT_DIR)
    print("param", (OUT_DIR / "pest.param").stat().st_size)
    print("bin", (OUT_DIR / "pest.bin").stat().st_size)
    return 0


if __name__ == "__main__":
    sys.exit(main())
