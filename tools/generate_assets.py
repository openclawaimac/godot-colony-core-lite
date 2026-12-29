#!/usr/bin/env python3
"""Generates cohesive 32x32 top-down pixel-art sprite atlas and CC0 WAV audio
for Colony Core demos. All assets are original work released under CC0-1.0."""

import math
import os
import struct
import wave
from PIL import Image, ImageDraw

OUT_SPRITES = "demo/assets/sprites"
OUT_AUDIO = "demo/assets/audio"
os.makedirs(OUT_SPRITES, exist_ok=True)
os.makedirs(OUT_AUDIO, exist_ok=True)

TILE = 32
COLS = 8
ROWS = 6
ATLAS_W = COLS * TILE
ATLAS_H = ROWS * TILE

# Cohesive warm frontier palette (inspired by classic cozy/tactical colony sims)
PAL = {
    "outline": (30, 32, 38, 255),
    "shadow": (18, 22, 26, 95),
    "grass_a": (106, 146, 94, 255),
    "grass_b": (96, 136, 86, 255),
    "grass_hi": (126, 166, 110, 255),
    "dirt_a": (168, 139, 102, 255),
    "dirt_b": (154, 126, 91, 255),
    "dirt_hi": (184, 156, 118, 255),
    "floor_wood": (162, 118, 76, 255),
    "floor_wood_d": (134, 94, 58, 255),
    "floor_wood_hi": (186, 140, 94, 255),
    "stone_base": (118, 124, 134, 255),
    "stone_dark": (82, 88, 98, 255),
    "stone_hi": (154, 160, 170, 255),
    "stone_top": (138, 144, 154, 255),
    "wood_bark": (112, 74, 44, 255),
    "wood_mid": (152, 104, 62, 255),
    "wood_hi": (192, 142, 92, 255),
    "metal_dark": (68, 76, 88, 255),
    "metal_mid": (122, 134, 150, 255),
    "metal_hi": (186, 198, 212, 255),
    "ember": (244, 132, 48, 255),
    "ember_hi": (255, 214, 92, 255),
    "copper": (198, 124, 68, 255),
    "skin": (238, 194, 158, 255),
    "skin_s": (208, 160, 126, 255),
    "hair": (74, 50, 36, 255),
    "tunic_blue": (72, 126, 184, 255),
    "tunic_blue_d": (48, 92, 144, 255),
    "tunic_amber": (208, 144, 56, 255),
    "tunic_amber_d": (164, 106, 36, 255),
    "tunic_green": (78, 152, 102, 255),
    "tunic_green_d": (52, 114, 74, 255),
    "tunic_red": (192, 82, 74, 255),
    "tunic_red_d": (146, 54, 48, 255),
    "blueprint": (84, 178, 242, 175),
    "blueprint_hi": (164, 224, 255, 235),
    "stockpile": (196, 168, 92, 160),
    "food_red": (214, 78, 68, 255),
    "food_gold": (236, 188, 76, 255),
    "bed_cloth": (96, 132, 184, 255),
    "bed_pillow": (238, 234, 224, 255),
}

atlas = Image.new("RGBA", (ATLAS_W, ATLAS_H), (0, 0, 0, 0))


def cell(cx: int, cy: int):
    img = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    return img, ImageDraw.Draw(img), cx * TILE, cy * TILE


def paste_cell(img: Image.Image, ox: int, oy: int):
    atlas.paste(img, (ox, oy))


def draw_grass(cx: int, cy: int, variant: int = 0):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([0, 0, 31, 31], fill=PAL["grass_a"] if variant == 0 else PAL["grass_b"])
    tufts = [(4, 6), (18, 4), (25, 14), (9, 22), (21, 26), (13, 12)] if variant == 0 else [(7, 9), (22, 7), (14, 18), (5, 26), (26, 22)]
    for x, y in tufts:
        d.rectangle([x, y, x + 2, y + 1], fill=PAL["grass_hi"])
        d.point((x + 1, y + 2), fill=PAL["grass_b"] if variant == 0 else PAL["grass_a"])
    paste_cell(img, ox, oy)


def draw_dirt(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([0, 0, 31, 31], fill=PAL["dirt_a"])
    for x, y in [(5, 5), (20, 8), (11, 17), (25, 21), (8, 26), (17, 27)]:
        d.rectangle([x, y, x + 2, y + 1], fill=PAL["dirt_b"])
    for x, y in [(13, 6), (6, 15), (23, 13), (15, 23)]:
        d.point((x, y), fill=PAL["dirt_hi"])
    paste_cell(img, ox, oy)


def draw_wood_floor(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([0, 0, 31, 31], fill=PAL["floor_wood"])
    for y in range(0, 32, 8):
        d.line([(0, y), (31, y)], fill=PAL["floor_wood_d"])
        d.line([(0, y + 1), (31, y + 1)], fill=PAL["floor_wood_hi"])
    for x, y in [(10, 0), (22, 8), (6, 16), (18, 24)]:
        d.line([(x, y), (x, y + 7)], fill=PAL["floor_wood_d"])
    paste_cell(img, ox, oy)


def draw_stone_wall(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    # Top-down 2.5D stone wall with bevelled cap and mortared bricks
    d.rectangle([0, 0, 31, 31], fill=PAL["stone_dark"])
    d.rectangle([1, 1, 30, 19], fill=PAL["stone_top"])
    d.line([(1, 1), (30, 1)], fill=PAL["stone_hi"])
    d.line([(1, 2), (30, 2)], fill=PAL["stone_hi"])
    # Front face bricks
    d.rectangle([1, 20, 30, 30], fill=PAL["stone_base"])
    d.line([(1, 20), (30, 20)], fill=PAL["stone_dark"])
    d.line([(1, 25), (30, 25)], fill=PAL["stone_dark"])
    for x in (10, 21):
        d.line([(x, 20), (x, 25)], fill=PAL["stone_dark"])
    for x in (6, 16, 26):
        d.line([(x, 25), (x, 30)], fill=PAL["stone_dark"])
    # Top mortar seams
    d.line([(1, 10), (30, 10)], fill=PAL["stone_base"])
    d.line([(15, 2), (15, 10)], fill=PAL["stone_base"])
    d.line([(8, 10), (8, 19)], fill=PAL["stone_base"])
    d.line([(23, 10), (23, 19)], fill=PAL["stone_base"])
    paste_cell(img, ox, oy)


def draw_wood_wall(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([0, 0, 31, 31], fill=PAL["wood_bark"])
    d.rectangle([1, 1, 30, 19], fill=PAL["wood_hi"])
    for x in range(4, 30, 6):
        d.line([(x, 1), (x, 19)], fill=PAL["wood_mid"])
    d.rectangle([1, 20, 30, 30], fill=PAL["wood_mid"])
    d.line([(1, 20), (30, 20)], fill=PAL["wood_bark"])
    for x in range(5, 30, 6):
        d.line([(x, 20), (x, 30)], fill=PAL["wood_bark"])
    paste_cell(img, ox, oy)


def draw_door(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    # Stone frame + timber door with copper hinge/handle
    d.rectangle([0, 0, 31, 31], fill=PAL["floor_wood"])
    d.rectangle([0, 10, 4, 22], fill=PAL["stone_top"], outline=PAL["outline"])
    d.rectangle([27, 10, 31, 22], fill=PAL["stone_top"], outline=PAL["outline"])
    d.rectangle([4, 12, 27, 20], fill=PAL["wood_mid"], outline=PAL["outline"])
    d.line([(5, 13), (26, 13)], fill=PAL["wood_hi"])
    d.rectangle([21, 15, 24, 17], fill=PAL["copper"])
    d.rectangle([6, 14, 8, 18], fill=PAL["metal_dark"])
    paste_cell(img, ox, oy)


def draw_stockpile_tile(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([2, 2, 29, 29], fill=(196, 168, 92, 55))
    c = (232, 204, 118, 220)
    # Corner brackets
    for x0, y0, dx, dy in [(2, 2, 6, 6), (29, 2, -6, 6), (2, 29, 6, -6), (29, 29, -6, -6)]:
        d.line([(x0, y0), (x0 + dx, y0)], fill=c, width=2)
        d.line([(x0, y0), (x0, y0 + dy)], fill=c, width=2)
    paste_cell(img, ox, oy)


def draw_blueprint_tile(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([2, 2, 29, 29], fill=PAL["blueprint"], outline=PAL["blueprint_hi"])
    for i in range(6, 28, 6):
        d.line([(i, 3), (i, 28)], fill=(164, 224, 255, 80))
        d.line([(3, i), (28, i)], fill=(164, 224, 255, 80))
    d.line([(6, 6), (25, 25)], fill=PAL["blueprint_hi"])
    d.line([(25, 6), (6, 25)], fill=PAL["blueprint_hi"])
    paste_cell(img, ox, oy)


# Row 0: Terrain & walls
draw_grass(0, 0, 0)
draw_grass(1, 0, 1)
draw_dirt(2, 0)
draw_wood_floor(3, 0)
draw_stone_wall(4, 0)
draw_wood_wall(5, 0)
draw_door(6, 0)
draw_stockpile_tile(7, 0)


# Row 1: Resources (wood, plank, stone, ore, iron, food, meal, blueprint)
def draw_wood_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([5, 19, 27, 27], fill=PAL["shadow"])
    for dy in (0, -5):
        d.rounded_rectangle([6, 15 + dy, 25, 22 + dy], radius=3, fill=PAL["wood_mid"], outline=PAL["outline"])
        d.line([(8, 17 + dy), (22, 17 + dy)], fill=PAL["wood_hi"])
        d.ellipse([21, 15 + dy, 26, 22 + dy], fill=PAL["wood_hi"], outline=PAL["outline"])
    paste_cell(img, ox, oy)


def draw_plank_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([5, 20, 27, 27], fill=PAL["shadow"])
    for dy in (0, -4, -8):
        d.rectangle([5, 18 + dy, 26, 22 + dy], fill=PAL["wood_hi"], outline=PAL["outline"])
        d.line([(6, 19 + dy), (25, 19 + dy)], fill=(224, 178, 122, 255))
    paste_cell(img, ox, oy)


def draw_stone_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([5, 19, 27, 27], fill=PAL["shadow"])
    d.polygon([(7, 22), (9, 13), (18, 10), (25, 15), (24, 23), (14, 24)], fill=PAL["stone_base"], outline=PAL["outline"])
    d.polygon([(9, 13), (18, 10), (21, 15), (12, 17)], fill=PAL["stone_hi"])
    paste_cell(img, ox, oy)


def draw_ore_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([5, 19, 27, 27], fill=PAL["shadow"])
    d.polygon([(6, 22), (10, 12), (20, 11), (26, 17), (23, 24), (11, 24)], fill=PAL["stone_dark"], outline=PAL["outline"])
    for px, py in [(11, 15), (17, 14), (19, 19), (13, 20)]:
        d.rectangle([px, py, px + 3, py + 2], fill=PAL["copper"])
        d.point((px + 1, py), fill=PAL["ember_hi"])
    paste_cell(img, ox, oy)


def draw_iron_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([5, 20, 27, 27], fill=PAL["shadow"])
    d.polygon([(6, 22), (9, 15), (23, 15), (26, 22)], fill=PAL["metal_mid"], outline=PAL["outline"])
    d.polygon([(9, 15), (23, 15), (21, 18), (11, 18)], fill=PAL["metal_hi"])
    d.polygon([(10, 14), (12, 9), (20, 9), (22, 14)], fill=PAL["metal_mid"], outline=PAL["outline"])
    d.line([(12, 10), (19, 10)], fill=PAL["metal_hi"])
    paste_cell(img, ox, oy)


def draw_food_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([6, 20, 26, 27], fill=PAL["shadow"])
    d.ellipse([8, 12, 23, 24], fill=PAL["food_red"], outline=PAL["outline"])
    d.ellipse([11, 14, 15, 18], fill=(246, 134, 124, 255))
    d.line([(16, 12), (18, 8)], fill=PAL["wood_bark"], width=2)
    d.ellipse([17, 8, 22, 12], fill=PAL["grass_hi"], outline=PAL["outline"])
    paste_cell(img, ox, oy)


def draw_meal_item(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([5, 20, 27, 27], fill=PAL["shadow"])
    d.ellipse([6, 14, 26, 25], fill=PAL["bed_pillow"], outline=PAL["outline"])
    d.ellipse([9, 16, 23, 22], fill=PAL["food_gold"], outline=PAL["wood_mid"])
    d.ellipse([13, 17, 19, 20], fill=PAL["food_red"])
    paste_cell(img, ox, oy)


draw_wood_item(0, 1)
draw_plank_item(1, 1)
draw_stone_item(2, 1)
draw_ore_item(3, 1)
draw_iron_item(4, 1)
draw_food_item(5, 1)
draw_meal_item(6, 1)
draw_blueprint_tile(7, 1)


# Row 2: Workstations & Furniture (sawmill, smithy, kitchen, bed, crate, torch, tree, rock_node)
def draw_sawmill(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([3, 23, 29, 30], fill=PAL["shadow"])
    d.rectangle([4, 9, 27, 26], fill=PAL["wood_mid"], outline=PAL["outline"])
    d.rectangle([6, 11, 25, 22], fill=PAL["wood_hi"])
    # Circular saw blade
    d.ellipse([11, 12, 21, 22], fill=PAL["metal_hi"], outline=PAL["outline"])
    d.ellipse([15, 16, 17, 18], fill=PAL["metal_dark"])
    d.line([(5, 16), (26, 16)], fill=PAL["wood_bark"])
    paste_cell(img, ox, oy)


def draw_smithy(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([3, 23, 29, 30], fill=PAL["shadow"])
    d.rectangle([4, 7, 27, 25], fill=PAL["stone_dark"], outline=PAL["outline"])
    d.rectangle([6, 9, 25, 21], fill=PAL["stone_base"])
    # Glowing forge pit
    d.ellipse([8, 10, 18, 18], fill=PAL["ember"], outline=PAL["outline"])
    d.ellipse([10, 12, 16, 16], fill=PAL["ember_hi"])
    # Anvil
    d.rectangle([19, 13, 25, 19], fill=PAL["metal_dark"], outline=PAL["outline"])
    d.line([(20, 14), (24, 14)], fill=PAL["metal_hi"])
    paste_cell(img, ox, oy)


def draw_kitchen(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([3, 23, 29, 30], fill=PAL["shadow"])
    d.rectangle([4, 8, 27, 26], fill=PAL["metal_dark"], outline=PAL["outline"])
    d.rectangle([6, 10, 25, 23], fill=PAL["metal_mid"])
    d.ellipse([8, 12, 16, 20], fill=PAL["ember"], outline=PAL["outline"])
    d.ellipse([17, 13, 24, 20], fill=PAL["copper"], outline=PAL["outline"])
    paste_cell(img, ox, oy)


def draw_bed(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.rectangle([5, 3, 26, 29], fill=PAL["wood_mid"], outline=PAL["outline"])
    d.rectangle([7, 5, 24, 27], fill=PAL["bed_cloth"])
    d.rectangle([8, 6, 23, 12], fill=PAL["bed_pillow"], outline=PAL["stone_base"])
    d.line([(7, 14), (24, 14)], fill=PAL["bed_pillow"], width=2)
    paste_cell(img, ox, oy)


def draw_tree(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([6, 22, 26, 30], fill=PAL["shadow"])
    d.rectangle([13, 17, 18, 27], fill=PAL["wood_bark"], outline=PAL["outline"])
    d.ellipse([5, 4, 27, 22], fill=(64, 114, 62, 255), outline=PAL["outline"])
    d.ellipse([8, 6, 23, 17], fill=(92, 146, 82, 255))
    d.ellipse([11, 7, 18, 12], fill=PAL["grass_hi"])
    paste_cell(img, ox, oy)


def draw_rock_node(cx: int, cy: int):
    img, d, ox, oy = cell(cx, cy)
    d.ellipse([4, 21, 28, 29], fill=PAL["shadow"])
    d.polygon([(5, 24), (8, 10), (17, 6), (26, 12), (27, 24), (15, 26)], fill=PAL["stone_base"], outline=PAL["outline"])
    d.polygon([(8, 10), (17, 6), (21, 13), (12, 16)], fill=PAL["stone_hi"])
    paste_cell(img, ox, oy)


draw_sawmill(0, 2)
draw_smithy(1, 2)
draw_kitchen(2, 2)
draw_bed(3, 2)
draw_tree(4, 2)
draw_rock_node(5, 2)


# Row 3 & 4: Colonists (4 role tunic colors x 4 states: idle, walkA, work, sleep)
ROLES = [
    (PAL["tunic_blue"], PAL["tunic_blue_d"]),
    (PAL["tunic_amber"], PAL["tunic_amber_d"]),
    (PAL["tunic_green"], PAL["tunic_green_d"]),
    (PAL["tunic_red"], PAL["tunic_red_d"]),
]


def draw_colonist(cx: int, cy: int, tunic, tunic_d, pose: int):
    img, d, ox, oy = cell(cx, cy)
    # Shadow
    d.ellipse([8, 23, 24, 29], fill=PAL["shadow"])
    bob = -1 if pose == 1 else (1 if pose == 2 else 0)
    # Feet
    lx = 11 if pose != 1 else 9
    rx = 18 if pose != 1 else 20
    d.rectangle([lx, 23, lx + 3, 26], fill=PAL["wood_bark"], outline=PAL["outline"])
    d.rectangle([rx, 23, rx + 3, 26], fill=PAL["wood_bark"], outline=PAL["outline"])
    # Body / tunic
    d.rounded_rectangle([9, 14 + bob, 23, 24 + bob], radius=3, fill=tunic, outline=PAL["outline"])
    d.rectangle([10, 20 + bob, 22, 23 + bob], fill=tunic_d)
    # Arms
    if pose == 2:
        # Working: tool raised
        d.rectangle([22, 11 + bob, 26, 17 + bob], fill=PAL["skin"], outline=PAL["outline"])
        d.line([(25, 6 + bob), (25, 16 + bob)], fill=PAL["wood_bark"], width=2)
        d.rectangle([23, 5 + bob, 28, 8 + bob], fill=PAL["metal_hi"], outline=PAL["outline"])
    else:
        d.rectangle([7, 15 + bob, 10, 21 + bob], fill=PAL["skin"], outline=PAL["outline"])
        d.rectangle([22, 15 + bob, 25, 21 + bob], fill=PAL["skin"], outline=PAL["outline"])
    # Head
    d.ellipse([10, 5 + bob, 22, 16 + bob], fill=PAL["skin"], outline=PAL["outline"])
    # Hair cap
    d.pieslice([10, 4 + bob, 22, 14 + bob], 180, 360, fill=PAL["hair"], outline=PAL["outline"])
    # Eyes (closed if sleeping pose == 3)
    if pose == 3:
        d.line([(13, 11 + bob), (15, 11 + bob)], fill=PAL["outline"])
        d.line([(17, 11 + bob), (19, 11 + bob)], fill=PAL["outline"])
        # Small Zzz badge
        d.line([(23, 4), (27, 4), (23, 8), (27, 8)], fill=(190, 225, 255, 255))
    else:
        d.point((14, 11 + bob), fill=PAL["outline"])
        d.point((18, 11 + bob), fill=PAL["outline"])
    paste_cell(img, ox, oy)


for r_idx, (tc, td) in enumerate(ROLES):
    for p_idx in range(4):
        draw_colonist(p_idx + (r_idx % 2) * 4, 3 + (r_idx // 2), tc, td, p_idx)

atlas_path = os.path.join(OUT_SPRITES, "colony_atlas.png")
atlas.save(atlas_path)
print("Saved", atlas_path, atlas.size)


# --- Synthesize clean CC0 WAV SFX and gentle ambient loop ---
SR = 22050


def write_wav(path: str, samples):
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SR)
        frames = bytearray()
        for s in samples:
            v = max(-1.0, min(1.0, s))
            frames += struct.pack("<h", int(v * 32767))
        wf.writeframes(bytes(frames))


def gen_pickup():
    dur = 0.09
    n = int(SR * dur)
    out = []
    for i in range(n):
        t = i / SR
        env = math.exp(-t * 32.0)
        freq = 320.0 + 480.0 * (t / dur)
        out.append(0.35 * env * math.sin(2.0 * math.pi * freq * t))
    return out


def gen_drop():
    dur = 0.10
    n = int(SR * dur)
    out = []
    for i in range(n):
        t = i / SR
        env = math.exp(-t * 36.0)
        freq = 280.0 - 150.0 * (t / dur)
        out.append(0.38 * env * math.sin(2.0 * math.pi * freq * t))
    return out


def gen_complete():
    dur = 0.28
    n = int(SR * dur)
    out = []
    for i in range(n):
        t = i / SR
        f1 = 523.25 if t < 0.11 else 659.25
        env = math.exp(-(t if t < 0.11 else t - 0.11) * 14.0)
        out.append(0.28 * env * (math.sin(2.0 * math.pi * f1 * t) + 0.35 * math.sin(4.0 * math.pi * f1 * t)))
    return out


def gen_click():
    dur = 0.045
    n = int(SR * dur)
    out = []
    for i in range(n):
        t = i / SR
        env = math.exp(-t * 80.0)
        out.append(0.28 * env * math.sin(2.0 * math.pi * 880.0 * t))
    return out


def gen_ambience():
    # Soft warm 4-second seamless pastoral drone/breeze loop
    dur = 4.0
    n = int(SR * dur)
    out = []
    for i in range(n):
        t = i / SR
        # Seamless harmonics (integer cycles over 4.0 s)
        lfo = 0.65 + 0.35 * math.sin(2.0 * math.pi * 0.25 * t)
        pad = (
            0.055 * math.sin(2.0 * math.pi * 130.75 * t)
            + 0.040 * math.sin(2.0 * math.pi * 196.00 * t)
            + 0.025 * math.sin(2.0 * math.pi * 261.50 * t)
        )
        out.append(pad * lfo)
    return out


write_wav(os.path.join(OUT_AUDIO, "sfx_pickup.wav"), gen_pickup())
write_wav(os.path.join(OUT_AUDIO, "sfx_drop.wav"), gen_drop())
write_wav(os.path.join(OUT_AUDIO, "sfx_complete.wav"), gen_complete())
write_wav(os.path.join(OUT_AUDIO, "sfx_click.wav"), gen_click())
write_wav(os.path.join(OUT_AUDIO, "ambience_colony.wav"), gen_ambience())
print("Saved 5 WAV files in", OUT_AUDIO)
