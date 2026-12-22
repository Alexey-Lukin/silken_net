# SPDX-License-Identifier: AGPL-3.0-or-later
"""
HW.54 — the carrier of one TMAG3001A1 (WCSP) for the dendrometer's calibration session `[bench:dendro-cal]` and for «the
door to (В)», the same sensor on the pilot's trunk. The session calibrates the chip AS SOLDERED, so the board that was
calibrated is the board that goes to the tree. Procedure — docs/protocols/hardware/dendrometer_sensor_calibration_sheet.md
§2 (X–Y: the package edge-on to the wall; X–Z: flat); why X–Y — 01_03 §4 (в) (д)(е).

The generator is the source; the board, the project and the files under fab/ are its output (hardware design —
CERN-OHL-S-2.0 by the zone map in /NOTICE). Run it with the Python that ships inside KiCad 10:

    ~/Applications/KiCad/KiCad.app/Contents/Frameworks/Python.framework/Versions/3.9/bin/python3.9 -B \
        tools/pcb/hw54_tmag3001_carrier/build_board.py

(-B keeps __pycache__ out of KiCad.app — written bytecode breaks the bundle's code signature.)

Primary source: TI SLYS053C (TMAG3001, November 2023, revised May 2025):
  · Fig. 4-1 (top view): A1 VCC · A2 ADDR · B1 INT · B2 GND · C1 SDA · C2 SCL; ADDR tied to VCC answers at 35h.
  · Fig. 6-2: the Z element 0.338 mm from the die centre towards row A, 0.007 mm across; X 0.10 mm from Z in X, Y 0.099 mm
    from Z in Y, back towards the centre — so row A is the end the elements sit at, and Y is the farther one of the pair.
  · drawing 4224328/A (YBG0006): body 1.256–1.316 × 0.764–0.824 mm, 0.5 max high; land pattern ⌀0.23 on 0.4 pitch, NSMD
    with ≤ 0.05 mask clearance; stencil opening 0.25 at 0.1 mm.
  · Table 7-11, INT_CONFIG_1 bit 0 MASK_INT «Mask INT pin when INT connected to GND» — INT may be grounded; the firmware
    must set the bit (no driver exists yet).
  · §8.4: a ceramic capacitor of at least 0.01 µF.

Choices that are ours, each a knob below:
  • ROW A FACES THE WALL. On the die the long side is 0.014 mm nearer (`114` (2h) reads the pair by it); on a board the
    copper-to-edge rule counts from the outer PAD, and the end wins by ≈ 0.03 mm. The motion then runs along the chip's X
    and the wall's normal along its Y — the other way round than edge-on by the long side; write it into the protocol.
  • COPPER_EDGE 0.30 mm — the strictest of the fabs read on 2026-12-22 (AISLER 0.30, JLCPCB 0.20), so one file suits all.
  • MASK 0.035 mm a side, not 0.05: at 0.4 pitch 0.05 would leave a 0.07 mm dam between pads, 0.035 leaves AISLER's 0.10.
  • The capacitor stands on the chip's side, CAP_Y from the wall: the scale's field falls as e^(−2πz/P), so its nickel
    terminations sit in ≈ a tenth of the field the chip sees; the price is that mounted FLAT (X–Z) an 0402 may touch the
    wall before the chip does.
  • No pull-ups: the LoRa-E5 mini carries 4.7 kΩ on its I²C (02_04 §3.4).

⚠️ The wall edge must come out of the panel CLEAN — no tab, no mouse bite: what stands proud of it is taken from the gap.
"""
from __future__ import annotations

import csv
import io
import json
import re
import subprocess
import sys
from pathlib import Path

import pcbnew

HERE = Path(__file__).resolve().parent
KICAD = Path(pcbnew.__file__).resolve().parents[7]
FP_LIB = KICAD / "SharedSupport/footprints"
STEM = "hw54_tmag3001_carrier"
DATE = "2026-12-22"
STAMP = re.compile(r"\d{4}-\d\d-\d\d([T ])\d\d:\d\d:\d\d(?:[+-]\d\d:?\d\d)?")   # KiCad's run time in its outputs

WIDTH, LENGTH = 12.0, 22.0                  # mm; AISLER asks for more than 10 in both
PITCH, PAD, STENCIL = 0.4, 0.23, 0.25
COPPER_EDGE, MASK = 0.30, 0.035
CLEARANCE, FINE, TRACK = 0.125, 0.15, 0.25  # FINE ≤ 2/3 of the pad (TI SNVA009 §4.1)
VIA = (0.6, 0.3)
DIE_Y = PITCH + PAD / 2 + COPPER_EDGE + 0.005   # die centre from the wall edge; 0.005 keeps the DRC off its own rounding
ELEMENT = {"X": 0.338, "Y": 0.338 - 0.099}      # from the die centre towards row A
BODY = (0.824, 1.316)
CAP_Y, HOLE_Y, HEADER_Y, POUR_Y = 4.0, 10.0, 19.0, 2.0
WALL_MM, GAP_MM = 2.0, 3.0                      # mirrors: tools/cad/cem/radome.json · `114` GAP_REALISTIC_MM

BALLS = {"A1": "VCC", "A2": "VCC", "B1": "GND", "B2": "GND", "C1": "SDA", "C2": "SCL"}
HEADER = {"1": "VCC", "2": "SDA", "3": "SCL", "4": "GND"}


def mm(x: float) -> int:
    return pcbnew.FromMM(x)


def pt(x: float, y: float) -> pcbnew.VECTOR2I:
    return pcbnew.VECTOR2I(mm(x), mm(y))


def ball(name: str) -> tuple:
    return ((int(name[1]) - 1.5) * PITCH, DIE_Y + ("ABC".index(name[0]) - 1) * PITCH)


def line(parent, layer, a, b, width) -> None:
    s = pcbnew.PCB_SHAPE(parent)
    s.SetShape(pcbnew.SHAPE_T_SEGMENT)
    s.SetStart(pt(*a))
    s.SetEnd(pt(*b))
    s.SetLayer(layer)
    s.SetWidth(mm(width))
    parent.Add(s)


def box(parent, layer, x0, y0, x1, y1, width) -> None:
    corners = ((x0, y0), (x1, y0), (x1, y1), (x0, y1))
    for i in range(4):
        line(parent, layer, corners[i], corners[(i + 1) % 4], width)


def route(board, net, width, *points) -> None:
    for i in range(1, len(points)):
        t = pcbnew.PCB_TRACK(board)
        t.SetWidth(mm(width))
        t.SetStart(pt(*points[i - 1]))
        t.SetEnd(pt(*points[i]))
        t.SetLayer(pcbnew.F_Cu)
        t.SetNet(net)
        board.Add(t)


def via(board, at, net) -> None:
    v = pcbnew.PCB_VIA(board)
    v.SetPosition(pt(*at))
    v.SetWidth(mm(VIA[0]))
    v.SetDrill(mm(VIA[1]))
    v.SetNet(net)
    board.Add(v)


def text(board, s, at, layer, size=0.8) -> None:
    t = pcbnew.PCB_TEXT(board)
    t.SetText(s)
    t.SetPosition(pt(*at))
    t.SetLayer(layer)
    t.SetTextSize(pt(size, size))
    t.SetTextThickness(mm(0.15))
    t.SetMirrored(layer == pcbnew.B_SilkS)
    board.Add(t)


def sensor(board, nets) -> pcbnew.FOOTPRINT:
    fp = pcbnew.FOOTPRINT(board)
    fp.SetFPID(pcbnew.LIB_ID("SilkenNet", "TI_YBG0006_DSBGA-6_P0.4mm"))
    fp.SetReference("U1")
    fp.SetValue("TMAG3001A1YBGR")
    fp.SetAttributes(pcbnew.FP_SMD)
    fp.SetPosition(pt(0, DIE_Y))
    for name, net in BALLS.items():
        pad = pcbnew.PAD(fp)
        pad.SetNumber(name)
        pad.SetAttribute(pcbnew.PAD_ATTRIB_SMD)
        pad.SetShape(pcbnew.F_Cu, pcbnew.PAD_SHAPE_CIRCLE)
        pad.SetSize(pcbnew.F_Cu, pt(PAD, PAD))
        pad.SetLayerSet(pad.SMDMask())
        pad.SetLocalSolderMaskMargin(mm(MASK))
        pad.SetLocalSolderPasteMargin(mm((STENCIL - PAD) / 2))
        pad.SetPosition(pt(*ball(name)))
        pad.SetNet(nets[net])
        fp.Add(pad)
    w, h = BODY[0] / 2, BODY[1] / 2
    box(fp, pcbnew.F_Fab, -w, DIE_Y - h, w, DIE_Y + h, 0.05)
    box(fp, pcbnew.F_CrtYd, -w - 0.1, DIE_Y - h - 0.1, w + 0.1, DIE_Y + h + 0.1, 0.05)
    fp.Reference().SetVisible(False)
    fp.Value().SetVisible(False)
    board.Add(fp)
    return fp


def library(board, lib, name, ref, value, at, angle, nets) -> pcbnew.FOOTPRINT:
    fp = pcbnew.FootprintLoad(str(FP_LIB / f"{lib}.pretty"), name)
    fp.SetReference(ref)
    fp.SetValue(value)
    fp.SetOrientationDegrees(angle)
    fp.SetPosition(pt(*at))
    for pad in fp.Pads():
        if pad.GetNumber() in nets:
            pad.SetNet(nets[pad.GetNumber()])
    fp.Reference().SetVisible(False)
    fp.Value().SetVisible(False)
    board.Add(fp)
    return fp


def pad_at(fp, number) -> tuple:
    p = next(p for p in fp.Pads() if p.GetNumber() == number).GetPosition()
    return pcbnew.ToMM(p.x), pcbnew.ToMM(p.y)


def build() -> pcbnew.BOARD:
    pcbnew.KIID.SeedGenerator(3001)             # an unchanged board regenerates without a reshuffled diff
    board = pcbnew.BOARD()
    board.SetCopperLayerCount(2)
    tb = board.GetTitleBlock()
    tb.SetTitle("HW.54 TMAG3001A1 carrier — row A to the wall")
    tb.SetCompany("SilkenNet")
    tb.SetRevision("1")
    tb.SetDate(DATE)
    board.GetDesignSettings().SetBoardThickness(mm(1.6))
    nets = {}
    for n in ("GND", "VCC", "SDA", "SCL"):
        nets[n] = pcbnew.NETINFO_ITEM(board, n)
        board.Add(nets[n])
    box(board, pcbnew.Edge_Cuts, -WIDTH / 2, 0, WIDTH / 2, LENGTH, 0.1)

    sensor(board, nets)
    cap = library(board, "Capacitor_SMD", "C_0402_1005Metric", "C1", "0.1uF", (-1.9, CAP_Y), 180,
                  {"1": nets["VCC"], "2": nets["GND"]})
    header = library(board, "Connector_PinHeader_2.54mm", "PinHeader_1x04_P2.54mm_Vertical", "J1", "1x04 2.54",
                     (-3.81, HEADER_Y), 90, {k: nets[v] for k, v in HEADER.items()})
    for i, x in enumerate((-3.8, 3.8), 1):
        library(board, "MountingHole", "MountingHole_2.2mm_M2", f"H{i}", "M2", (x, HOLE_Y), 0, {})
    if pad_at(cap, "1")[0] < pad_at(cap, "2")[0] or pad_at(header, "1")[0] > pad_at(header, "4")[0]:
        raise SystemExit("a library part turned the wrong way round")

    side = 0.75                                 # where the wall-side balls' lines turn away from the wall
    # the thin line itself turns the corner: a TRACK-wide end here would stand 0.295 mm from the wall edge
    route(board, nets["VCC"], FINE, ball("A2"), ball("A1"), (-side, ball("A1")[1]), (-side, DIE_Y))
    route(board, nets["VCC"], TRACK, (-side, DIE_Y), (-side, 15.0), (-3.81, 15.0 + 3.81 - side), pad_at(header, "1"))
    route(board, nets["VCC"], TRACK, (-side, CAP_Y), pad_at(cap, "1"))
    route(board, nets["GND"], FINE, ball("B1"), ball("B2"), (side, ball("B2")[1]))
    route(board, nets["GND"], TRACK, (side, ball("B2")[1]), (side, POUR_Y + 0.8))
    via(board, (side, POUR_Y + 0.8), nets["GND"])
    route(board, nets["GND"], TRACK, pad_at(cap, "2"), (-3.4, CAP_Y))
    via(board, (-3.4, CAP_Y), nets["GND"])
    for name, pin in (("C1", "2"), ("C2", "3")):
        net, (bx, by), (hx, hy) = nets[BALLS[name]], ball(name), pad_at(header, pin)
        route(board, net, FINE, (bx, by), (bx, 16.0), (hx, 16.0 + abs(hx - bx)), (hx, hy))

    pour = pcbnew.ZONE(board)
    pour.SetLayer(pcbnew.B_Cu)
    outline = pour.Outline()
    outline.NewOutline()
    for x, y in ((-WIDTH / 2, POUR_Y), (WIDTH / 2, POUR_Y), (WIDTH / 2, LENGTH), (-WIDTH / 2, LENGTH)):
        outline.Append(mm(x), mm(y))
    pour.SetNet(nets["GND"])
    pour.SetLocalClearance(mm(0.3))
    pour.SetMinThickness(mm(0.25))
    board.Add(pour)

    for number, net in HEADER.items():
        text(board, net, (pad_at(header, number)[0], HEADER_Y + 2.15), pcbnew.F_SilkS)
    # Pin 1: the 2 × 3 grid is the same after half a turn, so a chip set backwards lands on six good pads and no DRC sees
    # it — the dot beside A1 is the only mark a person has.
    dot = pcbnew.PCB_SHAPE(board)
    dot.SetShape(pcbnew.SHAPE_T_CIRCLE)
    dot.SetCenter(pt(-1.25, ball("A1")[1] + 0.05))
    dot.SetEnd(pt(-1.25 + 0.15, ball("A1")[1] + 0.05))
    dot.SetFilled(True)
    dot.SetWidth(0)
    dot.SetLayer(pcbnew.F_SilkS)
    board.Add(dot)
    text(board, "WALL", (3.6, 0.9), pcbnew.F_SilkS)
    text(board, "TMAG3001A1", (0, 7.0), pcbnew.B_SilkS, 1.0)
    text(board, "I2C 35h", (0, 13.5), pcbnew.B_SilkS, 1.0)
    pcbnew.ZONE_FILLER(board).Fill(board.Zones())
    return board


def project() -> str:
    """The DRC reads its rules from the project: AISLER's 2-layer ENIG set (2026-12-22), the strictest of the fabs read."""
    return json.dumps({
        "board": {"design_settings": {"rules": {
            "min_clearance": CLEARANCE, "min_track_width": 0.125, "min_copper_edge_clearance": COPPER_EDGE,
            "min_through_hole_diameter": 0.25, "min_hole_to_hole": 0.3, "min_via_annular_width": 0.1,
            "min_hole_clearance": 0.25, "solder_mask_to_copper_clearance": 0.0},
            "rule_severities": {"lib_footprint_issues": "ignore", "lib_footprint_mismatch": "ignore"}}},
        "meta": {"filename": f"{STEM}.kicad_pro", "version": 3},
        "net_settings": {"classes": [{"name": "Default", "clearance": CLEARANCE, "track_width": TRACK,
                                      "via_diameter": VIA[0], "via_drill": VIA[1]}], "meta": {"version": 4}},
    }, indent=2) + "\n"


def cli(*args: str) -> None:
    subprocess.run([str(KICAD / "MacOS/kicad-cli"), "pcb", *args], check=True, capture_output=True, text=True)


def drc(board_file: Path, fab: Path) -> None:
    report = fab / "drc.json"
    cli("drc", "--format", "json", "--units", "mm", "--severity-all", "--output", str(report), str(board_file))
    data = json.loads(report.read_text())
    bad = data.get("violations", []) + data.get("unconnected_items", [])
    report.unlink()
    if bad:
        raise SystemExit("DRC failed:\n  " + "\n  ".join(
            f"{v['severity']} {v['type']}: {v['description']} @ {[i.get('pos') for i in v.get('items', [])]}" for v in bad))


def fabrication(board_file: Path, fab: Path) -> None:
    gerbers = fab / "gerbers"
    gerbers.mkdir(parents=True, exist_ok=True)
    for old in gerbers.iterdir():
        old.unlink()
    cli("export", "gerbers", "--no-x2", "--layers", "F.Cu,B.Cu,F.Paste,F.SilkS,B.SilkS,F.Mask,B.Mask,Edge.Cuts",
        "--output", f"{gerbers}/", str(board_file))
    cli("export", "drill", "--format", "excellon", "--output", f"{gerbers}/", str(board_file))
    for f in gerbers.iterdir():
        f.write_text(STAMP.sub(rf"{DATE}\g<1>00:00:00", f.read_text()))
    cpl = fab / f"{STEM}_cpl.csv"
    cli("export", "pos", "--format", "csv", "--units", "mm", "--side", "front", "--smd-only", "--output", str(cpl), str(board_file))
    rows = list(csv.DictReader(io.StringIO(cpl.read_text())))
    with cpl.open("w", newline="") as f:        # the columns fabs ask for, as in hw9_stack_test_decks
        w = csv.writer(f, lineterminator="\n")
        w.writerow(("Designator", "Mid X", "Mid Y", "Layer", "Rotation"))
        for r in rows:
            w.writerow((r["Ref"], f"{float(r['PosX']):.4f}mm", f"{float(r['PosY']):.4f}mm", "Top", f"{float(r['Rot']):.0f}"))
    with (fab / f"{STEM}_bom.csv").open("w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(("Designator", "Qty", "Footprint", "Manufacturer", "Part", "Fit"))
        w.writerow(("U1", 1, "YBG0006 (DSBGA-6, 0.4 mm)", "Texas Instruments", "TMAG3001A1YBGR", "assembler"))
        w.writerow(("C1", 1, "0402", "Murata", "GRM155R71H104ME14D", "assembler"))   # the part TI's own EVM names (SLYU066A)
        w.writerow(("J1", 1, "1x04 2.54 mm", "—", "pin header or wires", "by hand"))


def reach(board: pcbnew.BOARD) -> dict:
    """What the board leaves of the design gap — read off the PLACED pads, not off the constants above."""
    u1 = next(f for f in board.GetFootprints() if f.GetReference() == "U1")
    centre = pcbnew.ToMM(u1.GetPosition().y)
    copper = min(pcbnew.ToMM(p.GetPosition().y) for p in u1.Pads()) - PAD / 2
    far = max(centre - e for e in ELEMENT.values())
    return {"copper_to_edge": copper, "element_to_edge": far, "min_gap": WALL_MM + far, "left_at_3mm": GAP_MM - WALL_MM - far}


def main() -> int:
    board_file, pro = HERE / f"{STEM}.kicad_pcb", HERE / f"{STEM}.kicad_pro"
    fab = HERE / "fab"
    fab.mkdir(exist_ok=True)
    board = build()
    board.Save(str(board_file))
    pro.write_text(project())
    try:
        drc(board_file, fab)
    except SystemExit:
        board_file.unlink()                     # a board that failed DRC is not left in the tree
        pro.unlink()
        raise
    fabrication(board_file, fab)
    r = reach(board)
    print(f"wrote {STEM} — DRC clean; copper to the wall edge {r['copper_to_edge']:.3f}, the farther element of X–Y "
          f"{r['element_to_edge']:.3f}, smallest gap behind a {WALL_MM} mm wall {r['min_gap']:.3f}, left of {GAP_MM} mm for "
          f"the scale's clearance, the holder and the outline tolerance {r['left_at_3mm']:.3f} mm")
    return 0


if __name__ == "__main__":
    sys.exit(main())
