#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 `Views/ToolsView.swift` 注入 `AevisApp.xcodeproj/project.pbxproj`（幂等）。

为什么必须有这一步：磁盘上有这个 .swift 不代表 Xcode 会编它。新文件要**四处**同时存在，
缺一处 macOS runner 就报 `Build input file cannot be found`：

  1. `PBXBuildFile`             —— A10000000000000000000072
  2. `PBXFileReference`         —— B10000000000000000000072
  3. `PBXGroup`（Views）children —— 让 Xcode 侧边栏能看到
  4. `PBXSourcesBuildPhase`     —— 真正参与编译

锚点选 `ContextLastSheet.swift`：它就在 `Views/` 里，四处都在，插在邻居后面最稳
（Views group / Sources 阶段都按文件排列，插在锚点后面不会打乱结构）。

ID 后缀 72 是当前未被占用的最小空位（70 / 71 已被 Core 的 AppBootstrap / SilentPrefetch 用了）。

用法：python build_user/_add_toolsview_pbx.py [工程根，默认上一级]
退出码 0 = 全部就位（含「本来就有」）。
"""
import io
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(HERE)
PBX = os.path.join(ROOT, "AevisApp.xcodeproj", "project.pbxproj")

NAME = "ToolsView.swift"
SUFFIX = "72"

ANCHOR_BUILD = ("\t\tA10000000000000000000051 /* ContextLastSheet.swift in Sources */ = "
                "{isa = PBXBuildFile; fileRef = B10000000000000000000051 /* ContextLastSheet.swift */; };\n")
ANCHOR_REF = ("\t\tB10000000000000000000051 /* ContextLastSheet.swift */ = {isa = PBXFileReference; "
              "lastKnownFileType = sourcecode.swift; path = ContextLastSheet.swift; sourceTree = \"<group>\"; };\n")
ANCHOR_GROUP = "\t\t\t\tB10000000000000000000051 /* ContextLastSheet.swift */,\n"
ANCHOR_SOURCES = "\t\t\t\tA10000000000000000000051 /* ContextLastSheet.swift in Sources */,\n"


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

    if ("/* %s */" % NAME) in src:
        print("[SKIP] %s 已在 pbxproj 里，无需再注入" % NAME)
        return 0

    build_id = "A100000000000000000000%s" % SUFFIX
    file_id = "B100000000000000000000%s" % SUFFIX
    if build_id in src or file_id in src:
        raise SystemExit("[FAIL] ID %s / %s 已被占用，换一个后缀" % (build_id, file_id))

    build_line = ("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                  % (build_id, NAME, file_id, NAME))
    file_line = ("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = "
                 "sourcecode.swift; path = %s; sourceTree = \"<group>\"; };\n"
                 % (file_id, NAME, NAME))
    group_line = "\t\t\t\t%s /* %s */,\n" % (file_id, NAME)
    sources_line = "\t\t\t\t%s /* %s in Sources */,\n" % (build_id, NAME)

    checks = [
        (ANCHOR_BUILD, build_line, "PBXBuildFile"),
        (ANCHOR_REF, file_line, "PBXFileReference"),
        (ANCHOR_GROUP, group_line, "Views group children"),
        (ANCHOR_SOURCES, sources_line, "Sources build phase"),
    ]
    for anchor, line, what in checks:
        src = insert_after(src, anchor, line, "%s / %s" % (NAME, what))
        print("[OK] %s -> %s" % (NAME, what))

    with io.open(PBX, "w", encoding="utf-8", newline="") as f:
        f.write(src)
    print("[DONE] %s 注入完成：%s / %s" % (NAME, build_id, file_id))
    return 0


if __name__ == "__main__":
    sys.exit(main())
