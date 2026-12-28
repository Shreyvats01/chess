"""Dynamic int8 quantisation of a Maia-3 fp32 export (weights int8 per
channel, activations quantised at run time), for the plan's int8 gate.

    python -I ml/quantize_maia3.py maia3-23m.fp32.onnx maia3-23m.int8.onnx per-channel
    cargo run --release -p coach_tools -- compare-mind maia3-23m.fp32.onnx maia3-23m.int8.onnx \
        --tier maia3-23m --min-top1 0.99 --max-kl 0.02

Offline only; the app does not use int8 (see docs/coach-architecture.md)."""
import sys
from collections import Counter

import onnx
from onnxruntime.quantization import QuantType, quantize_dynamic

src, dst = sys.argv[1], sys.argv[2]
per_channel = len(sys.argv) > 3 and sys.argv[3] == "per-channel"
m = onnx.load(src)
print("ops in", src, Counter(n.op_type for n in m.graph.node).most_common(12))
quantize_dynamic(src, dst, weight_type=QuantType.QInt8, per_channel=per_channel, op_types_to_quantize=["MatMul", "Gemm"])
q = onnx.load(dst)
print("ops out", Counter(n.op_type for n in q.graph.node).most_common(14))
