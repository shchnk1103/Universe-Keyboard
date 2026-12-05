---
name: pre-push-review
description: Verify and prepare scoped Git commits, feature-branch pushes, or PRs only when explicitly authorized.
---

# Pre-Push Review

- 严格按 Human 当前授权执行（commit / push / PR / merge）；使用显式文件列表 stage，禁止 `git add -A`，不推默认分支。
- 复用已有证据须满足最终内容、基线、环境与覆盖 target 均未失效；改 App/Extension 测试不能只跑 KeyboardCore。
