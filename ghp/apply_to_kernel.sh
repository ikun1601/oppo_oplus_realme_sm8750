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
for f in "$K/arch/arm64/configs/gki_defconfig"; do
	[ -f "$f" ] || continue
	if grep -q '^CONFIG_GH_HUGEPAGE_RESERVE=' "$f"; then
		echo "    $(basename "$f") already has it, skip"
	else
		printf 'CONFIG_GH_HUGEPAGE_RESERVE=y\n' >> "$f"
		echo "    $(basename "$f") += CONFIG_GH_HUGEPAGE_RESERVE=y"
	fi
done

echo ">>> [ghp] 完成：$(grep -c . "$DEST/Kconfig") 行 Kconfig，$(ls "$DEST/parts" | wc -l) 个 parts"
echo ">>> [ghp] 内核参数位于 /sys/module/gh_hugepage_reserve/parameters/ （内置后路径不变）"
