# kos_pack quick --dry-run 实跑记录（2026-12-10）

在真实 KOS 根 `~/.kos-work/Universe-Keyboard` 与真实岗位牌上跑了一次 `quick --dry-run`。选人工具指向本次工作树里的 `scripts/kos/kos-board.py`（带 `--read-only`）。跑完后删除了临时目录 `_tmp-kos-tool-fixes-dryrun`。

前后对比：权威看板 `KOS-ROLES-001/BOARD.md` 与旧副本 `BOARD.md` 的 SHA-256 前缀、mtime、大小都没变；没有生成 `BOARD.md.lock`。

实际标准输出：

```text
包：/Users/doubleshy0n/.kos-work/Universe-Keyboard/_tmp-kos-tool-fixes-dryrun/packet.md
SHA-256：19ccf3d356d9bec2343b905931eb73997451dda2ac62ef7014dcf62c86dcb602
pick：PICK [Executor（代码）]: Lucy（Executor（代码） | 上次：2026-12-10 22:26 PASTE-BAR-CONTRACT-FIX-001）
任务：KOS-TOOL-FIXES-DRYRUN-20261210
角色：Lucy（Executor（代码））
包路径：/Users/doubleshy0n/.kos-work/Universe-Keyboard/_tmp-kos-tool-fixes-dryrun/packet.md
SHA-256：19ccf3d356d9bec2343b905931eb73997451dda2ac62ef7014dcf62c86dcb602
```

标准错误为空，退出码 0。默认的 `~/.kos-work/Universe-Keyboard/tools/kos-board.py` 还不认识 `--read-only`，所以不指定 `--board-tool` 时 quick 会在选人处失败并拒绝打印派发块，看板同样没有被改写。
