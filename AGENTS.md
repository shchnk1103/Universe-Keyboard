# AGENTS.md

## 沟通与授权边界
- 面向 Human 的对话回复与台账（如 `docs/PORTFOLIO.md`）用中文；新建 KOS 任务包、员工报告与代码注释用英文（界面文案除外）。
- 正式任务进入 `Ready` 或开始执行前，必须按 [docs/ASSIGNMENT_POLICY.md](docs/ASSIGNMENT_POLICY.md) 核对 Assignment。任何必需字段为 `UNKNOWN` 时，停止并交回 Product Lead。
- 除非 Human 明确要求修改或已授权，否则先讨论方案，不直接改文件。
- 发布动作（commit、push、PR、merge、Release）按 Human 授权逐项核对；仅要求本地提交不推送。
- 合并前须通过本机定向快验与适用的托管 CI；功能分支未确认合并前不得删除本地或远端分支（PF-023 见 `docs/kos/pf-023-cleanup.md`）。

## 工程判断原则
- 根因不明时不猜修，先加精准观测点并区分：UI 主线程、KeyboardCore 状态机、RIME session、App Group/部署状态。
- 不做与任务无关的重构；UI 改动遵守 `docs/UI_STYLE_GUIDE.md`。
- 新会话按需按 [docs/KNOWLEDGE_INDEX.md](docs/KNOWLEDGE_INDEX.md) 与 [docs/READING_MAPS.md](docs/READING_MAPS.md) 加载对应文档；KOS 协作与命令以 `docs/kos/tier-routing.md`、`docs/kos/local-ci-commands.md` 为准。什么改动可以在 CI 绿后合并，只以 `docs/kos/merge-gate.md` 为准。
- 需要领域 agent 时，必须选择并遵循 [docs/playbooks/](docs/playbooks/) 下对应的手册，包括其中的停止、交接和证据规则。
