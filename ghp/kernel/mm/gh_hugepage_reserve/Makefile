# SPDX-License-Identifier: GPL-2.0
#
# gh_hugepage_reserve -- in-tree (built-in) variant of the out-of-tree module.
# Unity build: the whole thing is gh_hugepage_reserve.c, which #includes the
# parts/*.inc files.

obj-$(CONFIG_GH_HUGEPAGE_RESERVE) += gh_hugepage_reserve.o

# The unity build deliberately has file-scope helpers without prototypes and
# functions that are only reachable in some configurations; the .ko build
# disables the same two warnings, keep both builds identical.
ccflags-y += -Wno-missing-prototypes -Wno-unused-function -Wno-unused-variable
