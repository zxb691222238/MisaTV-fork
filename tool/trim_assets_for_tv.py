#!/usr/bin/env python3
"""TV 精简版：从 pubspec 的 assets 段剔除安卓上无读取者的目录。

为什么要改 pubspec，而不是只靠 Gradle 的 resources.excludes：
  build.gradle.kts 里那两条 excludes
    assets/flutter_assets/assets/jvm/**
    assets/flutter_assets/assets/aria2/**
  在 AGP 9.1 上实测不再生效 —— build-android-tv.yml 的裁剪断言每次都能在
  APK 里列到这些文件（jvm 4.0 MB + aria2 5.5 MB）。路径写法本身没问题
  （断言里看到的正是这个路径），问题出在 AGP 处理 Flutter 注入 assets 的
  时机上，靠 gradle 配置改不动。

  真正可靠的位置是 pubspec：Flutter 只把 pubspec 声明过的目录打进 APK。
  这与 tool/trim_fonts_for_tv.py 的做法一致（那边同样改 pubspec）。

剔除的内容与理由：
  · assets/jvm/   桌面 JRE 用的 shim jar。安卓走 ART / DexClassLoader，
                  JvmRuntime.jarSpiderReady() 对 Android 直接返回 true，
                  这些 jar 在安卓上没有任何读取者。
  · assets/aria2/ Windows 的 aria2c.exe，安卓用内置 BT 实现。

用法（在仓库根目录）：
    python3 tool/trim_assets_for_tv.py
"""

from __future__ import annotations

import re
import sys

PUBSPEC = "pubspec.yaml"

DROP_DIRS = ("assets/jvm/", "assets/jvm/shell-real/", "assets/aria2/")


def trim_pubspec():
    with open(PUBSPEC, encoding="utf-8") as f:
        src = f.read()

    removed = []
    for entry in DROP_DIRS:
        pattern = re.compile(r"(?P<indent>[ ]*)- " + re.escape(entry) + "\n")
        src, count = pattern.subn("", src)
        removed.append((entry, count))

    missing = [entry for entry, count in removed if count == 0]
    if missing:
        # 不能静默跳过：pubspec 结构变了说明本脚本要跟着改，否则构建会
        # 带着未裁剪的资源继续跑，断言在最后一刻才失败。
        raise SystemExit(
            "pubspec.yaml 里找不到这些 assets 条目，裁剪未生效："
            + ", ".join(missing)
        )

    with open(PUBSPEC, "w", encoding="utf-8") as f:
        f.write(src)
    return removed


def main() -> int:
    for entry, count in trim_pubspec():
        print("removed %s (%d entry)" % (entry, count))
    return 0


if __name__ == "__main__":
    sys.exit(main())
