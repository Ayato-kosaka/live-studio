#!/usr/bin/env python3
"""端末の無い場所で、アプリと同じ検出モデルを動かす。標準入出力で、1回ずつ float32 を受けて返す。

試験の「FaceLab」が使う。要る部品: ai-edge-litert（Apache-2.0）・numpy。
使い方: python3 net_server.py <face_detector.tflite> <face_landmarks_detector.tflite>
"""
import sys

import numpy as np
from ai_edge_litert.interpreter import Interpreter

detector, mesh = (Interpreter(p, num_threads=2) for p in sys.argv[1:3])
for net in (detector, mesh):
    net.allocate_tensors()


def run(net, shape, order):
    n = int(np.prod(shape)) * 4
    data = sys.stdin.buffer.read(n)
    net.set_tensor(net.get_input_details()[0]["index"], np.frombuffer(data, "<f4").reshape(shape))
    net.invoke()
    out = net.get_output_details()
    for i in order:
        sys.stdout.buffer.write(net.get_tensor(out[i]["index"]).astype("<f4").tobytes())
    sys.stdout.buffer.flush()


while True:
    kind = sys.stdin.buffer.read(1)
    if not kind:
        break
    if kind == b"d":
        run(detector, (1, 128, 128, 3), (0, 1))
    else:
        run(mesh, (1, 256, 256, 3), (0, 1))
