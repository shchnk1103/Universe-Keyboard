# Worker handoff note

`scripts/kos/kos-handoff-note.py` writes the machine-checked ending of a worker report. It does not claim a badge and it does not dispatch the next task.

## Identity line

Line 2 of a report is one line, shared with report lint (R8):

```text
Lucy (Executor); runtime identity: Codex
```

The pattern lives only in `scripts/kos/clauses_spec.py` (`REPORT_IDENTITY_RE`). A new report is checked even when no `REPORT_ACK.json` is present. Older reports stay exempt only when an ack ledger records them before the R8 cutoff.

## Snapshot

The generator copies the report bytes into a sibling file named `report.md.snapshot-<sha256>` before it appends the handoff. The name is not `*.md`, so report scanners do not treat it as another report. The file is created with `xb`: an existing path is never overwritten. The `NEXT-HANDOFF` `input` is that snapshot plus the sha256 measured from those bytes.

## Two paste regions

Stdout is two regions. Paste only the first into the report, so `NEXT-HANDOFF` stays the last non-empty line.

1. Report ending: the worker's own badge-release line, a fenced four-line hand-back block (`交回` / `事项` / `报告` / `SHA-256`), then the `NEXT-HANDOFF` line.
2. Draft dispatch block, only when the next station is not PM. It is printed after the tail line and is not part of the report.

## Draft block versus a real dispatch

The draft is `scripts/kos/kos-block.sh --print` with no `--task-id`, `--task-dir`, or `--auth-path`. That path only renders. It does not pass the queue gate, take resource locks, or write `CURRENT.json`. The task id is derived from `.../Universe-Keyboard/<TASK-ID>/...` in the packet path. Sending the block still requires the normal dispatch entry, which does those checks. A seat must be free (badge released and no task in flight), and the same task id must not already be claimed.

## Packet type

`packet_type` is not implied by every role. Defaults: Quality → `quality-review`, Executor（代码） → `code`, Executor（记录/文档） → `publish`, PM → `none`. Preflight, architecture, and any ambiguous role need `--packet-type`. `fix` stays available for old reports. `none` is only a handoff back to PM. A non-success status (`FAIL`, `BLOCKED`, `STOPPED`, `PARTIAL`) must hand back to PM.

## Check

`--check` reads the report already on disk. It requires the badge line, the fenced hand-back, and a final `NEXT-HANDOFF` whose snapshot exists, hashes to the recorded sha256, and is a byte prefix of the report.
