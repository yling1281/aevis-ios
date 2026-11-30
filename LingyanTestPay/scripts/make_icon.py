#!/usr/bin/env python3
"""生成「零砚内测通」App 图标（纯 zlib 手写 PNG，无第三方依赖）。
构图：黑底 + 白色方形印章 + 黑色「零」字点阵（跟素材管理器 favicon 一致）。
iOS 会把图标裁成圆角方形，沿对角线可视半径约 0.42×边长，装饰都落在内圈。
输出 color type 2（RGB，无 alpha）。
用法: python3 make_icon.py <ResourcesDir>
"""
import os, struct, sys, zlib

SIZE = 1024


def render(size):
    rows = bytearray()
    c = size / 2.0
    box = size * 0.46          # 印章半边长（避开圆角裁切）
    bg = (11, 11, 13)
    seal = (242, 242, 242)
    ink = (11, 11, 13)

    # 粗笔画「零」：宝盖头 + 下部方框（10x10 点阵，可辨识）
    glyph = [
        "0011111100",
        "0111111110",
        "1100000011",
        "0011111100",
        "0110011010",
        "1100000011",
        "0011111100",
        "0001101000",
        "0010010100",
        "0110000110",
    ]
    gw = gh = 10
    cell = size * 0.58 / gw
    gx0 = c - gw * cell / 2
    gy0 = c - gh * cell / 2

    for y in range(size):
        rows.append(0)  # filter byte
        for x in range(size):
            col = bg
            if abs(x - c) <= box and abs(y - c) <= box:
                col = seal
                gx = int((x - gx0) / cell)
                gy = int((y - gy0) / cell)
                if 0 <= gx < gw and 0 <= gy < gh and glyph[gy][gx] == "1":
                    col = ink
            rows.extend(col)
    return bytes(rows)


def chunk(tag, data):
    return (struct.pack(">I", len(data)) + tag + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))


def write_png(path, size):
    raw = render(size)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", ihdr))
        f.write(chunk(b"IDAT", zlib.compress(raw, 9)))
        f.write(chunk(b"IEND", b""))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "."
    assets = os.path.join(out, "Assets.xcassets", "AppIcon.appiconset")
    os.makedirs(assets, exist_ok=True)
    write_png(os.path.join(assets, "AppIcon-1024.png"), SIZE)
    import json
    contents = {
        "images": [{"filename": "AppIcon-1024.png", "idiom": "universal",
                    "platform": "ios", "size": "1024x1024"}],
        "info": {"author": "xcode", "version": 1},
    }
    with open(os.path.join(assets, "Contents.json"), "w") as f:
        json.dump(contents, f, ensure_ascii=False, indent=2)
    print("icon written to", assets)


if __name__ == "__main__":
    main()
