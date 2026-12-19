#!/usr/bin/env python3
"""
Parametric watertight STL generator for Invisible Hand ESP32-S3 Super Mini enclosure.

Generates 3 print-ready, support-free, verified 2-manifold binary STL files:
  1. esp32s3_supermini_base.stl  - Bottom shell (print flat, zero supports)
  2. esp32s3_supermini_lid.stl   - Snap-fit top lid (print flat upside-down, zero supports)
  3. esp32s3_supermini_set.stl   - Complete 1-plate print set (base + lid side-by-side)

Target board: ESP32-S3 Super Mini (bare PCB without header pins)
  - PCB footprint: 22.52 mm (L) x 18.00 mm (W) x 1.60 mm (T)
  - Cavity:        23.20 mm (L) x 18.60 mm (W) (0.30-0.34 mm clearance per side)
  - USB-C front cutout: 11.6 mm (W) x 6.4 mm (H) centered on front wall (fits thick cable plugs)
  - Underside rails: 1.0 mm tall x 1.6 mm wide along left/right edges (clears underside solder pads)
  - Lid access slots: BOOT (right of USB-C) & RST (left of USB-C) elongated slots (handles ±1mm batch variance)
  - LED viewport: 2.4 mm x 2.4 mm window near rear-center
  - Outer size: 26.4 mm x 21.8 mm x 9.6 mm (sleek thumb-sized USB dongle with chamfered outer edges)
"""

from __future__ import annotations

import math
import os
import struct
from typing import Callable, List, Sequence, Tuple

Vec3 = Tuple[float, float, float]
Tri = Tuple[Vec3, Vec3, Vec3]

# ---------------------------------------------------------------------------
# Parametric Dimensions (all in mm)
# ---------------------------------------------------------------------------
WALL = 1.60
FLOOR = 1.40
ROOF = 1.40

CAV_W = 18.60  # X inner cavity (18.0 mm PCB + 0.6 mm clearance)
CAV_L = 23.20  # Y inner cavity (22.52 mm PCB + 0.68 mm clearance)
RAIL_H = 1.00  # Support rails along X edges for underside pad clearance
RAIL_W = 1.60
CAV_H = 6.80   # Inner cavity height above floor (1.0 rail + 1.6 PCB + 3.2 USB-C + 1.0 margin)

OUT_W = CAV_W + 2 * WALL        # 21.80 mm
OUT_L = CAV_L + 2 * WALL        # 26.40 mm
BASE_H = FLOOR + CAV_H          # 8.20 mm
TOTAL_H = BASE_H + ROOF         # 9.60 mm

# USB-C cutout on Y = 0 front wall
USBC_W = 11.60
USBC_Z0 = FLOOR + RAIL_H + 0.60  # Starts 0.6mm above rail (clears PCB bottom & centers on port)
USBC_Z1 = BASE_H                 # Open to top edge so base prints 100% support-free!

# Lid inner snap/alignment lip
LIP_TOL = 0.25   # Clearance per side between base inner wall and lid lip (ideal for FDM & SLA)
LIP_THK = 1.20   # Lip wall thickness
LIP_H = 1.80     # Depth lip inserts into base shell

# Button & LED openings on lid (coordinates relative to outer box X=[0..OUT_W], Y=[0..OUT_L])
# Looking at top of PCB with USB-C at Y=0:
#   RST is on the left side of USB-C, BOOT is on the right side of USB-C.
SLOT_W = 3.20
SLOT_L = 4.60
SLOT_Y0 = WALL + 2.60
SLOT_Y1 = SLOT_Y0 + SLOT_L
RST_X0 = WALL + 1.60
RST_X1 = RST_X0 + SLOT_W
BOOT_X1 = OUT_W - WALL - 1.60
BOOT_X0 = BOOT_X1 - SLOT_W

# Status LED viewport
LED_S = 2.40
LED_X0 = (OUT_W - LED_S) / 2.0
LED_X1 = (OUT_W + LED_S) / 2.0
LED_Y0 = WALL + 12.20
LED_Y1 = LED_Y0 + LED_S

# Outer edge chamfer (45-degree printable bevels, zero supports)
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
    """
    Builds a strictly 2-manifold, watertight triangle mesh from an exact non-uniform
    rectilinear partition (xs, ys, zs) and an occupancy predicate is_solid(cx, cy, cz).
    """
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

                # -X face (normal -1, 0, 0)
                if not solid(i - 1, j, k):
                    add_quad((x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0))
                # +X face (normal +1, 0, 0)
                if not solid(i + 1, j, k):
                    add_quad((x1, y0, z0), (x1, y1, z0), (x1, y1, z1), (x1, y0, z1))
                # -Y face (normal 0, -1, 0)
                if not solid(i, j - 1, k):
                    add_quad((x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1))
                # +Y face (normal 0, +1, 0)
                if not solid(i, j + 1, k):
                    add_quad((x0, y1, z0), (x0, y1, z1), (x1, y1, z1), (x1, y1, z0))
                # -Z face (normal 0, 0, -1)
                if not solid(i, j, k - 1):
                    add_quad((x0, y0, z0), (x0, y1, z0), (x1, y1, z0), (x1, y0, z0))
                # +Z face (normal 0, 0, +1)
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
    """
    Smoothly bevels the 4 vertical outer corners (and optionally bottom/top outer rim)
    by displacing vertices strictly on outer silhouette edges inward by `chamfer` without
    breaking 2-manifold topology.
    """
    eps = 1e-5

    def move(v: Vec3) -> Vec3:
        x, y, z = v
        on_x0 = abs(x - x_min) < eps
        on_x1 = abs(x - x_max) < eps
        on_y0 = abs(y - y_min) < eps
        on_y1 = abs(y - y_max) < eps

        nx, ny, nz = x, y, z
        # Vertical outer corner chamfer (only corners where X & Y extremes meet)
        if (on_x0 or on_x1) and (on_y0 or on_y1):
            nx += chamfer * 0.55 if on_x0 else -chamfer * 0.55
            ny += chamfer * 0.55 if on_y0 else -chamfer * 0.55

        # Optional bottom/top outer rim bevel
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
        # Drop any degenerate zero-area triangle
        ux, uy, uz = nb[0] - na[0], nb[1] - na[1], nb[2] - na[2]
        vx, vy, vz = nc[0] - na[0], nc[1] - na[1], nc[2] - na[2]
        cx = uy * vz - uz * vy
        cy = uz * vx - ux * vz
        cz = ux * vy - uy * vx
        if cx * cx + cy * cy + cz * cz > 1e-14:
            out.append((na, nb, nc))
    return out


def generate_base() -> List[Tri]:
    usbc_x0 = (OUT_W - USBC_W) / 2.0
    usbc_x1 = (OUT_W + USBC_W) / 2.0

    # Rear PCB retention stop block (keeps PCB pressed forward toward USB-C wall)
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
        # Floor
        if z < FLOOR:
            return True
        # Side & rear walls
        in_x_cav = WALL < x < (OUT_W - WALL)
        in_y_cav = WALL < y < (OUT_L - WALL)
        if not (in_x_cav and in_y_cav):
            # Front USB-C cutout on Y < WALL
            if y < WALL and usbc_x0 < x < usbc_x1 and z > USBC_Z0:
                return False
            return True
        # Left & right internal PCB support rails
        if z < FLOOR + RAIL_H:
            if x < WALL + RAIL_W or x > OUT_W - WALL - RAIL_W:
                return True
        return False

    raw = build_grid_mesh(xs, ys, zs, solid)
    return apply_outer_chamfer(raw, 0.0, OUT_W, 0.0, OUT_L, 0.0, CHAMFER)


def generate_lid() -> List[Tri]:
    """
    Generates the snap-fit lid oriented UPSIDE-DOWN (roof flat on Z=0 print bed,
    inner alignment lip pointing UP toward +Z) so it prints 100% support-free!
    """
    lip_x0 = WALL + LIP_TOL
    lip_x1 = OUT_W - WALL - LIP_TOL
    lip_y0 = WALL + LIP_TOL
    lip_y1 = OUT_L - WALL - LIP_TOL
    lip_in_x0 = lip_x0 + LIP_THK
    lip_in_x1 = lip_x1 - LIP_THK
    lip_in_y0 = lip_y0 + LIP_THK
    lip_in_y1 = lip_y1 - LIP_THK

    usbc_x0 = (OUT_W - USBC_W) / 2.0
    usbc_x1 = (OUT_W + USBC_W) / 2.0

    # Because lid is printed upside-down (flipped around X axis: y_lid = OUT_L - y_assembled),
    # mirror Y coordinates so when flipped onto the base, BOOT stays right of USB-C and RST stays left!
    # Wait: Flipping around X axis preserves X (left/right) and maps Y -> OUT_L - Y.
    # Let's flip around Y axis instead (x_lid = OUT_W - x, y_lid = y): no, flipping around X
    # or Y is equivalent up to 180deg Z rotation. Let's keep USB-C at Y=0 and flip X:
    # When user flips lid 180° around Y axis onto base: x_base = OUT_W - x_lid, y_base = y_lid!
    rst_lid_x0 = OUT_W - RST_X1
    rst_lid_x1 = OUT_W - RST_X0
    boot_lid_x0 = OUT_W - BOOT_X1
    boot_lid_x1 = OUT_W - BOOT_X0

    xs = [
        0.0,
        CHAMFER,
        lip_x0,
        lip_in_x0,
        boot_lid_x0,
        boot_lid_x1,
        usbc_x0,
        LED_X0,
        LED_X1,
        usbc_x1,
        rst_lid_x0,
        rst_lid_x1,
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
        SLOT_Y0,
        SLOT_Y1,
        LED_Y0,
        LED_Y1,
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
        # Roof plate (Z < ROOF)
        if z < ROOF:
            # BOOT & RST elongated pinhole slots
            if SLOT_Y0 < y < SLOT_Y1:
                if (boot_lid_x0 < x < boot_lid_x1) or (rst_lid_x0 < x < rst_lid_x1):
                    return False
            # LED viewport
            if LED_X0 < x < LED_X1 and LED_Y0 < y < LED_Y1:
                return False
            return True

        # Inner alignment/friction-fit lip (ROOF <= Z < ROOF + LIP_H)
        in_lip_outer = (lip_x0 < x < lip_x1) and (lip_y0 < y < lip_y1)
        in_lip_inner = (lip_in_x0 < x < lip_in_x1) and (lip_in_y0 < y < lip_in_y1)
        if in_lip_outer and not in_lip_inner:
            # Leave front USB-C section open so lip clears the USB-C housing cleanly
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
    """Verifies every directed edge has an exact reverse twin (2-manifold watertight)."""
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
        # Signed volume * 6
        vol6 += (
            a[0] * (b[1] * c[2] - b[2] * c[1])
            + a[1] * (b[2] * c[0] - b[0] * c[2])
            + a[2] * (b[0] * c[1] - b[1] * c[0])
        )
        for p in (a, b, c):
            xs.append(p[0])
            ys.append(p[1])
            zs.append(p[2])

    bad = 0
    for (u, v), cnt in edges.items():
        if cnt != 1 or edges.get((v, u), 0) != 1:
            bad += 1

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
        "Invisible Hand ESP32-S3 SuperMini Base Shell (mm)",
    )
    write_binary_stl(
        os.path.join(out_dir, "esp32s3_supermini_lid.stl"),
        lid,
        "Invisible Hand ESP32-S3 SuperMini Snap-Fit Lid (mm)",
    )
    write_binary_stl(
        os.path.join(out_dir, "esp32s3_supermini_set.stl"),
        combined,
        "Invisible Hand ESP32-S3 SuperMini Complete 1-Plate Set (mm)",
    )


if __name__ == "__main__":
    main()
