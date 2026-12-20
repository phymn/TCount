#!/usr/bin/env python3
"""Export a YOLO small detector to Core ML FP16 with NMS for TCount Version LiDAR.

Prefers the newest small (`s`) weights that convert cleanly and stay under 45 MB.
Requires: pip install ultralytics coremltools
Use a PyTorch version that coremltools has tested (2.7.x at the time of writing).
"""
from __future__ import annotations

import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "TCount/Resources/PersonDetector.mlpackage"
CANDIDATES = ["yolo26s.pt", "yolo12s.pt", "yolo11s.pt"]


def package_size_mb(path: Path) -> float:
    total = sum(p.stat().st_size for p in path.rglob("*") if p.is_file())
    return total / (1024 * 1024)


def main() -> None:
    try:
        from ultralytics import YOLO
    except ImportError as exc:
        raise SystemExit("Install ultralytics and coremltools first.") from exc

    last_error: Exception | None = None
    for name in CANDIDATES:
        try:
            model = YOLO(name)
            exported = Path(
                model.export(format="coreml", nms=True, half=True, imgsz=640)
            )
            size = package_size_mb(exported)
            print(f"{name}: {size:.2f} MB")
            if size > 45:
                print(f"{name} exceeds 45 MB; trying the next candidate")
                continue
            if OUT.exists():
                shutil.rmtree(OUT)
            shutil.copytree(exported, OUT)
            print(f"Wrote {OUT} from {name}")
            return
        except Exception as exc:  # noqa: BLE001
            last_error = exc
            print(f"{name} failed: {exc}")
    raise SystemExit(f"Core ML export failed: {last_error}")


if __name__ == "__main__":
    main()
