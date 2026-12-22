#!/usr/bin/env python3
"""Fleet management and GitOps deploy CLI for Albi's NixOS machines.

Installed as both `deploy` (default: interactive flake-input update) and
`fleet` (default: parallel status overview across all NixOS hosts).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import dataclasses
import datetime
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Configuration (overridable via environment variables set by Nix wrapper)
# ---------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class FleetConfig:
    hosts: tuple[str, ...]
    repo_url: str
    flake_subdir: str
    ssh_user: str
    default_prebuild_hosts: tuple[str, ...]
    expected_tailnet: str
    ssh_timeout: int


def load_config() -> FleetConfig:
    def split_csv(env_key: str, default: str) -> tuple[str, ...]:
        raw = os.environ.get(env_key, default)
        return tuple(item.strip() for item in raw.split(",") if item.strip())

    return FleetConfig(
        hosts=split_csv("FLEET_HOSTS", "redstone,netherite,water,iron,slime"),
        repo_url=os.environ.get(
            "FLEET_REPO_URL", "https://github.com/albi005/.config.git"
        ),
        flake_subdir=os.environ.get("FLEET_FLAKE_SUBDIR", "nixos"),
        ssh_user=os.environ.get("FLEET_SSH_USER", "albi"),
        default_prebuild_hosts=split_csv("FLEET_DEFAULT_PREBUILD_HOSTS", "iron"),
        expected_tailnet=os.environ.get("FLEET_EXPECTED_TAILNET", "alb1.hu"),
        ssh_timeout=int(os.environ.get("FLEET_SSH_TIMEOUT", "3")),
    )


# ---------------------------------------------------------------------------
# Terminal formatting helpers (zero external deps)
# ---------------------------------------------------------------------------


class Style:
    def __init__(self, enabled: bool) -> None:
        self.enabled = enabled

    def wrap(self, code: str, text: str) -> str:
        if not self.enabled:
            return text
        return f"\033[{code}m{text}\033[0m"

    def bold(self, text: str) -> str:
        return self.wrap("1", text)

    def dim(self, text: str) -> str:
        return self.wrap("2", text)

    def green(self, text: str) -> str:
        return self.wrap("32", text)

    def yellow(self, text: str) -> str:
        return self.wrap("33", text)

    def red(self, text: str) -> str:
        return self.wrap("31", text)

    def cyan(self, text: str) -> str:
        return self.wrap("36", text)

    def magenta(self, text: str) -> str:
        return self.wrap("35", text)


ANSI_RE = re.compile(r"\033\[[0-9;]*m")


def visible_len(text: str) -> int:
    return len(ANSI_RE.sub("", text))


def pad_cell(text: str, width: int) -> str:
    return text + " " * max(0, width - visible_len(text))


# ---------------------------------------------------------------------------
# Subprocess helpers
# ---------------------------------------------------------------------------


def run_cmd(
    cmd: list[str],
    *,
    cwd: Path | str | None = None,
    input_text: str | None = None,
    capture: bool = True,
    check: bool = True,
    timeout: float | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd) if cwd is not None else None,
        input=input_text,
        text=True,
        capture_output=capture,
        check=check,
        timeout=timeout,
    )


def local_hostname() -> str:
    return os.environ.get("FLEET_LOCAL_HOST") or socket.gethostname().split(".")[0]


def state_dir() -> Path:
    base = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state"))
    path = base / "deploy"
    path.mkdir(parents=True, exist_ok=True)
    return path


def has_tty() -> bool:
    return sys.stdin.isatty() and sys.stdout.isatty()


def gum_filter(choices: list[str], *, header: str, placeholder: str) -> str | None:
    if not choices:
        return None
    if shutil.which("gum") and has_tty():
        proc = subprocess.run(
            [
                "gum",
                "filter",
                "--height=20",
                "--header",
                header,
                "--placeholder",
                placeholder,
            ],
            input="\n".join(choices) + "\n",
            text=True,
            stdout=subprocess.PIPE,
            check=False,
        )
        selected = proc.stdout.strip()
        return selected or None

    print(header)
    for idx, item in enumerate(choices, 1):
        print(f"  {idx:2d}. {item}")
    try:
        raw = input("Pick number or name [1]: ").strip()
    except EOFError:
        return None
    if not raw:
        return choices[0]
    if raw.isdigit():
        idx = int(raw)
        if 1 <= idx <= len(choices):
            return choices[idx - 1]
    if raw in choices:
        return raw
    return None


def gum_choose_multi(
    choices: list[str], *, selected: list[str], header: str
) -> list[str]:
    if not choices:
        return []
    if shutil.which("gum") and has_tty():
        cmd = ["gum", "choose", "--no-limit", "--header", header]
        valid_selected = [h for h in selected if h in choices]
        if valid_selected:
            cmd.append(f"--selected={','.join(valid_selected)}")
        cmd.extend(choices)
        proc = subprocess.run(cmd, text=True, stdout=subprocess.PIPE, check=False)
        if proc.returncode != 0:
            return []
        return [line.strip() for line in proc.stdout.splitlines() if line.strip()]

    default_str = ",".join(h for h in selected if h in choices)
    print(f"{header} (available: {', '.join(choices)})")
    try:
        raw = input(
            f"Comma-separated hosts [{default_str or 'none'}] ('none' to skip): "
        ).strip()
    except EOFError:
        return [h for h in selected if h in choices]
    if not raw:
        return [h for h in selected if h in choices]
    if raw.lower() == "none":
        return []
    return [h.strip() for h in raw.split(",") if h.strip() in choices]


def gum_confirm(prompt: str, *, default: bool = False) -> bool:
    if shutil.which("gum") and has_tty():
        cmd = ["gum", "confirm", prompt]
        if default:
            cmd.append("--default=true")
        else:
            cmd.append("--default=false")
        return subprocess.run(cmd, check=False).returncode == 0

    hint = "[Y/n]" if default else "[y/N]"
    try:
        raw = input(f"{prompt} {hint} ").strip().lower()
    except EOFError:
        return default
    if not raw:
        return default
    return raw in {"y", "yes"}


# ---------------------------------------------------------------------------
# Flake lock parsing & diffing
# ---------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class LockDiff:
    name: str
    old_rev: str
    new_rev: str
    old_date: str | None
    new_date: str | None
    compare_url: str | None


def parse_lock_inputs(lock_data: dict[str, Any]) -> list[str]:
    root_name = lock_data.get("root", "root")
    root_node = lock_data.get("nodes", {}).get(root_name, {})
    return sorted(root_node.get("inputs", {}).keys())


def _resolve_root_node(lock_data: dict[str, Any], input_name: str) -> dict[str, Any]:
    root_name = lock_data.get("root", "root")
    nodes = lock_data.get("nodes", {})
    ref = nodes.get(root_name, {}).get("inputs", {}).get(input_name)
    if isinstance(ref, list) and ref:
        # Follow path from root
        curr = root_name
        for step in ref:
            curr = nodes.get(curr, {}).get("inputs", {}).get(step)
            if not isinstance(curr, str):
                return {}
        ref = curr
    if isinstance(ref, str):
        return nodes.get(ref, {})
    return {}


def _format_epoch_date(ts: Any) -> str | None:
    if isinstance(ts, (int, float)):
        return datetime.datetime.fromtimestamp(ts, tz=datetime.UTC).strftime(
            "%Y-%m-%d"
        )
    return None


def compute_lock_diffs(
    old_lock: dict[str, Any], new_lock: dict[str, Any], candidates: list[str]
) -> list[LockDiff]:
    diffs: list[LockDiff] = []
    for name in candidates:
        old_locked = _resolve_root_node(old_lock, name).get("locked", {})
        new_locked = _resolve_root_node(new_lock, name).get("locked", {})
        old_full = str(old_locked.get("rev") or old_locked.get("narHash") or "?")
        new_full = str(new_locked.get("rev") or new_locked.get("narHash") or "?")
        if old_full == new_full:
            continue
        compare_url: str | None = None
        if (
            new_locked.get("type") == "github"
            and new_locked.get("owner")
            and new_locked.get("repo")
            and old_locked.get("rev")
            and new_locked.get("rev")
        ):
            owner = new_locked["owner"]
            repo = new_locked["repo"]
            compare_url = f"https://github.com/{owner}/{repo}/compare/{old_full[:7]}...{new_full[:7]}"
        diffs.append(
            LockDiff(
                name=name,
                old_rev=old_full[:7],
                new_rev=new_full[:7],
                old_date=_format_epoch_date(old_locked.get("lastModified")),
                new_date=_format_epoch_date(new_locked.get("lastModified")),
                compare_url=compare_url,
            )
        )
    return diffs


def format_lock_diffs_markdown(diffs: list[LockDiff]) -> str:
    lines: list[str] = []
    for d in diffs:
        line = f"- `{d.name}`: `{d.old_rev}` -> `{d.new_rev}`"
        if d.compare_url:
            line += f" ([compare]({d.compare_url}))"
        lines.append(line)
    return "\n".join(lines)


def format_lock_diffs_terminal(diffs: list[LockDiff], style: Style) -> str:
    lines: list[str] = []
    for d in diffs:
        date_part = ""
        if d.old_date and d.new_date:
            date_part = style.dim(f" ({d.old_date} -> {d.new_date})")
        line = (
            f"  - {style.bold(d.name)}: "
            f"{style.red(d.old_rev)} -> {style.green(d.new_rev)}{date_part}"
        )
        if d.compare_url:
            line += f"\n    {style.dim(d.compare_url)}"
        lines.append(line)
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Fleet status probing & rendering
# ---------------------------------------------------------------------------

REMOTE_PROBE_SCRIPT = """
printf '===UPTIME===\\n'
cat /proc/uptime 2>/dev/null || true
printf '===DISK===\\n'
df -B1 / 2>/dev/null | tail -n 1 || true
printf '===COMIN===\\n'
comin status --json 2>/dev/null || true
printf '\\n===TAILSCALE===\\n'
tailscale status --json 2>/dev/null || true
printf '\\n===END===\\n'
""".strip()


@dataclasses.dataclass
class HostStatus:
    host: str
    is_local: bool
    state: str  # online | offline | other_tailnet | unreachable
    detail: str = ""
    branch: str = ""
    is_testing: bool = False
    rev: str = ""
    pending_rev: str = ""
    comin_state: str = ""  # ok | building | evaluating | deploying | failed | suspended | unknown
    comin_error: str = ""
    need_to_reboot: bool = False
    deployed_at: str = ""
    disk_pct: int | None = None
    disk_free_gb: float | None = None
    uptime_secs: float | None = None
    tailnet: str = ""


def format_duration(seconds: float) -> str:
    secs = max(0, int(seconds))
    days, rem = divmod(secs, 86400)
    hours, rem = divmod(rem, 3600)
    minutes, _ = divmod(rem, 60)
    if days > 0:
        return f"{days}d {hours}h"
    if hours > 0:
        return f"{hours}h {minutes}m"
    return f"{minutes}m"


def format_relative_iso(iso_ts: str, now: datetime.datetime | None = None) -> str:
    if not iso_ts:
        return ""
    try:
        cleaned = re.sub(r"\.\d+(?=Z|[+-])", "", iso_ts)
        cleaned = cleaned.replace("Z", "+00:00")
        dt = datetime.datetime.fromisoformat(cleaned)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.UTC)
        ref = now or datetime.datetime.now(datetime.UTC)
        delta = max(0.0, (ref - dt).total_seconds())
        return f"{format_duration(delta)} ago"
    except ValueError:
        return ""


def parse_probe_sections(raw: str) -> dict[str, str]:
    sections: dict[str, str] = {}
    current: str | None = None
    buf: list[str] = []
    for line in raw.splitlines():
        if line.startswith("===") and line.endswith("==="):
            if current is not None:
                sections[current] = "\n".join(buf).strip()
            name = line.strip("=")
            if name == "END":
                current = None
                buf = []
                break
            current = name
            buf = []
        elif current is not None:
            buf.append(line)
    if current is not None:
        sections[current] = "\n".join(buf).strip()
    return sections


def parse_probe_output(
    host: str,
    raw: str,
    *,
    is_local: bool,
    remote_refs: dict[str, str],
) -> HostStatus:
    sections = parse_probe_sections(raw)
    status = HostStatus(host=host, is_local=is_local, state="online")

    # Uptime
    uptime_raw = sections.get("UPTIME", "")
    if uptime_raw:
        try:
            status.uptime_secs = float(uptime_raw.split()[0])
        except (ValueError, IndexError):
            pass

    # Disk (/): df -B1 output -> Filesystem 1B-blocks Used Available Use% Mounted
    disk_raw = sections.get("DISK", "")
    if disk_raw:
        parts = disk_raw.split()
        if len(parts) >= 5:
            try:
                avail_bytes = int(parts[3])
                pct_str = parts[4].rstrip("%")
                status.disk_free_gb = avail_bytes / (1024**3)
                status.disk_pct = int(pct_str)
            except ValueError:
                pass

    # Tailscale
    ts_raw = sections.get("TAILSCALE", "")
    if ts_raw:
        try:
            ts = json.loads(ts_raw)
            backend = ts.get("BackendState", "")
            cur_tn = ts.get("CurrentTailnet") or {}
            status.tailnet = cur_tn.get("Name") or backend or ""
        except json.JSONDecodeError:
            pass

    # Comin
    comin_raw = sections.get("COMIN", "")
    if comin_raw:
        try:
            comin = json.loads(comin_raw)
            status.need_to_reboot = bool(comin.get("need_to_reboot", False))
            is_suspended = bool(comin.get("is_suspended", False))

            deployer = comin.get("deployer") or {}
            deployment = deployer.get("deployment") or {}
            dep_git = (
                (deployment.get("generation") or {}).get("source") or {}
            ).get("git") or {}

            builder = comin.get("builder") or {}
            bld_gen = builder.get("generation") or {}
            bld_git = (bld_gen.get("source") or {}).get("git") or {}

            git_info = dep_git if dep_git.get("selected_commit_id") else bld_git
            status.branch = git_info.get("selected_branch_name", "")
            status.is_testing = bool(git_info.get("selected_branch_is_testing", False))
            full_rev = git_info.get("selected_commit_id", "")
            status.rev = full_rev[:7] if full_rev else ""
            status.deployed_at = deployment.get("ended_at", "")

            dep_err = deployment.get("error_msg", "")
            eval_err = bld_gen.get("eval_err", "")
            build_err = bld_gen.get("build_err", "")
            err = dep_err or build_err or eval_err

            if is_suspended:
                status.comin_state = "suspended"
            elif deployer.get("is_deploying"):
                status.comin_state = "deploying"
            elif builder.get("is_building"):
                status.comin_state = "building"
            elif builder.get("is_evaluating"):
                status.comin_state = "evaluating"
            elif err or deployment.get("status") == "failed":
                status.comin_state = "failed"
                status.comin_error = err.splitlines()[0] if err else "deployment failed"
            elif full_rev:
                status.comin_state = "ok"
            else:
                status.comin_state = "unknown"

            # Compare against remote ref for pending update detection
            target_ref = (
                f"refs/heads/host/{host}"
                if f"refs/heads/host/{host}" in remote_refs
                else "refs/heads/main"
            )
            expected_rev = remote_refs.get(target_ref, "")
            if expected_rev and full_rev and not expected_rev.startswith(full_rev):
                status.pending_rev = expected_rev[:7]
        except json.JSONDecodeError:
            status.comin_state = "unknown"

    return status


def get_local_tailscale_peers() -> tuple[str | None, str | None, dict[str, dict[str, Any]]]:
    """Return (current_tailnet_name, magic_dns_suffix, {hostname: peer_dict})."""
    if not shutil.which("tailscale"):
        return None, None, {}
    try:
        proc = run_cmd(["tailscale", "status", "--json"], check=False, timeout=3)
    except subprocess.TimeoutExpired:
        return None, None, {}
    if proc.returncode != 0 or not proc.stdout.strip():
        return None, None, {}
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None, None, {}

    if data.get("BackendState") != "Running":
        return None, None, {}

    cur_tn = data.get("CurrentTailnet") or {}
    current_tailnet = cur_tn.get("Name")
    magic_dns_suffix = cur_tn.get("MagicDNSSuffix")
    peers: dict[str, dict[str, Any]] = {}
    self_node = data.get("Self") or {}
    if self_node.get("HostName"):
        peers[self_node["HostName"].lower()] = {**self_node, "Online": True}
    for peer in (data.get("Peer") or {}).values():
        name = (peer.get("HostName") or "").lower()
        if name:
            peers[name] = peer
    return current_tailnet, magic_dns_suffix, peers


def resolve_ssh_target(
    host: str,
    *,
    ts_magic_suffix: str | None,
    ts_peers: dict[str, dict[str, Any]],
) -> str:
    """Resolve SSH host; uses Tailscale IP for cross-tailnet shared peers."""
    peer = ts_peers.get(host.lower())
    if not peer:
        return host
    dns_name = str(peer.get("DNSName") or "").rstrip(".").lower()
    ips = peer.get("TailscaleIPs") or []
    if (
        ips
        and ts_magic_suffix
        and dns_name
        and not dns_name.endswith(f".{ts_magic_suffix.lower()}")
    ):
        return str(ips[0])
    return host


def get_remote_git_refs(repo_url: str) -> dict[str, str]:
    """Fetch main and host/* branch SHAs via lightweight git ls-remote."""
    try:
        proc = run_cmd(
            ["git", "ls-remote", "--heads", repo_url, "main", "host/*"],
            check=False,
            timeout=5,
        )
    except (subprocess.TimeoutExpired, FileNotFoundError):
        return {}
    if proc.returncode != 0:
        return {}
    refs: dict[str, str] = {}
    for line in proc.stdout.splitlines():
        parts = line.split()
        if len(parts) == 2:
            refs[parts[1]] = parts[0]
    return refs


def probe_host(
    host: str,
    cfg: FleetConfig,
    *,
    local_host: str,
    ts_tailnet: str | None,
    ts_magic_suffix: str | None = None,
    ts_peers: dict[str, dict[str, Any]],
    remote_refs: dict[str, str],
    ssh_timeout: int,
    probe_offline: bool,
) -> HostStatus:
    is_local = host == local_host
    if is_local:
        proc = run_cmd(["sh", "-c", REMOTE_PROBE_SCRIPT], check=False, timeout=5)
        return parse_probe_output(
            host, proc.stdout, is_local=True, remote_refs=remote_refs
        )

    peer = ts_peers.get(host.lower())
    if peer is not None and not peer.get("Online", False) and not probe_offline:
        ago = format_relative_iso(peer.get("LastSeen", ""))
        return HostStatus(
            host=host,
            is_local=False,
            state="offline",
            detail=ago,
        )

    ssh_target = resolve_ssh_target(
        host, ts_magic_suffix=ts_magic_suffix, ts_peers=ts_peers
    )
    ssh_cmd = [
        "ssh",
        "-o",
        f"ConnectTimeout={ssh_timeout}",
        "-o",
        "BatchMode=yes",
        "-o",
        "ConnectionAttempts=1",
        f"{cfg.ssh_user}@{ssh_target}",
        REMOTE_PROBE_SCRIPT,
    ]
    try:
        proc = run_cmd(ssh_cmd, check=False, timeout=ssh_timeout + 4)
    except subprocess.TimeoutExpired:
        return HostStatus(host=host, is_local=False, state="unreachable", detail="timeout")
    except FileNotFoundError:
        return HostStatus(host=host, is_local=False, state="unreachable", detail="no ssh")

    if proc.returncode != 0:
        err = (proc.stderr or "").strip()
        if (
            "Could not resolve hostname" in err
            or "Name or service not known" in err
        ) and ts_tailnet and peer is None:
            return HostStatus(
                host=host,
                is_local=False,
                state="other_tailnet",
                detail=f"not on {ts_tailnet}",
            )
        reason = "timeout" if "timed out" in err.lower() else "ssh failed"
        return HostStatus(host=host, is_local=False, state="unreachable", detail=reason)

    return parse_probe_output(
        host, proc.stdout, is_local=False, remote_refs=remote_refs
    )


def render_status_table(
    statuses: list[HostStatus],
    *,
    remote_refs: dict[str, str],
    expected_tailnet: str,
    style: Style,
) -> str:
    headers = ["HOST", "STATE", "BRANCH", "REV / COMIN", "DISK /", "UPTIME", "TAILNET"]
    rows: list[list[str]] = []

    for st in statuses:
        host_label = style.bold(f"{st.host}*") if st.is_local else style.bold(st.host)

        if st.state == "online":
            state_str = style.green("online")
        elif st.state == "offline":
            suffix = f" ({st.detail})" if st.detail else ""
            state_str = style.dim(f"offline{suffix}")
        elif st.state == "other_tailnet":
            state_str = style.yellow("other tailnet")
        else:
            suffix = f" ({st.detail})" if st.detail else ""
            state_str = style.red(f"unreachable{suffix}")

        if st.state != "online":
            rows.append([host_label, state_str, "-", "-", "-", "-", "-"])
            continue

        branch_str = st.branch or "-"
        if st.is_testing:
            branch_str = style.magenta(f"{branch_str} [test]")

        rev_parts: list[str] = []
        if st.rev:
            rev_parts.append(st.rev)
        badge_map = {
            "ok": style.green("✓"),
            "building": style.cyan("⟳ building"),
            "evaluating": style.cyan("⟳ eval"),
            "deploying": style.cyan("⟳ deploy"),
            "failed": style.red("✗ failed"),
            "suspended": style.yellow("⏸ paused"),
        }
        if st.comin_state in badge_map:
            rev_parts.append(badge_map[st.comin_state])
        if st.pending_rev:
            rev_parts.append(style.yellow(f"↑ {st.pending_rev}"))
        if st.need_to_reboot:
            rev_parts.append(style.yellow("↻ reboot"))
        rev_str = " ".join(rev_parts) if rev_parts else "-"

        if st.disk_pct is not None and st.disk_free_gb is not None:
            raw_disk = f"{st.disk_pct}% ({st.disk_free_gb:.0f}G free)"
            if st.disk_pct >= 90:
                disk_str = style.red(raw_disk)
            elif st.disk_pct >= 80:
                disk_str = style.yellow(raw_disk)
            else:
                disk_str = raw_disk
        else:
            disk_str = "-"

        uptime_str = (
            format_duration(st.uptime_secs) if st.uptime_secs is not None else "-"
        )

        if st.tailnet:
            if expected_tailnet and st.tailnet != expected_tailnet:
                tailnet_str = style.yellow(f"⚠ {st.tailnet}")
            else:
                tailnet_str = style.green(st.tailnet)
        else:
            tailnet_str = "-"

        rows.append(
            [host_label, state_str, branch_str, rev_str, disk_str, uptime_str, tailnet_str]
        )

    widths = [visible_len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], visible_len(cell))

    lines: list[str] = []
    header_line = "  ".join(
        pad_cell(style.dim(h), widths[i]) for i, h in enumerate(headers)
    )
    lines.append(header_line)
    for row in rows:
        lines.append("  ".join(pad_cell(cell, widths[i]) for i, cell in enumerate(row)))

    # Footer metadata
    footer: list[str] = []
    main_rev = remote_refs.get("refs/heads/main", "")
    if main_rev:
        footer.append(f"origin/main: {style.bold(main_rev[:7])}")

    test_branches = sorted(
        ref.removeprefix("refs/heads/")
        for ref in remote_refs
        if ref.startswith("refs/heads/host/")
    )
    if test_branches:
        footer.append(
            f"active test branches: {style.magenta(', '.join(test_branches))}"
        )

    if footer:
        lines.append("")
        lines.append("  ".join(footer))

    errors = [st for st in statuses if st.comin_error]
    if errors:
        lines.append("")
        for st in errors:
            lines.append(style.red(f"  {st.host}: {st.comin_error}"))

    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Subcommand: status
# ---------------------------------------------------------------------------


def cmd_status(args: argparse.Namespace, cfg: FleetConfig) -> int:
    style = Style(enabled=sys.stdout.isatty() and not args.no_color and not args.json)
    hosts = tuple(args.hosts) if args.hosts else cfg.hosts
    lh = local_hostname()

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(2, len(hosts) + 2)) as pool:
        ts_future = pool.submit(get_local_tailscale_peers)
        refs_future = pool.submit(get_remote_git_refs, cfg.repo_url)
        ts_tailnet, ts_magic_suffix, ts_peers = ts_future.result()
        remote_refs = refs_future.result()

        host_futures = {
            host: pool.submit(
                probe_host,
                host,
                cfg,
                local_host=lh,
                ts_tailnet=ts_tailnet,
                ts_magic_suffix=ts_magic_suffix,
                ts_peers=ts_peers,
                remote_refs=remote_refs,
                ssh_timeout=args.timeout,
                probe_offline=args.probe_offline,
            )
            for host in hosts
        }
        statuses = [host_futures[h].result() for h in hosts]

    if args.json:
        payload = {
            "origin_main": remote_refs.get("refs/heads/main", ""),
            "test_branches": {
                ref.removeprefix("refs/heads/"): sha
                for ref, sha in sorted(remote_refs.items())
                if ref.startswith("refs/heads/host/")
            },
            "hosts": [dataclasses.asdict(st) for st in statuses],
        }
        print(json.dumps(payload, indent=2))
        return 0

    print(
        render_status_table(
            statuses,
            remote_refs=remote_refs,
            expected_tailnet=cfg.expected_tailnet,
            style=style,
        )
    )
    return 0


# ---------------------------------------------------------------------------
# Subcommand: update (default `deploy` workflow)
# ---------------------------------------------------------------------------


def _show_closure_diff(
    host: str,
    out_path: str,
    *,
    local_host: str,
    cfg: FleetConfig,
    copied_to_remote: bool,
    style: Style,
) -> None:
    if host == local_host:
        current = Path("/run/current-system")
        if current.exists() and shutil.which("nvd"):
            print(style.cyan(f"\nClosure diff for {host} (nvd):"))
            run_cmd(["nvd", "diff", str(current), out_path], capture=False, check=False)
            return
    elif copied_to_remote:
        print(style.cyan(f"\nClosure diff for {host} (remote nvd):"))
        run_cmd(
            [
                "ssh",
                "-o",
                f"ConnectTimeout={cfg.ssh_timeout}",
                "-o",
                "BatchMode=yes",
                f"{cfg.ssh_user}@{host}",
                f"nvd diff /run/current-system {out_path}",
            ],
            capture=False,
            check=False,
        )
        return

    # Fallback (e.g. dry-run for remote host): try local nvd if remote's current closure is in local store,
    # otherwise print concise closure size.
    if host != local_host and shutil.which("nvd"):
        try:
            res = run_cmd(
                [
                    "ssh",
                    "-o",
                    f"ConnectTimeout={cfg.ssh_timeout}",
                    "-o",
                    "BatchMode=yes",
                    f"{cfg.ssh_user}@{host}",
                    "readlink -f /run/current-system",
                ],
                check=False,
                timeout=cfg.ssh_timeout + 2,
            )
            remote_curr = res.stdout.strip()
            if res.returncode == 0 and remote_curr and Path(remote_curr).exists():
                print(style.cyan(f"\nClosure diff for {host} (local nvd):"))
                run_cmd(["nvd", "diff", remote_curr, out_path], capture=False, check=False)
                return
        except subprocess.TimeoutExpired:
            pass

    size_proc = run_cmd(["nix", "path-info", "-Sh", out_path], check=False)
    if size_proc.returncode == 0 and size_proc.stdout.strip():
        print(style.dim(f"  closure: {size_proc.stdout.strip()}"))


def _trigger_comin_fetch(host: str, *, local_host: str, cfg: FleetConfig) -> bool:
    if host == local_host:
        return run_cmd(["comin", "fetch"], capture=False, check=False).returncode == 0
    _, ts_magic_suffix, ts_peers = get_local_tailscale_peers()
    ssh_target = resolve_ssh_target(
        host, ts_magic_suffix=ts_magic_suffix, ts_peers=ts_peers
    )
    return (
        run_cmd(
            [
                "ssh",
                "-o",
                f"ConnectTimeout={max(cfg.ssh_timeout, 5)}",
                "-o",
                "BatchMode=yes",
                f"{cfg.ssh_user}@{ssh_target}",
                "comin",
                "fetch",
            ],
            capture=False,
            check=False,
        ).returncode
        == 0
    )


def cmd_update(args: argparse.Namespace, cfg: FleetConfig) -> int:
    style = Style(enabled=sys.stdout.isatty() and not args.no_color)
    dry_run: bool = args.dry_run
    st_dir = state_dir()
    last_input_file = st_dir / "last-input"
    last_hosts_file = st_dir / "last-hosts"

    if dry_run:
        print(style.yellow("[dry-run] No git push, PR, nix copy, merge, or comin fetch will occur."))

    with tempfile.TemporaryDirectory(prefix="deploy-config-") as tmp_str:
        tmp = Path(tmp_str)
        if args.local:
            source = Path(args.local).expanduser().resolve()
            print(f"Cloning local repo {source}...")
            run_cmd(["git", "clone", "--quiet", str(source), str(tmp)], capture=False)
        else:
            print(f"Cloning {cfg.repo_url} (main)...")
            run_cmd(
                [
                    "git",
                    "clone",
                    "--quiet",
                    "--depth=1",
                    "--branch",
                    "main",
                    cfg.repo_url,
                    str(tmp),
                ],
                capture=False,
            )

        lock_path = tmp / cfg.flake_subdir / "flake.lock"
        old_lock = json.loads(lock_path.read_text(encoding="utf-8"))
        available = parse_lock_inputs(old_lock)

        if args.inputs:
            inputs = list(args.inputs)
        else:
            last_input = (
                last_input_file.read_text(encoding="utf-8").strip()
                if last_input_file.exists()
                else ""
            )
            ordered = (
                [last_input] + [k for k in available if k != last_input]
                if last_input and last_input in available
                else available
            )
            selected = gum_filter(
                ordered,
                header="Select flake input to update (type to search, Enter to pick)",
                placeholder="Search flake inputs...",
            )
            if not selected:
                print("No input selected.")
                return 0
            inputs = [selected]

        unknown = [i for i in inputs if i not in available]
        if unknown:
            print(
                style.red(
                    f"Unknown flake input(s): {', '.join(unknown)}. "
                    f"Available: {', '.join(available)}"
                ),
                file=sys.stderr,
            )
            return 2

        if not dry_run:
            last_input_file.write_text(f"{inputs[0]}\n", encoding="utf-8")

        print(f"Updating flake input(s): {' '.join(inputs)}...")
        run_cmd(
            ["nix", "flake", "update", "--flake", f"./{cfg.flake_subdir}", *inputs],
            cwd=tmp,
            capture=False,
        )

        diff_proc = run_cmd(
            ["git", "diff", "--quiet", f"{cfg.flake_subdir}/flake.lock"],
            cwd=tmp,
            check=False,
        )
        if diff_proc.returncode == 0:
            print(style.green(f"Already up to date ({cfg.flake_subdir}/flake.lock unchanged)."))
            return 0

        new_lock = json.loads(lock_path.read_text(encoding="utf-8"))
        diffs = compute_lock_diffs(old_lock, new_lock, inputs)
        if not diffs:
            # Transitive lock change
            diffs = compute_lock_diffs(old_lock, new_lock, available)

        print()
        if diffs:
            print(format_lock_diffs_terminal(diffs, style))
        else:
            print("  (flake.lock metadata updated)")
        print()

        # Choose hosts to pre-build
        lh = local_hostname()
        host_choices: list[str] = []
        for h in (*cfg.default_prebuild_hosts, lh, *cfg.hosts):
            if h not in host_choices:
                host_choices.append(h)

        if args.no_build:
            prebuild_hosts: list[str] = []
        elif args.build:
            prebuild_hosts = [
                h.strip() for h in args.build.split(",") if h.strip()
            ]
        else:
            if last_hosts_file.exists():
                default_hosts = [
                    line.strip()
                    for line in last_hosts_file.read_text(encoding="utf-8").splitlines()
                    if line.strip()
                ]
            else:
                default_hosts = list(cfg.default_prebuild_hosts)

            header = (
                "Build locally for preview? (Space to toggle, Enter to continue)"
                if dry_run
                else "Pre-build & push closure before merging? (Space to toggle, Enter to continue)"
            )
            prebuild_hosts = gum_choose_multi(
                host_choices, selected=default_hosts, header=header
            )
            if not dry_run:
                last_hosts_file.write_text(
                    "\n".join(prebuild_hosts) + ("\n" if prebuild_hosts else ""),
                    encoding="utf-8",
                )

        if dry_run:
            for host in prebuild_hosts:
                print(f"[dry-run] Building nixosConfigurations.{host}...")
                out = run_cmd(
                    [
                        "nix",
                        "build",
                        "--no-link",
                        "--print-out-paths",
                        f"./{cfg.flake_subdir}#nixosConfigurations.{host}.config.system.build.toplevel",
                    ],
                    cwd=tmp,
                ).stdout.strip().splitlines()[-1]
                print(f"  built: {out}")
                if not args.no_diff:
                    _show_closure_diff(
                        host,
                        out,
                        local_host=lh,
                        cfg=cfg,
                        copied_to_remote=False,
                        style=style,
                    )
            print(style.yellow("\n[dry-run] Done — nothing pushed or modified."))
            return 0

        # Real deploy: commit, push branch, open PR, pre-build & copy, preview nvd diff, merge
        slug = "-".join(inputs)
        ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        branch = f"update/{slug}-{ts}"
        title = f"Update {' '.join(inputs)}"
        body = f"Updated flake input(s):\n\n{format_lock_diffs_markdown(diffs)}"

        run_cmd(["git", "checkout", "-q", "-b", branch], cwd=tmp)
        run_cmd(["git", "add", f"{cfg.flake_subdir}/flake.lock"], cwd=tmp)
        run_cmd(["git", "commit", "-q", "-m", title], cwd=tmp)
        run_cmd(["git", "push", "-q", "-u", "origin", branch], cwd=tmp)

        pr_url = run_cmd(
            [
                "gh",
                "pr",
                "create",
                "--base",
                "main",
                "--head",
                branch,
                "--title",
                title,
                "--body",
                body,
            ],
            cwd=tmp,
        ).stdout.strip()
        pr_num = pr_url.rsplit("/", 1)[-1]
        print(f"Opened PR #{pr_num}: {pr_url}")

        for host in prebuild_hosts:
            print(f"Building nixosConfigurations.{host}...")
            out = run_cmd(
                [
                    "nix",
                    "build",
                    "--no-link",
                    "--print-out-paths",
                    f"./{cfg.flake_subdir}#nixosConfigurations.{host}.config.system.build.toplevel",
                ],
                cwd=tmp,
            ).stdout.strip().splitlines()[-1]
            copied = False
            if host != lh:
                print(f"Copying closure to {host}...")
                run_cmd(
                    [
                        "nix",
                        "copy",
                        "--to",
                        f"ssh://{cfg.ssh_user}@{host}",
                        "--substitute-on-destination",
                        out,
                    ],
                    cwd=tmp,
                    capture=False,
                )
                copied = True
            if not args.no_diff:
                _show_closure_diff(
                    host,
                    out,
                    local_host=lh,
                    cfg=cfg,
                    copied_to_remote=copied,
                    style=style,
                )

        if args.yes or gum_confirm(f"Merge PR #{pr_num} and trigger comin fetch?"):
            run_cmd(
                ["gh", "pr", "merge", pr_num, "--squash", "--delete-branch"],
                cwd=tmp,
                capture=False,
            )
            for host in prebuild_hosts:
                _trigger_comin_fetch(host, local_host=lh, cfg=cfg)
            print(style.green(f"Merged PR #{pr_num} and triggered comin."))
        else:
            print(f"Left PR #{pr_num} open: {pr_url}")

    return 0


# ---------------------------------------------------------------------------
# Subcommands: test / untest (comin host/<host> testing branch workflow)
# ---------------------------------------------------------------------------


def _ensure_config_repo(cfg: FleetConfig, *, force: bool) -> Path | None:
    proc = run_cmd(["git", "rev-parse", "--show-toplevel"], check=False)
    if proc.returncode != 0:
        print("Error: not inside a git repository.", file=sys.stderr)
        return None
    root = Path(proc.stdout.strip())
    flake = root / cfg.flake_subdir / "flake.nix"
    if not flake.exists():
        print(
            f"Error: {flake} not found — run this from your NixOS config repository.",
            file=sys.stderr,
        )
        return None

    remote_proc = run_cmd(
        ["git", "remote", "get-url", "origin"], cwd=root, check=False
    )
    origin_url = remote_proc.stdout.strip()
    expected_slug = cfg.repo_url.removesuffix(".git").rsplit("/", 2)[-2:]
    if not force and origin_url and "/".join(expected_slug) not in origin_url:
        print(
            f"Error: origin ({origin_url}) does not match configured repo ({cfg.repo_url}). "
            "Pass --force to override.",
            file=sys.stderr,
        )
        return None
    return root


def cmd_test(args: argparse.Namespace, cfg: FleetConfig) -> int:
    style = Style(enabled=sys.stdout.isatty() and not args.no_color)
    host: str = args.host

    if host not in cfg.hosts and not args.force:
        print(
            style.red(
                f"Unknown host '{host}'. Known hosts: {', '.join(cfg.hosts)} "
                "(pass --force to override)."
            ),
            file=sys.stderr,
        )
        return 2

    root = _ensure_config_repo(cfg, force=args.force)
    if root is None:
        return 2

    # Dirty tree safety check
    porcelain = run_cmd(["git", "status", "--porcelain"], cwd=root).stdout.splitlines()
    tracked_dirty = [line for line in porcelain if not line.startswith("?? ")]
    untracked_nixos = [
        line
        for line in porcelain
        if line.startswith("?? ")
        and line[3:].startswith(f"{cfg.flake_subdir}/")
    ]
    if (tracked_dirty or untracked_nixos) and not args.allow_dirty:
        print(
            style.red(
                "Refusing to push a test branch with uncommitted changes "
                "(commit/stash first, or pass --allow-dirty):"
            ),
            file=sys.stderr,
        )
        for line in tracked_dirty + untracked_nixos:
            print(f"  {line}", file=sys.stderr)
        return 1

    branch = run_cmd(
        ["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=root
    ).stdout.strip()
    head_sha = run_cmd(["git", "rev-parse", "HEAD"], cwd=root).stdout.strip()
    head_subject = run_cmd(
        ["git", "log", "-1", "--format=%s"], cwd=root
    ).stdout.strip()

    remote_refs = get_remote_git_refs(cfg.repo_url)
    main_sha = remote_refs.get("refs/heads/main", "")
    existing_test_sha = remote_refs.get(f"refs/heads/host/{host}", "")

    if (branch == "main" or (main_sha and head_sha == main_sha)) and not args.force:
        print(
            style.red(
                f"Refusing to push host/{host}: HEAD ({head_sha[:7]}) is on/identical to main. "
                "Switch to a feature branch with commits (or pass --force)."
            ),
            file=sys.stderr,
        )
        return 1

    print(
        f"Test target : {style.bold(host)} (remote branch {style.magenta(f'host/{host}')})"
    )
    print(f"Local HEAD  : {style.bold(head_sha[:7])} ({branch}) — {head_subject}")
    if existing_test_sha:
        print(
            style.yellow(
                f"Warning     : origin/host/{host} already exists at {existing_test_sha[:7]} (will be updated)"
            )
        )

    stat_proc = run_cmd(
        ["git", "diff", "--stat", "origin/main..HEAD"], cwd=root, check=False
    )
    if stat_proc.returncode == 0 and stat_proc.stdout.strip():
        print("\nChanges vs origin/main:")
        print(stat_proc.stdout.rstrip())

    push_cmd = ["git", "push"]
    if existing_test_sha:
        push_cmd.append(f"--force-with-lease=refs/heads/host/{host}:{existing_test_sha}")
    push_cmd.extend(["origin", f"HEAD:refs/heads/host/{host}"])

    if args.dry_run:
        print(style.yellow("\n[dry-run] Would run:"))
        print(f"  {' '.join(push_cmd)}")
        print(f"  comin fetch on {host}")
        return 0

    if not args.yes and not gum_confirm(
        f"Push {head_sha[:7]} to origin/host/{host} and trigger comin test on {host}?"
    ):
        print("Cancelled.")
        return 0

    run_cmd(push_cmd, cwd=root, capture=False)
    print(f"Triggering comin fetch on {host}...")
    _trigger_comin_fetch(host, local_host=local_hostname(), cfg=cfg)
    print(
        style.green(f"Pushed host/{host}. When done testing, run: deploy untest {host}")
    )
    return 0


def cmd_untest(args: argparse.Namespace, cfg: FleetConfig) -> int:
    style = Style(enabled=sys.stdout.isatty() and not args.no_color)
    host: str = args.host

    if host not in cfg.hosts and not args.force:
        print(
            style.red(
                f"Unknown host '{host}'. Known hosts: {', '.join(cfg.hosts)} "
                "(pass --force to override)."
            ),
            file=sys.stderr,
        )
        return 2

    root = _ensure_config_repo(cfg, force=args.force)
    if root is None:
        return 2

    remote_refs = get_remote_git_refs(cfg.repo_url)
    ref_name = f"refs/heads/host/{host}"
    existing_sha = remote_refs.get(ref_name, "")
    if not existing_sha:
        print(f"No remote host/{host} branch found — {host} already tracks main.")
        return 0

    del_cmd = ["git", "push", "origin", f":{ref_name}"]
    if args.dry_run:
        print(
            style.yellow(
                f"[dry-run] Would delete origin/host/{host} ({existing_sha[:7]}) and trigger comin fetch on {host}:"
            )
        )
        print(f"  {' '.join(del_cmd)}")
        print(f"  comin fetch on {host}")
        return 0

    if not args.yes and not gum_confirm(
        f"Delete origin/host/{host} ({existing_sha[:7]}) and return {host} to main?"
    ):
        print("Cancelled.")
        return 0

    run_cmd(del_cmd, cwd=root, capture=False)
    print(f"Triggering comin fetch on {host}...")
    _trigger_comin_fetch(host, local_host=local_hostname(), cfg=cfg)
    print(style.green(f"Deleted host/{host} — {host} will return to main."))
    return 0


# ---------------------------------------------------------------------------
# Subcommand: fetch (trigger comin fetch on hosts)
# ---------------------------------------------------------------------------


def cmd_fetch(args: argparse.Namespace, cfg: FleetConfig) -> int:
    style = Style(enabled=sys.stdout.isatty() and not args.no_color)
    hosts = tuple(args.hosts) if args.hosts else cfg.hosts
    lh = local_hostname()

    if args.dry_run:
        print(style.yellow(f"[dry-run] Would trigger comin fetch on: {', '.join(hosts)}"))
        return 0

    ok_all = True
    for host in hosts:
        print(f"Triggering comin fetch on {host}...")
        if not _trigger_comin_fetch(host, local_host=lh, cfg=cfg):
            print(style.yellow(f"  failed or unreachable: {host}"))
            ok_all = False
    return 0 if ok_all else 1


# ---------------------------------------------------------------------------
# CLI argument parsing (supports both `deploy` and `fleet` entrypoints)
# ---------------------------------------------------------------------------

SUBCOMMANDS = {"status", "update", "deploy", "test", "untest", "fetch"}


def build_parser(prog: str) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog=prog,
        description=(
            "NixOS fleet management & GitOps deploy CLI.\n\n"
            "Shorthand:\n"
            "  deploy [input...]          Interactive (or direct) flake.lock update + PR + prebuild\n"
            "  deploy --dry-run [input]   Preview flake update & local build without pushing\n"
            "  deploy test <host>         Push HEAD to host/<host> for comin testing\n"
            "  deploy untest <host>       Delete host/<host> and return host to main\n"
            "  deploy status | fleet      Fast parallel status table across all hosts"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    sub = parser.add_subparsers(dest="command")

    # status
    p_status = sub.add_parser("status", help="Parallel fleet status overview")
    p_status.add_argument("hosts", nargs="*", help="Subset of hosts to query")
    p_status.add_argument("--json", action="store_true", help="Output JSON")
    p_status.add_argument(
        "--timeout", type=int, default=3, help="SSH connect timeout in seconds (default: 3)"
    )
    p_status.add_argument(
        "--probe-offline",
        action="store_true",
        help="Try SSH even if Tailscale marks the peer offline",
    )
    p_status.add_argument("--no-color", action="store_true", help="Disable ANSI colors")

    # update / deploy
    for name in ("update", "deploy"):
        p_upd = sub.add_parser(
            name, help="Update flake input(s), open PR, pre-build & copy, merge"
        )
        p_upd.add_argument("inputs", nargs="*", help="Flake input name(s) to update")
        p_upd.add_argument(
            "-n",
            "--dry-run",
            action="store_true",
            help="Show rev diff and optional local build without pushing/PR/merging",
        )
        p_upd.add_argument(
            "--local",
            metavar="PATH",
            help="Clone from a local repo path instead of GitHub (useful with --dry-run)",
        )
        p_upd.add_argument(
            "--build",
            metavar="HOSTS",
            help="Comma-separated hosts to pre-build (skips interactive host picker)",
        )
        p_upd.add_argument(
            "--no-build",
            action="store_true",
            help="Skip pre-building host closures",
        )
        p_upd.add_argument(
            "--no-diff",
            action="store_true",
            help="Skip nvd closure diff preview",
        )
        p_upd.add_argument(
            "-y", "--yes", action="store_true", help="Auto-confirm PR merge"
        )
        p_upd.add_argument("--no-color", action="store_true", help="Disable ANSI colors")

    # test
    p_test = sub.add_parser(
        "test", help="Push current branch to host/<host> for comin test activation"
    )
    p_test.add_argument("host", help="Target NixOS host")
    p_test.add_argument("-n", "--dry-run", action="store_true", help="Print actions only")
    p_test.add_argument("-y", "--yes", action="store_true", help="Skip confirmation")
    p_test.add_argument(
        "--allow-dirty",
        action="store_true",
        help="Allow pushing even with uncommitted working-tree changes",
    )
    p_test.add_argument(
        "--force", action="store_true", help="Allow unknown host or testing from main"
    )
    p_test.add_argument("--no-color", action="store_true", help="Disable ANSI colors")

    # untest
    p_untest = sub.add_parser(
        "untest", help="Delete remote host/<host> branch so host returns to main"
    )
    p_untest.add_argument("host", help="Target NixOS host")
    p_untest.add_argument(
        "-n", "--dry-run", action="store_true", help="Print actions only"
    )
    p_untest.add_argument("-y", "--yes", action="store_true", help="Skip confirmation")
    p_untest.add_argument("--force", action="store_true", help="Allow unknown host")
    p_untest.add_argument("--no-color", action="store_true", help="Disable ANSI colors")

    # fetch
    p_fetch = sub.add_parser("fetch", help="Trigger `comin fetch` on one or more hosts")
    p_fetch.add_argument("hosts", nargs="*", help="Target hosts (default: all fleet hosts)")
    p_fetch.add_argument(
        "-n", "--dry-run", action="store_true", help="Print actions only"
    )
    p_fetch.add_argument("--no-color", action="store_true", help="Disable ANSI colors")

    return parser


def normalize_argv(prog: str, argv: list[str]) -> list[str]:
    """Allow `fleet` -> `status` and `deploy [opts] [inputs...]` -> `update ...`."""
    if not argv:
        return ["status"] if prog == "fleet" else ["update"]
    first = argv[0]
    if first in {"-h", "--help"} or first in SUBCOMMANDS:
        return argv
    if prog == "fleet":
        # `fleet --json` or `fleet iron redstone` -> `status ...`
        return ["status", *argv]
    # `deploy alb1`, `deploy --dry-run alb1` -> `update ...`
    return ["update", *argv]


def main(argv: list[str] | None = None, *, prog: str | None = None) -> int:
    cfg = load_config()
    invoked_as = prog or os.environ.get("FLEET_PROG") or Path(sys.argv[0]).name
    if invoked_as not in {"deploy", "fleet"}:
        invoked_as = "deploy"

    raw_args = sys.argv[1:] if argv is None else argv
    normalized = normalize_argv(invoked_as, raw_args)
    parser = build_parser(invoked_as)
    args = parser.parse_args(normalized)

    try:
        if args.command == "status":
            return cmd_status(args, cfg)
        if args.command in {"update", "deploy"}:
            return cmd_update(args, cfg)
        if args.command == "test":
            return cmd_test(args, cfg)
        if args.command == "untest":
            return cmd_untest(args, cfg)
        if args.command == "fetch":
            return cmd_fetch(args, cfg)
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
    except subprocess.CalledProcessError as exc:
        print(f"Command failed ({exc.returncode}): {' '.join(exc.cmd)}", file=sys.stderr)
        return exc.returncode or 1

    parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
