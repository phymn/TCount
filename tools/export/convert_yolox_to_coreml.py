#!/usr/bin/env python3
"""Convert a YOLOX person ONNX detector to Core ML for TCount Version LiDAR.

Run on a Mac with:  pip install coremltools onnx
Then compile the package with Xcode's coremlcompiler and add
PersonDetector.mlmodelc to the TCount app target.
"""
from __future__ import annotations

import argparse
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--onnx",
        default="legacy/web/crowd/models/yolox_tiny_person_w8.onnx",
        help="Path to the person-only YOLOX ONNX file",
    )
    parser.add_argument("--out", default="PersonDetector.mlpackage")
    args = parser.parse_args()

    try:
        import coremltools as ct
    except ImportError as exc:
        raise SystemExit("Install coremltools on a Mac: pip install coremltools") from exc

    onnx_path = Path(args.onnx)
    if not onnx_path.exists():
        raise SystemExit(f"ONNX model not found: {onnx_path}")

    convert = getattr(ct.converters, "onnx", None)
    if convert is None:
        raise SystemExit("This coremltools build has no ONNX converter; export via Torch instead.")

    model = ct.converters.onnx.convert(
        model=str(onnx_path),
        minimum_ios_deployment_target="17",
    )
    try:
        model = ct.models.neural_network.quantization_utils.quantize_weights(model, nbits=16)
    except Exception:
        pass
    model.save(args.out)
    print(f"Wrote {args.out}")
    print("Compile: xcrun coremlcompiler compile", args.out, ".")
    print("Add PersonDetector.mlmodelc to the TCount target in Xcode.")


if __name__ == "__main__":
    main()
