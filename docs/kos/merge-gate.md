# 合并闸门：先真机，再合并

这是「什么改动可以在 CI 绿后合并」的唯一正文。其他文档只引用本页，不另写一份。

来源：Human 2026-12-01 拍板，并于 2026-12-01 16:55 再次强调。触发：诊断包 PASTE-BAR-PILL-PROBE-DIAG-001 被写成「CI 绿后 `gh pr merge --squash`」，执行者在 Human 真机看结果之前走到了合并。

## 三档

只看候选相对基线改了哪些路径，外加包里是否声明「这单的交付物要人在真机上判读」。拿不准就按产品行为改动，不合并。

| 档 | 怎么判定 | 合并前置 |
|---|---|---|
| 纯工具 | 每个改动路径都在工具白名单 | CI 按该类全绿即可合并。不需要真机。 |
| 纯文档 | 每个改动路径都在文档白名单（含仓库根目录的 `*.md`） | 同上。 |
| 产品行为改动 | 任一路径不在上面两份白名单里，或路径读不出来 | Human 真机验收通过，且批文对得上这个 head。PR 可以先开，CI 可以先跑。 |
| 诊断交付 | 任务声明交付物本身要人在真机上判读（探针、诊断包）。路径看起来像工具或文档也不降档 | 与产品行为改动相同：先真机，再合并。 |

工具和文档混在一起、没有产品路径时，仍按「CI 绿即可合并」。

默认白名单（可配，见下）：

- 工具：`scripts/kos/`、`.kos/`
- 文档：`docs/`，以及仓库根目录的 `*.md`

`Keyboard/`、`Packages/`、`Universe Keyboard/`、`*.pbxproj`、`*.xcodeproj` 和其他任何未点名的路径都是产品行为改动。

## 中间态：PR 已开，合并在等真机

产品行为改动和诊断交付允许同时处于：

1. PR 已打开；
2. CI 已绿，或还在跑；
3. 合并状态是「等 Human 真机」，不是「下一步合并」。

没拿到批文之前，不写「CI 绿后合并」，也不把 `land --merge` 放进执行包。批文是 `reports/human-verify.md` 里的 `VERDICT: APPROVED`，并且 `BUILD:` 的第一个词就是这个 head 的完整 SHA。对不上、写的是别的提交、或只有 Quality PASS，都不算通过。

纯工具、纯文档没有这个中间态：CI 绿就是合并前置已经满足。

## 谁来拦

`scripts/kos/kos-merge-gate.py` 做判定，退出码 0 才允许合并，1 是在等真机，2 是无法判定（同样不合并）。`scripts/kos/pr_flow.py land --merge` 在 CI 绿之后、调用 `gh pr merge` 之前跑它。没有 `--force` 之类的绕过开关。

人工合并前也可以自己跑：

```text
python3 -B scripts/kos/kos-merge-gate.py --base <base> --head <head>
python3 -B scripts/kos/kos-merge-gate.py --pr <号码> --deliverable diagnostic --human-verify <批文路径>
```

白名单放在 JSON 里：`{"tool_prefixes": ["scripts/kos/"], "doc_prefixes": ["docs/"]}`，用 `--config` 传入。
