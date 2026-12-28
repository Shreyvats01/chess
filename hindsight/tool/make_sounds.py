#!/usr/bin/env python3
"""Synthesises Hindsight's original sound effects into assets/sounds/.

Pure-Python (wave + math), so the sounds are reproducible and carry no
third-party licence.
"""
import math
import os
import random
import struct
import wave

RATE = 44100
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "assets", "sounds")


def write(name, samples):
    os.makedirs(OUT, exist_ok=True)
    with wave.open(os.path.join(OUT, name + ".wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        peak = max(1e-9, max(abs(s) for s in samples))
        w.writeframes(b"".join(struct.pack("<h", int(32000 * s / peak * 0.9)) for s in samples))


def knock(duration, freq, decay, noise=0.6, seed=1):
    rnd = random.Random(seed)
    n = int(RATE * duration)
    out = []
    lp = 0.0
    for i in range(n):
        t = i / RATE
        env = math.exp(-t * decay)
        tone = math.sin(2 * math.pi * freq * t) + 0.4 * math.sin(2 * math.pi * freq * 2.7 * t)
        lp += 0.25 * (rnd.uniform(-1, 1) - lp)
        out.append(env * (tone * (1 - noise) + lp * noise * 3))
    return out


def chime(notes, length=0.16):
    out = []
    for f in notes:
        n = int(RATE * length)
        for i in range(n):
            t = i / RATE
            env = min(1.0, t * 200) * math.exp(-t * 9)
            out.append(env * (math.sin(2 * math.pi * f * t) + 0.25 * math.sin(2 * math.pi * 2 * f * t)))
    return out


if __name__ == "__main__":
    write("move", knock(0.09, 620, 60, seed=3))
    write("capture", knock(0.07, 480, 55, seed=5) + knock(0.09, 760, 50, seed=8))
    # Each solve in a row sounds a step higher, up to the fifth.
    for i, (a, b) in enumerate([(659.3, 880.0), (740.0, 987.8), (784.0, 1046.5), (880.0, 1174.7), (987.8, 1318.5)]):
        write("correct" if i == 0 else f"correct_{i + 1}", chime([a, b]))
    write("wrong", chime([392.0, 311.1], length=0.14))
    write("done", chime([523.3, 784.0], length=0.2))
    write("open", knock(0.05, 900, 90, noise=0.9, seed=11) + chime([587.3, 880.0], length=0.14))
    write("badge", chime([523.3, 659.3, 784.0, 1046.5], length=0.18))
    print("wrote", sorted(os.listdir(OUT)))
