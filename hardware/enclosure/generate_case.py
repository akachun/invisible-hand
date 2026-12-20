#!/usr/bin/env python3
"""
Parametric watertight STL generator for Invisible Hand ESP32-S3 Super Mini enclosure (v4 - Ruler Verified).

All coordinates measured directly from the user's actual ESP32-S3 Super Mini alongside a mm steel ruler
(calibration: 22.00 px/mm across 0-50 mm span, 9-pin pitch 20.36 mm vs 8 x 2.54 = 20.32 mm):
  - PCB size:          23.00 mm (L, v) x 18.00 mm (W, u) x 1.60 mm (T)  [9 pins/side]
  - USB-C connector:   8.95 mm (W) x 7.95 mm (L) x 3.20 mm (H), overhangs 1.50 mm forward -> flush with 1.6 mm wall
  - BOOT plunger:      u = 4.20 mm (left of center),  v = 8.40 mm from front PCB edge
  - RESET plunger:     u = 13.05 mm (right of center), v = 8.40 mm from front PCB edge
  - WS2812 RGB LED 48: u = 14.20 mm (lower-right),    v = 17.70 mm from front PCB edge
  - Ceramic Antenna:   u = 3.5..9.5 mm (rear-left),   v = 20.9..22.8 mm (clear of metal)

Enclosure dimensions (v4 slim & zero-rattle):
  - Internal cavity:   23.60 mm (L) x 18.60 mm (W) x 6.20 mm (H)  [0.30 mm clearance/side]
  - Outer envelope:    26.80 mm (L) x 21.80 mm (W) x 9.00 mm (H)  [slim thumb-sized dongle!]
  - Support rails:     1.00 mm (H) x 1.50 mm (W) under left/right pin pads (1.0 mm underside air gap)
  - Vertical stack:    1.4 floor + 1.0 rail + 1.6 PCB + 3.2 USB-C + 0.4 top margin + 1.4 roof = 9.00 mm
"""

from __future__ import annotations

import math
import os
import struct
from typing import Callable, List, Sequence, Tuple

Vec3 = Tuple[float, float, float]
Tri = Tuple[Vec3, Vec3, Vec3]

# ---------------------------------------------------------------------------
# Ruler-Verified PCB Specs (all in mm; u=width 0..18, v=length 0..23 from USB-C edge)
# ---------------------------------------------------------------------------
PCB_W = 18.00
PCB_L = 23.00
PCB_T = 1.60

USBC_BODY_W = 8.95
USBC_BODY_L = 7.95
USBC_BODY_H = 3.20
USBC_OVERHANG = 1.50

BOOT_U = 4.20
BOOT_V = 8.40
RST_U = 13.05
RST_V = 8.40
BTN_HEIGHT = 1.50

LED_U = 14.20
LED_V = 17.70

ANT_U0, ANT_U1 = 3.50, 9.50
ANT_V0, ANT_V1 = 20.90, 22.80

# ---------------------------------------------------------------------------
# Parametric Enclosure Dimensions (all in mm)
# ---------------------------------------------------------------------------
WALL = 1.60
FLOOR = 1.40
ROOF = 1.40

CAV_CLR_X = 0.30  # 0.30 mm clearance on each X side
CAV_CLR_Y = 0.30  # 0.30 mm clearance on each Y end

CAV_W = PCB_W + 2 * CAV_CLR_X   # 18.60 mm
CAV_L = PCB_L + 2 * CAV_CLR_Y   # 23.60 mm
RAIL_H = 1.00                   # Underside clearance for B+/B- & inner GPIO pads
RAIL_W = 1.50                   # Supports only outer gold pin edges
CAV_H = 6.20                    # 1.0 rail + 1.6 PCB + 3.2 USB-C + 0.4 top margin

OUT_W = CAV_W + 2 * WALL        # 21.80 mm
OUT_L = CAV_L + 2 * WALL        # 26.80 mm
BASE_H = FLOOR + CAV_H          # 7.60 mm
TOTAL_H = BASE_H + ROOF         # 9.00 mm

# PCB seated origin inside outer box (pushed forward to front wall so USB-C is flush)
PCB_X0 = WALL + CAV_CLR_X       # 1.90 mm
PCB_Y0 = WALL                   # 1.60 mm

# USB-C front cutout (Y = 0 wall, open to top of base shell -> 100% support-free!)
USBC_CUT_W = 11.60
USBC_Z0 = FLOOR + RAIL_H + 0.60  # 3.00 mm (clears PCB bottom & centers on USB-C collar)
USBC_Z1 = BASE_H                 # 7.60 mm (cutout height = 4.60 mm + roof notch = clean plug entry)

# Lid inner friction-fit alignment lip
LIP_TOL = 0.25
LIP_THK = 1.20
LIP_H = 1.80

# Lid BOOT & RST access slots (exact ruler coordinates + generous ±1.1 mm press window)
BTN_SLOT_W = 3.20
BTN_SLOT_L = 4.20
BTN_Y_CTR = PCB_Y0 + BOOT_V      # 10.00 mm from front outer face
BTN_Y0 = BTN_Y_CTR - BTN_SLOT_L / 2.0
BTN_Y1 = BTN_Y_CTR + BTN_SLOT_L / 2.0

BOOT_X_CTR = PCB_X0 + BOOT_U     # 6.10 mm
BOOT_X0 = BOOT_X_CTR - BTN_SLOT_W / 2.0
BOOT_X1 = BOOT_X_CTR + BTN_SLOT_W / 2.0

RST_X_CTR = PCB_X0 + RST_U       # 14.95 mm
RST_X0 = RST_X_CTR - BTN_SLOT_W / 2.0
RST_X1 = RST_X_CTR + BTN_SLOT_W / 2.0

# Lid WS2812 RGB LED (48) viewport
LED_S = 2.60
RGB_LED_X_CTR = PCB_X0 + LED_U   # 16.10 mm
RGB_LED_Y_CTR = PCB_Y0 + LED_V   # 19.30 mm
RGB_LED_X0 = RGB_LED_X_CTR - LED_S / 2.0
RGB_LED_X1 = RGB_LED_X_CTR + LED_S / 2.0
RGB_LED_Y0 = RGB_LED_Y_CTR - LED_S / 2.0
RGB_LED_Y1 = RGB_LED_Y_CTR + LED_S / 2.0

CHAMFER = 0.80


def unique_sorted(vals: Sequence[float], eps: float = 1e-6) -> List[float]:
    s = sorted(vals)
    out: List[float] = []
    for v in s:
        if not out or abs(v - out[-1]) > eps:
            out.append(v)
    return out


def build_grid_mesh(
    xs: Sequence[float],
    ys: Sequence[float],
    zs: Sequence[float],
    is_solid: Callable[[float, float, float], bool],
) -> List[Tri]:
    xs = unique_sorted(xs)
    ys = unique_sorted(ys)
    zs = unique_sorted(zs)
    nx, ny, nz = len(xs) - 1, len(ys) - 1, len(zs) - 1

    occ = [
        [
            [
                is_solid(
                    0.5 * (xs[i] + xs[i + 1]),
                    0.5 * (ys[j] + ys[j + 1]),
                    0.5 * (zs[k] + zs[k + 1]),
                )
                for k in range(nz)
            ]
            for j in range(ny)
        ]
        for i in range(nx)
    ]

    def solid(i: int, j: int, k: int) -> bool:
        if 0 <= i < nx and 0 <= j < ny and 0 <= k < nz:
            return occ[i][j][k]
        return False

    tris: List[Tri] = []

    def add_quad(v0: Vec3, v1: Vec3, v2: Vec3, v3: Vec3) -> None:
        tris.append((v0, v1, v2))
        tris.append((v0, v2, v3))

    for i in range(nx):
        x0, x1 = xs[i], xs[i + 1]
        for j in range(ny):
            y0, y1 = ys[j], ys[j + 1]
            for k in range(nz):
                if not occ[i][j][k]:
                    continue
                z0, z1 = zs[k], zs[k + 1]

                if not solid(i - 1, j, k):
                    add_quad((x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0))
                if not solid(i + 1, j, k):
                    add_quad((x1, y0, z0), (x1, y1, z0), (x1, y1, z1), (x1, y0, z1))
                if not solid(i, j - 1, k):
                    add_quad((x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1))
                if not solid(i, j + 1, k):
                    add_quad((x0, y1, z0), (x0, y1, z1), (x1, y1, z1), (x1, y1, z0))
                if not solid(i, j, k - 1):
                    add_quad((x0, y0, z0), (x0, y1, z0), (x1, y1, z0), (x1, y0, z0))
                if not solid(i, j, k + 1):
                    add_quad((x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1))

    return tris


def apply_outer_chamfer(
    tris: List[Tri],
    x_min: float,
    x_max: float,
    y_min: float,
    y_max: float,
    z_chamfer: float | None,
    chamfer: float,
) -> List[Tri]:
    eps = 1e-5

    def move(v: Vec3) -> Vec3:
        x, y, z = v
        on_x0 = abs(x - x_min) < eps
        on_x1 = abs(x - x_max) < eps
        on_y0 = abs(y - y_min) < eps
        on_y1 = abs(y - y_max) < eps

        nx, ny, nz = x, y, z
        if (on_x0 or on_x1) and (on_y0 or on_y1):
            nx += chamfer * 0.55 if on_x0 else -chamfer * 0.55
            ny += chamfer * 0.55 if on_y0 else -chamfer * 0.55

        if z_chamfer is not None and abs(z - z_chamfer) < eps:
            if on_x0:
                nx = max(nx, x_min + chamfer * 0.45)
            elif on_x1:
                nx = min(nx, x_max - chamfer * 0.45)
            if on_y0:
                ny = max(ny, y_min + chamfer * 0.45)
            elif on_y1:
                ny = min(ny, y_max - chamfer * 0.45)

        return (nx, ny, nz)

    out: List[Tri] = []
    for a, b, c in tris:
        na, nb, nc = move(a), move(b), move(c)
        ux, uy, uz = nb[0] - na[0], nb[1] - na[1], nb[2] - na[2]
        vx, vy, vz = nc[0] - na[0], nc[1] - na[1], nc[2] - na[2]
        cx = uy * vz - uz * vy
        cy = uz * vx - ux * vz
        cz = ux * vy - uy * vx
        if cx * cx + cy * cy + cz * cz > 1e-14:
            out.append((na, nb, nc))
    return out


def generate_base() -> List[Tri]:
    usbc_x0 = (OUT_W - USBC_CUT_W) / 2.0
    usbc_x1 = (OUT_W + USBC_CUT_W) / 2.0

    xs = [
        0.0,
        CHAMFER,
        WALL,
        WALL + RAIL_W,
        usbc_x0,
        usbc_x1,
        OUT_W - WALL - RAIL_W,
        OUT_W - WALL,
        OUT_W - CHAMFER,
        OUT_W,
    ]
    ys = [
        0.0,
        CHAMFER,
        WALL,
        OUT_L - WALL,
        OUT_L - CHAMFER,
        OUT_L,
    ]
    zs = [
        0.0,
        CHAMFER,
        FLOOR,
        FLOOR + RAIL_H,
        USBC_Z0,
        BASE_H,
    ]

    def solid(x: float, y: float, z: float) -> bool:
        if z < FLOOR:
            return True
        in_x_cav = WALL < x < (OUT_W - WALL)
        in_y_cav = WALL < y < (OUT_L - WALL)
        if not (in_x_cav and in_y_cav):
            if y < WALL and usbc_x0 < x < usbc_x1 and z > USBC_Z0:
                return False
            return True
        if z < FLOOR + RAIL_H:
            if x < WALL + RAIL_W or x > OUT_W - WALL - RAIL_W:
                return True
        return False

    raw = build_grid_mesh(xs, ys, zs, solid)
    return apply_outer_chamfer(raw, 0.0, OUT_W, 0.0, OUT_L, 0.0, CHAMFER)


def generate_lid() -> List[Tri]:
    """
    Oriented UPSIDE-DOWN (roof flat on Z=0, alignment lip pointing +Z) for support-free printing.
    Flipping 180 deg around the Y-axis onto the base maps: x_assembled = OUT_W - x_lid, y_assembled = y_lid.
    """
    lip_x0 = WALL + LIP_TOL
    lip_x1 = OUT_W - WALL - LIP_TOL
    lip_y0 = WALL + LIP_TOL
    lip_y1 = OUT_L - WALL - LIP_TOL
    lip_in_x0 = lip_x0 + LIP_THK
    lip_in_x1 = lip_x1 - LIP_THK
    lip_in_y0 = lip_y0 + LIP_THK
    lip_in_y1 = lip_y1 - LIP_THK

    usbc_x0 = (OUT_W - USBC_CUT_W) / 2.0
    usbc_x1 = (OUT_W + USBC_CUT_W) / 2.0

    def mx(x0: float, x1: float) -> Tuple[float, float]:
        return (OUT_W - x1, OUT_W - x0)

    boot_lx0, boot_lx1 = mx(BOOT_X0, BOOT_X1)
    rst_lx0, rst_lx1 = mx(RST_X0, RST_X1)
    rgb_lx0, rgb_lx1 = mx(RGB_LED_X0, RGB_LED_X1)

    xs = [
        0.0,
        CHAMFER,
        lip_x0,
        lip_in_x0,
        usbc_x0 - 0.4,
        usbc_x0,
        boot_lx0,
        boot_lx1,
        rst_lx0,
        rst_lx1,
        rgb_lx0,
        rgb_lx1,
        usbc_x1,
        usbc_x1 + 0.4,
        lip_in_x1,
        lip_x1,
        OUT_W - CHAMFER,
        OUT_W,
    ]
    ys = [
        0.0,
        CHAMFER,
        lip_y0,
        lip_in_y0,
        BTN_Y0,
        BTN_Y1,
        RGB_LED_Y0,
        RGB_LED_Y1,
        lip_in_y1,
        lip_y1,
        OUT_L - CHAMFER,
        OUT_L,
    ]
    zs = [
        0.0,
        CHAMFER,
        ROOF,
        ROOF + LIP_H,
    ]

    def solid(x: float, y: float, z: float) -> bool:
        if z < ROOF:
            if BTN_Y0 < y < BTN_Y1:
                if (boot_lx0 < x < boot_lx1) or (rst_lx0 < x < rst_lx1):
                    return False
            if RGB_LED_Y0 < y < RGB_LED_Y1 and rgb_lx0 < x < rgb_lx1:
                return False
            return True

        in_lip_outer = (lip_x0 < x < lip_x1) and (lip_y0 < y < lip_y1)
        in_lip_inner = (lip_in_x0 < x < lip_in_x1) and (lip_in_y0 < y < lip_in_y1)
        if in_lip_outer and not in_lip_inner:
            if y < lip_in_y0 and (usbc_x0 - 0.4) < x < (usbc_x1 + 0.4):
                return False
            return True
        return False

    raw = build_grid_mesh(xs, ys, zs, solid)
    return apply_outer_chamfer(raw, 0.0, OUT_W, 0.0, OUT_L, 0.0, CHAMFER)


def translate_mesh(tris: List[Tri], dx: float, dy: float, dz: float) -> List[Tri]:
    return [
        (
            (a[0] + dx, a[1] + dy, a[2] + dz),
            (b[0] + dx, b[1] + dy, b[2] + dz),
            (c[0] + dx, c[1] + dy, c[2] + dz),
        )
        for a, b, c in tris
    ]


def validate_watertight(name: str, tris: List[Tri]) -> Tuple[float, Tuple[Vec3, Vec3]]:
    def q(v: Vec3) -> Tuple[int, int, int]:
        return (round(v[0] * 10000), round(v[1] * 10000), round(v[2] * 10000))

    edges: dict[Tuple[Tuple[int, int, int], Tuple[int, int, int]], int] = {}
    vol6 = 0.0
    xs: List[float] = []
    ys: List[float] = []
    zs: List[float] = []

    for a, b, c in tris:
        qa, qb, qc = q(a), q(b), q(c)
        for u, v in ((qa, qb), (qb, qc), (qc, qa)):
            edges[(u, v)] = edges.get((u, v), 0) + 1
        vol6 += (
            a[0] * (b[1] * c[2] - b[2] * c[1])
            + a[1] * (b[2] * c[0] - b[0] * c[2])
            + a[2] * (b[0] * c[1] - b[1] * c[0])
        )
        for p in (a, b, c):
            xs.append(p[0])
            ys.append(p[1])
            zs.append(p[2])

    bad = sum(1 for (u, v), cnt in edges.items() if cnt != 1 or edges.get((v, u), 0) != 1)
    volume_mm3 = vol6 / 6.0
    bbox = ((min(xs), min(ys), min(zs)), (max(xs), max(ys), max(zs)))
    print(
        f"[STL OK] {name}: {len(tris)} tris, bad_edges={bad}, "
        f"vol={volume_mm3:.1f} mm^3 ({volume_mm3/1000.0:.2f} cm^3), "
        f"size={bbox[1][0]-bbox[0][0]:.2f} x {bbox[1][1]-bbox[0][1]:.2f} x {bbox[1][2]-bbox[0][2]:.2f} mm"
    )
    if bad != 0 or volume_mm3 <= 0:
        raise RuntimeError(f"Mesh validation failed for {name}: bad_edges={bad}, vol={volume_mm3}")
    return volume_mm3, bbox


def write_binary_stl(path: str, tris: List[Tri], header_text: str) -> None:
    hdr = header_text.encode("ascii", errors="ignore")[:80].ljust(80, b"\x00")
    with open(path, "wb") as f:
        f.write(hdr)
        f.write(struct.pack("<I", len(tris)))
        for a, b, c in tris:
            ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
            vx, vy, vz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
            nx = uy * vz - uz * vy
            ny = uz * vx - ux * vz
            nz = ux * vy - uy * vx
            mag = math.sqrt(nx * nx + ny * ny + nz * nz)
            if mag > 0:
                nx /= mag
                ny /= mag
                nz /= mag
            f.write(
                struct.pack(
                    "<12fH",
                    nx, ny, nz,
                    a[0], a[1], a[2],
                    b[0], b[1], b[2],
                    c[0], c[1], c[2],
                    0,
                )
            )


def main() -> None:
    out_dir = os.path.dirname(os.path.abspath(__file__))

    base = generate_base()
    lid = generate_lid()
    combined = base + translate_mesh(lid, OUT_W + 4.0, 0.0, 0.0)

    validate_watertight("esp32s3_supermini_base.stl", base)
    validate_watertight("esp32s3_supermini_lid.stl", lid)
    validate_watertight("esp32s3_supermini_set.stl", combined)

    write_binary_stl(
        os.path.join(out_dir, "esp32s3_supermini_base.stl"),
        base,
        "Invisible Hand ESP32-S3 SuperMini Base Shell v4 Ruler-Verified (mm)",
    )
    write_binary_stl(
        os.path.join(out_dir, "esp32s3_supermini_lid.stl"),
        lid,
        "Invisible Hand ESP32-S3 SuperMini Snap-Fit Lid v4 Ruler-Verified (mm)",
    )
    write_binary_stl(
        os.path.join(out_dir, "esp32s3_supermini_set.stl"),
        combined,
        "Invisible Hand ESP32-S3 SuperMini 1-Plate Set v4 Ruler-Verified (mm)",
    )


if __name__ == "__main__":
    main()
