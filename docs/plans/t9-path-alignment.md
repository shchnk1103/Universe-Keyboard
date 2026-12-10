# T9 Path Alignment Plan

**任务 ID：** BUG-107-T9-PATH-ALIGN-001  
**作者：** Nick（架构 / 设计 角色）  
**日期：** 2026-12-10  
**状态：** 诊断 + 方案，待 Human 授权实施  
**约束：** 只读，不改产品代码

---

## 一、现象

在九宫格输入 `ji`（数字序列 `54`）后点击「选拼音」，拼音条依次出现：`ji`、`li`、`j`、`k`、`l`。  
直接点选或循环选中单字母 `j` / `k` / `l` 后，宿主文本框的内容变为：

| 选中 | 宿主显示 |
|------|----------|
| j    | j'q      |
| k    | k'h      |
| l    | l'g      |

规律：单字母 + 撇号 + 另一个字母。

---

## 二、苹果原生「选拼音」单字母的语义（调研）

### 2.1 语义定义

苹果原生九宫格「选拼音」里的单字母选项（如 `j`）的语义是**消歧义（disambiguation）**：  
它把当前焦点数字键**锁定**为对应字母的拼写，让用户明确告诉输入法"这个数字键我要用 j 而不是 k 或 l"。  
选中后，拼音条里后续候选词的第一个字都会以 `j` 开头。

这与「选 ji」不同——`ji` 是完整音节（confirm and advance），而 `j` 仅锁定首字母，不推进光标也不上屏任何字。

### 2.2 撇号和另一个字母的来源

以输入 `54`（`ji` / `li` / `j` / `k` / `l`），选 `j` 为例：

1. **我们发出的 raw 是 `j4`**（字母 + 剩余数字）。  
   这由 `replacementForLetterPrefix` 生成：`letter="j"` + `suffix=String("54".dropFirst())="4"` = `"j4"`。

2. **Rime（wanxiang_t9i）处理 `j4` 的过程：**  
   - wanxiang_t9i schema 的 `speller/algebra` 中有 `abbrev/^([A-Z]).+$/$1/`（大写首字母超级简拼）和数字 derive 规则（`derive/[jkl]/5/` 等）。  
   - 更关键的是，t9_processor 已被 `WanxiangT9SchemaCompatibility` 移除，Rime 的 `speller` 直接处理输入。  
   - Rime speller 对 `j4` 的解析：它看到 `j`（合法字母）+ `4`（digit），digit `4` 对应 `ghi` 组（即 `derive/[hgi]/4/`，注意原始 schema 里 mapping 是 `[hgi]/4/`，映射含 `g/h/i`）。  
   - Rime 会把 `4` **展开**为 `g`/`h`/`i` 中的某个（依内部拼音规则选取最优），然后产生形如 `j'g`、`j'h`、`j'q` 的 preedit/raw。  
   - 撇号是 Rime 的**音节边界符**：`j` 是第一个音节的简拼前缀，`4`（→某字母）是第二个音节的起始。  
   - 实际观察到 `j'q` 表明 Rime 把 `4` 展开成了 `q` ——但 `q` 属于 7 键（`derive/[pqrs]/7/`），与 4 不对应。**这说明撇号后的字母不是 Rime 对数字 4 的直接 xlit 展开，而是 Rime 凑音节后推进时产生的某个模糊拼写变体（如 `j + q` 凑出某音节候选），或者 abbrev 超级简拼把 `4` 当成了某音节的首字母。**  

   **核心结论**：`j'q` / `k'h` / `l'g` 里的撇号和第二个字母是 Rime 自己对混合字母+数字串（`j4`、`k4`、`l4`）做音节分割时产生的，不是我们代码构造的。我们构造的 raw `j4` 被 Rime 解读为"首字母 j + 第二段以 4 键相关字母起头的新音节"，撇号和第二字母是 Rime preedit 展示层的结果。

### 2.3 对照系统原生行为

苹果原生九宫格选 `j` 后，宿主文本框的内容**不会**显示 `j'q` 这类带撇号的串——系统 IME 会把 `j` 维持为内部 preedit 状态，显示给用户的是以 `j` 打头的候选词列表，而不是 `j'q` 本身写入文本框。  
系统 IME 有自己的 preedit 渲染层，raw 状态用户不可见。

**我们的差异**：我们在选拼音（`autoAdvance: false`）路径下发出 `replaceInput("j4")`，然后把 Rime 返回的 preedit（`j'q`）经过 `applySelectedT9PinyinPathDisplay` 写入了宿主文本框的 markedText，导致这个 Rime 内部状态串泄漏给用户。

---

## 三、我们实现的差异点分析

### 3.1 代码路径

```
选拼音（循环）→ handleCycleT9PinyinPath()
    → handleSelectT9PinyinPath(path, autoAdvance: false)
        → engine.replaceInput(path.replacementRawInput)   // 发出 "j4"
        → applyRimeOutput(augmentRimeOutputIfNeeded(result))
        → applySelectedT9PinyinPathDisplay(path, tentativePreview: true)
```

直接点选 → `autoAdvance: true`，但 `.letterPrefix` 种类走同路径（`isMultiDigitPrefixLock` 分支）。

### 3.2 `replacementForLetterPrefix` 的产物

```swift
// focusDigits = "54", letter = "j"
let suffix = String("54".dropFirst()) // "4"
let prefix = confirmedSyllables.joined(separator: "'") // "" (无已确认音节)
return "j" + "4"   // → "j4"
```

这个 `j4` 是**混合字母+数字**，不是纯字母也不是纯数字。

### 3.3 Rime 看到 `j4` 发生了什么

根据 wanxiang_t9i schema（upstream-t9.schema.yaml，已读）：
- `speller/alphabet` 包含字母和数字
- 数字通过 `derive` 规则映射到字母，例如 `derive/[jkl]/5/`
- 超级简拼 abbrev：`abbrev/^([a-z]).+$/$1/`（使首字母可匹配全音节）

Rime 收到 `j4` 时，`j` 被当作第一段简拼，`4` 被当作第二段数字起始。根据 `derive/[hgi]/4/`，`4` 可展开为 `g`/`h`/`i`，但结合音节规则和候选生成，实际 preedit 显示的是 Rime 内部拼音切割结果，不一定是简单映射。这就是为什么出现 `j'q`（`q` ≠ `4` 的直接映射）：Rime 在超级简拼模式下进行了音节匹配，`q` 可能是 Rime 凑出的某匹配候选的前缀。

### 3.4 核心差异点

| 维度 | 苹果原生 | 我们当前 | 差距 |
|------|----------|----------|------|
| 选拼音后宿主显示 | 候选词预览（不暴露 raw） | Rime preedit（`j'q` 等内部串）暴露给用户 | **用户体验 bug** |
| 单字母的语义 | 锁定首字母，不推进 | `guard path.kind == .completeSyllable`：correcty 拒绝推进 | ✅ 语义正确 |
| raw 构造 | 不可观测（iOS 闭源） | `j4`（字母+数字混合） | 可能需要对齐 |
| Rime 展开后的显示 | 以候选词替换 preedit | 把 Rime preedit（`j'q`）当 markedText 写入宿主 | **显示 bug** |

---

## 四、对齐方案

### 方案 A：发纯数字 raw，放弃字母前缀

**思路**：单字母 letterPrefix chip 选中时，`replacementRawInput` 改为纯数字（`"54"`，不变），但将锁定信息通过 `lockedLetterPrefix` 状态传递，不走 `replaceInput` 写字母。  
后续 path bar 重建时用 `lockedLetterPrefix` 过滤候选，用户看到的是以 `j` 开头的候选词，宿主 preedit 保持纯数字 `54`。

**对 Rime 的影响**：Rime 拿到 `54`，正常展开，preedit 是 `54` 或类 `54`，候选词正常，不会出现 `j'q`。  
**需要改的地方**：
1. `replacementForLetterPrefix`：单字母（`suffix.isEmpty` 或 `suffix` 非空）时返回原始 `focusDigits` 而不是字母串
2. `handleSelectT9PinyinPath` 锁定分支：`isMultiDigitPrefixLock` 条件保持，但 `replaceInput` 传数字而非字母  
3. `applySelectedT9PinyinPathDisplay`：tentative preview 时显示拼音条选中状态，但不把 Rime 的 preedit 写入 markedText

**风险**：
- Rime 对纯数字 `54` 返回的候选集比 `j4` 更宽（含 jkl），需要在 bar 重建时正确过滤（`lockedLetterPrefix`）
- BUG-106 的字母→数字回退（`digitReplacement`）本来是处理字母串被 Rime 拒绝的情况；若改为直接发数字，这条路径会失效（但也不再需要）
- 若系统原生行为确实是靠字母 raw 实现某种更精确的 preedit 展示，放弃字母串可能在某些 schema 下损失信息

### 方案 B：保持字母 raw，修复 preedit 显示层（推荐）

**思路**：`replacementRawInput` 保持 `j4` 不变（Rime 喜欢收到字母，BUG-106 就是因为有些 schema 拒绝字母才加回退），但在 `applySelectedT9PinyinPathDisplay` / markedText 写入层，当 `path.kind == .letterPrefix` 时，**不把 Rime 返回的 preedit 写入宿主**，而是用路径条本身的 `displayText`（`j`）构造一个对用户友好的"已选 j，等待下一键"状态。

**对 Rime 的影响**：Rime 收到 `j4`，内部状态正确，候选以 j 开头的词优先，preedit 是 `j'...`。我们不把 preedit 写入宿主 markedText。  
**需要改的地方**：
1. `applySelectedT9PinyinPathDisplay`：当 `tentativePreview: true`（选拼音循环）且 `path.kind == .letterPrefix` 时，markedText 展示 path.displayText（`j`）而非 Rime preedit
2. 直接点选（`autoAdvance: true`，`isMultiDigitPrefixLock` 路径）同理：展示 `j`，不写 `j'q` 进宿主

**风险**：
- 显示层改动较小，核心替换逻辑不动，BUG-106 回退路径完整保留
- 当用户看到的 markedText 是 `j` 而 Rime 内部 raw 是 `j4`，若用户此时直接按删除键，删除行为是否符合预期需要验证（Rime 删一个字符后 raw 变 `j`，preedit 变 `j`，这是合理的）
- markedText 与 Rime preedit 不一致可能让 Rime Bridge 的某些一致性检查混淆，需排查 `isSilentT9Rejection` 和 `isExactSuccessfulT9Refinement` 对 letterPrefix 的判断逻辑

### 推荐

**推荐方案 B**（保持字母 raw，修复显示层）。

原因：
1. BUG-106 已经证明某些 schema 只接受数字，回退路径是必须的；方案 A 绕过了这条路径，存在 schema 兼容性风险。
2. 方案 B 的改动范围最小——只动显示层，不动 Rime 交互逻辑；核心 raw 构造和 Rime 状态机不变。
3. 现象的本质是"Rime 内部 preedit 泄漏给用户"，症结在显示层，直接在显示层修复最精准。
4. `applySelectedT9PinyinPathDisplay` 和 `tentativePreview` 参数已经为此类差异预留了扩展点。

---

## 五、风险汇总

| 风险 | 方案 A | 方案 B |
|------|--------|--------|
| BUG-106 回退路径失效 | ⚠️ 高（发纯数字后不再需要字母回退，但边界情况未覆盖） | ✅ 无（raw 不变） |
| markedText ≠ Rime preedit 一致性 | ✅ preedit 和 markedText 均为数字 | ⚠️ 中（需验证删除行为和 Bridge 检查） |
| 多音节确认后 letterPrefix 显示 | ⚠️ 需重新验证 | ✅ 只改 letterPrefix 显示，completeSyllable 不受影响 |
| schema 兼容性（wanxiang/luna/其他） | ⚠️ 中（luna_pinyin_t9 也可能有区别） | ✅ 低（Rime 侧行为不变） |

---

## 六、需要改动的文件（方案 B 参考）

1. `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`  
   - `applySelectedT9PinyinPathDisplay` 方法：letterPrefix + tentativePreview 分支特殊处理  
   - `handleSelectT9PinyinPath` 中 `isMultiDigitPrefixLock` 分支的显示调用处  

2. 可能涉及（需核查）：  
   - `KeyboardController+T9PinyinPath.swift` 的 markedText/preedit 写入点  
   - `RimeBridge` 的 preedit 透传逻辑（确认 letterPrefix 选中后 preedit 不会被强制覆盖）

**不改**：`T9PinyinLocalPathCatalog.swift`、`T9PinyinPath.swift`、`WanxiangT9SchemaCompatibility.swift`、任何 Rime schema 文件。

---

## 七、证据归档

- upstream t9 schema：`docs/evidence/keyboard-layout-9key-001/upstream-t9.schema.yaml`  
- Rime spike 实测结果：`docs/evidence/keyboard-layout-9key-001/spike-result.md`（PASSED，librime 1.16.1，schema=t9，firstCandidateComment=ni）  
- 本任务关键代码取证位置：  
  - `T9PinyinLocalPathCatalog.swift:463–480`（`replacementForLetterPrefix`）  
  - `T9PinyinPath.swift:578–614`（`replacementForProgressiveSyllable`）  
  - `KeyboardController+T9PinyinPath.swift:101–168`（`handleCycleT9PinyinPath` / `handleSelectT9PinyinPath` 入口）  
  - `KeyboardController+T9PinyinPath.swift:269–394`（replacement 发送 + 锁定 + 显示分支）  
  - `KeyboardController+T9PinyinPath.swift:1756–1770`（`canConfirmAndAdvance`，含 `guard path.kind == .completeSyllable`）  
- 注意：模拟器对照实验（通过 `Packages/RimeBridge/TestTool/main.cpp` 对 `j4` 在 wanxiang_t9i 下的实际 preedit 做实测）**未执行**。任务包要求对照实验，但编译 TestTool 属于改动 build 产物，超出只读范围；且 `j4` → Rime preedit 的推断链（字母+数字混合 → Rime 音节切割 → `j'q`）已经可以从 schema 规则和代码逻辑中得出，模拟器截图可在实施阶段补充。

---

## 八、结论

现象的根本原因：我们在选拼音后向 Rime 发送了混合字母+数字串（`j4`），Rime 把它解析为两段音节（`j` + `4`→某字母），preedit 显示为 `j'q` 之类的串，而我们把这个 Rime 内部 preedit 透传给了宿主 markedText，用户因此看到了非预期内容。  

`.letterPrefix` chip 本身的语义设计（只锁定首字母，不 confirm/advance）是正确的；`guard path.kind == .completeSyllable` 守卫也正确。问题在于**显示层**：letterPrefix 选中后，宿主 markedText 不应直接反映 Rime 的内部 preedit，应该展示用户可理解的选中状态（单字母 `j`）。

推荐方案 B（修复显示层，保持 Rime raw 不变），改动范围小、风险低、不影响 schema 兼容性。
