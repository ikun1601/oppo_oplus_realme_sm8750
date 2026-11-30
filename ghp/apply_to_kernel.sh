#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# ghp/apply_to_kernel.sh -- drop gh_hugepage_reserve into a kernel tree as a
# built-in (obj-y) component instead of an out-of-tree .ko.
#
#   bash ghp/apply_to_kernel.sh ./common
#
# What it does, all idempotent:
#   1. copy ghp/kernel/mm/gh_hugepage_reserve/ -> <common>/mm/gh_hugepage_reserve/
#   2. append one obj-y line to <common>/mm/Makefile
#   3. insert a Kconfig source line into <common>/mm/Kconfig (before endmenu)
#   4. append CONFIG_GH_HUGEPAGE_RESERVE=y to <common>/arch/arm64/configs/gki_defconfig
#
# No mm/*.c file is touched at this stage: the first integration keeps the
# module's kprobes, so the only delta is "it is in vmlinux now".
set -euo pipefail

TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
K="${1:-}"
[ -n "$K" ] || { echo "usage: $0 <kernel-common-dir>" >&2; exit 2; }
K="$(cd "$K" && pwd)"

[ -f "$K/mm/Makefile" ] && [ -f "$K/mm/Kconfig" ] && [ -f "$K/Makefile" ] ||
	{ echo "error: $K does not look like a kernel tree (no mm/Makefile)" >&2; exit 1; }

SRC="$TOP/kernel/mm/gh_hugepage_reserve"
DEST="$K/mm/gh_hugepage_reserve"

echo ">>> [ghp] 安装内置源码 -> $DEST"
rm -rf "$DEST"
mkdir -p "$DEST"
cp -a "$SRC/." "$DEST/"

echo ">>> [ghp] 接入 mm/Makefile"
if grep -q 'CONFIG_GH_HUGEPAGE_RESERVE' "$K/mm/Makefile"; then
	echo "    already present, skip"
else
	printf '\nobj-$(CONFIG_GH_HUGEPAGE_RESERVE) += gh_hugepage_reserve/\n' >> "$K/mm/Makefile"
fi

echo ">>> [ghp] 接入 mm/Kconfig"
if grep -q 'gh_hugepage_reserve/Kconfig' "$K/mm/Kconfig"; then
	echo "    already present, skip"
else
	python3 - "$K/mm/Kconfig" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
i = s.rfind("endmenu")
if i < 0:
    sys.exit("no endmenu in %s" % p)
s = s[:i] + 'source "mm/gh_hugepage_reserve/Kconfig"\n\n' + s[i:]
open(p, "w").write(s)
PY
fi

echo ">>> [ghp] 打开 defconfig"
DEFCONFIG="$K/arch/arm64/configs/gki_defconfig"
[ -f "$DEFCONFIG" ] || { echo "error: 找不到 $DEFCONFIG" >&2; exit 1; }
if grep -q '^CONFIG_GH_HUGEPAGE_RESERVE=' "$DEFCONFIG"; then
	echo "    gki_defconfig already has it, skip"
else
	printf 'CONFIG_GH_HUGEPAGE_RESERVE=y\n' >> "$DEFCONFIG"
	echo "    gki_defconfig += CONFIG_GH_HUGEPAGE_RESERVE=y"
fi

# ---- 自检：任何一项没落地就失败，别让构建"绿着"产出没有内置的 Image ----
echo ">>> [ghp] 自检"
fail=0
[ -f "$DEST/gh_hugepage_reserve.c" ] || { echo "    FAIL 源码没拷进去" >&2; fail=1; }
grep -q 'gh_hugepage_reserve/' "$K/mm/Makefile" || { echo "    FAIL mm/Makefile 未接入" >&2; fail=1; }
grep -q 'gh_hugepage_reserve/Kconfig' "$K/mm/Kconfig" || { echo "    FAIL mm/Kconfig 未接入" >&2; fail=1; }
grep -q '^CONFIG_GH_HUGEPAGE_RESERVE=y' "$DEFCONFIG" || { echo "    FAIL defconfig 未打开" >&2; fail=1; }
[ "$fail" = 0 ] || { echo "error: ghp 注入不完整" >&2; exit 1; }

echo "    mm/Makefile: $(grep -c 'gh_hugepage_reserve/' "$K/mm/Makefile") 处"
echo "    mm/Kconfig : $(grep -c 'gh_hugepage_reserve/Kconfig' "$K/mm/Kconfig") 处"
echo "    defconfig  : $(grep '^CONFIG_GH_HUGEPAGE_RESERVE=' "$DEFCONFIG")"
echo "    parts      : $(ls "$DEST/parts" | wc -l) 个"
echo ">>> [ghp] 完成（内核参数 /sys/module/gh_hugepage_reserve/parameters/ 内置后路径不变）"
