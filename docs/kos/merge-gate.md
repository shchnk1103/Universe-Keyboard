# 交付闸门：先真机，再 push 和合并

这是产品行为改动、诊断交付和纯工具文档改动的交付顺序唯一正文。其他文档引用本页。

来源：Human 2026-12-01 拍板要求真机验收后合并；Human 2026-12-10 明确，鉴于 push 会触发 GitHub Actions 消耗额度，产品行为改动和诊断交付必须先完成真机验收，再 push 跑 CI。

## 三档

只看候选相对基线改了哪些路径，外加包里是否声明「这单的交付物要人在真机上判读」。拿不准就按产品行为改动，不合并。

| 档 | 怎么判定 | 合并前置 |
|---|---|---|
| 纯工具或文档 | 每个改动路径都在工具或文档白名单（含仓库根目录的 `*.md`），且不是诊断交付 | 可以正常 push、跑 CI；按该类 CI 全绿后合并，不需要真机。 |
| 产品行为改动 | 任一路径不在上面两份白名单里，或路径读不出来 | 本地构建安装并经 Human 真机验收通过，批文对得上候选 head 后，才能 push 跑 CI；CI 全绿后合并。 |
| 诊断交付 | 任务声明交付物本身要人在真机上判读（探针、诊断包）。路径看起来像工具或文档也不降档 | 与产品行为改动相同：真机验收通过后才能 push 跑 CI，再合并。 |

工具和文档混在一起、没有产品路径时，仍按「CI 绿即可合并」。

默认白名单（可配，见下）：

- 工具：`scripts/kos/`、`.kos/`
- 文档：`docs/`，以及仓库根目录的 `*.md`

`Keyboard/`、`Packages/`、`Universe Keyboard/`、`*.pbxproj`、`*.xcodeproj` 和其他任何未点名的路径都是产品行为改动。

## 顺序：真机通过后才 push

产品行为改动和诊断交付按以下顺序执行：

1. 本地完成改动并确定候选提交；
2. 本地构建并安装到真机；
3. Human 真机验收通过，批文对应候选 head；
4. push，开 PR 并跑 CI；
5. 适用的 CI 全绿后合并。

拿到匹配批文之前，不得 push 候选改动，也不把 `land --merge` 放进执行包。批文是 `reports/human-verify.md` 里的 `VERDICT: APPROVED`，并且 `BUILD:` 的第一个词就是这个 head 的完整 SHA。对不上、写的是别的提交、或只有 Quality PASS，都不算通过。候选 head 发生变化后，原批文不再匹配，须重新取得针对新 head 的真机验收。

纯工具、纯文档可以正常 push 跑 CI，不受真机前置限制。

## 谁来拦

执行者须在 push 前遵守上述顺序；当前工具不会自动拦截提前 push。`scripts/kos/kos-merge-gate.py` 判定能否合并，退出码 0 才允许合并，1 是在等真机，2 是无法判定（同样不合并）。`scripts/kos/pr_flow.py land --merge` 在 CI 绿之后、调用 `gh pr merge` 之前跑它。没有 `--force` 之类的绕过开关。

人工合并前也可以自己跑：

```text
python3 -B scripts/kos/kos-merge-gate.py --base <base> --head <head>
python3 -B scripts/kos/kos-merge-gate.py --pr <号码> --deliverable diagnostic --human-verify <批文路径>
```

白名单放在 JSON 里：`{"tool_prefixes": ["scripts/kos/"], "doc_prefixes": ["docs/"]}`，用 `--config` 传入。
