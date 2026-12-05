---
name: pre-push-review
description: Verify and prepare scoped Git commits, feature-branch pushes, or PRs only when explicitly authorized.
---

# Pre-Push Review

- 发布审查仅做只读检查。执行 commit、push、PR、merge 或 Release 前，逐项核对 Human 当前授权，已明确给出的同范围授权继续有效。
- 先检查工作区与暂存区差异，保留其他任务的改动。按任务文件清单显式暂存，禁止 `git add -A`。发布前复核实际分支、远端、暂存路径和完整暂存差异。
- 仅发布当前任务已审查的隔离功能分支。在默认分支上工作时，先建立隔离功能分支再发布。
- 按 `docs/CI_CHANGE_CLASSIFICATION.md` 分级，未知路径走完整门禁。复用已有证据须满足最终内容、基线、环境与覆盖 target 均未失效。改 App/Extension 测试不能只跑 KeyboardCore。
- 修复未获授权或检查失败源于另一任务时，保留可恢复的检查点，并报告具体阻断及已有验证证据。
