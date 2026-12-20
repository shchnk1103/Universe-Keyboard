#!/usr/bin/env python3
"""Resolve one deterministic iOS Simulator target for the CI jobs.

Why this script exists
----------------------
A GitHub macOS runner can have the same device name (for example
"iPhone 17 Pro") installed on more than one iOS runtime. When xcodebuild is
given only ``-destination 'platform=iOS Simulator,name=iPhone 17 Pro'`` it
matches every such device and silently uses the first one. The simulator the
"ensure" step reported and the simulator xcodebuild actually used can then
disagree, which makes the CI evidence impossible to trust.

This script waits for CoreSimulator to register the device (GitHub runners can
answer before any device exists), selects one device deterministically when
several runtimes match, and prints/exports its full UDID. The workflow then
passes ``id=<udid>`` to xcodebuild, so the target is pinned and reproducible.

The script only *reads* simulator state. It never creates or deletes devices.
"""

import argparse
import json
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from typing import Any, Dict, Mapping, Optional, Sequence, Tuple

DEFAULT_DEVICE_NAME = "iPhone 17 Pro"
DEFAULT_TIMEOUT_SECONDS = 120.0
DEFAULT_POLL_SECONDS = 5.0


@dataclass(frozen=True)
class RuntimeInfo:
    identifier: str
    version: str
    name: str


@dataclass(frozen=True)
class SimulatorTarget:
    device_name: str
    udid: str
    ios_version: str
    runtime_identifier: str


def version_key(version: str) -> Tuple[int, ...]:
    """Turn "26.5" into (26, 5), so 26.10 sorts after 26.9.

    Comparing the raw strings would put "26.10" before "26.9"; CI must pick
    the newest runtime by its numeric version.
    """
    return tuple(int(part) for part in re.findall(r"\d+", version or ""))


def parse_runtimes(payload: Mapping[str, Any]) -> Dict[str, RuntimeInfo]:
    """Map runtime identifier -> metadata, keeping only available iOS runtimes."""
    runtimes: Dict[str, RuntimeInfo] = {}
    for entry in payload.get("runtimes") or []:
        identifier = str(entry.get("identifier") or "")
        # These test bundles only run on iOS. Guard against picking watchOS or
        # tvOS by accident if the runner image ever reports them.
        if not identifier or "iOS" not in identifier:
            continue
        if entry.get("isAvailable") is False:
            continue
        runtimes[identifier] = RuntimeInfo(
            identifier=identifier,
            version=str(entry.get("version") or ""),
            name=str(entry.get("name") or ""),
        )
    return runtimes


def matching_devices(
    devices: Mapping[str, Any], device_name: str
) -> Sequence[Tuple[str, Mapping[str, Any]]]:
    """Return (runtime identifier, device) pairs for the requested device name.

    ``devices`` is the ``devices`` map from ``simctl list devices -j``:
    runtime identifier -> list of devices.
    """
    matches: list = []
    for runtime_identifier, entries in devices.items():
        for device in entries or []:
            if device.get("name") != device_name:
                continue
            # Older simctl payloads omit "isAvailable"; treat omission as available.
            if device.get("isAvailable") is False:
                continue
            matches.append((str(runtime_identifier), device))
    return matches


def select_target(
    devices: Mapping[str, Any],
    runtimes_payload: Mapping[str, Any],
    device_name: str,
) -> Tuple[Optional[SimulatorTarget], str]:
    """Pick the newest matching runtime; return (target or None, human reason)."""
    runtimes = parse_runtimes(runtimes_payload)
    candidates = []
    for runtime_identifier, device in matching_devices(devices, device_name):
        runtime = runtimes.get(runtime_identifier)
        # Only devices on an available iOS runtime can host these test bundles.
        # A device whose runtime metadata is absent (for example watchOS, or a
        # runtime CoreSimulator has not registered yet) is not a candidate.
        if runtime is None:
            continue
        ios_version = runtime.version
        candidates.append(
            {
                "runtime_identifier": runtime_identifier,
                "device": device,
                "ios_version": ios_version,
                # Newest runtime first. Runtime identifier and UDID break ties so
                # the same runner image always resolves to the same device.
                "sort_key": (
                    version_key(ios_version),
                    runtime_identifier,
                    str(device.get("udid") or ""),
                ),
            }
        )

    if not candidates:
        return None, f'No available "{device_name}" simulator is registered yet.'

    candidates.sort(key=lambda candidate: candidate["sort_key"], reverse=True)
    chosen = candidates[0]
    chosen_version = chosen["ios_version"] or "unknown"

    if len(candidates) == 1:
        reason = (
            f'Only one available "{device_name}" is registered '
            f'(iOS {chosen_version}, {chosen["runtime_identifier"]}).'
        )
    else:
        other_versions = ", ".join(
            sorted({candidate["ios_version"] or "unknown" for candidate in candidates[1:]})
        )
        reason = (
            f'{len(candidates)} available "{device_name}" devices span multiple '
            f'runtimes; selected iOS {chosen_version} '
            f'({chosen["runtime_identifier"]}) as the newest. '
            f'Other versions: {other_versions}.'
        )

    target = SimulatorTarget(
        device_name=device_name,
        udid=str(chosen["device"].get("udid") or ""),
        ios_version=chosen_version,
        runtime_identifier=chosen["runtime_identifier"],
    )
    return target, reason


def evidence_line(target: SimulatorTarget) -> str:
    """One line carrying the full identity of the chosen simulator."""
    return (
        f"Simulator target: {target.device_name} · iOS {target.ios_version} · "
        f"UDID {target.udid} · runtime {target.runtime_identifier}"
    )


def write_github_output(path: str, target: SimulatorTarget) -> None:
    """Append step outputs consumed by ``steps.<id>.outputs`` in the workflow."""
    lines = [
        f"udid={target.udid}",
        f"ios_version={target.ios_version}",
        f"runtime_identifier={target.runtime_identifier}",
        f"device_name={target.device_name}",
    ]
    with open(path, "a", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")


def append_step_summary(path: str, target: SimulatorTarget) -> None:
    """Add the evidence line to the GitHub Actions job summary."""
    line = (
        f"Simulator: {target.device_name} · iOS {target.ios_version} · "
        f"UDID {target.udid}"
    )
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(line + "\n")


def query_simctl_json(arguments: Sequence[str]) -> Mapping[str, Any]:
    """Run ``xcrun simctl <arguments>`` and parse its JSON output."""
    completed = subprocess.run(
        ["xcrun", "simctl", *arguments],
        check=True,
        capture_output=True,
        text=True,
    )
    return json.loads(completed.stdout)


def dump_available_simulators() -> None:
    """Dump the runner's devices and runtimes to stderr for troubleshooting."""
    for arguments in (
        ("list", "devices", "available"),
        ("list", "runtimes", "available"),
    ):
        try:
            completed = subprocess.run(
                ["xcrun", "simctl", *arguments],
                capture_output=True,
                text=True,
            )
            print(completed.stdout or completed.stderr, file=sys.stderr)
        except OSError as error:  # xcrun itself is missing
            print(f"xcrun simctl {' '.join(arguments)} failed: {error}", file=sys.stderr)


def resolve(
    device_name: str,
    timeout_seconds: float,
    poll_seconds: float,
) -> SimulatorTarget:
    """Poll until a matching device is registered, or raise TimeoutError."""
    deadline = time.monotonic() + timeout_seconds
    attempt = 0
    last_reason = "no query attempted"

    while True:
        attempt += 1
        try:
            devices_payload = query_simctl_json(["list", "devices", "available", "-j"])
            runtimes_payload = query_simctl_json(
                ["list", "runtimes", "available", "-j"]
            )
            target, reason = select_target(
                devices_payload.get("devices") or {}, runtimes_payload, device_name
            )
            if target is not None:
                print(f"Attempt {attempt}: {reason}")
                return target
            last_reason = reason
            print(f"Attempt {attempt}: {reason} Waiting for CoreSimulator.")
        except (subprocess.CalledProcessError, OSError, json.JSONDecodeError) as error:
            last_reason = str(error)
            print(f"Attempt {attempt}: simctl query failed: {error}")

        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        time.sleep(min(poll_seconds, remaining))

    dump_available_simulators()
    raise TimeoutError(
        f'No usable "{device_name}" simulator after {attempt} attempt(s) '
        f"in {timeout_seconds:g}s: {last_reason}"
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--name",
        default=DEFAULT_DEVICE_NAME,
        help=f'simulator device name (default: "{DEFAULT_DEVICE_NAME}")',
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=DEFAULT_TIMEOUT_SECONDS,
        help=f"seconds to wait for the device to register (default: {DEFAULT_TIMEOUT_SECONDS:g})",
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=DEFAULT_POLL_SECONDS,
        help=f"seconds between attempts (default: {DEFAULT_POLL_SECONDS:g})",
    )
    parser.add_argument(
        "--github-output",
        help="path to $GITHUB_OUTPUT; writes udid/ios_version/runtime_identifier/device_name",
    )
    parser.add_argument(
        "--step-summary",
        help="path to $GITHUB_STEP_SUMMARY; appends the simulator evidence line",
    )
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        target = resolve(args.name, args.timeout, args.interval)
    except TimeoutError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    print(evidence_line(target))
    if args.github_output:
        write_github_output(args.github_output, target)
    if args.step_summary:
        append_step_summary(args.step_summary, target)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
