# Knowledge OS 2.0

> **Version:** `2.0.0`
>
> **Status:** Canonical specification, Zero-Context Startup and operational migration accepted
>
> **Source of Truth:** this directory for frozen governance and startup; [`../KNOWLEDGE_OS.md`](../KNOWLEDGE_OS.md) for operational entry
>
> **Assignments:** [`KOS-GOV-001`](../assignments/kos-gov-001.md), [`KOS-BOOT-001`](../assignments/kos-boot-001.md), [`KOS-MIG-001`](../assignments/kos-mig-001.md); design-only **[`KOS-2.1-OPS-001`](../assignments/kos-2.1-ops-001.md)** (2.0 remains binding)

This directory is the canonical repository-backed specification for Knowledge OS 2.0.

Knowledge OS 2.0 is a governance specification. It defines how repository knowledge is organized, assigned, changed, reviewed and migrated. It is not product runtime behavior, implementation code, Benchmark evidence or domain architecture.

## 看板与任务状态对账

派发前运行 `python3 scripts/kos/kos-reconcile.py`，检查看板、任务状态和角色是否一致。ack 单条或批量报告后也会自动检查，有差异时打印警告，不改变 ack 的退出码。输出仅供核查，不会修改状态；排查期间可能看到操作进行中的短暂差异。

加 `--fail-on-drift` 可在发现差异时返回非零退出码；`--home PATH` 可指定 KOS 工作目录。运行 `python3 scripts/kos/kos-reconcile.py --live-drift` 可比较 live 工具和仓库脚本的 SHA-256 前 12 位，包括单边缺失的文件；此命令不会部署工具。可用 `--repo PATH` 指定仓库根目录。

## Canonical Documents

- [`Knowledge OS 2.0 Specification`](knowledge-os-2.0-specification.md) — frozen principles, authority model, lifecycle model, state and phase model, task level specification, repository change policy, migration specification and repository structure specification.
- [`Zero-Context Startup Layer`](zero-context-startup.md) — startup workflow, reading order, discovery rules, repository-truth discovery, validation and prompt compression guidance for new AI sessions.
- [`Migration Readiness Assessment`](migration-readiness.md) — historical readiness assessment from KOS-GOV-001 publication (not current migration status).
- [`Migration completion record`](migration-001-record.md) — KOS-MIG-001 execution evidence, validation, scope compliance and rollback.

## Post-Migration Authority

After [`KOS-MIG-001`](../assignments/kos-mig-001.md):

| Concern | Owner |
|---|---|
| Frozen Knowledge OS 2.0 contract | `knowledge-os-2.0-specification.md` |
| Zero-Context Startup | `zero-context-startup.md` |
| Operational layers / navigation protocol / self-healing | [`../KNOWLEDGE_OS.md`](../KNOWLEDGE_OS.md) |
| Migration execution evidence | `migration-001-record.md` |

Navigation is single-track. Do not treat pre-migration “v1 remains operational” language as current guidance.

## Authority Boundary

If this directory conflicts with an applicable open Assignment, return to Product Lead for revalidation. Do not resolve the conflict by redesigning Knowledge OS.

Closed publication Assignments remain historical authority for their own deliverables; they do not authorize new redesign or domain migration by themselves.

## Knowledge OS 2.1 Operational Maturity (ops under 2.0)

| Artifact | Role |
|---|---|
| [`kos-2.1-operational-maturity.md`](kos-2.1-operational-maturity.md) | **Published ops package** (M-01…M-05, S-02/S-03) |
| [`ACTIVE_WORK.md`](../ACTIVE_WORK.md) | Historical snapshot (frozen 2026-11-07); unfinished work and priorities live in [`PORTFOLIO.md`](../PORTFOLIO.md); Assignment remains lifecycle SoT |
| [`PD-KOS-2.1-OPS-IMPL-001`](../product-decisions/KOS-2.1-OPS-IMPL-001-authorization.md) | Implementation authorization |
| [`kos-2.1-ops-design-draft.md`](kos-2.1-ops-design-draft.md) | Historical design draft |
| [`Architecture review`](../assignments/kos-2.1-ops-001-architecture-review.md) | Design Pass with conditions |

**2.0 remains the frozen constitution.** The 2.1 ops package does not replace it
and does not authorize dual-track or Migration by itself.

## KOS 2.2 Advisory Reliability Layer

Universe Keyboard has adopted KOS Agent Kit v0.9.0 in advisory mode. E-01, A-01/B-01, P-01 and D-01 still require explicit opt-in on new records. The selected M-02 and new reviewer-lane rules are prospective; see UPGRADE_STATUS for their boundaries:

| Artifact | Role |
|---|---|
| [`UPGRADE_STATUS.md`](UPGRADE_STATUS.md) | Adopted version, disposition and next review Source of Truth |
| [`.kos/project.json`](../../.kos/project.json) | Included records, claims, environments, Gate policies and mode |
| [`KOS-UPGRADE-UK-001`](../assignments/kos-upgrade-uk-001.md) | First advisory adoption (`v0.5.0`) |
| [`KOS-ASTRA-UPGRADE-001`](../assignments/kos-astra-upgrade-001.md) | Historical v0.7.0 adoption |
| [KOS-UPGRADE-UK-006](../product-decisions/KOS-UPGRADE-UK-006-v0.9.0-adoption.md) | Current Adopted pin v0.9.0 advisory; M-02 and new independent reviewer-lane clauses apply prospectively |
| [`PD-KOS-UPGRADE-UK-005`](../product-decisions/KOS-UPGRADE-UK-005-release-evidence-adoption.md) | Project-level `kos.release-evidence` v1.0 prospective adoption decision |
| [`PD-KOS-UPGRADE-UK-005-P1-B-SCOPE`](../product-decisions/KOS-UPGRADE-UK-005-P1-B-scope.md) | Option A residual disposition: duplicate UI/storage `Not applicable`; migration/backfill and background sync `Deferred`/unauthorized |
| [`KOS-RELEASE-EVIDENCE-IMPLEMENTATION-001`](../assignments/kos-release-evidence-implementation-001.md) | Parent handoff; P0 Profile/owner-map stage closed, child P1 remains active for P-01/D-01 and Product/Release boundaries; `REP-Q-01` and candidate-bound hosted provenance closed |
| [`KOS-RELEASE-EVIDENCE-IMPLEMENTATION-001-P1`](../assignments/kos-release-evidence-implementation-001-p1.md) | P1-A delta-aware adapter/fixtures/focused-validation scope; [REP-Q-01 / hosted provenance receipt](../evidence/kos-release-evidence-implementation-001-p1-rep-q-01-hosted-provenance-2026-09-15.md); no P1-B implementation handoff under Option A |
| [`AUTH-KOS-RELEASE-EVIDENCE-IMPLEMENTATION-001-P1`](../authorizations/AUTH-KOS-RELEASE-EVIDENCE-IMPLEMENTATION-001-P1.md) | Active P1-A implementation Authorization; scoped commit/push/PR separately authorized; no merge or publication authorization |
| [`release-evidence-profile.md`](release-evidence-profile.md) | Project-owned adapter Profile; content-free fields and derived-state boundary |

KOS 2.2 adds machine-readable record envelopes and deterministic read-only
validation on top of KOS 2.0/2.1. It does not replace their authority or
lifecycle rules. Historical records are not automatically invalid because they
lack an envelope; adoption remains progressive until a separately authorized
Upgrade Assignment enables `required`.

Structural validator success is not Product, Architecture, Quality, merge,
TestFlight or Release approval. Do not copy the upstream Kit into this directory
or rewrite frozen KOS 2.0 text; use the pinned upstream release for executable
envelope semantics and keep project-specific truth in this repository.

## Non-goals

This directory does not authorize by mere existence:

- further repository migration beyond accepted records;
- implementation work;
- production code changes;
- test changes;
- Runtime, RIME, Benchmark, Registry or ADR product changes;
- Knowledge OS 2.1 or 3.0;
- new roles, lifecycle concepts, object models or governance principles without a new Product Assignment.

## Scheme Delivery 复盘建议

> **Superseded for current status:** see [PD-KOS-IMPROVEMENT-SUGGESTIONS-001](../product-decisions/KOS-IMPROVEMENT-SUGGESTIONS-001-disposition.md) (`2026-09-10 Asia/Shanghai`). Eight directions are Adopted and `KOS-SUG-04` is Deferred. Adopted is not implementation authority.

- [原始建议稿](kos-improvement-suggestions-scheme-delivery-2026-09-09.md) — 历史提案，不再是当前处置。
- [处置台账](kos-improvement-suggestions-scheme-delivery-2026-09-09-disposition-ledger.md) — 当前方向、边界与后续 Assignment。

## 外部公测发布复盘建议

- [证据分级与差异验证建议稿](kos-improvement-suggestions-public-beta-release-2026-09-13.md) — **建议稿；未采纳**，不改变当前 KOS、Release Gate 或任何授权边界。
- 该建议稿派生的有界 [ADR 0035](../architecture/decisions/0035-release-evidence-accumulation-and-promotion.md) 已由 Human Product Owner 正式采纳；建议稿其余方向不因此自动采纳。
- 工具路由：[KOS 包生成与报告核对工具](../../scripts/kos/README.md) — 新建任务目录、冻结任务包、核对报告、事实来源检查与目录清单对照（仓库内权威来源）。

## PM 工作手册

- [PM 手册](pm-playbook.md) — PM 职责与工作规则。
- [固定条款库](pm-packet-clauses.md) — 写任务包时复制粘贴用的条款。
- [PM 状态与交接约定](pm-state-and-handoff.md) — PM 外置文件布局、当前状态文件格式与交接清单。
