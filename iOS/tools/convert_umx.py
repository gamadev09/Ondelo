#!/usr/bin/env python3
"""Packs the Android app's Open-Unmix vocals model (vocals_umxhq_int8.onnx,
MIT) into vocals_umx.bin for the iOS VocalSeparator, which runs the network
with Accelerate instead of ONNX Runtime.

    python3 iOS/tools/convert_umx.py app/src/main/assets/vocals_umxhq_int8.onnx iOS/Sonora/Models/vocals_umx.bin

Layout: b"UMX1", u32 header length, JSON header, then each tensor's raw
little-endian data (f32 or i8) at the offset the header gives. Int8 tensors
carry their per-direction (or single) scale and zero point in the header.
"""
import json, struct, sys

def varint(b, i):
    r = s = 0
    while True:
        c = b[i]; i += 1; r |= (c & 0x7f) << s; s += 7
        if c < 0x80: return r, i

def fields(b):
    i, out = 0, []
    while i < len(b):
        k, i = varint(b, i); f, t = k >> 3, k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 1: v = b[i:i + 8]; i += 8
        elif t == 5: v = b[i:i + 4]; i += 4
        elif t == 2: l, i = varint(b, i); v = b[i:i + l]; i += l
        else: raise ValueError(t)
        out.append((f, t, v))
    return out

def packed(fs, n, signed=False):
    vals = []
    for f, t, v in fs:
        if f != n: continue
        if t == 0: vals.append(v)
        elif t == 2:
            j = 0
            while j < len(v): d, j = varint(v, j); vals.append(d)
    if signed: vals = [x - (1 << 64) if x >= 1 << 63 else x for x in vals]
    return vals

def tensor(b):
    fs = fields(b)
    t = {"dims": packed(fs, 1), "dtype": packed(fs, 2)[0]}
    t["name"] = next((v.decode() for f, _, v in fs if f == 8), "")
    raw = next((v for f, _, v in fs if f == 9), b"")
    floats = b"".join(v for f, ty, v in fs if f == 4)
    if t["dtype"] == 1:      # float
        data = raw or floats
        t["values"] = list(struct.unpack("<%df" % (len(data) // 4), data))
    elif t["dtype"] == 3:    # int8
        t["values"] = list(struct.unpack("<%db" % len(raw), raw)) if raw else \
            [((x + 128) % 256) - 128 for x in packed(fs, 5, signed=True)]
    elif t["dtype"] == 7:    # int64
        t["values"] = list(struct.unpack("<%dq" % (len(raw) // 8), raw)) if raw else packed(fs, 7, signed=True)
    return t

def main(src, dst):
    model = fields(open(src, "rb").read())
    graph = fields(next(v for f, _, v in model if f == 7))
    inits = {t["name"]: t for t in (tensor(v) for f, _, v in graph if f == 5)}
    # The LSTM's starting state must be zero for the port to ignore it.
    for f, _, v in graph:
        if f != 1: continue
        node = fields(v)
        if next(x for g, _, x in node if g == 4) == b"Constant":
            value = tensor(next(x for g, _, x in fields(next(x for g, _, x in node if g == 5)) if g == 5))
            if value["dims"] == [2, 1, 256]: assert not any(value["values"]), "non-zero LSTM state"

    header, blobs, offset = {}, [], 0
    def add(name, key):
        nonlocal offset
        t = inits[name]
        entry = {"dims": t["dims"]}
        if t["dtype"] == 3:
            data = struct.pack("<%db" % len(t["values"]), *t["values"])
            entry["type"] = "i8"
            entry["scale"] = inits[name.replace("_quantized", "_scale")]["values"]
            entry["zero"] = inits[name.replace("_quantized", "_zero_point")]["values"]
        else:
            data = struct.pack("<%df" % len(t["values"]), *t["values"])
            entry["type"] = "f32"
        pad = (-offset) % 16
        blobs.append(b"\0" * pad); offset += pad
        entry["offset"] = offset
        blobs.append(data); offset += len(data)
        header[key] = entry

    for name in ["input_mean", "input_scale", "output_scale", "output_mean"]: add(name, name)
    for layer in (1, 2, 3):
        for part in ("weight", "bias", "running_mean", "running_var"):
            add(f"bn{layer}.{part}", f"bn{layer}.{part}")
    add("onnx::MatMul_571_quantized", "fc1")
    add("onnx::MatMul_716_quantized", "fc2")
    add("onnx::MatMul_717_quantized", "fc3")
    for layer, (w, r, b) in enumerate([(613, 614, 612), (660, 661, 659), (707, 708, 706)]):
        add(f"onnx::LSTM_{w}_quantized", f"lstm{layer}.W")
        add(f"onnx::LSTM_{r}_quantized", f"lstm{layer}.R")
        add(f"onnx::LSTM_{b}", f"lstm{layer}.B")
    head = json.dumps(header, separators=(",", ":")).encode()
    with open(dst, "wb") as out:
        out.write(b"UMX1" + struct.pack("<I", len(head)) + head)
        out.write(b"".join(blobs))
    for k, v in header.items():
        print(k, v["dims"], v["type"], v.get("zero", ""))

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
