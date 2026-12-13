#!/usr/bin/env python3
"""Tailnet safety guard: taskbar warning, notifications, and optional auto-switch-back.

Prevents forgetting a machine on a secondary Tailscale tailnet by providing:
  - `tailnet-guard bar`          Waybar/AGS-compatible status output (empty when OK)
  - `tailnet-guard check`        Periodic check (systemd user timer): notify + optional auto-switch
  - `tailnet-guard status`       Human-readable or JSON status summary
  - `tailnet-guard switch-back`  Switch back to the expected primary tailnet
  - `tailnet-guard snooze <min>` Temporarily snooze warnings & auto-switch
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Config & state
# ---------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class GuardConfig:
    expected_tailnet: str | None
    expected_profile: str | None
    notify_after_minutes: int
    notify_repeat_minutes: int
    auto_switch_after_minutes: int | None


def _user_config_path() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    return base / "tailnet-guard" / "config.json"


def _state_path() -> Path:
    base = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state"))
    return base / "tailnet-guard" / "state.json"


def _parse_optional_int(raw: str | None) -> int | None:
    if raw is None or raw.strip() == "":
        return None
    return int(raw.strip())


def load_config(expected_override: str | None = None) -> GuardConfig:
    expected = os.environ.get("TAILNET_GUARD_EXPECTED", "").strip() or None
    profile = os.environ.get("TAILNET_GUARD_PROFILE", "").strip() or None
    notify_after = int(os.environ.get("TAILNET_GUARD_NOTIFY_AFTER_MIN", "15"))
    notify_repeat = int(os.environ.get("TAILNET_GUARD_NOTIFY_REPEAT_MIN", "15"))
    auto_switch = _parse_optional_int(os.environ.get("TAILNET_GUARD_AUTO_SWITCH_MIN"))

    cfg_file = _user_config_path()
    if cfg_file.exists():
        try:
            overrides = json.loads(cfg_file.read_text(encoding="utf-8"))
            if isinstance(overrides, dict):
                if "expected_tailnet" in overrides:
                    expected = overrides["expected_tailnet"] or None
                if "expected_profile" in overrides:
                    profile = overrides["expected_profile"] or None
                if "notify_after_minutes" in overrides:
                    notify_after = int(overrides["notify_after_minutes"])
                if "notify_repeat_minutes" in overrides:
                    notify_repeat = int(overrides["notify_repeat_minutes"])
                if "auto_switch_after_minutes" in overrides:
                    val = overrides["auto_switch_after_minutes"]
                    auto_switch = None if val is None else int(val)
        except (OSError, ValueError, TypeError):
            pass

    if expected_override is not None:
        expected = expected_override.strip() or None

    return GuardConfig(
        expected_tailnet=expected,
        expected_profile=profile,
        notify_after_minutes=max(0, notify_after),
        notify_repeat_minutes=max(1, notify_repeat),
        auto_switch_after_minutes=auto_switch,
    )


@dataclasses.dataclass
class GuardState:
    off_primary_tailnet: str | None = None
    off_primary_since: float | None = None
    last_notified_at: float | None = None
    snooze_until: float | None = None
    inferred_primary: str | None = None


def load_state(path: Path | None = None) -> GuardState:
    target = path or _state_path()
    if not target.exists():
        return GuardState()
    try:
        raw = json.loads(target.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            return GuardState()
        return GuardState(
            off_primary_tailnet=raw.get("off_primary_tailnet"),
            off_primary_since=raw.get("off_primary_since"),
            last_notified_at=raw.get("last_notified_at"),
            snooze_until=raw.get("snooze_until"),
            inferred_primary=raw.get("inferred_primary"),
        )
    except (OSError, ValueError):
        return GuardState()


def save_state(state: GuardState, path: Path | None = None) -> None:
    target = path or _state_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(dataclasses.asdict(state), indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, target)


# ---------------------------------------------------------------------------
# Tailscale querying & profile parsing
# ---------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class TailscaleStatus:
    available: bool
    backend_state: str
    tailnet_name: str
    magic_dns_suffix: str
    error: str = ""


@dataclasses.dataclass(frozen=True)
class TailscaleProfile:
    profile_id: str
    tailnet: str
    account: str
    active: bool


def query_tailscale_status() -> TailscaleStatus:
    if not shutil.which("tailscale"):
        return TailscaleStatus(
            available=False,
            backend_state="Unavailable",
            tailnet_name="",
            magic_dns_suffix="",
            error="tailscale binary not found",
        )
    try:
        proc = subprocess.run(
            ["tailscale", "status", "--json"],
            text=True,
            capture_output=True,
            check=False,
            timeout=5,
        )
    except subprocess.TimeoutExpired:
        return TailscaleStatus(
            available=False,
            backend_state="Timeout",
            tailnet_name="",
            magic_dns_suffix="",
            error="tailscale status timed out",
        )

    if proc.returncode != 0:
        return TailscaleStatus(
            available=False,
            backend_state="Error",
            tailnet_name="",
            magic_dns_suffix="",
            error=(proc.stderr or proc.stdout).strip(),
        )

    try:
        data: dict[str, Any] = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        return TailscaleStatus(
            available=False,
            backend_state="Error",
            tailnet_name="",
            magic_dns_suffix="",
            error=f"invalid json: {exc}",
        )

    cur = data.get("CurrentTailnet") or {}
    return TailscaleStatus(
        available=True,
        backend_state=str(data.get("BackendState") or "Unknown"),
        tailnet_name=str(cur.get("Name") or ""),
        magic_dns_suffix=str(cur.get("MagicDNSSuffix") or ""),
    )


def parse_switch_list(raw: str) -> list[TailscaleProfile]:
    """Parse `tailscale switch --list` tabular output."""
    profiles: list[TailscaleProfile] = []
    for line in raw.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("ID"):
            continue
        # Columns are separated by 2+ spaces, or fall back to whitespace split.
        parts = re.split(r"\s{2,}", stripped)
        if len(parts) < 3:
            parts = stripped.split(None, 2)
        if len(parts) < 3:
            continue
        profile_id, tailnet, account_raw = parts[0].strip(), parts[1].strip(), parts[2].strip()
        active = account_raw.endswith("*")
        account = account_raw.rstrip("*")
        profiles.append(
            TailscaleProfile(
                profile_id=profile_id,
                tailnet=tailnet,
                account=account,
                active=active,
            )
        )
    return profiles


def list_tailscale_profiles() -> list[TailscaleProfile]:
    if not shutil.which("tailscale"):
        return []
    try:
        proc = subprocess.run(
            ["tailscale", "switch", "--list"],
            text=True,
            capture_output=True,
            check=False,
            timeout=5,
        )
    except subprocess.TimeoutExpired:
        return []
    if proc.returncode != 0:
        return []
    return parse_switch_list(proc.stdout)


def resolve_target_profile(cfg: GuardConfig, expected_tailnet: str | None) -> str | None:
    if cfg.expected_profile:
        return cfg.expected_profile
    if not expected_tailnet:
        return None
    target_lower = expected_tailnet.lower()
    for prof in list_tailscale_profiles():
        if prof.tailnet.lower() == target_lower:
            return prof.profile_id
    return None


def send_notification(summary: str, body: str, *, urgency: str = "normal") -> bool:
    if not shutil.which("notify-send"):
        return False
    try:
        proc = subprocess.run(
            [
                "notify-send",
                "--app-name=tailnet-guard",
                f"--urgency={urgency}",
                summary,
                body,
            ],
            check=False,
            capture_output=True,
            timeout=5,
        )
        return proc.returncode == 0
    except subprocess.TimeoutExpired:
        return False


def format_minutes(minutes: float) -> str:
    total = max(0, int(minutes))
    hours, mins = divmod(total, 60)
    if hours > 0:
        return f"{hours}h{mins:02d}m"
    return f"{mins}m"


# ---------------------------------------------------------------------------
# Core evaluation
# ---------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class Evaluation:
    status: str  # ok | wrong_tailnet | disconnected
    current_tailnet: str
    expected_tailnet: str
    backend_state: str
    elapsed_minutes: float | None
    snoozed_minutes: float | None


def evaluate(
    ts: TailscaleStatus,
    cfg: GuardConfig,
    state: GuardState,
    *,
    now: float,
) -> Evaluation:
    expected = cfg.expected_tailnet or state.inferred_primary or ts.tailnet_name
    snoozed_min: float | None = None
    if state.snooze_until and state.snooze_until > now:
        snoozed_min = (state.snooze_until - now) / 60.0

    if not ts.available or ts.backend_state != "Running":
        return Evaluation(
            status="disconnected",
            current_tailnet=ts.tailnet_name,
            expected_tailnet=expected,
            backend_state=ts.backend_state,
            elapsed_minutes=None,
            snoozed_minutes=snoozed_min,
        )

    if not expected or ts.tailnet_name.lower() == expected.lower():
        return Evaluation(
            status="ok",
            current_tailnet=ts.tailnet_name,
            expected_tailnet=expected,
            backend_state=ts.backend_state,
            elapsed_minutes=0.0,
            snoozed_minutes=snoozed_min,
        )

    elapsed_min: float | None = None
    if (
        state.off_primary_tailnet == ts.tailnet_name
        and state.off_primary_since is not None
    ):
        elapsed_min = max(0.0, (now - state.off_primary_since) / 60.0)

    return Evaluation(
        status="wrong_tailnet",
        current_tailnet=ts.tailnet_name,
        expected_tailnet=expected,
        backend_state=ts.backend_state,
        elapsed_minutes=elapsed_min,
        snoozed_minutes=snoozed_min,
    )


# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------


def cmd_bar(args: argparse.Namespace) -> int:
    now = time.time()
    cfg = load_config(args.expected)
    state = load_state()
    ts = query_tailscale_status()
    ev = evaluate(ts, cfg, state, now=now)

    if ev.status == "ok":
        payload = {
            "text": "",
            "tooltip": f"Tailscale: {ev.current_tailnet}",
            "class": "ok",
            "alt": "ok",
        }
        plain = ""
    elif ev.status == "disconnected":
        payload = {
            "text": "⚠ tailscale off",
            "tooltip": f"Tailscale state: {ev.backend_state}",
            "class": "disconnected",
            "alt": "disconnected",
        }
        plain = f"⚠ tailscale ({ev.backend_state})"
    else:
        dur = format_minutes(ev.elapsed_minutes) if ev.elapsed_minutes is not None else ""
        suffix = f" ({dur})" if dur else ""
        snooze_note = (
            f"\nSnoozed for {format_minutes(ev.snoozed_minutes)}"
            if ev.snoozed_minutes is not None
            else ""
        )
        cls = (
            "critical"
            if ev.elapsed_minutes is not None
            and ev.elapsed_minutes >= cfg.notify_after_minutes
            else "warning"
        )
        payload = {
            "text": f"⚠ {ev.current_tailnet}{suffix}",
            "tooltip": (
                f"Non-primary tailnet: {ev.current_tailnet}{suffix}\n"
                f"Expected: {ev.expected_tailnet}\n"
                f"Run 'tailnet-guard switch-back' to switch back{snooze_note}"
            ),
            "class": cls,
            "alt": cls,
        }
        plain = payload["text"]

    if args.format == "plain":
        print(plain)
    else:
        print(json.dumps(payload, ensure_ascii=False))
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    now = time.time()
    cfg = load_config(args.expected)
    state = load_state()
    ts = query_tailscale_status()
    ev = evaluate(ts, cfg, state, now=now)

    if args.json:
        data = {
            **dataclasses.asdict(ev),
            "notify_after_minutes": cfg.notify_after_minutes,
            "auto_switch_after_minutes": cfg.auto_switch_after_minutes,
        }
        print(json.dumps(data, indent=2))
        return 0

    print(f"Backend state : {ev.backend_state}")
    print(f"Current       : {ev.current_tailnet or '-'}")
    print(f"Expected      : {ev.expected_tailnet or '(auto)'}")
    print(f"Guard status  : {ev.status}")
    if ev.status == "wrong_tailnet" and ev.elapsed_minutes is not None:
        print(f"Off-primary   : {format_minutes(ev.elapsed_minutes)}")
    if ev.snoozed_minutes is not None:
        print(f"Snoozed       : {format_minutes(ev.snoozed_minutes)} remaining")
    auto_str = (
        f"{cfg.auto_switch_after_minutes}m"
        if cfg.auto_switch_after_minutes is not None
        else "disabled"
    )
    print(f"Notify after  : {cfg.notify_after_minutes}m | Auto-switch: {auto_str}")
    return 0


def _switch_back(cfg: GuardConfig, expected: str | None, *, dry_run: bool) -> tuple[bool, str]:
    target = resolve_target_profile(cfg, expected)
    if not target:
        return (
            False,
            f"Could not find a Tailscale profile matching '{expected}' in `tailscale switch --list`.",
        )
    if dry_run:
        return True, f"[dry-run] Would run: tailscale switch {target} (for {expected})"

    proc = subprocess.run(
        ["tailscale", "switch", target],
        text=True,
        capture_output=True,
        check=False,
        timeout=10,
    )
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout).strip()
        return False, f"tailscale switch {target} failed: {err}"
    return True, f"Switched back to {expected} (profile {target})."


def cmd_check(args: argparse.Namespace) -> int:
    now = time.time()
    cfg = load_config(args.expected)
    state = load_state()
    ts = query_tailscale_status()

    # If no expected tailnet was configured, remember the first running tailnet as primary.
    if not cfg.expected_tailnet and not state.inferred_primary and ts.available and ts.backend_state == "Running" and ts.tailnet_name:
        state.inferred_primary = ts.tailnet_name
        if not args.dry_run:
            save_state(state)

    ev = evaluate(ts, cfg, state, now=now)

    if ev.status == "disconnected":
        if state.off_primary_tailnet is not None:
            state.off_primary_tailnet = None
            state.off_primary_since = None
            state.last_notified_at = None
            if not args.dry_run:
                save_state(state)
        if args.dry_run:
            print(f"[dry-run] Tailscale is {ev.backend_state}; no action.")
        return 0

    if ev.status == "ok":
        if state.off_primary_tailnet is not None or state.snooze_until is not None:
            state.off_primary_tailnet = None
            state.off_primary_since = None
            state.last_notified_at = None
            state.snooze_until = None
            if not args.dry_run:
                save_state(state)
        if args.dry_run:
            print(f"[dry-run] On expected tailnet '{ev.current_tailnet}'; OK.")
        return 0

    # Wrong tailnet
    if state.off_primary_tailnet != ev.current_tailnet or state.off_primary_since is None:
        state.off_primary_tailnet = ev.current_tailnet
        state.off_primary_since = now
        state.last_notified_at = None

    elapsed_min = max(0.0, (now - state.off_primary_since) / 60.0)
    snoozed = state.snooze_until is not None and state.snooze_until > now

    if snoozed:
        if args.dry_run:
            rem = format_minutes((state.snooze_until - now) / 60.0)
            print(f"[dry-run] On '{ev.current_tailnet}' ({format_minutes(elapsed_min)}), snoozed ({rem} left).")
        else:
            save_state(state)
        return 0

    # Optional auto-switch-back
    if (
        cfg.auto_switch_after_minutes is not None
        and elapsed_min >= cfg.auto_switch_after_minutes
    ):
        ok, msg = _switch_back(cfg, ev.expected_tailnet, dry_run=args.dry_run)
        if args.dry_run:
            print(msg)
            return 0 if ok else 1
        if ok:
            state.off_primary_tailnet = None
            state.off_primary_since = None
            state.last_notified_at = None
            save_state(state)
            send_notification(
                f"Tailnet auto-switched to {ev.expected_tailnet}",
                f"Was on {ev.current_tailnet} for {format_minutes(elapsed_min)}.",
                urgency="normal",
            )
            return 0
        send_notification(
            "Tailnet auto-switch failed",
            msg,
            urgency="critical",
        )
        state.last_notified_at = now
        save_state(state)
        return 1

    # Desktop reminder notification
    should_notify = elapsed_min >= cfg.notify_after_minutes and (
        state.last_notified_at is None
        or (now - state.last_notified_at) >= cfg.notify_repeat_minutes * 60
    )
    if should_notify:
        summary = f"Wrong Tailnet: {ev.current_tailnet}"
        body = (
            f"Connected for {format_minutes(elapsed_min)} "
            f"(expected {ev.expected_tailnet}).\n"
            "Run `tailnet-guard switch-back` or `tailnet-guard snooze 30`."
        )
        if args.dry_run:
            print(f"[dry-run] Would notify: {summary} — {body}")
            return 0
        send_notification(summary, body, urgency="critical")
        state.last_notified_at = now

    if args.dry_run:
        print(
            f"[dry-run] On '{ev.current_tailnet}' for {format_minutes(elapsed_min)} "
            f"(notify threshold: {cfg.notify_after_minutes}m)."
        )
    else:
        save_state(state)
    return 0


def cmd_switch_back(args: argparse.Namespace) -> int:
    cfg = load_config(args.expected)
    state = load_state()
    ts = query_tailscale_status()
    expected = cfg.expected_tailnet or state.inferred_primary

    if not expected:
        print("Error: no expected tailnet configured (pass --expected NAME).", file=sys.stderr)
        return 2

    if ts.available and ts.backend_state == "Running" and ts.tailnet_name.lower() == expected.lower():
        print(f"Already on expected tailnet '{expected}'.")
        return 0

    ok, msg = _switch_back(cfg, expected, dry_run=args.dry_run)
    print(msg, file=sys.stdout if ok else sys.stderr)
    if ok and not args.dry_run:
        state.off_primary_tailnet = None
        state.off_primary_since = None
        state.last_notified_at = None
        state.snooze_until = None
        save_state(state)
        send_notification(f"Switched to {expected}", msg, urgency="normal")
    return 0 if ok else 1


def cmd_snooze(args: argparse.Namespace) -> int:
    minutes: int = args.minutes
    state = load_state()
    if minutes <= 0:
        state.snooze_until = None
        save_state(state)
        print("Cleared tailnet-guard snooze.")
        return 0
    state.snooze_until = time.time() + minutes * 60
    save_state(state)
    print(f"Snoozed tailnet-guard for {minutes} minutes.")
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="tailnet-guard",
        description="Warn and optionally switch back when on a non-primary Tailscale tailnet.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_bar = sub.add_parser("bar", help="Status-bar output (Waybar JSON or AGS plain)")
    p_bar.add_argument(
        "--format", choices=("json", "plain"), default="json", help="Output format"
    )
    p_bar.add_argument("--expected", help="Override expected tailnet name")

    p_status = sub.add_parser("status", help="Show current tailnet-guard status")
    p_status.add_argument("--json", action="store_true", help="Output JSON")
    p_status.add_argument("--expected", help="Override expected tailnet name")

    p_check = sub.add_parser(
        "check", help="Check tailnet, update timer state, notify or auto-switch"
    )
    p_check.add_argument(
        "-n", "--dry-run", action="store_true", help="Evaluate without mutating state or switching"
    )
    p_check.add_argument("--expected", help="Override expected tailnet name")

    p_sw = sub.add_parser("switch-back", help="Switch back to the expected primary tailnet")
    p_sw.add_argument(
        "-n", "--dry-run", action="store_true", help="Resolve profile without switching"
    )
    p_sw.add_argument("--expected", help="Override expected tailnet name")

    p_snz = sub.add_parser(
        "snooze", help="Snooze notifications & auto-switch for N minutes (0 clears)"
    )
    p_snz.add_argument("minutes", type=int, help="Minutes to snooze (0 to clear)")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.command == "bar":
        return cmd_bar(args)
    if args.command == "status":
        return cmd_status(args)
    if args.command == "check":
        return cmd_check(args)
    if args.command == "switch-back":
        return cmd_switch_back(args)
    if args.command == "snooze":
        return cmd_snooze(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
