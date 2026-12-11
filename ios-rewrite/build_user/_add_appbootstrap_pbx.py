#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 `Core/AppBootstrap.swift` 注入 `AevisApp.xcodeproj/project.pbxproj`（幂等）。

为什么必须有这一步：`project.pbxproj` 是手写/脚本生成的，磁盘上有这个 .swift
不代表 Xcode 会编它。新文件要**四处**同时存在，缺一处 macOS runner 就报
`Build input file cannot be found`：

  1. `PBXBuildFile`             —— A10000000000000000000070
  2. `PBXFileReference`         —— B10000000000000000000070
  3. `PBXGroup`（Core）children —— 让 Xcode 侧边栏能看到
  4. `PBXSourcesBuildPhase`     —— 真正参与编译

锚点选 `HotConfig.swift`：它就在 `Core/` 里，四处都在，顺序贴着它最稳
（Core group / Sources 阶段都按文件排列，插在邻居后面不会打乱结构）。

用法：python build_user/_add_appbootstrap_pbx.py [工程根，默认上一级]
退出码 0 = 已经注入（含「本来就有」）。
"""
import io
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(HERE)
PBX = os.path.join(ROOT, "AevisApp.xcodeproj", "project.pbxproj")

BUILD_ID = "A10000000000000000000070"
FILE_ID = "B10000000000000000000070"
NAME = "AppBootstrap.swift"

BUILD_LINE = "\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n" % (
    BUILD_ID, NAME, FILE_ID, NAME)
FILE_LINE = ("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = "
             "sourcecode.swift; path = %s; sourceTree = \"<group>\"; };\n" % (FILE_ID, NAME, NAME))
GROUP_LINE = "\t\t\t\t%s /* %s */,\n" % (FILE_ID, NAME)
SOURCES_LINE = "\t\t\t\t%s /* %s in Sources */,\n" % (BUILD_ID, NAME)


def insert_after(src, anchor, line, what):
    """在 anchor 那行之后插入 line；anchor 必须唯一出现。"""
    n = src.count(anchor)
    if n != 1:
        raise SystemExit("[FAIL] 锚点 %s 出现 %d 次（应为 1），拒绝盲插" % (what, n))
    idx = src.index(anchor) + len(anchor)
    return src[:idx] + line + src[idx:]


def main():
    with io.open(PBX, "r", encoding="utf-8", newline="") as f:
        src = f.read()

    if NAME in src:
        print("[SKIP] %s 已在 pbxproj 里，无需重复注入" % NAME)
        return 0

    checks = [
        # (锚点文本, 待插入行, 说明)
        ("\t\tA10000000000000000000060 /* HotConfig.swift in Sources */ = "
         "{isa = PBXBuildFile; fileRef = B10000000000000000000060 /* HotConfig.swift */; };\n",
         BUILD_LINE, "PBXBuildFile"),
        ("\t\tB10000000000000000000060 /* HotConfig.swift */ = {isa = PBXFileReference; "
         "lastKnownFileType = sourcecode.swift; path = HotConfig.swift; sourceTree = \"<group>\"; };\n",
         FILE_LINE, "PBXFileReference"),
        ("\t\t\t\tB10000000000000000000060 /* HotConfig.swift */,\n",
         GROUP_LINE, "Core group children"),
        ("\t\t\t\tA10000000000000000000060 /* HotConfig.swift in Sources */,\n",
         SOURCES_LINE, "Sources build phase"),
    ]

    for anchor, line, what in checks:
        src = insert_after(src, anchor, line, what)
        print("[OK] 已插入 %s" % what)

    with io.open(PBX, "w", encoding="utf-8", newline="") as f:
        f.write(src)

    print("[DONE] %s 注入完成：%s / %s" % (NAME, BUILD_ID, FILE_ID))
    return 0


if __name__ == "__main__":
    sys.exit(main())
