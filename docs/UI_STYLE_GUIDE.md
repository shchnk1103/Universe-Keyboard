# Universe Keyboard UI Style Guide

This guide defines the visual rules for the main app and keyboard extension. It is written for both humans and AI agents. Before changing UI code, read this file and keep changes consistent with it.

## Goal

Universe Keyboard should feel close to the native iOS keyboard and native iOS Settings app:

- Quiet, functional, and system-like.
- High contrast in both light and dark mode.
- Compact enough for repeated typing and configuration.
- No decorative visual language that competes with the host app.

When in doubt, choose the more native-looking option over a more branded or expressive option.

## Required Workflow

For every UI change:

1. Identify whether the change affects the main app, the keyboard extension, or both.
2. Reuse existing components and style helpers before adding new one-off styling.
3. Preserve light and dark mode contrast.
4. Keep touch targets stable; dynamic content must not resize rows or keys unexpectedly.
5. Build after code changes:

```bash
xcodebuild -project "Universe Keyboard.xcodeproj" -scheme "Universe Keyboard" -destination 'generic/platform=iOS Simulator' build
```

If the build cannot run because of local Xcode or simulator state, state that clearly in the final note.

## Keyboard Extension

The keyboard extension lives under `Keyboard/` and is UIKit-based. It should resemble the native iOS keyboard more than a custom app panel.

### V1 UI Freeze

Keyboard UI is frozen for V1. Future keyboard UI changes must state a specific usability reason, such as reducing mistouches, fixing clipping, improving accessibility, or correcting a real interaction regression. Do not make cosmetic tuning changes during the freeze.

**Exception — Chinese nine-key chrome:** matching the system 九宫格 layout (letter-group primary labels, left four-column pad, right delete/颜表情/tall return, bottom emoji+选拼音+拼音) is an authorized usability alignment under closed Assignment `KEYBOARD-LAYOUT-9KEY-UI-001`. Structure details live in `KEYBOARD_LAYOUT.md`. Do not redesign 26-key QWERTY metrics or candidate-bar constants without a separate reason. Shared type-scale constants (below) apply to both layouts where noted.

**Exception — Delete-key scrub overlay:** `DELETE-KEY-SCRUB-001` adds a delete-key-only `trash` bubble above the key during long-press repeat. It may cover the candidate bar or Path chips and must stay inside the keyboard bounds. It does not change key metrics, candidate-bar height, or `KeyPopupView`. The symbol is a template SF Symbol, not a filled `UIButton.Configuration` or emoji. On iOS 26 the plate is regular Liquid Glass; while the finger is inside, the glass and symbol take a light system-red tint. Below iOS 26 the plate uses adaptable `systemUltraThinMaterial`, not a fixed light or dark blur. Reduce Transparency uses a solid fill with the same red state. The state is also exposed as the accessibility value 「松手清空光标前文字」.

**Exception — Character key press callout (`PB-019-PR2-KEY-POPUP-SETTINGS-AND-T9-001`):** The resident single-instance `KeyCalloutView` shows a character-confirmation bubble above pressed character keys: 26-key letters-page character keys and all Chinese nine-key letter-group keys (digits **2–9**: ABC / DEF / GHI / JKL / MNO / PQRS / TUV / WXYZ). The digits page, symbol pages, function keys, the delete key, and the multi-character punctuation utility key（，。？！）stay excluded, and the callout never coexists with the long-press variant panel. *(History: the PR-2 frozen decision allowed callouts on the first letter row only (`["2", "3"]` whitelist); Human approved reversing it to digits 2–9 via [PR #466](https://github.com/shchnk1103/Universe-Keyboard/pull/466) (`864c421e`) on 2026-11-28, which supersedes that scope — kept here as annotation, not erased.)* Visual spec: bubble is key-cap width × 44pt floating 6pt above the key top, with a bottom pointer arrow that keeps pointing at the triggering key after the 3pt horizontal edge clamp; corner radius `9pt` continuous (same as key caps); the character is 22pt semibold `.label` from the same `displayTitle` pipeline as the key-cap title. The plate is a `UIVisualEffectView`: iOS 26 regular Liquid Glass, adaptable `systemUltraThinMaterial` below, and a solid `secondarySystemGroupedBackground` fill under Reduce Transparency; Reduce Motion shows the bubble directly without the 0.12s fade + 0.85→1.0 pop. It is a pure display layer — it never intercepts touches and never enters the VoiceOver tree. **Transient candidate-bar coverage precedent:** like the delete-key trash bubble and the long-press variant panel before it, the top-row callout briefly covers the candidate bar (and the reserved Path strip when present); this is an accepted transient overlay, and callouts must never resize the candidate bar, Path strip, or key metrics. **Fail-closed contract (iPad):** the 44pt bubble itself must fit between the container top edge and the key top — the 6pt gap clamps down toward 0 first (the frozen host layout puts the top letter row at 48pt, so the gap becomes 4pt), and when even the bubble cannot fit (extremely short floating keyboards, host-compressed split-view surfaces) the callout is suppressed entirely instead of being clipped; every `reloadKeyboard` rebuild (page, mode, rotation) force-hides the resident instance. The feature respects the shared App Group switch `keyboard.keyPopupEnabled` (default on; main app 「键盘反馈」 page, 「按键气泡预览」 row; the keyboard snapshots it into its settings cache so toggling takes effect without a keyboard process restart).

**Exception — Debug key touch overlay:** `PD-DEBUG-KEY-HITBOX-001` authorizes a Debug-only, default-off overlay that paints the live hit-test `touchFrame` (solid) and the matching visual key (dashed), including space and return. It is not product chrome and must not change key metrics or candidate-bar constants. 26-key and nine-key both fill neighbor gaps at the midline; nine-key only supplies column/row structure. 26-key nested rows (`z…m` inside Shift/Delete) still belong to that same snapshot (`PD-KEY-TOUCH-FILL-001`); overlay on/off must not change hits.

**Exception — Precise pinyin path bar (ADR 0020 + ADR 0021 Amendments B/C):** Under [T9-PATH-ROW-RESERVED-001](product-decisions/T9-PATH-ROW-RESERVED-001-product-decision.md), Chinese nine-key letters page with T9 readiness always reserves a **34 pt** path bar above the Chinese candidate bar (order: path bar → candidates → keys). Paths use plain **single-line** labels on a transparent background (no candidate pills, no multi-line wrap). A single key displays its complete canonical letter group; whole multi-key state shows at most five progressive items (`mi / ni / m / n / o` for two keys)—never a multi-syllable whole path such as `ni xian zai` as one cell. A **direct path tap** selects and immediately confirms/advances to the next syllable-level choices (`xian / zhan…`) or live-authorized letter-group branches when remaining digits exist. A newly advanced focus is always visually unselected, even when it contains only one valid choice. **选拼音** only first/next/wraps the tentative selection within the current focus—it does not confirm a segment or open a panel. Active T9 composition retitles the wide space key to **选定**. Hit targets should stay ≥ 44 pt where layout allows; Path chips expand vertically to that minimum without growing the 34 pt reservation, and taps must select the chip even in the upper third. VoiceOver reports path buttons and active selected state.

Path selection visual contract: before first selection all labels remain plain. The active path reuses the preferred-candidate treatment—dynamic `.label` background, `.systemBackground` text, continuous `8 pt` corner radius, and compact `8 pt` horizontal insets. Do not encode selection through color alone: `.selected` accessibility traits and “已选中” value remain required.

Path list presentation (implementation): Path cells render with plain `UILabel` plus an explicit selected-highlight background view—same anti-material rule as candidates. Avoid `UIButton.Configuration` for on-screen Path chips; on iOS 26 keyboard chrome it can wash the entire 34 pt Path strip and create a hard rectangular band under the top rounded corners. Path `UICollectionView`s must use `CandidateScrollViewStyle.apply(to:)`. Keep Path container/cell/contentView clear and non-opaque; do not add an opaque Path card fill to “fix” haze. Selection plumbing may still use a non-visible `T9PinyinPathButton` proxy for the existing selector contract.

**Idle empty-state Path hint:** Retired. Empty content leaves a transparent34pt blank row, with no separator, no tappable empty Path and no VoiceOver content. Existing content/Recovery presentation remains unchanged; the integrated candidate container is46pt with no extra14pt bridge. Do not bring back 「点选拼音可加快输入」 or mid-type “after N digits” banners.

**Exception — Compact candidate header (`KEYBOARD-COMPACT-HEADER-001`):** Human authorized a 46pt total shared candidate row, a full-trailing 56pt action zone and 22pt medium symbols. Local parameters live in `Keyboard/Views/KeyboardDesignTokens.swift`; the compact Cell derives its height from the same total. The original 14pt gesture bridge is already included and must not be added again. Candidate fonts, key metrics and expanded-panel Cell height are unchanged. The former UI-2 initial0pt / Sticky34pt is superseded by the accepted always-reserved34pt decision; adaptive remains archived. Real Extension integration acceptance remains pending.

**Exception — UI-4 row height (`UI4-HEIGHT-001`):** The user may adjust the shared effective row height; the frozen default remains45pt (254pt without Path, 288pt with34pt Path). Candidate46pt, Path34pt, fonts, widths and spacing keep their frozen values. The extension applies direction caps and actual-budget clipping without implicitly saving clipped values; below four40pt rows the whole surface is hidden. See [current values and priority limits](KEYBOARD_VALUES.md#p3-r2-旋转完成后的高度请求优先级) and [the product contract](product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md). This exception does not unfreeze other metrics or establish device-wide acceptance.

**Exception — UI-3 candidate font (`UI3-FONT-001`):** Only candidate/composition text is adjustable via integer tiers13–22; default17 retains independent17/15 body scaling capped at28. Other tiers use fixed n/n−2 without Dynamic Type. This does not alter key fonts, candidate height or UI-4 geometry. See Candidate Bar below.

Frozen keyboard baseline (with the authorized compact-header exception):

- Keyboard content top inset: `2`.
- Keyboard content bottom inset: `0`.
- Candidate bar **total** height / normal Cell height: `46` (shared semantic token).
- Additional candidate-to-key spacing: `0` (no extra legacy 14pt outside the total).
- Letter key height: `45` by default (frozen baseline; UI-4 effective-height exception below).
- Function key width for Shift, Delete, 123, globe, and input-mode keys: `46`.
- Function key symbol size: `22` (Delete / Return / Globe / emoji SF Symbols only).
- Character / letter-group title size: `17` (increased from 16 pt after repeated public-beta feedback that English letters and punctuation were too small).
- Function key text title size: `15` (中、选拼音、123 等；与符号字号分离).
- Space key title size: `14`（含「拼音」）.
- Vertical row spacing: `8`.
- Letter-area to bottom-row group spacing: `10`.
- Third-row function-key to letter-group spacing: `10`.
- Within-row horizontal key spacing: `6`.
- Keyboard content horizontal margins: `7`.
- Key corner radius: near `9`, using continuous corners.

### Color

Use semantic colors when possible, but keep the keyboard surface close to native iOS keyboard tones:

- Keyboard background: use `keyboardBackgroundColor`.
- Character key background: use `characterKeyColor`.
- Function key background: use `functionKeyColor`.
- Pressed key background: use `highlightedKeyColor`.
- Text on keys and candidates: prefer `.label` unless a secondary/de-emphasized state is intentional.
- Secondary text, composition text, and chrome: use `.secondaryLabel`.

Never use low-contrast colored text on a colored or translucent pill. Candidate text, especially the first candidate, must remain readable at a glance.

### Keys

Use `makeKeyButton(...)` and `applyKeyStyle(_:to:)` for all keyboard keys. Do not hand-style button colors, fonts, corner radii, or shadows at call sites unless a new reusable style is first added.

Keyboard keys must use the custom `KeyboardKeyButton` created by `makeKeyButton(...)`, not raw `UIButton(type: .system)`. The custom button expands touch tracking with a small slop area so fast typing is tolerant of slight finger drift.

Current key styles:

- `.character`: letters, numbers, and symbols.
- `.function`: globe, page switch, input mode, shift off, delete, and shortcut keys.
- `.space`: space key.
- `.returnKey`: return/search/go/send key.
- `.active`: strong active state such as caps lock.

Key rules:

- Keep the default letter key height at `45`; only the authorized UI-4 row-height setting may change its effective value.
- Keep primary function keys at `46` wide unless a usability issue requires a change.
- Keep vertical row spacing at `8`, letter-area to bottom-row group spacing at `10`, third-row function spacing at `10`, and within-row horizontal spacing at `6`.
- Keep keyboard content horizontal margins at `7`.
- Keep key corner radius near `9`; do not make keys pill-shaped.
- Character keys may have a subtle 1 px downward shadow.
- Function keys should be flatter and darker/lower-emphasis than character keys. In dark mode, iOS 26+ keeps character `62,62,64` and function `44,44,46`. iOS 18 lifts the letter/space plate to `86,86,88` and keeps function keys recessed at `46,46,48`, then adds a `0.5 pt` white 16% hairline so the plate still reads against the flatter tray. Do not copy this edge onto iOS 26+ or replace it with a black shadow.
- Function key symbols should remain readable at `22` point size (shared Delete / Return / Globe / emoji).
- Keep visual key gaps native-looking, but do not leave dead touch zones inside the key input area: first and last rows fill `keyRegion` (stack bounds below the candidate header) while visible key size stays unchanged. Split key-area gaps at adjacent midlines into per-key touch cells through one root-container snapshot instead of changing visible spacing. Hit testing, button tracking bounds, and diagnostic drawing must consume that same snapshot; diagnostic visuals must not be the reason hit testing works.
- Press feedback should use brief background highlight plus subtle scale, not full alpha fading.
- Visual press state, key click, and haptic feedback should be emitted together from key touch-down for standard keys. Paths without a normal touch-down, such as candidate commit or long-press variant commit, should use the shared feedback helper at commit time.
- The middle letter row should stay slightly inset, matching native QWERTY rhythm.
- Shuangpin keycap sub-legends (PB-017 PR-2): when a double-pinyin schema (flypy / zrm) is active on the 26-key slot, letter keys may show a small right-bottom sub-legend for the mapped final/initial (data from KeyboardCore `ShuangpinLegendTable`). Spec: `9` pt regular, `.secondaryLabel` color, right-bottom anchored with a minimum `2` pt vertical clearance from the centered `17` pt primary title, and the `45` pt frozen key height must not change. Toggle via `keyboard.shuangpin.sublegendEnabled` (default on). Sub-legends hide entirely on the nine-key layout, on non-shuangpin schemas, and when the toggle is off; they must never alter primary title layout or key geometry, and VoiceOver text switches between `<Key>, shuangpin <legend>` and the plain default label with visibility.

### Candidate Bar

The candidate bar must prioritize readability and speed:

- The bar background should match the keyboard background.
- Do not add a card-like container or separator between the candidate bar and key rows unless a specific readability regression requires it.
- The first real candidate, such as `你好` after typing `nihao`, should be visually clear:
  - Text color: `.label`.
  - Weight: semibold.
  - Background: high-contrast pill drawn by `CandidateCollectionCell`.
- Composition/preedit fallback should use `.secondaryLabel`.
- Placeholder items should not appear as selectable candidates.
- The trailing candidate-bar control is always present in a 56 × 46pt action zone, flush with the keyboard surface trailing edge (`PD-CANDIDATE-BAR-IDLE-DISMISS-001`, superseded for the glyph by `KEYBOARD-BAR-CHEVRON-001`). Expand and idle-dismiss both use template `chevron.down` at the same point size (`KEYBOARD-BAR-CHEVRON-001` replaces the idle hollow-circle decision). Draw it with `UIButton(type: .custom)` and `.alwaysTemplate`, not `UIButton.Configuration`. A 1-pixel `.separator` stands on the button leading edge (height 0.6 × bar height, vertically centered) and hides with the button; the candidate viewport clips at that edge. Swipe-down expands only in expand mode. VoiceOver labels switch with the mode.
- Scoped exception (`KB-QUICKMENU-REDESIGN-001`): the idle leading quick-menu control is an iconless single-line bold rounded `Universe` wordmark (16 pt, or 14 pt when 16 pt would overlap the trailing 56 × 46 pt zone; hidden rather than truncated). Horizontal padding is 10 pt and the hit height is the full 46 pt bar (at least 44 pt). There is no leading entry separator; the trailing candidate-action separator stays. The expanded quick menu is not an outer card: it is pinned to the scrim under the candidate bar, uses the keyboard background, and lays out a 2 × 4 grid (8 pt outer margin, 6 pt spacing, 14 pt continuous corners). Row 1 shows the four existing actions with an SF Symbol, title, and visible current state; row 2 is geometry only (no label, button, or accessibility stop). Hits stay at least 44 pt, scrolling instead of clipping on short or sub-210 pt surfaces. While the menu is open the trailing control shows `chevron.up` and “关闭快捷设置”, and that branch calls `forceDismissQuickMenu` before any candidate-expand or keyboard-dismiss path.
- UI3-FONT-001 default tier 17 preserves the 17pt candidate / 15pt composition bases, each independently scaled with body Dynamic Type and capped at 28pt. The main App offers integer tiers 13–22 under 设置 → 键盘布局 → 候选字大小; every other tier uses fixed n / n−2 pt without system scaling. `CandidateFontSnapshot` is shared by keyboard rendering, measurement and the static App preview. Candidate row geometry remains unchanged.
- Candidate cells should render text with `UILabel` and an explicit highlighted background view. Avoid `UIButton.Configuration` for candidate display; it can interact poorly with system material compositing.
- Candidate `UICollectionView`s must use `CandidateScrollViewStyle.apply(to:)`. On iOS 26+, `UIScrollEdgeEffect` can create a rectangular fade/overlay over the first candidate row inside the system keyboard glass container.
- Candidate `UICollectionView` layouts should avoid real spacing between items. Keep item spacing at zero, put the visual gap inside the cell, and keep a nearly invisible backing view (`alpha` around `0.001`) so the apparent gap remains part of a cell's touch area in the Keyboard Extension.
- Compact expand/dismiss hits are exactly the visible 56 × 46pt action zone, disjoint from the clipped candidate viewport. Do not restore horizontal hit outsets into candidate text. The expanded-panel collapse control uses the same 56 × 46pt zone and screen position. Every expanded row ends at the panel width minus `minimumTouchSize` (44pt) and does not also subtract the right content inset, retaining 42pt candidate Cells. A cell may overlap the button by at most `actionZoneWidth − 44`; the centered glyph must not meet the chevron.
- The compact action zone and the expanded-panel collapse control have no gradient, material, or tint behind the button (`KEYBOARD-BAR-CHEVRON-001`). The collapse control keeps only the rotated `chevron.down` and its nearly transparent touch backing. Candidates in the compact bar clip at the trailing separator, with no additional 56pt trailing content inset. Recovery hides the compact button and separator together. Keep remaining effect ancestors at alpha 1 and unmasked; expanded-panel transitions hide the covered compact header rather than fading a material ancestor. The expanded viewport begins at the compact header and retains top-only corners; its clear background shares the existing keyboard surface. A temporary content-stack reveal mask hides covered keys without changing their frames or masking the Controller root; the original fixed T9 path bar above stays visible and interactive. The hidden compact header is restored only after that mask is removed.
- Candidate touch diagnostics should use the shared logger. Diagnostic logging must not change visible candidate or chevron styling; otherwise real-device hit testing can accidentally depend on the debug view.

Do not use tint-colored candidate text if it reduces contrast against the candidate background.

### Layout

Keyboard layout is built from `UIStackView` rows:

- Row construction lives in `KeyboardViewController+Rows.swift`, `KeyboardViewController+BottomRow.swift` and `KeyboardViewController+Presentation.swift`; `KeyboardViewController+Layout.swift` holds the height constraints and the rotation-priority lease.
- Keep style creation in `KeyboardViewController+KeyFactory.swift`.
- Keep candidate styling in `CandidateCell.swift` and candidate scroll-view safeguards in `CandidateScrollViewStyle.swift`.
- Keep Path Bar presentation in `T9PinyinPathBarView.swift` (plain labels + `CandidateScrollViewStyle`); do not reintroduce Configuration-drawn Path chips.
- Keep visual state refresh in `KeyboardViewController+Display.swift`.
- Keep press and long-press visuals in `KeyboardViewController+Gestures.swift`.

Avoid mixing business state and visual styling. Business logic belongs in `KeyboardCore`; the view controller should delegate actions to `KeyboardController.handle(_:)`.

### Programmatic view and concurrency hygiene

- Every programmatically added subview in `Keyboard` / `CandidateBarView` must set `translatesAutoresizingMaskIntoConstraints = false` immediately next to its `addSubview(_:)` call — never in a later setup block. A missing or deferred flag is the usual cause of views falling back to autoresizing frames and ending up misplaced or resized at runtime.
- Under `-default-isolation=MainActor`, pure value types that are exercised from `nonisolated` test suites must be marked `nonisolated` themselves. Do not force value-type logic onto the main actor just so a test can reach it, and do not mark view/controller types `nonisolated` to work around it.

## Main App

The main app lives under `Universe Keyboard/` and is SwiftUI-based. It should feel like a small **refined** companion Settings app—system-like hierarchy and density, with clearer rhythm and a little warmth in copy—not a marketing page.

### Structure

- Use `NavigationStack` per tab.
- Use `TabView` only for top-level main-App tabs (Home, optional Help while activation/recovery requires it, Settings). Help packaging is the activation sheet + Settings **？** recovery; the TipKit packaging of `PD-HELP-TIPKIT-001` was removed (`PB-020-TIPKIT-REMOVAL-001`).
- Settings root has four groups: **打字习惯** (剪贴板、联想与符号 / 键盘布局 / 键盘反馈 / 删除键 / 键盘外观), **输入方案** (RIME 方案设置), **数据与工具** (用户词典 / 词典文件 / RIME 云同步 / 输入洞察), and **通用** (显示与外观 / 通知与提醒 / 关于). Each group uses one card with hairline row separators. Use `AppIconTile` for row icons; never display raw schema IDs as subtitles. The trailing help icon stays secondary, with an orange incomplete badge. Keyboard height, candidate font and character-key style live under 键盘外观; 智能纠错 lives under 关于 → 诊断. Advanced input, fuzzy pinyin, candidate count and default-simplified stay in RIME 方案设置. Do not add a fourth tab or put identity/contact on Home.
- The keyboard-appearance page is a two-row hub; its two subpages hide the tab bar and use a non-interactive preview.
- UI4 storage exception: confirming keyboard height may write `keyboard_private_row_height` to the App Group. A present App Group value wins. Reset removes that key and does not write 45; on next appearance the extension deletes its private key instead of reviving it. In-keyboard confirmation still writes both stores. Direction and host-budget clamps still do not write back, and the keyboard V1 metric freeze remains in force.
- Prefer `Form` for detailed settings screens.
- Prefer grouped-background scroll layouts for guide/overview screens.
- Keep custom containers close to system grouped list appearance.
- Phase-1 polish scope: **Home** and **Settings** list chrome. Help / soft first-run packaging is the activation sheet track (`HELP-GUIDE-SHEET-001`); the TipKit packaging track (`HELP-TIPKIT-001`) was removed (`PB-020-TIPKIT-REMOVAL-001`); do not fold that redesign into unrelated list chrome polish.

### Components

Reuse these components:

- `AppTokens` (`AppRadius`, `AppSpacing`, `AppIconSize`): semantic layout constants — prefer these over raw `14` / `16` in shared chrome.
- `AppActionButton`: main-app content actions such as download, deploy, retry, reset, and destructive management commands. Visual owner is `AppActionButtonChrome` (`PD-APP-ACTION-BUTTON-CONTRAST-001`): iOS 26 uses Liquid Glass (`.regular.interactive()`) unless Reduce Transparency is on. Primary enabled = label fill + systemBackground text (light black/white text, dark white/black text) with `0.92` glass tint; secondary = untinted glass + label text (iOS 18 grouped fill + `0.5 pt` separator); destructive = red-tinted glass + red text. Disabled/busy keep the same pair at `0.40` opacity. Do not hand-style a gray pill that reads as disabled. Hit owner is the same chrome (`PD-APP-ACTION-BUTTON-HIT-AREA-001`): the full visible capsule (padding and empty glass included) is tappable via `contentShape` matching `cornerRadius` 16; do not leave `.plain` hitting only the title glyphs.
- `AppIconTile`: neutral grayscale soft icon tiles for lists and home cards.
- `AppCard`: secondary grouped card chrome (default continuous corner `AppRadius.card`).
- `SettingsGroup`: settings section title + content + optional caption footer.
- `SettingsIconRow`: leading `AppIconTile` + trailing control content.
- `EmptyStateView`: centered SF Symbol + title + optional message (dictionary, diagnostics, insights).
- `MetricCell`: value + label metric; optional selection/action for filter chips.
- `KeyValueRow`: title + trailing value status/detail row.
- `LoadingStateView`: inline `ProgressView` ± message for Form/overview busy states.
- `InfoSection`: titled grouped information sections (Guide and detail cards; radius `AppRadius.card`).
- `SettingsNavigationLink`: settings-style navigation rows (built on `AppCard` + `AppIconTile`).
- `ToggleRow` + shared `.toggleStyle(.appSwitch)` for all main-App switches (same look as Diagnostics). The style hosts system `UISwitch` and applies `AppSwitchChrome`: light on = black track + white thumb; dark on = white track + black thumb; off thumbs stay white. Do **not** reintroduce custom-drawn `ToggleStyle` Capsules in `Form` — they correlated with `SwiftUI.AsyncRenderer` / libdispatch crashes. Page-level `.tint(.primary)` keeps on-track monochrome and must not override the shared thumb pair. For gated children: always-mounted + `.disabled` + opacity dimming (no section insert/remove on master toggle).
- `BulletRow`: concise feature/checklist rows.
- `CapsuleBadge`: small metadata badges.
- `AppMotion` helpers: press style and card entrance (see Motion below).

Do not duplicate navigation row markup when `SettingsNavigationLink` fits. Do not hand-roll solid multicolor icon squares on Home/Settings when `AppIconTile` fits. Do not invent per-feature empty/metric/card chrome when the shared components above cover the pattern. Prefer `AppSpacing` / `AppRadius` over new magic numbers in main-app list chrome.

### Visual Rules

- Use `Color(.systemGroupedBackground)` for screen backgrounds.
- Use `Color(.secondarySystemGroupedBackground)` for grouped containers.
- Use rounded rectangles with continuous corners via `AppRadius.card` (**14**) for home cards and settings rows via `AppCard` (detail `Form` screens may stay closer to system defaults).
- App/settings icon tiles: `AppIconSize` + `AppRadius.control` through `AppIconTile`. Fill with tertiary system fill; symbol uses `.primary` monochrome—**not** solid brand-colored tiles.
- Keep spacing readable via `AppSpacing`: `screen` (16), `section` / `sectionLoose` (20–22), `group` (10), `card` / `cardComfort` (14–18).
- **Neutral palette (phase 1):** black / white / gray hierarchy (label / secondary / tertiary). Do not introduce a brand accent color yet. Global tab tint may stay `.primary`.
- **Semantic color exceptions:** clear status only—e.g. home streak flame may use `.orange` when the user has input today. Do not repaint whole sections with category rainbows.
- Copy tone: practical first, **slightly warm** one-liners OK on Home status captions and Settings group footers; avoid marketing slogans and long promotional blocks.
- Use `AppActionButton` for explicit in-page commands. Do not hand-style `.bordered` / `.borderedProminent` buttons for download, deploy, retry, reset, license acceptance, or destructive management actions unless a new reusable variant is added first. Do not override fill or foreground at call sites; pass `prominence` and `.disabled` only.
- First-download of a third-party scheme uses one primary `AppActionButton` titled `查看许可并下载`. It opens `SchemeLicenseView`; the sheet bottom button is `同意并下载` and is the only control that accepts the license and starts download/deploy (`PD-SCHEME-LICENSE-DOWNLOAD-CTA-001`). Do not pair `查看许可证` with a separate gray `同意并下载` on the card.
- For dense management actions inside `Form` sections, prefer a two-column adaptive grid with stable full-width action buttons over a single horizontal button row. Button labels must remain one line at normal text sizes and avoid vertical wrapping on narrow devices.
- RIME deployment progress, success, and failure notifications should use the main-app global bottom toast instead of one-off page-local popups. Detail pages may keep logs and retry actions, but should not duplicate transient deployment notifications.
- RIME candidate-learning backup, restore, reset, and automatic-backup operation results should also use the global bottom toast. The settings page should show stable per-scheme status with short text and compact icons, not a persistent message section for the last operation.
- Multi-scheme RIME settings should scale as a scheme list with per-scheme detail pages when each scheme has multiple controls. Avoid repeating every scheme across separate feature sections such as learning, backup, and reset.
- Scheme-specific RIME actions belong on that scheme's detail page. Keep global settings, such as candidate count, simplification, and deployment status, at the top-level RIME settings page unless the setting truly belongs to one scheme.
- Avoid oversized hero sections, gradients, decorative illustrations, and promotional copy.

### Silver accent tokens (main app, phase 2, §2.5)

Silver is a **metallic grayscale layer, not a brand accent**. It lives inside the neutral black/white/gray system and never introduces a hue. The token table is frozen to exactly four layers, defined only in `Universe Keyboard/Views/Components/AppSilverToken.swift`:

| Layer | Surface | Normal state |
|---|---|---|
| `hairline` | `AppCard` / `SettingsNavigationLink` card stroke (0.5pt overlay) | `Color(.separator)` base + 3% white→transparent top-lit linear gradient |
| `tileFill` | `AppIconTile` fill | tertiary fill base + 4% top-lit silver gradient; symbol stays `.primary` monochrome |
| `activePill` | Selected-state stroke (theme sample, current scheme row) | `Color(.label)` @ 25%, 1pt; selection semantics still rely on weight/background — silver stroke is only a second signal |
| `sliderTrack` | Slider tracks (feedback intensity, candidate count) | Reuses the `hairline` gradient structure; thumb stays the black/white `AppSwitchChrome` pair |

Rules:

- **Silver is not a brand accent.** It never renders text — the token table defines fills, strokes and tracks only, with no text-color token — and never paints functional keys, candidate text, the Path Bar, or tab tint. Statistics numerals and version numbers stay on the `.secondary` gray scale.
- **Keyboard Extension chapter: zero changes.** Silver tokens are main-App-only and must never be referenced from `Keyboard/`.
- Resolution is paired light/dark automatically via dynamic system colors; call sites must not hand-write silver values (use the token, do not restyle at the call site).
- **Reduce Transparency on:** gradients are disabled and every layer degrades to its solid base gray — no information loss.
- **Increase Contrast on:** layers switch to `Color(.opaqueSeparator)`.

### Motion (main app, phase P0)

Keep motion quiet and purposeful. Prefer shared helpers in `AppMotion.swift`:

- **Press:** `AppPressableButtonStyle` — brief scale (~0.98) + light opacity; no scale when Reduce Motion is on.
- **Home entrance:** staggered opacity + short rise via `appCardEntrance` (~0.32s, ~55ms stagger); play once per view lifetime; skip motion under Reduce Motion (show content immediately).
- **Status changes:** `contentTransition` (numeric / opacity) with ~0.2s ease; flame bounce only when motion is allowed.
- Do **not** add full-page parallax, looping springs, Lottie marketing loops, or custom Tab transitions in this phase.
- Always honor `accessibilityReduceMotion`.

## Accessibility And Contrast

Every UI change must pass this mental checklist:

- Text and important symbols are readable in light mode.
- Text and important symbols are readable in dark mode.
- Candidate text remains readable while typing quickly.
- Dynamic labels such as return key titles fit their button.
- Buttons keep stable sizes across state changes.
- Internal state is not stored in accessibility labels, identifiers, or values unless it is genuinely accessibility-related.

## Common Mistakes To Avoid

- Making the keyboard look like an app toolbar instead of a native keyboard.
- Using brand blue for candidate text when it lowers contrast.
- Adding card backgrounds inside the keyboard surface.
- Reintroducing candidate or Path scroll fade masks, or leaving iOS 26 `UIScrollEdgeEffect` enabled on candidate/Path lists.
- Drawing Path chips with `UIButton.Configuration` or opaque cell backgrounds that reintroduce a washed Path strip / hard top rectangle.
- Styling one button directly instead of adding or reusing a key style.
- Adding large custom SwiftUI sections when a `Form` or existing component would be more native.
- Changing layout constants without checking keyboard height and row stability.
- Introducing decorative gradients, large rounded pills, or marketing-style copy.

## Review Checklist

Before considering a UI change complete:

- The relevant style guide section was followed.
- Existing components/helpers were reused.
- Light/dark contrast was considered explicitly.
- Keyboard candidate readability was preserved.
- The Xcode build command above succeeded, or the blocker was documented.

Manual keyboard UI verification before changing the frozen baseline:

- Slow typing: press and hold a letter briefly, then release. Visual, click, and haptic feedback should feel like one event at touch-down.
- Rapid typing: type a short sequence quickly. System input clicks should remain natural, must not transfer Bluetooth route ownership, and the keyboard should remain responsive.
- Repeated key presses: press Shift, 123, input mode, Return, and Delete repeatedly. Feedback should not double-fire.
- Long-press delete: first delete should feel immediate; repeated deletes should keep a natural feedback rhythm.
- Edge keys: first and last keys in each row should not feel too close to the screen edge.
- Candidate commit: selecting candidates and expanded-panel candidates should keep readable candidate state and emit feedback once.
- Accessibility: VoiceOver labels remain semantic, and dynamic labels such as Return still fit.

### Continuous candidate reading (local UI-1)

Keep the existing compact and expanded CollectionViews over one published ordered list. Reading anchors
are presentation observations, not candidate IDs or selection authority. A meaningful partial item has
at least max(12pt,20% of its axis extent) visible; a pixel sliver yields to the next readable item.
Unscrolled collapse restores the original offset; a user pan transfers the current visible anchor.
Validate publication generation/revision/origin, live revision/origin, raw input, compact-view identity
and the candidate value before reusing an index. On mismatch reset deterministically; append-only
paging with unchanged snapshot preserves the anchor. Earlier items remain scrollable, never sliced off.

Flow positions are stable while scrolling. Only initial rows avoid the fixed action; later candidates
may pass behind its blur, whose hit zone never forwards selection. Reveal clips content rather than
resizing the keyboard; 0.18/0.16s transitions reject repeated toggles and candidate touches, and Reduce
Motion is immediate. Preserve V1–V6; integrated T9 Path always reserves34pt on eligible Chinese nine-key letters chrome (empty is blank and non-interactive).

## Key touch geometry publication

The root key stack completes pending nested layout before publishing one shared touch snapshot. Its own layout callback and explicit controller refresh use the same bounded synchronous publication; neither schedules retries or invalidates layout. Button tracking bounds, the persistent gap canvas and Debug drawing are updated together. Gap routing compares root/canvas and key layout geometry in root coordinates, with zero-point tolerance and no pixel rounding so subpixel midline moves remain observable. A mismatch publishes current cells once at the hit-test entry without running layout or retrying; both gap ownership and key-face protection must remain valid. The input point is rebased through root coordinates if publication moves the canvas. Touch layout ignores the transient button press-feedback transform, so feedback does not resize touch ownership. This repairs publication timing without changing key spacing, midpoint ownership or height negotiation.
