---
name: keyboard-test-writer
description: Design and run behavior tests for Universe Keyboard across KeyboardCore, RimeBridge, App, and Extension targets.
---

# Keyboard Test Writer

- 从真实被测代码确定归属 target，观察行为与不变式；禁止把 Core fake 输出当真实 RimeBridge 解析证据，禁止删弱断言掩盖回归。
- 修复 bug 时先写可复现失败断言；改了某测试必须运行其实际 target。
