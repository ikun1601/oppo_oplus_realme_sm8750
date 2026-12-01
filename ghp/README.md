# ghp — gh_hugepage_reserve 作为内核内置组件

这个目录把 [Droid-VM/gh-hugepage-reserve](https://github.com/Droid-VM/gh-hugepage-reserve)
的 v12 源码以 **obj-y（编进 vmlinux）** 的方式接进 `common/` 内核树，不再需要
Magisk/KernelSU 去 insmod `.ko`。

## 改了什么

| 位置 | 改动 |
|---|---|
| `mm/gh_hugepage_reserve/` | 新增：模块源码（unity build，原样）+ `Makefile` + `Kconfig` |
| `mm/Makefile` | 加一行 `obj-$(CONFIG_GH_HUGEPAGE_RESERVE) += gh_hugepage_reserve/` |
| `mm/Kconfig` | 在 `endmenu` 前加 `source "mm/gh_hugepage_reserve/Kconfig"` |
| `arch/arm64/configs/gki_defconfig` | 加 `CONFIG_GH_HUGEPAGE_RESERVE=y` |

内核源码本身只有一处适应：`gh_hugepage_reserve.c` 的初始化

- `module_init(gh_init)` → `late_initcall_sync(gh_init)`（内置没有 module_init 的加载时机）
- `module_exit(gh_exit)` 用 `#ifdef MODULE` 包起来（内置没有卸载）
- **删掉 init 里的同步预填充**：`.ko` 是在开机后 insmod，内置则会在开机约 1 秒时跑，
  那时直接抓几个 GB 就是上次 5GB 池开机卡死的形状。内置版只建表 + 挂 hook，
  池子等开机后用户态按 `acquire` 再填。

用户态接口完全不变：`/sys/module/gh_hugepage_reserve/parameters/`（内置后同名存在，
因为 `KBUILD_MODNAME = gh_hugepage_reserve`），`refill_stat` / `reclaim_debug` / `pool_want` /
`acquire` 的语义和 `.ko` 一样。

## 这一版仍然是 kprobe

第一步只做「进内核」，不改机制：serve 还是 `__alloc_pages` 上的 kretprobe，
free 还是 `android_vh_free_one_page_bypass` tracepoint，VM 生命周期还是 kprobe。
好处是行为与已验证的 `.ko` 完全一致，风险最低。

第二步（另行提交）再做：`mm/page_alloc.c` 的 `__alloc_pages()` 的 `out:` 处直接调
`gh_serve_order9()` 替掉 kretprobe，`__free_one_page()` 里直接调回收函数替掉 tracepoint。
`__alloc_pages` 是内核最热的函数之一，kretprobe 每次进出都付 int3/trampoline 的代价，
这步是纯收益。

## 用法

```
bash ghp/apply_to_kernel.sh ./common
```

CI（`.github/workflows/fastbuild_6.6.89.yml`）和本地脚本（`local/builder_6.6.89.sh`）
都已经接好了这一步，源码解压/克隆完就自动执行。脚本是幂等的，重复跑只覆盖源码目录。

## 刷入后怎么验证

```sh
# 1. 初始化有没有跑（不预填充，所以 held=0 是对的）
dmesg | grep gh_hugepage_reserve
#    gh_hugepage_reserve: RAM: N ranges, 15xxx MB present
#    gh_hugepage_reserve: hooks: serve=1 create=1 destroy=1 reclaim=1 exit=1 free=1
#    gh_hugepage_reserve: ready: held=0 cma=0 (want=0 with_cma=0)

# 2. 参数节点（和旧模块同路径）
ls /sys/module/gh_hugepage_reserve/parameters/

# 3. 开机稳定后再分段拿池
echo 1024 > /sys/module/gh_hugepage_reserve/parameters/pool_want
echo 1    > /sys/module/gh_hugepage_reserve/parameters/acquire
cat /sys/module/gh_hugepage_reserve/parameters/refill_stat
```

## 回退

- 不想用了就重编：去掉 `CONFIG_GH_HUGEPAGE_RESERVE=y`（或 `# CONFIG_GH_HUGEPAGE_RESERVE is not set`）。
- 已经编进去的，只要不写 `pool_want` / 不按 `acquire`，池子就是空的，hook 在
  `avail==0` 时直接放行，等于没有这个功能（只多一次分支）。
- 内置没有 rmmod，所以任何改动都要重编刷 boot —— 这是内置换来的代价。

## 注意

- 这版没有在本机编译验证过（手机上没有 clang18 + 完整内核构建环境），
  第一次 CI 编译是真正的验证。有 warning 不会失败（这棵树没开 `CONFIG_WERROR`）。
- `depends on ARM64 && KPROBES`，GKI defconfig 两者都满足。
- 与 KernelSU/susfs 的补丁不冲突：只新增目录 + 两行 Kbuild，没有改 `mm/*.c`。

## v2 热修（2026-12-01）：空洞导致的 Oops

`gh_pool_init_table()` 原来只为"有 RAM 的 1GB 桶"分配槽位 chunk，`gh_slot_at()`
对没有 RAM 的 1GB 空洞返回 NULL；而 `gh_classify()` / `gh_rehome()` /
`gh_try_complete_block()` 直接在槽位上读写。当 acquire 拿到的页正好落在一个
跨空洞的 2 槽块里（pageblock_order=10 → S=2），就 NULL 解引用 panic：

```
Unable to handle kernel NULL pointer dereference at 0x0
Workqueue: events gh_adjust_fn
pc : gh_pool_ext_to_avail+0x5c4
```

修法：span 内每个 1GB 桶都分配 chunk（空洞桶的槽位保持 `GH_NOT_USEABLE`，
10KB/GB，16GB 机型约 160KB），并给 `gh_classify` / `gh_rehome` /
`gh_try_complete_block` 加空指针保护。init 会打印
`in-tree build v2 (hole-safe slot table)` 便于确认版本。

## v3 热修（2026-12-01 晚）：内置没有 load.sh，两个真值要自己取

`.ko` 的 `migrate_cma_val` / `pageblock_order_val` 是 `kapi_check` 从
`/proc/pagetypeinfo` 预检后、作为 insmod 参数注入的。内置没有加载器，这两个值
一直是 **-1**，日志里就是 `migrate_cma=-1 pb_order=-1`，后果：

- `1UL << pageblock_order_val`（`gh_a_cma_floor_ok`、`gh_a_set_pageblock_mt`）移位负数为 UB；
- `gh_cma_order = -1` 时 `GH_S = 1u << (-10)` 变成 1<<22，块划分彻底错乱；
- 实测：`pool_want=128` 的 acquire 只拿到 **14 页**，`acquire_stop_reason=migration exhausted`。

修法：内置分支里直接取编译期真值——

```c
WRITE_ONCE(pageblock_order_val, (int)pageblock_order);   /* 10 */
WRITE_ONCE(migrate_cma_val,   (int)MIGRATE_CMA);         /* 3 */
```

并给 `cma_order` 加下限兜底（绝不小于 `GH_PAGE_ORDER`）。init 会打印
`in-tree build v3 (hole-safe + in-tree cma/pageblock order)`。
