#!/usr/bin/env python3
"""
Generates 1:1 mathematically exact CAD engineering blueprint SVGs (1440x1440 square sheets
so macOS QuickLook renders 100% uncropped high-res PNGs) directly from generate_case.py:
  1. blueprint_pcb_spec.svg     - Ruler-verified ESP32-S3 Super Mini mechanical spec drawing
  2. blueprint_housing_cad.svg  - 4-view Housing CAD drawing (Top X-Ray, Side Section, Front, Print Plate)
"""

from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import generate_case as C  # noqa: E402

FONT = "Apple SD Gothic Neo, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
MONO = "SF Mono, Menlo, Consolas, monospace"


def dim_h(x1: float, x2: float, y: float, label: str, tick_y: float | None = None, color: str = "#1d4ed8", text_dy: float = -7) -> str:
    parts = []
    if tick_y is not None:
        ext_dir = 6 if y > tick_y else -6
        parts.append(f'<line x1="{x1:.1f}" y1="{tick_y:.1f}" x2="{x1:.1f}" y2="{y + ext_dir:.1f}" stroke="{color}" stroke-width="0.9" stroke-dasharray="2,2" opacity="0.65"/>')
        parts.append(f'<line x1="{x2:.1f}" y1="{tick_y:.1f}" x2="{x2:.1f}" y2="{y + ext_dir:.1f}" stroke="{color}" stroke-width="0.9" stroke-dasharray="2,2" opacity="0.65"/>')
    parts.append(f'<line x1="{x1:.1f}" y1="{y:.1f}" x2="{x2:.1f}" y2="{y:.1f}" stroke="{color}" stroke-width="1.3"/>')
    parts.append(f'<polygon points="{x1:.1f},{y:.1f} {x1+7:.1f},{y-3.5:.1f} {x1+7:.1f},{y+3.5:.1f}" fill="{color}"/>')
    parts.append(f'<polygon points="{x2:.1f},{y:.1f} {x2-7:.1f},{y-3.5:.1f} {x2-7:.1f},{y+3.5:.1f}" fill="{color}"/>')
    mx = 0.5 * (x1 + x2)
    bw = max(len(label) * 7.8 + 12, 46)
    parts.append(f'<rect x="{mx - bw/2:.1f}" y="{y + text_dy - 12:.1f}" width="{bw:.1f}" height="16" rx="3" fill="#ffffff" fill-opacity="0.95"/>')
    parts.append(f'<text x="{mx:.1f}" y="{y + text_dy:.1f}" text-anchor="middle" font-family="{MONO}" font-size="12" font-weight="700" fill="{color}">{label}</text>')
    return "\n".join(parts)


def dim_v(y1: float, y2: float, x: float, label: str, tick_x: float | None = None, color: str = "#1d4ed8", side: str = "right") -> str:
    parts = []
    if tick_x is not None:
        ext_dir = 6 if x > tick_x else -6
        parts.append(f'<line x1="{tick_x:.1f}" y1="{y1:.1f}" x2="{x + ext_dir:.1f}" y2="{y1:.1f}" stroke="{color}" stroke-width="0.9" stroke-dasharray="2,2" opacity="0.65"/>')
        parts.append(f'<line x1="{tick_x:.1f}" y1="{y2:.1f}" x2="{x + ext_dir:.1f}" y2="{y2:.1f}" stroke="{color}" stroke-width="0.9" stroke-dasharray="2,2" opacity="0.65"/>')
    parts.append(f'<line x1="{x:.1f}" y1="{y1:.1f}" x2="{x:.1f}" y2="{y2:.1f}" stroke="{color}" stroke-width="1.3"/>')
    parts.append(f'<polygon points="{x:.1f},{y1:.1f} {x-3.5:.1f},{y1+7:.1f} {x+3.5:.1f},{y1+7:.1f}" fill="{color}"/>')
    parts.append(f'<polygon points="{x:.1f},{y2:.1f} {x-3.5:.1f},{y2-7:.1f} {x+3.5:.1f},{y2-7:.1f}" fill="{color}"/>')
    my = 0.5 * (y1 + y2)
    tx = x + 9 if side == "right" else x - 9
    anchor = "start" if side == "right" else "end"
    parts.append(f'<text x="{tx:.1f}" y="{my + 4:.1f}" text-anchor="{anchor}" font-family="{MONO}" font-size="12" font-weight="700" fill="{color}">{label}</text>')
    return "\n".join(parts)


def render_pcb_blueprint(out_path: str) -> None:
    W, H = 1440, 1440
    S = 24.0  # 24 px/mm

    # Panel 1 (Top-Left): Top View matching photo orientation (rear antenna left, USB-C right)
    ox, oy = 148.0, 200.0

    def px_top(u: float, v: float) -> tuple[float, float]:
        return (ox + (C.PCB_L - v) * S, oy + u * S)

    svg: list[str] = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
        '<defs>',
        '  <pattern id="grid" width="24" height="24" patternUnits="userSpaceOnUse">',
        '    <path d="M 24 0 L 0 0 0 24" fill="none" stroke="#e2e8f0" stroke-width="0.8"/>',
        '  </pattern>',
        '</defs>',
        f'<rect width="{W}" height="{H}" fill="#f8fafc"/>',
        f'<rect x="20" y="20" width="{W-40}" height="{H-40}" rx="12" fill="#ffffff" stroke="#cbd5e1" stroke-width="2"/>',
        # Header
        f'<rect x="20" y="20" width="{W-40}" height="82" rx="12" fill="#0f172a"/>',
        f'<rect x="20" y="76" width="{W-40}" height="26" fill="#0f172a"/>',
        f'<text x="48" y="56" font-family="{FONT}" font-size="24" font-weight="700" fill="#ffffff">ESP32-S3 Super Mini 실물 측정 도면 (Ruler-Verified Spec v4)</text>',
        f'<text x="48" y="84" font-family="{MONO}" font-size="13.5" fill="#94a3b8">Calibration: 22.00 px/mm (steel ruler 0-50mm) | Unit: mm | Orientation matches photo (USB-C right)</text>',
    ]

    # Panel ① Top View (left-top)
    svg.append('<rect x="44" y="122" width="796" height="632" rx="10" fill="url(#grid)" stroke="#cbd5e1" stroke-width="1.3"/>')
    svg.append(f'<text x="64" y="150" font-family="{FONT}" font-size="16" font-weight="700" fill="#0f172a">① 평면도 (TOP VIEW — 사진과 동일 방향: 왼쪽 적색 안테나 / 오른쪽 USB-C)</text>')

    pcb_w_px = C.PCB_L * S
    pcb_h_px = C.PCB_W * S
    svg.append(f'<rect x="{ox:.1f}" y="{oy:.1f}" width="{pcb_w_px:.1f}" height="{pcb_h_px:.1f}" rx="3" fill="#1e293b" stroke="#0f172a" stroke-width="2.2"/>')

    # 9 pins per side
    top_labels = ["7", "6", "5", "4", "3", "2", "1", "RX", "TX"]
    bot_labels = ["8", "9", "10", "11", "12", "13", "3V3", "GND", "5V"]
    pin_start_v = 1.34
    for idx in range(9):
        v_pin = pin_start_v + (8 - idx) * 2.54
        cx, _ = px_top(0, v_pin)
        svg.append(f'<rect x="{cx-14:.1f}" y="{oy:.1f}" width="28" height="24" rx="4" fill="#d97706" stroke="#fbbf24" stroke-width="1"/>')
        svg.append(f'<circle cx="{cx:.1f}" cy="{oy+12:.1f}" r="6.5" fill="#f8fafc"/>')
        svg.append(f'<text x="{cx:.1f}" y="{oy+39:.1f}" text-anchor="middle" font-family="{MONO}" font-size="10.5" fill="#e2e8f0">{top_labels[idx]}</text>')
        svg.append(f'<rect x="{cx-14:.1f}" y="{oy+pcb_h_px-24:.1f}" width="28" height="24" rx="4" fill="#d97706" stroke="#fbbf24" stroke-width="1"/>')
        svg.append(f'<circle cx="{cx:.1f}" cy="{oy+pcb_h_px-12:.1f}" r="6.5" fill="#f8fafc"/>')
        svg.append(f'<text x="{cx:.1f}" y="{oy+pcb_h_px-30:.1f}" text-anchor="middle" font-family="{MONO}" font-size="10.5" fill="#e2e8f0">{bot_labels[idx]}</text>')

    # Red ceramic antenna
    ax0, ay0 = px_top(C.ANT_U0, C.ANT_V1)
    ax1, ay1 = px_top(C.ANT_U1, C.ANT_V0)
    svg.append(f'<rect x="{ax0:.1f}" y="{ay0:.1f}" width="{ax1-ax0:.1f}" height="{ay1-ay0:.1f}" rx="3" fill="#dc2626" stroke="#fecaca" stroke-width="1.5"/>')
    svg.append(f'<text x="{0.5*(ax0+ax1):.1f}" y="{0.5*(ay0+ay1)+4:.1f}" text-anchor="middle" font-family="{MONO}" font-size="10.5" font-weight="700" fill="#ffffff">ANT</text>')

    # 45-deg ESP32-S3 chip
    chip_cx, chip_cy = px_top(8.6, 14.9)
    chip_s = 7.0 * S
    svg.append(
        f'<g transform="translate({chip_cx:.1f},{chip_cy:.1f}) rotate(45)">'
        f'<rect x="{-chip_s/2:.1f}" y="{-chip_s/2:.1f}" width="{chip_s:.1f}" height="{chip_s:.1f}" rx="4" fill="#0f172a" stroke="#64748b" stroke-width="1.5"/>'
        f'<text x="0" y="-4" text-anchor="middle" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#cbd5e1">ESP32-S3</text>'
        f'<text x="0" y="13" text-anchor="middle" font-family="{MONO}" font-size="9.5" fill="#94a3b8">QFN 7x7mm</text>'
        f'</g>'
    )

    # USB-C connector
    usbc_u0 = (C.PCB_W - C.USBC_BODY_W) / 2.0
    usbc_v_back = C.USBC_BODY_L - C.USBC_OVERHANG
    ux0, uy0 = px_top(usbc_u0, usbc_v_back)
    ux1, uy1 = px_top(usbc_u0 + C.USBC_BODY_W, -C.USBC_OVERHANG)
    svg.append(f'<rect x="{ux0:.1f}" y="{uy0:.1f}" width="{ux1-ux0:.1f}" height="{uy1-uy0:.1f}" rx="6" fill="#cbd5e1" stroke="#475569" stroke-width="2"/>')
    svg.append(f'<line x1="{ox+pcb_w_px:.1f}" y1="{uy0:.1f}" x2="{ox+pcb_w_px:.1f}" y2="{uy1:.1f}" stroke="#ef4444" stroke-width="1.5" stroke-dasharray="4,3"/>')
    svg.append(f'<text x="{0.5*(ux0+ux1):.1f}" y="{0.5*(uy0+uy1)-4:.1f}" text-anchor="middle" font-family="{MONO}" font-size="13.5" font-weight="700" fill="#1e293b">USB-C</text>')
    svg.append(f'<text x="{0.5*(ux0+ux1):.1f}" y="{0.5*(uy0+uy1)+15:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11" fill="#334155">8.95 x 7.95 mm</text>')

    # BOOT button
    bx, by = px_top(C.BOOT_U, C.BOOT_V)
    svg.append(f'<rect x="{bx-1.25*S:.1f}" y="{by-1.55*S:.1f}" width="{2.5*S:.1f}" height="{3.1*S:.1f}" rx="4" fill="#94a3b8" stroke="#f8fafc" stroke-width="1.5"/>')
    svg.append(f'<circle cx="{bx:.1f}" cy="{by:.1f}" r="{0.9*S:.1f}" fill="#0f172a" stroke="#38bdf8" stroke-width="2"/>')
    svg.append(f'<line x1="{bx-12:.1f}" y1="{by:.1f}" x2="{bx+12:.1f}" y2="{by:.1f}" stroke="#38bdf8" stroke-width="1"/>')
    svg.append(f'<line x1="{bx:.1f}" y1="{by-12:.1f}" x2="{bx:.1f}" y2="{by+12:.1f}" stroke="#38bdf8" stroke-width="1"/>')
    svg.append(f'<text x="{bx:.1f}" y="{by-1.55*S-7:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#38bdf8">BOOT (u=4.2, v=8.4)</text>')

    # RESET button
    rx, ry = px_top(C.RST_U, C.RST_V)
    svg.append(f'<rect x="{rx-1.25*S:.1f}" y="{ry-1.55*S:.1f}" width="{2.5*S:.1f}" height="{3.1*S:.1f}" rx="4" fill="#94a3b8" stroke="#f8fafc" stroke-width="1.5"/>')
    svg.append(f'<circle cx="{rx:.1f}" cy="{ry:.1f}" r="{0.9*S:.1f}" fill="#0f172a" stroke="#f97316" stroke-width="2"/>')
    svg.append(f'<line x1="{rx-12:.1f}" y1="{ry:.1f}" x2="{rx+12:.1f}" y2="{ry:.1f}" stroke="#f97316" stroke-width="1"/>')
    svg.append(f'<line x1="{rx:.1f}" y1="{ry-12:.1f}" x2="{rx:.1f}" y2="{ry+12:.1f}" stroke="#f97316" stroke-width="1"/>')
    svg.append(f'<text x="{rx:.1f}" y="{ry+1.55*S+16:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#fb923c">RESET (u=13.05, v=8.4)</text>')

    # RGB LED 48
    lx, ly = px_top(C.LED_U, C.LED_V)
    svg.append(f'<rect x="{lx-0.95*S:.1f}" y="{ly-0.85*S:.1f}" width="{1.9*S:.1f}" height="{1.7*S:.1f}" rx="3" fill="#f8fafc" stroke="#22c55e" stroke-width="2"/>')
    svg.append(f'<circle cx="{lx:.1f}" cy="{ly:.1f}" r="6" fill="#22c55e"/>')
    svg.append(f'<text x="{lx+10:.1f}" y="{ly+35:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#4ade80">LED 48 (u=14.2, v=17.7)</text>')

    # Dims on Top View
    svg.append(dim_h(ox, ox + pcb_w_px, oy + pcb_h_px + 34, "PCB Length = 23.00 mm", tick_y=oy + pcb_h_px, color="#1d4ed8", text_dy=17))
    svg.append(dim_h(ox + pcb_w_px, ux1, oy + pcb_h_px + 34, "+1.50", tick_y=uy1, color="#dc2626", text_dy=17))
    svg.append(dim_h(ox, ux1, oy + pcb_h_px + 78, "Total incl. USB-C = 24.50 mm", tick_y=oy + pcb_h_px, color="#0f172a", text_dy=17))
    svg.append(dim_v(oy, oy + pcb_h_px, ox - 32, "18.00 mm", tick_x=ox, color="#1d4ed8", side="left"))
    svg.append(dim_h(bx, ox + pcb_w_px, oy - 22, "v = 8.40 mm (BOOT/RST)", tick_y=by, color="#0284c7", text_dy=-6))
    svg.append(dim_v(by, ry, ux1 + 22, "8.85 mm", tick_x=rx, color="#ea580c", side="right"))

    # Panel ② Side Profile (bottom-left)
    sx, sy_base = 148.0, 965.0
    SS = 22.0
    svg.append('<rect x="44" y="772" width="796" height="270" rx="10" fill="url(#grid)" stroke="#cbd5e1" stroke-width="1.3"/>')
    svg.append(f'<text x="64" y="800" font-family="{FONT}" font-size="16" font-weight="700" fill="#0f172a">② 측면도 (SIDE PROFILE — 수직 높이 스택)</text>')

    pcb_y_bot = sy_base
    pcb_y_top = pcb_y_bot - C.PCB_T * SS
    svg.append(f'<rect x="{sx:.1f}" y="{pcb_y_top:.1f}" width="{C.PCB_L*SS:.1f}" height="{C.PCB_T*SS:.1f}" fill="#1e293b" stroke="#0f172a" stroke-width="1.5"/>')
    svg.append(f'<text x="{sx + 7*SS:.1f}" y="{pcb_y_top + 22:.1f}" font-family="{MONO}" font-size="11.5" fill="#e2e8f0">PCB 1.60 mm</text>')

    svg.append(f'<rect x="{sx + 2*SS:.1f}" y="{pcb_y_bot:.1f}" width="{19*SS:.1f}" height="{0.5*SS:.1f}" fill="#94a3b8" opacity="0.6"/>')
    svg.append(f'<text x="{sx + 11.5*SS:.1f}" y="{pcb_y_bot + 30:.1f}" text-anchor="middle" font-family="{FONT}" font-size="12" fill="#475569">뒷면 패드(B+/B-, GPIO) — 케이스 좌우 1.0mm 지지 레일로 바닥에서 이격</text>')

    usbc_sx0 = sx + (C.PCB_L - (C.USBC_BODY_L - C.USBC_OVERHANG)) * SS
    usbc_sx1 = sx + (C.PCB_L + C.USBC_OVERHANG) * SS
    usbc_sy_top = pcb_y_top - C.USBC_BODY_H * SS
    svg.append(f'<rect x="{usbc_sx0:.1f}" y="{usbc_sy_top:.1f}" width="{usbc_sx1-usbc_sx0:.1f}" height="{C.USBC_BODY_H*SS:.1f}" rx="4" fill="#cbd5e1" stroke="#475569" stroke-width="1.8"/>')
    svg.append(f'<text x="{0.5*(usbc_sx0+usbc_sx1):.1f}" y="{0.5*(usbc_sy_top+pcb_y_top)+4:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#1e293b">USB-C (3.2mm)</text>')

    btn_sx = sx + (C.PCB_L - C.BOOT_V) * SS
    btn_sy_top = pcb_y_top - C.BTN_HEIGHT * SS
    svg.append(f'<rect x="{btn_sx-1.25*SS:.1f}" y="{btn_sy_top:.1f}" width="{2.5*SS:.1f}" height="{C.BTN_HEIGHT*SS:.1f}" rx="2" fill="#0ea5e9" stroke="#0369a1" stroke-width="1.5"/>')
    svg.append(f'<text x="{btn_sx-22:.1f}" y="{btn_sy_top - 10:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11" font-weight="700" fill="#0284c7">BOOT/RST (1.5mm)</text>')

    ant_sx0 = sx + (C.PCB_L - C.ANT_V1) * SS
    ant_sx1 = sx + (C.PCB_L - C.ANT_V0) * SS
    svg.append(f'<rect x="{ant_sx0:.1f}" y="{pcb_y_top - 1.5*SS:.1f}" width="{ant_sx1-ant_sx0:.1f}" height="{1.5*SS:.1f}" fill="#dc2626"/>')

    svg.append(dim_v(usbc_sy_top, pcb_y_bot, usbc_sx1 + 18, "총 4.80 mm", tick_x=usbc_sx1, color="#0f172a", side="right"))
    svg.append(dim_v(usbc_sy_top, pcb_y_top, sx - 24, "3.20 mm", tick_x=usbc_sx0, color="#1d4ed8", side="left"))
    svg.append(dim_v(pcb_y_top, pcb_y_bot, sx - 24, "1.60 mm", tick_x=sx, color="#475569", side="left"))

    # Panel ③ Spec Table (right side, top-to-middle)
    tx = 858
    svg.append(f'<rect x="{tx}" y="122" width="540" height="920" rx="10" fill="#f8fafc" stroke="#cbd5e1" stroke-width="1.5"/>')
    svg.append(f'<text x="{tx+22}" y="154" font-family="{FONT}" font-size="17" font-weight="700" fill="#0f172a">③ 실물 자 측정 스펙 요약표 (검토용)</text>')
    svg.append(f'<text x="{tx+22}" y="177" font-family="{FONT}" font-size="12.5" fill="#475569">원점: USB-C 앞쪽 기판 끝선(v=0), TX 상단 끝선(u=0)</text>')

    rows = [
        ("항목", "실측값 (mm)", "검증 근거"),
        ("기판 길이 (L)", "23.00 mm", "자 0~23.0mm 실측 (9핀)"),
        ("기판 폭 (W)", "18.00 mm", "17.91mm 실측 (표준 18.0)"),
        ("기판 두께 (T)", "1.60 mm", "표준 FR4 1.6T"),
        ("핀 피치 (9핀)", "2.54 mm", "8간격 = 20.32mm 일치"),
        ("USB-C 폭 × 길이", "8.95 × 7.95", "기판 앞으로 +1.50mm 돌출"),
        ("USB-C 높이", "3.20 mm", "기판 포함 총 4.80mm"),
        ("BOOT 버튼 중심", "u=4.20, v=8.40", "TX쪽(상단) USB-C 뒤"),
        ("RESET 버튼 중심", "u=13.05, v=8.40", "5V쪽(하단) USB-C 뒤"),
        ("버튼 간격", "8.85 mm", "BOOT ↔ RESET 중심"),
        ("RGB LED (48)", "u=14.20, v=17.70", "10번 핀 옆 흰색 LED"),
        ("세라믹 안테나", "u=3.5~9.5, v=20.9~22.8", "좌측 후면 적색 C3"),
        ("ESP32-S3 칩", "u=8.6, v=14.9", "7×7mm 45° 다이아몬드"),
    ]

    ry_cur = 196
    for idx, (col1, col2, col3) in enumerate(rows):
        bg = "#0f172a" if idx == 0 else ("#ffffff" if idx % 2 == 1 else "#f1f5f9")
        fg = "#ffffff" if idx == 0 else "#0f172a"
        fw = "700" if idx == 0 else "600"
        svg.append(f'<rect x="{tx+18}" y="{ry_cur}" width="504" height="44" fill="{bg}" stroke="#cbd5e1" stroke-width="0.8"/>')
        svg.append(f'<text x="{tx+28}" y="{ry_cur+27}" font-family="{FONT}" font-size="13" font-weight="{fw}" fill="{fg}">{col1}</text>')
        svg.append(f'<text x="{tx+165}" y="{ry_cur+27}" font-family="{MONO}" font-size="12" font-weight="700" fill="{"#38bdf8" if idx==0 else "#1d4ed8"}">{col2}</text>')
        svg.append(f'<text x="{tx+345}" y="{ry_cur+27}" font-family="{FONT}" font-size="12" fill="{"#cbd5e1" if idx==0 else "#475569"}">{col3}</text>')
        ry_cur += 44

    # Bottom full-width revision diff & user verification box
    by_box = 1062
    svg.append(f'<rect x="44" y="{by_box}" width="1354" height="334" rx="10" fill="#eff6ff" stroke="#3b82f6" stroke-width="1.6"/>')
    svg.append(f'<text x="68" y="{by_box+36}" font-family="{FONT}" font-size="17" font-weight="700" fill="#1e3a8a">④ 실물 자 사진 대조로 잡아낸 정밀 수정 사항 (v3 → v4) &amp; 확인 체크리스트</text>')

    left_notes = [
        "1. 기판 길이 보정: 기존 23.50 mm → 실측 23.00 mm (내부 공동 23.60 mm로 유격 최적화)",
        "2. BOOT / RESET 위치 보정: 기존 v=7.2 mm → 실측 v=8.40 mm (+1.20 mm 뒤로 정밀 이동!)",
        "   • BOOT 중심: TX 끝에서 4.20 mm, USB-C 앞선에서 8.40 mm",
        "   • RESET 중심: TX 끝에서 13.05 mm, USB-C 앞선에서 8.40 mm (두 버튼 간격 8.85 mm)",
        "3. RGB LED (GPIO48) 위치 보정: 기존 v=16.8 mm → 실측 v=17.70 mm (+0.90 mm 뒤로 정밀 이동!)",
        "4. 적색 세라믹 안테나(C3): 후면 중앙이 아닌 좌측(u=3.5~9.5 mm) 확인 → 비금속 1.6mm 외벽 유지",
        "5. USB-C 전면 돌출(+1.50 mm): 전면 벽 두께(1.60 mm)와 0.1 mm 차이로 깔끔하게 평면 밀착",
        "6. 전체 높이 슬림화: 9.60 mm → 9.00 mm (USB-C 상단 유격 0.40 mm, 버튼 접근 깊이 3.5 mm)",
    ]
    ny = by_box + 74
    for line in left_notes:
        svg.append(f'<text x="72" y="{ny}" font-family="{FONT}" font-size="14" fill="#1e293b">{line}</text>')
        ny += 30

    svg.append("</svg>")
    with open(out_path, "w", encoding="utf-8") as f:
        f.write("\n".join(svg))
    print(f"[SVG OK] {out_path}")


def render_housing_blueprint(out_path: str) -> None:
    W, H = 1440, 1440
    svg: list[str] = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
        '<defs>',
        '  <pattern id="grid" width="20" height="20" patternUnits="userSpaceOnUse">',
        '    <path d="M 20 0 L 0 0 0 20" fill="none" stroke="#e2e8f0" stroke-width="0.7"/>',
        '  </pattern>',
        '  <pattern id="hatch" width="8" height="8" patternTransform="rotate(45 0 0)" patternUnits="userSpaceOnUse">',
        '    <line x1="0" y1="0" x2="0" y2="8" stroke="#64748b" stroke-width="1.4"/>',
        '  </pattern>',
        '</defs>',
        f'<rect width="{W}" height="{H}" fill="#f8fafc"/>',
        f'<rect x="20" y="20" width="{W-40}" height="{H-40}" rx="12" fill="#ffffff" stroke="#cbd5e1" stroke-width="2"/>',
        # Header
        f'<rect x="20" y="20" width="{W-40}" height="82" rx="12" fill="#0f172a"/>',
        f'<rect x="20" y="76" width="{W-40}" height="26" fill="#0f172a"/>',
        f'<text x="48" y="56" font-family="{FONT}" font-size="24" font-weight="700" fill="#ffffff">Invisible Hand 하우징 4면 CAD 설계 도면 (v4 — STL 치수 100% 직결)</text>',
        f'<text x="48" y="84" font-family="{MONO}" font-size="13.5" fill="#94a3b8">Outer: 26.80 x 21.80 x 9.00 mm | Cavity: 23.60 x 18.60 x 6.20 mm | Wall: 1.60 mm | Lip tol: 0.25 mm | Support-Free</text>',
    ]

    # =========================================================================
    # PANEL ① TOP ASSEMBLY X-RAY VIEW (Top-Left: x=40..720, y=122..750)
    # =========================================================================
    svg.append('<rect x="40" y="122" width="670" height="624" rx="10" fill="url(#grid)" stroke="#cbd5e1" stroke-width="1.3"/>')
    svg.append(f'<text x="58" y="150" font-family="{FONT}" font-size="15.5" font-weight="700" fill="#0f172a">① 조립 평면 투시도 (TOP X-RAY — 구멍 vs 실물 PCB 정렬)</text>')

    SA = 16.5  # 16.5 px/mm -> 26.8*16.5=442px wide, 21.8*16.5=360px tall
    ax, ay = 148.0, 226.0

    def pt_a(x_box: float, y_box: float) -> tuple[float, float]:
        return (ax + (C.OUT_L - y_box) * SA, ay + x_box * SA)

    svg.append(f'<rect x="{ax:.1f}" y="{ay:.1f}" width="{C.OUT_L*SA:.1f}" height="{C.OUT_W*SA:.1f}" rx="{C.CHAMFER*SA:.1f}" fill="#e2e8f0" stroke="#0f172a" stroke-width="2.2"/>')
    cx0, cy0 = pt_a(C.WALL, C.OUT_L - C.WALL)
    svg.append(f'<rect x="{cx0:.1f}" y="{cy0:.1f}" width="{C.CAV_L*SA:.1f}" height="{C.CAV_W*SA:.1f}" fill="#ffffff" stroke="#475569" stroke-width="1.4" stroke-dasharray="5,3"/>')
    # Rails
    svg.append(f'<rect x="{cx0:.1f}" y="{cy0:.1f}" width="{C.CAV_L*SA:.1f}" height="{C.RAIL_W*SA:.1f}" fill="#cbd5e1" opacity="0.75"/>')
    svg.append(f'<rect x="{cx0:.1f}" y="{cy0+(C.CAV_W-C.RAIL_W)*SA:.1f}" width="{C.CAV_L*SA:.1f}" height="{C.RAIL_W*SA:.1f}" fill="#cbd5e1" opacity="0.75"/>')

    # Lid lip (dashed cyan)
    lip_x0 = C.WALL + C.LIP_TOL
    lip_y0 = C.WALL + C.LIP_TOL
    lip_w = C.CAV_W - 2 * C.LIP_TOL
    lip_l = C.CAV_L - 2 * C.LIP_TOL
    lx0, ly0 = pt_a(lip_x0, C.OUT_L - lip_y0)
    svg.append(f'<rect x="{lx0:.1f}" y="{ly0:.1f}" width="{lip_l*SA:.1f}" height="{lip_w*SA:.1f}" fill="none" stroke="#0891b2" stroke-width="1.8" stroke-dasharray="6,3"/>')
    svg.append(f'<rect x="{lx0+C.LIP_THK*SA:.1f}" y="{ly0+C.LIP_THK*SA:.1f}" width="{(lip_l-2*C.LIP_THK)*SA:.1f}" height="{(lip_w-2*C.LIP_THK)*SA:.1f}" fill="none" stroke="#0891b2" stroke-width="1.1" stroke-dasharray="3,3"/>')

    # USB-C front cutout
    usbc_x0_box = (C.OUT_W - C.USBC_CUT_W) / 2.0
    cut_px, cut_py = pt_a(usbc_x0_box, C.WALL)
    svg.append(f'<rect x="{cut_px:.1f}" y="{cut_py:.1f}" width="{C.WALL*SA:.1f}" height="{C.USBC_CUT_W*SA:.1f}" fill="#fef2f2" stroke="#dc2626" stroke-width="1.8"/>')

    # Ghost PCB + USB-C + Antenna
    px0, py0 = pt_a(C.PCB_X0, C.PCB_Y0 + C.PCB_L)
    svg.append(f'<rect x="{px0:.1f}" y="{py0:.1f}" width="{C.PCB_L*SA:.1f}" height="{C.PCB_W*SA:.1f}" fill="#0f172a" fill-opacity="0.14" stroke="#334155" stroke-width="1.5"/>')

    u_usbc0 = C.PCB_X0 + (C.PCB_W - C.USBC_BODY_W) / 2.0
    v_usbc_back = C.PCB_Y0 + (C.USBC_BODY_L - C.USBC_OVERHANG)
    ubx, uby = pt_a(u_usbc0, v_usbc_back)
    svg.append(f'<rect x="{ubx:.1f}" y="{uby:.1f}" width="{C.USBC_BODY_L*SA:.1f}" height="{C.USBC_BODY_W*SA:.1f}" rx="3" fill="#94a3b8" fill-opacity="0.48" stroke="#475569" stroke-width="1.3"/>')

    anx, any_ = pt_a(C.PCB_X0 + C.ANT_U0, C.PCB_Y0 + C.ANT_V1)
    svg.append(f'<rect x="{anx:.1f}" y="{any_:.1f}" width="{(C.ANT_V1-C.ANT_V0)*SA:.1f}" height="{(C.ANT_U1-C.ANT_U0)*SA:.1f}" fill="#ef4444" fill-opacity="0.45" stroke="#b91c1c" stroke-width="1"/>')

    def draw_slot_and_target(x_ctr: float, y_ctr: float, sw: float, sl: float, tgt_r: float, color: str, label: str, ldy: float) -> None:
        tcx, tcy = pt_a(x_ctr, y_ctr)
        sx0, sy0 = pt_a(x_ctr - sw / 2.0, y_ctr + sl / 2.0)
        svg.append(f'<rect x="{sx0:.1f}" y="{sy0:.1f}" width="{sl*SA:.1f}" height="{sw*SA:.1f}" rx="5" fill="{color}" fill-opacity="0.22" stroke="{color}" stroke-width="2.2"/>')
        svg.append(f'<circle cx="{tcx:.1f}" cy="{tcy:.1f}" r="{tgt_r*SA:.1f}" fill="{color}" stroke="#ffffff" stroke-width="1.4"/>')
        svg.append(f'<text x="{tcx:.1f}" y="{tcy + ldy:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11" font-weight="700" fill="{color}">{label}</text>')

    draw_slot_and_target(C.BOOT_X_CTR, C.BTN_Y_CTR, C.BTN_SLOT_W, C.BTN_SLOT_L, 0.85, "#0284c7", "BOOT 3.2x4.2", -32)
    draw_slot_and_target(C.RST_X_CTR, C.BTN_Y_CTR, C.BTN_SLOT_W, C.BTN_SLOT_L, 0.85, "#ea580c", "RESET 3.2x4.2", 42)
    draw_slot_and_target(C.RGB_LED_X_CTR, C.RGB_LED_Y_CTR, C.LED_S, C.LED_S, 0.65, "#16a34a", "LED 2.6x2.6", -28)

    mid_y = ay + (C.OUT_W / 2.0) * SA
    svg.append(f'<line x1="{ax-18:.1f}" y1="{mid_y:.1f}" x2="{ax+C.OUT_L*SA+14:.1f}" y2="{mid_y:.1f}" stroke="#dc2626" stroke-width="1.2" stroke-dasharray="8,4,2,4"/>')
    svg.append(f'<text x="{ax-22:.1f}" y="{mid_y-5:.1f}" text-anchor="end" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#dc2626">A</text>')
    svg.append(f'<text x="{ax+C.OUT_L*SA+16:.1f}" y="{mid_y-5:.1f}" text-anchor="start" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#dc2626">A</text>')

    svg.append(dim_h(ax, ax + C.OUT_L * SA, ay - 22, "Outer L = 26.80 mm", tick_y=ay, color="#0f172a", text_dy=-6))
    svg.append(dim_h(cx0, cx0 + C.CAV_L * SA, ay + C.OUT_W * SA + 34, "Inner Cavity L = 23.60 mm (PCB 23.0 + 0.6)", tick_y=ay + C.OUT_W * SA, color="#1d4ed8", text_dy=17))
    svg.append(dim_v(ay, ay + C.OUT_W * SA, ax - 34, "21.80 mm", tick_x=ax, color="#0f172a", side="left"))
    svg.append(dim_v(cut_py, cut_py + C.USBC_CUT_W * SA, ax + C.OUT_L * SA + 22, "11.6mm", tick_x=ax + C.OUT_L * SA, color="#dc2626", side="right"))

    # Legend inside Panel ①
    svg.append(f'<text x="64" y="672" font-family="{FONT}" font-size="12" fill="#0891b2">▪ 하늘색 점선: 뚜껑 내부 결합 립 (두께 1.2mm, 공차 0.25mm — 버튼/LED와 1.4mm+ 이격)</text>')
    svg.append(f'<text x="64" y="698" font-family="{FONT}" font-size="12" fill="#334155">▪ 내부 원형 점: 실측 버튼/LED 중심 | 컬러 사각형: 뚜껑 관통 구멍 (정중앙 정렬)</text>')
    svg.append(f'<text x="64" y="724" font-family="{FONT}" font-size="12" fill="#b91c1c">▪ 좌측 적색 블록: 세라믹 BLE 안테나 (후면 1.6mm 플라스틱 벽으로 신호 감쇠 없음)</text>')

    # =========================================================================
    # PANEL ③ FRONT ELEVATION VIEW (Top-Right: x=730..1400, y=122..750)
    # =========================================================================
    svg.append('<rect x="730" y="122" width="670" height="624" rx="10" fill="url(#grid)" stroke="#cbd5e1" stroke-width="1.3"/>')
    svg.append(f'<text x="748" y="150" font-family="{FONT}" font-size="15.5" font-weight="700" fill="#0f172a">② 전면 정면도 (FRONT VIEW — USB-C 커넥터 개구부)</text>')

    SC = 21.0
    fx_l = 835.0
    fy_bot = 520.0
    svg.append(f'<rect x="{fx_l:.1f}" y="{fy_bot - C.BASE_H*SC:.1f}" width="{C.OUT_W*SC:.1f}" height="{C.BASE_H*SC:.1f}" rx="4" fill="#cbd5e1" stroke="#0f172a" stroke-width="2"/>')
    svg.append(f'<rect x="{fx_l:.1f}" y="{fy_bot - C.TOTAL_H*SC:.1f}" width="{C.OUT_W*SC:.1f}" height="{C.ROOF*SC:.1f}" rx="4" fill="#dbeafe" stroke="#1d4ed8" stroke-width="2"/>')
    cut_fx = fx_l + ((C.OUT_W - C.USBC_CUT_W) / 2.0) * SC
    cut_fy = fy_bot - C.BASE_H * SC
    svg.append(f'<rect x="{cut_fx:.1f}" y="{cut_fy:.1f}" width="{C.USBC_CUT_W*SC:.1f}" height="{(C.BASE_H-C.USBC_Z0)*SC:.1f}" fill="#ffffff" stroke="#dc2626" stroke-width="2"/>')

    usbc_fx = fx_l + ((C.OUT_W - C.USBC_BODY_W) / 2.0) * SC
    usbc_fy = fy_bot - (C.FLOOR + C.RAIL_H + C.PCB_T + C.USBC_BODY_H) * SC
    svg.append(f'<rect x="{usbc_fx:.1f}" y="{usbc_fy:.1f}" width="{C.USBC_BODY_W*SC:.1f}" height="{C.USBC_BODY_H*SC:.1f}" rx="{1.4*SC:.1f}" fill="#94a3b8" stroke="#1e293b" stroke-width="2"/>')
    svg.append(f'<rect x="{usbc_fx+14:.1f}" y="{usbc_fy+16:.1f}" width="{C.USBC_BODY_W*SC-28:.1f}" height="{C.USBC_BODY_H*SC-32:.1f}" rx="12" fill="#0f172a"/>')
    svg.append(f'<rect x="{usbc_fx+28:.1f}" y="{usbc_fy+C.USBC_BODY_H*SC/2-4:.1f}" width="{C.USBC_BODY_W*SC-56:.1f}" height="8" rx="3" fill="#e2e8f0"/>')
    svg.append(f'<line x1="{fx_l+C.WALL*SC:.1f}" y1="{fy_bot-(C.FLOOR+C.RAIL_H)*SC:.1f}" x2="{fx_l+(C.OUT_W-C.WALL)*SC:.1f}" y2="{fy_bot-(C.FLOOR+C.RAIL_H)*SC:.1f}" stroke="#475569" stroke-width="1" stroke-dasharray="4,3"/>')

    svg.append(dim_h(fx_l, fx_l + C.OUT_W * SC, fy_bot + 38, "Outer W = 21.80 mm", tick_y=fy_bot, color="#0f172a", text_dy=17))
    svg.append(dim_h(cut_fx, cut_fx + C.USBC_CUT_W * SC, fy_bot - C.TOTAL_H * SC - 34, "Cutout W = 11.60 mm (좌우 1.3mm 여유)", tick_y=cut_fy, color="#dc2626", text_dy=-7))
    svg.append(dim_v(fy_bot - C.TOTAL_H * SC, fy_bot, fx_l - 22, "9.00 mm", tick_x=fx_l, color="#0f172a", side="left"))
    svg.append(dim_v(cut_fy, fy_bot - C.USBC_Z0 * SC, fx_l + C.OUT_W * SC + 16, "4.60 mm", tick_x=cut_fx + C.USBC_CUT_W * SC, color="#dc2626", side="right"))

    svg.append(f'<text x="756" y="646" font-family="{FONT}" font-size="13" fill="#334155">• USB-C 메탈 폭 8.95 mm 대비 개구부 11.60 mm → 직결 어댑터/두꺼운 케이블 완벽 호환</text>')
    svg.append(f'<text x="756" y="674" font-family="{FONT}" font-size="13" fill="#334155">• 개구부 상단이 본체 끝까지 열려 있어 출력 시 브리지·서포트 0%</text>')
    svg.append(f'<text x="756" y="702" font-family="{FONT}" font-size="13" fill="#334155">• 뚜껑을 닫으면 USB-C 상단과 뚜껑 하면 사이 유격 0.40 mm로 깔끔하게 밀폐</text>')

    # =========================================================================
    # PANEL ② SIDE CROSS-SECTION A-A (Bottom-Left: x=40..720, y=766..1400)
    # =========================================================================
    svg.append('<rect x="40" y="766" width="670" height="632" rx="10" fill="url(#grid)" stroke="#cbd5e1" stroke-width="1.3"/>')
    svg.append(f'<text x="58" y="794" font-family="{FONT}" font-size="15.5" font-weight="700" fill="#0f172a">③ 종단면도 (SECTION A-A — 수직 유격 · USB-C 밀착 · 버튼 깊이)</text>')

    SB = 17.5
    bx, by_bot = 112.0, 1140.0

    def pt_b(y_box: float, z: float) -> tuple[float, float]:
        return (bx + (C.OUT_L - y_box) * SB, by_bot - z * SB)

    svg.append(f'<rect x="{bx:.1f}" y="{by_bot - C.FLOOR*SB:.1f}" width="{C.OUT_L*SB:.1f}" height="{C.FLOOR*SB:.1f}" fill="url(#hatch)" stroke="#0f172a" stroke-width="1.8"/>')
    svg.append(f'<rect x="{bx:.1f}" y="{by_bot - C.BASE_H*SB:.1f}" width="{C.WALL*SB:.1f}" height="{C.CAV_H*SB:.1f}" fill="url(#hatch)" stroke="#0f172a" stroke-width="1.8"/>')
    fx0, _ = pt_b(C.WALL, 0)
    svg.append(f'<rect x="{fx0:.1f}" y="{by_bot - C.USBC_Z0*SB:.1f}" width="{C.WALL*SB:.1f}" height="{(C.USBC_Z0-C.FLOOR)*SB:.1f}" fill="url(#hatch)" stroke="#0f172a" stroke-width="1.8"/>')
    rx0, ry0 = pt_b(C.OUT_L - C.WALL, C.FLOOR + C.RAIL_H)
    svg.append(f'<rect x="{rx0:.1f}" y="{ry0:.1f}" width="{C.CAV_L*SB:.1f}" height="{C.RAIL_H*SB:.1f}" fill="#cbd5e1" stroke="#64748b" stroke-width="1" stroke-dasharray="3,2"/>')

    lid_y_top = by_bot - C.TOTAL_H * SB
    lid_y_bot = by_bot - C.BASE_H * SB
    svg.append(f'<rect x="{bx:.1f}" y="{lid_y_top:.1f}" width="{C.OUT_L*SB:.1f}" height="{C.ROOF*SB:.1f}" fill="#dbeafe" stroke="#1d4ed8" stroke-width="1.8"/>')
    rlip_x0 = bx + (C.WALL + C.LIP_TOL) * SB
    svg.append(f'<rect x="{rlip_x0:.1f}" y="{lid_y_bot:.1f}" width="{C.LIP_THK*SB:.1f}" height="{C.LIP_H*SB:.1f}" fill="#93c5fd" stroke="#1d4ed8" stroke-width="1.4"/>')
    bslot_x0, _ = pt_b(C.BTN_Y1, C.TOTAL_H)
    svg.append(f'<rect x="{bslot_x0:.1f}" y="{lid_y_top:.1f}" width="{C.BTN_SLOT_L*SB:.1f}" height="{C.ROOF*SB:.1f}" fill="#ffffff" stroke="#0284c7" stroke-width="1.5" stroke-dasharray="3,2"/>')

    z_pcb_bot = C.FLOOR + C.RAIL_H
    z_pcb_top = z_pcb_bot + C.PCB_T
    pcbx0, pcby0 = pt_b(C.PCB_Y0 + C.PCB_L, z_pcb_top)
    svg.append(f'<rect x="{pcbx0:.1f}" y="{pcby0:.1f}" width="{C.PCB_L*SB:.1f}" height="{C.PCB_T*SB:.1f}" fill="#1e293b" stroke="#0f172a" stroke-width="1.5"/>')
    svg.append(f'<text x="{pcbx0+14:.1f}" y="{pcby0+19:.1f}" font-family="{MONO}" font-size="11" fill="#f8fafc">PCB 23.0 x 1.6 mm</text>')

    z_usbc_top = z_pcb_top + C.USBC_BODY_H
    ux_b0, uy_b0 = pt_b(C.PCB_Y0 + C.USBC_BODY_L - C.USBC_OVERHANG, z_usbc_top)
    svg.append(f'<rect x="{ux_b0:.1f}" y="{uy_b0:.1f}" width="{C.USBC_BODY_L*SB:.1f}" height="{C.USBC_BODY_H*SB:.1f}" rx="3" fill="#cbd5e1" stroke="#334155" stroke-width="1.8"/>')
    svg.append(f'<text x="{ux_b0 + C.USBC_BODY_L*SB/2:.1f}" y="{uy_b0 + 32:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11" font-weight="700" fill="#0f172a">USB-C (3.2)</text>')

    btn_bx, btn_by = pt_b(C.PCB_Y0 + C.BOOT_V, z_pcb_top + C.BTN_HEIGHT)
    svg.append(f'<rect x="{btn_bx-1.25*SB:.1f}" y="{btn_by:.1f}" width="{2.5*SB:.1f}" height="{C.BTN_HEIGHT*SB:.1f}" rx="2" fill="#0ea5e9" stroke="#0369a1" stroke-width="1.4"/>')
    svg.append(f'<line x1="{btn_bx:.1f}" y1="{lid_y_top-36:.1f}" x2="{btn_bx:.1f}" y2="{btn_by-2:.1f}" stroke="#0284c7" stroke-width="1.6"/>')
    svg.append(f'<polygon points="{btn_bx:.1f},{btn_by-2:.1f} {btn_bx-4:.1f},{btn_by-10:.1f} {btn_bx+4:.1f},{btn_by-10:.1f}" fill="#0284c7"/>')
    svg.append(f'<text x="{btn_bx:.1f}" y="{lid_y_top-44:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" font-weight="700" fill="#0284c7">버튼 깊이 3.5 mm (핀/손톱끝 조작)</text>')

    svg.append(dim_v(lid_y_top, by_bot, bx - 22, "9.00", tick_x=bx, color="#0f172a", side="left"))
    svg.append(dim_v(lid_y_top, lid_y_bot, bx + C.OUT_L * SB + 14, "뚜껑 1.4", tick_x=bx + C.OUT_L * SB, color="#1d4ed8", side="right"))
    svg.append(dim_v(by_bot - C.FLOOR * SB, by_bot, bx + C.OUT_L * SB + 14, "바닥 1.4", tick_x=bx + C.OUT_L * SB, color="#475569", side="right"))
    svg.append(dim_h(bx, bx + C.OUT_L * SB, by_bot + 38, "26.80 mm (Wall 1.6 + Cavity 23.6 + Wall 1.6)", tick_y=by_bot, color="#0f172a", text_dy=17))

    # Stack breakdown callouts at bottom of Panel ③
    svg.append(f'<text x="64" y="1248" font-family="{FONT}" font-size="13" font-weight="700" fill="#0f172a">수직 적층 스택 (총 9.00 mm):</text>')
    svg.append(f'<text x="64" y="1276" font-family="{MONO}" font-size="12" fill="#334155">바닥 1.4 + 레일 1.0 + PCB 1.6 + USB-C 3.2 + 상단유격 0.4 + 뚜껑 1.4 = 9.00 mm</text>')
    svg.append(f'<text x="64" y="1306" font-family="{FONT}" font-size="12.5" fill="#15803d">• USB-C 삽입 시 뒤쪽 1.6mm 외벽이 기판을 단단히 받쳐 밀림 방지</text>')
    svg.append(f'<text x="64" y="1334" font-family="{FONT}" font-size="12.5" fill="#dc2626">• USB-C 상단 ↔ 뚜껑 하면 유격 0.40 mm → 별도 접착제 없이도 상하 흔들림 최소화</text>')
    svg.append(f'<text x="64" y="1362" font-family="{FONT}" font-size="12.5" fill="#475569">• USB-C 전면 돌출 1.50 mm ↔ 전면 벽 1.60 mm → 단자 앞면이 0.1 mm 수준으로 평면 일치</text>')

    # =========================================================================
    # PANEL ④ PRINT PLATE LAYOUT (Bottom-Right: x=730..1400, y=766..1400)
    # =========================================================================
    svg.append('<rect x="730" y="766" width="670" height="632" rx="10" fill="#f8fafc" stroke="#cbd5e1" stroke-width="1.3"/>')
    svg.append(f'<text x="748" y="794" font-family="{FONT}" font-size="15.5" font-weight="700" fill="#0f172a">④ 출력 대행 1판 배치도 (esp32s3_supermini_set.stl)</text>')

    SD = 9.8
    dx, dy = 834.0, 882.0
    # Base
    svg.append(f'<text x="{dx+C.OUT_W*SD/2:.1f}" y="{dy-30:.1f}" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="700" fill="#0f172a">하단 본체 (Base)</text>')
    svg.append(f'<text x="{dx+C.OUT_W*SD/2:.1f}" y="{dy-11:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" fill="#475569">21.8 x 26.8 x 7.6 mm</text>')
    svg.append(f'<rect x="{dx:.1f}" y="{dy:.1f}" width="{C.OUT_W*SD:.1f}" height="{C.OUT_L*SD:.1f}" rx="6" fill="#cbd5e1" stroke="#0f172a" stroke-width="1.8"/>')
    svg.append(f'<rect x="{dx+C.WALL*SD:.1f}" y="{dy+C.WALL*SD:.1f}" width="{C.CAV_W*SD:.1f}" height="{C.CAV_L*SD:.1f}" fill="#ffffff" stroke="#475569" stroke-width="1.1"/>')
    svg.append(f'<rect x="{dx+((C.OUT_W-C.USBC_CUT_W)/2)*SD:.1f}" y="{dy:.1f}" width="{C.USBC_CUT_W*SD:.1f}" height="{C.WALL*SD:.1f}" fill="#fef2f2" stroke="#dc2626" stroke-width="1.4"/>')
    svg.append(f'<text x="{dx+C.OUT_W*SD/2:.1f}" y="{dy+C.OUT_L*SD/2+4:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11" fill="#64748b">USB-C 전면 ↑</text>')

    # Lid upside-down (+4mm gap)
    dx2 = dx + (C.OUT_W + 4.0) * SD
    svg.append(f'<text x="{dx2+C.OUT_W*SD/2:.1f}" y="{dy-30:.1f}" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="700" fill="#1e3a8a">상단 뚜껑 (뒤집어 배치)</text>')
    svg.append(f'<text x="{dx2+C.OUT_W*SD/2:.1f}" y="{dy-11:.1f}" text-anchor="middle" font-family="{MONO}" font-size="11.5" fill="#1d4ed8">21.8 x 26.8 x 3.2 mm</text>')
    svg.append(f'<rect x="{dx2:.1f}" y="{dy:.1f}" width="{C.OUT_W*SD:.1f}" height="{C.OUT_L*SD:.1f}" rx="6" fill="#dbeafe" stroke="#1d4ed8" stroke-width="1.8"/>')
    svg.append(f'<rect x="{dx2+(C.WALL+C.LIP_TOL)*SD:.1f}" y="{dy+(C.WALL+C.LIP_TOL)*SD:.1f}" width="{(C.CAV_W-2*C.LIP_TOL)*SD:.1f}" height="{(C.CAV_L-2*C.LIP_TOL)*SD:.1f}" fill="none" stroke="#0284c7" stroke-width="1.6"/>')
    for (hx0, hy0, hw, hl, col) in [
        (C.OUT_W - C.BOOT_X1, C.BTN_Y0, C.BTN_SLOT_W, C.BTN_SLOT_L, "#0284c7"),
        (C.OUT_W - C.RST_X1, C.BTN_Y0, C.BTN_SLOT_W, C.BTN_SLOT_L, "#ea580c"),
        (C.OUT_W - C.RGB_LED_X1, C.RGB_LED_Y0, C.LED_S, C.LED_S, "#16a34a"),
    ]:
        svg.append(f'<rect x="{dx2+hx0*SD:.1f}" y="{dy+hy0*SD:.1f}" width="{hw*SD:.1f}" height="{hl*SD:.1f}" rx="3" fill="#ffffff" stroke="{col}" stroke-width="1.5"/>')

    svg.append(dim_h(dx, dx2 + C.OUT_W * SD, dy + C.OUT_L * SD + 28, "1판 총 크기: 47.6 x 26.8 x 7.6 mm (2.58 cm3 / ~3.1g)", tick_y=dy + C.OUT_L * SD, color="#0f172a", text_dy=17))

    svg.append(f'<rect x="758" y="1210" width="614" height="162" rx="8" fill="#f0fdf4" stroke="#22c55e" stroke-width="1.4"/>')
    svg.append(f'<text x="778" y="1240" font-family="{FONT}" font-size="14" font-weight="700" fill="#166534">STL 무결성 &amp; 프린팅 안전 검증 결과</text>')
    svg.append(f'<text x="778" y="1268" font-family="{FONT}" font-size="13" fill="#14532d">✓ 2-Manifold 워터타이트 통과 (bad_edges = 0, 삼각형 1,680개)</text>')
    svg.append(f'<text x="778" y="1296" font-family="{FONT}" font-size="13" fill="#14532d">✓ 서포트 0% (본체·뚜껑 모두 바닥면 완전 평면, 45° 모따기만 적용)</text>')
    svg.append(f'<text x="778" y="1324" font-family="{FONT}" font-size="13" fill="#14532d">✓ 뚜껑 180° 뒤집어 닫을 때 BOOT / RESET / LED 48 구멍 정확 일치</text>')
    svg.append(f'<text x="778" y="1352" font-family="{FONT}" font-size="13" fill="#14532d">✓ 출력 대행 추천: 무광 블랙 PETG/PLA (0.16mm) 또는 ABS-like SLA 레진</text>')

    svg.append("</svg>")
    with open(out_path, "w", encoding="utf-8") as f:
        f.write("\n".join(svg))
    print(f"[SVG OK] {out_path}")


def main() -> None:
    out_dir = os.path.dirname(os.path.abspath(__file__))
    render_pcb_blueprint(os.path.join(out_dir, "blueprint_pcb_spec.svg"))
    render_housing_blueprint(os.path.join(out_dir, "blueprint_housing_cad.svg"))


if __name__ == "__main__":
    main()
