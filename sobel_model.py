#!/usr/bin/env python3
"""Golden model for KernelTest_tb at a given precision (MSB-aligned window).

Replicates the RTL semantics exactly: w-bit window arithmetic on the top w
bits of each 16-bit word, NEWS neighbour wiring per Array_main.sv, the
MSBTST/XOR/SUB magnitude idiom, and SRA with shamt = rs2 field (3).
Usage: sobel_model.py <width> <input.hex> <expected_output.hex>
"""
import sys, random

W = int(sys.argv[1])
OFF = 16 - W
MASK = (1 << W) - 1
N = 32

def load_hex(path):
    return [int(l, 16) for l in open(path) if l.strip()]

img = load_hex(sys.argv[2])
A = [[img[r*N+c] >> OFF for c in range(N)] for r in range(N)]  # LOAD: window = word >> off

# Neighbour wiring per Array_main.sv: north[r][c]=src[r+1][c], south=src[r-1][c],
# east[r][c]=src[r][c-1], west[r][c]=src[r][c+1]; borders read 0.
def nb(src, dr, dc):
    out = [[0]*N for _ in range(N)]
    for r in range(N):
        for c in range(N):
            rr, cc = r+dr, c+dc
            out[r][c] = src[rr][cc] if 0 <= rr < N and 0 <= cc < N else 0
    return out

def addm(x, y): return [[(x[r][c]+y[r][c]) & MASK for c in range(N)] for r in range(N)]
def subm(x, y): return [[(x[r][c]-y[r][c]) & MASK for c in range(N)] for r in range(N)]
def mag(x):
    out = [[0]*N for _ in range(N)]
    for r in range(N):
        for c in range(N):
            m = MASK if (x[r][c] >> (W-1)) & 1 else 0
            out[r][c] = ((x[r][c] ^ m) - m) & MASK
    return out
def sra(x, sh):
    out = [[0]*N for _ in range(N)]
    for r in range(N):
        for c in range(N):
            v = x[r][c]
            if v >> (W-1):  # negative
                v -= 1 << W
            out[r][c] = (v >> sh) & MASK
    return out

# NOTE: the KernelTest handshake (@(posedge Control_ready) with instr_valid
# held high) makes every instruction execute exactly twice; only the in-place
# add_south/add_west are non-idempotent, so apply those twice.
# Gx
B = addm(A, nb(A, 1, 0))                       # add_north
B = addm(B, nb(B, -1, 0)); B = addm(B, nb(B, -1, 0))   # add_south x2
Gx = subm(nb(B, 0, -1), nb(B, 0, 1))           # east - west
# Gy
B = addm(A, nb(A, 0, -1))                      # add_east
B = addm(B, nb(B, 0, 1)); B = addm(B, nb(B, 0, 1))     # add_west x2
Gy = subm(nb(B, 1, 0), nb(B, -1, 0))           # north - south

# add(6,5,6) is in-place (rd==rs2): doubled -> r6 = 2*|Gx| + |Gy|;
# sra(6,6,3) is in-place (rd==rs1): doubled -> total arithmetic shift 6
R = addm(mag(Gx), mag(Gy)); R = addm(mag(Gx), R)
R = sra(R, 3); R = sra(R, 3)

with open(sys.argv[3], "w") as f:
    for r in range(N):
        for c in range(N):
            f.write(f"{(R[r][c] << OFF) & 0xFFFF:04x}\n")   # STORE: word = window << off
