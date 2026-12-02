#!/usr/bin/env python3
"""Generate RNE expected results for the FPU testbench.

Each output line is: op rm a b result flags check_flags
check_flags is 0 for random numeric results (flags not compared).
Directed lines set check_flags to 1.
"""
import math
import random
import struct
import sys

ADD, SUB, MUL = 0, 1, 2
EQ, LT, LE = 3, 4, 5
MVXW, MVWX = 6, 7
WS, WUS, SW, SWU = 8, 9, 10, 11
RNE = 0

def f32(u):
    return struct.unpack(">f", struct.pack(">I", u & 0xFFFFFFFF))[0]

def b32(f):
    if math.isinf(f):
        return 0x7F800000 if f > 0 else 0xFF800000
    if math.isnan(f):
        return 0x7FC00000
    try:
        return struct.unpack(">I", struct.pack(">f", f))[0]
    except OverflowError:
        return 0x7F800000 if f > 0 else 0xFF800000

OUT = []

def line(op, rm, a, b, result, flags, check):
    OUT.append(f"{op:x} {rm:x} {a:08x} {b:08x} {result:08x} {flags:02x} {check:x}")

def add_bits(a, b, sub=False):
    fb = f32(b)
    if sub:
        fb = -fb
    return b32(f32(a) + fb)

def mul_bits(a, b):
    return b32(f32(a) * f32(b))

def rne_int(x):
    if math.isnan(x) or math.isinf(x):
        return None
    ax = abs(x)
    fl = math.floor(ax)
    diff = ax - fl
    if diff > 0.5:
        n = fl + 1
    elif diff < 0.5:
        n = fl
    else:
        n = fl if (int(fl) % 2 == 0) else fl + 1
    return int(-n if x < 0 else n)

def cvt_w(a, unsigned=False):
    x = f32(a)
    if math.isnan(x):
        return (0xFFFFFFFF if unsigned else 0x7FFFFFFF), 0x10
    if math.isinf(x):
        if x > 0:
            return (0xFFFFFFFF if unsigned else 0x7FFFFFFF), 0x10
        return (0x00000000 if unsigned else 0x80000000), 0x10
    n = rne_int(x)
    if unsigned:
        if n < 0 or n > 0xFFFFFFFF:
            return (0 if n < 0 else 0xFFFFFFFF), 0x10
        flags = 0 if float(n) == x else 0x01
        return n & 0xFFFFFFFF, flags
    if n < -0x80000000 or n > 0x7FFFFFFF:
        return (0x80000000 if n < 0 else 0x7FFFFFFF), 0x10
    flags = 0 if float(n) == x else 0x01
    return n & 0xFFFFFFFF, flags

def cvt_s(a, unsigned=False):
    if unsigned:
        mag = a & 0xFFFFFFFF
        return b32(float(mag)), 0
    if a == 0x80000000:
        return 0xCF000000, 0
    v = a if a < 0x80000000 else a - 0x100000000
    return b32(float(v)), 0

def main():
    rng = random.Random(1)
    # Directed numeric values, RNE, result checked, flags checked when we know them.
    vals = [
        0x00000000, 0x80000000,  # +0 -0
        0x3F800000, 0xBF800000,  # 1 -1
        0x40000000, 0xC0000000,  # 2 -2
        0x3FC00000, 0xBFC00000,  # 1.5 -1.5
        0x40200000,              # 2.5
        0x3F000000, 0xBF000000,  # 0.5 -0.5
        0x7F800000, 0xFF800000,  # +inf -inf
        0x7FC00000, 0x7F800001,  # qNaN sNaN
        0x7F7FFFFF, 0x00800000,  # max finite, min normal
        0x00000001, 0x007FFFFF,  # min subnormal, max subnormal
        0x4F000000,              # 2^31
        0xCF000000,              # -2^31
        0x5F000000,              # huge ~ 2^63
    ]
    for a in vals:
        for b in vals:
            if ((a >> 23) & 0xFF) == 0xFF or ((b >> 23) & 0xFF) == 0xFF:
                continue  # specials are directed below; Python NaN payloads vary
            line(ADD, RNE, a, b, add_bits(a, b), 0, 0)
            line(SUB, RNE, a, b, add_bits(a, b, sub=True), 0, 0)
            line(MUL, RNE, a, b, mul_bits(a, b), 0, 0)

    for i in range(200):
        a = rng.randrange(0, 0x100000000)
        b = rng.randrange(0, 0x100000000)
        # Skip NaN/Inf so struct round-trips stay quiet.
        if ((a >> 23) & 0xFF) == 0xFF or ((b >> 23) & 0xFF) == 0xFF:
            continue
        line(ADD, RNE, a, b, add_bits(a, b), 0, 0)
        line(MUL, RNE, a, b, mul_bits(a, b), 0, 0)

    # Directed specials with known flags. NV=0x10 NX=0x01 OF=0x04 UF=0x02
    qnan, snan = 0x7FC00000, 0x7F800001
    inf, ninf = 0x7F800000, 0xFF800000
    one, none = 0x3F800000, 0xBF800000
    zero, mzero = 0x00000000, 0x80000000
    line(ADD, RNE, inf, ninf, qnan, 0x10, 1)
    line(SUB, RNE, inf, inf, qnan, 0x10, 1)
    line(MUL, RNE, inf, zero, qnan, 0x10, 1)
    line(MUL, RNE, zero, inf, qnan, 0x10, 1)
    line(ADD, RNE, qnan, one, qnan, 0x00, 1)
    line(ADD, RNE, snan, one, qnan, 0x10, 1)
    line(MUL, RNE, snan, one, qnan, 0x10, 1)
    line(ADD, RNE, zero, mzero, zero, 0x00, 1)
    line(ADD, RNE, mzero, mzero, mzero, 0x00, 1)
    line(SUB, RNE, one, one, zero, 0x00, 1)
    line(ADD, RNE, inf, one, inf, 0x00, 1)
    line(MUL, RNE, inf, none, ninf, 0x00, 1)
    line(MUL, RNE, mzero, one, mzero, 0x00, 1)

    # Compares
    line(EQ, RNE, one, one, 1, 0x00, 1)
    line(EQ, RNE, zero, mzero, 1, 0x00, 1)
    line(EQ, RNE, one, none, 0, 0x00, 1)
    line(EQ, RNE, qnan, one, 0, 0x00, 1)
    line(EQ, RNE, snan, one, 0, 0x10, 1)
    line(LT, RNE, none, one, 1, 0x00, 1)
    line(LT, RNE, zero, mzero, 0, 0x00, 1)
    line(LT, RNE, qnan, one, 0, 0x10, 1)
    line(LE, RNE, one, one, 1, 0x00, 1)
    line(LE, RNE, snan, snan, 0, 0x10, 1)

    # Moves copy bits
    line(MVXW, RNE, snan, 0, snan, 0x00, 1)
    line(MVWX, RNE, 0x80000000, 0, 0x80000000, 0x00, 1)

    # Conversions, RNE
    for a in (one, 0x3FC00000, 0x3F000000, 0x40200000, none, 0xBFC00000,
              0xBF000000, zero, mzero, inf, ninf, qnan, snan,
              0x4F000000, 0xCF000000, 0x4EFFFFFF, 0x00000001):
        y, f = cvt_w(a, unsigned=False)
        line(WS, RNE, a, 0, y, f, 1)
        y, f = cvt_w(a, unsigned=True)
        line(WUS, RNE, a, 0, y, f, 1)

    for a in (0, 1, 2, 3, 0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFFFFFF, 16777217):
        y, f = cvt_s(a, unsigned=False)
        # flags for inexact int->float are not predicted here; check result only
        line(SW, RNE, a, 0, y, 0, 0)
        y, f = cvt_s(a, unsigned=True)
        line(SWU, RNE, a, 0, y, 0, 0)

    # Rounding modes other than RNE. Results are exact bit patterns.
    one5, n15 = 0x3FC00000, 0xBFC00000
    half, nhalf = 0x3F000000, 0xBF000000
    two5 = 0x40200000
    # float -> signed int
    for rm, y15, yn15, yhalf, ynhalf, y25 in (
        (0, 2, 0xFFFFFFFE, 0, 0, 2),          # RNE
        (1, 1, 0xFFFFFFFF, 0, 0, 2),          # RTZ
        (2, 1, 0xFFFFFFFE, 0, 0xFFFFFFFF, 2), # RDN
        (3, 2, 0xFFFFFFFF, 1, 0, 3),          # RUP
        (4, 2, 0xFFFFFFFE, 1, 0xFFFFFFFF, 3), # RMM
    ):
        line(WS, rm, one5, 0, y15, 0x01, 1)
        line(WS, rm, n15, 0, yn15, 0x01, 1)
        line(WS, rm, half, 0, yhalf, 0x01, 1)
        line(WS, rm, nhalf, 0, ynhalf, 0x01, 1)
        line(WS, rm, two5, 0, y25, 0x01, 1)
    # 1.0 + 2^-24 is a tie at the ulp of 1.0
    tiny = 0x33800000
    line(ADD, 0, one, tiny, one, 0x01, 1)          # RNE stays at even 1.0
    line(ADD, 1, one, tiny, one, 0x01, 1)          # RTZ
    line(ADD, 2, one, tiny, one, 0x01, 1)          # RDN
    line(ADD, 3, one, tiny, 0x3F800001, 0x01, 1)   # RUP
    line(ADD, 4, one, tiny, 0x3F800001, 0x01, 1)   # RMM
    # overflow of max finite * 2
    mx = 0x7F7FFFFF
    two = 0x40000000
    line(MUL, 0, mx, two, 0x7F800000, 0x05, 1)
    line(MUL, 1, mx, two, mx, 0x05, 1)
    line(MUL, 2, mx, two, mx, 0x05, 1)
    line(MUL, 3, mx, two, 0x7F800000, 0x05, 1)
    line(MUL, 4, mx, two, 0x7F800000, 0x05, 1)
    nmx = 0xFF7FFFFF
    line(MUL, 0, nmx, two, 0xFF800000, 0x05, 1)
    line(MUL, 1, nmx, two, nmx, 0x05, 1)
    line(MUL, 2, nmx, two, 0xFF800000, 0x05, 1)
    line(MUL, 3, nmx, two, nmx, 0x05, 1)
    # exact cancellation sign
    line(SUB, 2, one, one, 0x80000000, 0x00, 1)    # RDN: 1-1 = -0
    line(ADD, 2, zero, mzero, 0x80000000, 0x00, 1)
    # half-ulp subnormal: min_sub * 0.5
    line(MUL, 0, 0x00000001, half, 0x00000000, 0x03, 1)
    line(MUL, 3, 0x00000001, half, 0x00000001, 0x03, 1)
    line(MUL, 2, 0x80000001, half, 0x80000001, 0x03, 1) # neg tiny, RDN away from zero

if __name__ == "__main__":
    main()
    with open("fp_vectors.txt", "w", newline="\n") as f:
        f.write("\n".join(OUT) + "\n")
    print(f"wrote {len(OUT)} vectors", file=sys.stderr)
