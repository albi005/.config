#!/usr/bin/env python3
"""Unit and integration tests for fleet.py and tailnet-guard.py."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

MODULES_DIR = Path(__file__).resolve().parent.parent / "modules"


def _load_module(name: str, filename: str):
    spec = importlib.util.spec_from_file_location(name, MODULES_DIR / filename)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


fleet = _load_module("fleet_cli", "fleet.py")
tg = _load_module("tailnet_guard", "tailnet-guard.py")


def _completed(
    cmd: list[str], stdout: str = "", stderr: str = "", returncode: int = 0
) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(cmd, returncode, stdout=stdout, stderr=stderr)


# ===========================================================================
# Tests for fleet.py
# ===========================================================================


class FleetArgvTests(unittest.TestCase):
    def test_deploy_entrypoint_backwards_compat(self) -> None:
        self.assertEqual(fleet.normalize_argv("deploy", []), ["update"])
        self.assertEqual(fleet.normalize_argv("deploy", ["alb1"]), ["update", "alb1"])
        self.assertEqual(
            fleet.normalize_argv("deploy", ["--dry-run", "alb1"]),
            ["update", "--dry-run", "alb1"],
        )
        self.assertEqual(fleet.normalize_argv("deploy", ["status"]), ["status"])
        self.assertEqual(
            fleet.normalize_argv("deploy", ["test", "iron"]), ["test", "iron"]
        )
        self.assertEqual(
            fleet.normalize_argv("deploy", ["untest", "iron"]), ["untest", "iron"]
        )

    def test_fleet_entrypoint_defaults_to_status(self) -> None:
        self.assertEqual(fleet.normalize_argv("fleet", []), ["status"])
        self.assertEqual(
            fleet.normalize_argv("fleet", ["--json"]), ["status", "--json"]
        )
        self.assertEqual(
            fleet.normalize_argv("fleet", ["iron", "redstone"]),
            ["status", "iron", "redstone"],
        )
        self.assertEqual(
            fleet.normalize_argv("fleet", ["test", "iron"]), ["test", "iron"]
        )


class FleetLockDiffTests(unittest.TestCase):
    def test_compute_lock_diffs_with_github_compare(self) -> None:
        old_lock = {
            "root": "root",
            "nodes": {
                "root": {"inputs": {"alb1": "alb1", "unchanged": "unchanged"}},
                "alb1": {
                    "locked": {
                        "type": "github",
                        "owner": "albi005",
                        "repo": "alb1.hu",
                        "rev": "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                        "lastModified": 1765324800,
                    }
                },
                "unchanged": {"locked": {"rev": "aaaaaaa000000000000"}},
            },
        }
        new_lock = {
            "root": "root",
            "nodes": {
                "root": {"inputs": {"alb1": "alb1", "unchanged": "unchanged"}},
                "alb1": {
                    "locked": {
                        "type": "github",
                        "owner": "albi005",
                        "repo": "alb1.hu",
                        "rev": "2222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                        "lastModified": 1765584000,
                    }
                },
                "unchanged": {"locked": {"rev": "aaaaaaa000000000000"}},
            },
        }
        self.assertEqual(fleet.parse_lock_inputs(old_lock), ["alb1", "unchanged"])
        diffs = fleet.compute_lock_diffs(old_lock, new_lock, ["alb1", "unchanged"])
        self.assertEqual(len(diffs), 1)
        d = diffs[0]
        self.assertEqual(d.name, "alb1")
        self.assertEqual(d.old_rev, "1111111")
        self.assertEqual(d.new_rev, "2222222")
        self.assertEqual(
            d.compare_url,
            "https://github.com/albi005/alb1.hu/compare/1111111...2222222",
        )
        md = fleet.format_lock_diffs_markdown(diffs)
        self.assertIn("`1111111` -> `2222222`", md)
        self.assertIn("[compare](", md)


class FleetProbeAndRenderTests(unittest.TestCase):
    def _sample_probe(
        self,
        *,
        commit: str = "edd4ec0f29ac6488dcd986adc2b78123f3a51bfe",
        branch: str = "main",
        is_testing: bool = False,
        tailnet: str = "alb1.hu",
        need_reboot: bool = False,
        suspended: bool = False,
        eval_err: str = "",
    ) -> str:
        comin = {
            "need_to_reboot": need_reboot,
            "is_suspended": suspended,
            "builder": {
                "is_evaluating": False,
                "is_building": False,
                "generation": {
                    "eval_err": eval_err,
                    "build_err": "",
                    "source": {
                        "git": {
                            "selected_branch_name": branch,
                            "selected_commit_id": commit,
                            "selected_branch_is_testing": is_testing,
                        }
                    },
                },
            },
            "deployer": {
                "is_deploying": False,
                "deployment": {
                    "status": "done",
                    "error_msg": "",
                    "ended_at": "2026-12-13T00:27:00Z",
                    "generation": {
                        "source": {
                            "git": {
                                "selected_branch_name": branch,
                                "selected_commit_id": commit,
                                "selected_branch_is_testing": is_testing,
                            }
                        }
                    },
                },
            },
        }
        ts = {
            "BackendState": "Running",
            "CurrentTailnet": {"Name": tailnet},
        }
        return (
            "===UPTIME===\n"
            "172800.50 10000.00\n"
            "===DISK===\n"
            "/dev/nvme0n1p2 500000000000 200000000000 322122547200 40% /\n"
            "===COMIN===\n"
            f"{json.dumps(comin)}\n"
            "===TAILSCALE===\n"
            f"{json.dumps(ts)}\n"
            "===END===\n"
        )

    def test_parse_probe_healthy_and_pending(self) -> None:
        raw = self._sample_probe(commit="aaaaaaa111111")
        st = fleet.parse_probe_output(
            "iron",
            raw,
            is_local=False,
            remote_refs={"refs/heads/main": "bbbbbbb222222"},
        )
        self.assertEqual(st.state, "online")
        self.assertEqual(st.rev, "aaaaaaa")
        self.assertEqual(st.pending_rev, "bbbbbbb")
        self.assertEqual(st.comin_state, "ok")
        self.assertEqual(st.disk_pct, 40)
        self.assertAlmostEqual(st.disk_free_gb or 0.0, 300.0, delta=0.5)
        self.assertEqual(st.tailnet, "alb1.hu")
        self.assertEqual(fleet.format_duration(st.uptime_secs or 0), "2d 0h")

    def test_parse_probe_failed_and_testing(self) -> None:
        raw = self._sample_probe(
            branch="host/iron",
            is_testing=True,
            eval_err="error: syntax error in configuration.nix\nmore details",
            need_reboot=True,
        )
        st = fleet.parse_probe_output(
            "iron", raw, is_local=False, remote_refs={}
        )
        self.assertTrue(st.is_testing)
        self.assertEqual(st.comin_state, "failed")
        self.assertEqual(st.comin_error, "error: syntax error in configuration.nix")
        self.assertTrue(st.need_to_reboot)

    def test_resolve_ssh_target_cross_tailnet_peer(self) -> None:
        peers = {
            "iron": {
                "DNSName": "iron.tail-primary.ts.net.",
                "TailscaleIPs": ["100.64.0.2"],
            },
            "slime": {
                "DNSName": "slime.tail-other.ts.net.",
                "TailscaleIPs": ["100.64.9.2"],
            },
        }
        self.assertEqual(
            fleet.resolve_ssh_target(
                "iron", ts_magic_suffix="tail-primary.ts.net", ts_peers=peers
            ),
            "iron",
        )
        self.assertEqual(
            fleet.resolve_ssh_target(
                "slime", ts_magic_suffix="tail-primary.ts.net", ts_peers=peers
            ),
            "100.64.9.2",
        )

    def test_probe_host_offline_and_other_tailnet(self) -> None:
        cfg = fleet.load_config()
        # Offline peer skips SSH entirely
        with mock.patch.object(fleet, "run_cmd") as m_run:
            st = fleet.probe_host(
                "water",
                cfg,
                local_host="netherite",
                ts_tailnet="alb1.hu",
                ts_peers={"water": {"Online": False, "LastSeen": "2026-12-12T00:00:00Z"}},
                remote_refs={},
                ssh_timeout=3,
                probe_offline=False,
            )
            m_run.assert_not_called()
            self.assertEqual(st.state, "offline")

        # Host not in local tailnet peers and DNS fails -> other_tailnet
        with mock.patch.object(
            fleet,
            "run_cmd",
            return_value=_completed(
                ["ssh"], stderr="ssh: Could not resolve hostname slime: Name or service not known", returncode=255
            ),
        ):
            st = fleet.probe_host(
                "slime",
                cfg,
                local_host="netherite",
                ts_tailnet="alb1.hu",
                ts_peers={"iron": {"Online": True}},
                remote_refs={},
                ssh_timeout=3,
                probe_offline=False,
            )
            self.assertEqual(st.state, "other_tailnet")

    def test_render_status_table_formatting(self) -> None:
        statuses = [
            fleet.HostStatus(
                host="netherite",
                is_local=True,
                state="online",
                branch="main",
                rev="edd4ec0",
                comin_state="ok",
                disk_pct=55,
                disk_free_gb=120.0,
                uptime_secs=90000,
                tailnet="alb1.hu",
            ),
            fleet.HostStatus(
                host="water",
                is_local=False,
                state="offline",
                detail="3h ago",
            ),
            fleet.HostStatus(
                host="slime",
                is_local=False,
                state="other_tailnet",
            ),
        ]
        table = fleet.render_status_table(
            statuses,
            remote_refs={
                "refs/heads/main": "edd4ec0f29ac6488",
                "refs/heads/host/redstone": "1234567abcdef",
            },
            expected_tailnet="alb1.hu",
            style=fleet.Style(enabled=False),
        )
        self.assertIn("netherite*", table)
        self.assertIn("offline (3h ago)", table)
        self.assertIn("other tailnet", table)
        self.assertIn("origin/main: edd4ec0", table)
        self.assertIn("host/redstone", table)


class FleetUpdateAndTestWorkflowTests(unittest.TestCase):
    def test_deploy_dry_run_never_pushes_or_creates_pr(self) -> None:
        old_lock = {
            "root": "root",
            "nodes": {
                "root": {"inputs": {"alb1": "alb1"}},
                "alb1": {
                    "locked": {
                        "type": "github",
                        "owner": "albi005",
                        "repo": "alb1.hu",
                        "rev": "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                        "lastModified": 1765324800,
                    }
                },
            },
        }
        new_lock = json.loads(json.dumps(old_lock))
        new_lock["nodes"]["alb1"]["locked"]["rev"] = "2222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

        calls: list[list[str]] = []

        def fake_run_cmd(cmd, *, cwd=None, **kwargs):
            calls.append(cmd)
            if cmd[:2] == ["git", "clone"]:
                target = Path(cmd[-1]) / "nixos"
                target.mkdir(parents=True, exist_ok=True)
                (target / "flake.lock").write_text(json.dumps(old_lock), encoding="utf-8")
                return _completed(cmd)
            if cmd[:3] == ["nix", "flake", "update"]:
                lock = Path(cwd) / "nixos" / "flake.lock"
                lock.write_text(json.dumps(new_lock), encoding="utf-8")
                return _completed(cmd)
            if cmd[:3] == ["git", "diff", "--quiet"]:
                return _completed(cmd, returncode=1)
            if cmd[:2] == ["nix", "build"]:
                return _completed(cmd, stdout="/nix/store/fake-system-netherite\n")
            if cmd[:2] == ["nix", "path-info"]:
                return _completed(cmd, stdout="/nix/store/fake-system-netherite 1.2G\n")
            return _completed(cmd)

        with (
            tempfile.TemporaryDirectory() as state_tmp,
            mock.patch.dict(os.environ, {"XDG_STATE_HOME": state_tmp}),
            mock.patch.object(fleet, "run_cmd", side_effect=fake_run_cmd),
            mock.patch.object(fleet, "local_hostname", return_value="netherite"),
            mock.patch.object(fleet.shutil, "which", return_value=None),
        ):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = fleet.main(
                    ["--dry-run", "--build", "iron", "alb1"], prog="deploy"
                )
            self.assertEqual(rc, 0)
            out = buf.getvalue()
            self.assertIn("[dry-run]", out)
            self.assertIn("1111111", out)
            self.assertIn("2222222", out)

        # Ensure zero mutating commands were invoked
        for cmd in calls:
            self.assertNotEqual(cmd[:2], ["git", "push"])
            self.assertNotEqual(cmd[0], "gh")
            self.assertNotEqual(cmd[:2], ["nix", "copy"])
            self.assertNotEqual(cmd[0], "comin")

    def test_deploy_test_safety_checks_and_dry_run(self) -> None:
        with tempfile.TemporaryDirectory() as repo_tmp:
            repo = Path(repo_tmp)
            (repo / "nixos").mkdir()
            (repo / "nixos" / "flake.nix").write_text("{ }", encoding="utf-8")

            def make_runner(*, porcelain: str, branch: str, head_sha: str):
                def _run(cmd, **kwargs):
                    if cmd[:3] == ["git", "rev-parse", "--show-toplevel"]:
                        return _completed(cmd, stdout=str(repo) + "\n")
                    if cmd[:3] == ["git", "remote", "get-url"]:
                        return _completed(cmd, stdout="https://github.com/albi005/.config.git\n")
                    if cmd[:3] == ["git", "status", "--porcelain"]:
                        return _completed(cmd, stdout=porcelain)
                    if cmd[:3] == ["git", "rev-parse", "--abbrev-ref"]:
                        return _completed(cmd, stdout=branch + "\n")
                    if cmd[:3] == ["git", "rev-parse", "HEAD"]:
                        return _completed(cmd, stdout=head_sha + "\n")
                    if cmd[:2] == ["git", "log"]:
                        return _completed(cmd, stdout="Test commit\n")
                    if cmd[:3] == ["git", "diff", "--stat"]:
                        return _completed(cmd, stdout=" nixos/modules/fleet.nix | 10 +\n")
                    return _completed(cmd)
                return _run

            # 1. Refuses unknown host
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                rc = fleet.main(["test", "bogushost"], prog="deploy")
            self.assertEqual(rc, 2)

            # 2. Refuses dirty working tree
            with (
                mock.patch.object(
                    fleet,
                    "run_cmd",
                    side_effect=make_runner(
                        porcelain=" M nixos/flake.nix\n",
                        branch="feat/demo",
                        head_sha="abc1234000000",
                    ),
                ),
                contextlib.redirect_stderr(io.StringIO()),
            ):
                rc = fleet.main(["test", "iron"], prog="deploy")
                self.assertEqual(rc, 1)

            # 3. Refuses testing from main
            with (
                mock.patch.object(
                    fleet,
                    "run_cmd",
                    side_effect=make_runner(
                        porcelain="",
                        branch="main",
                        head_sha="edd4ec0000000",
                    ),
                ),
                mock.patch.object(
                    fleet,
                    "get_remote_git_refs",
                    return_value={"refs/heads/main": "edd4ec0000000"},
                ),
                contextlib.redirect_stderr(io.StringIO()),
            ):
                rc = fleet.main(["test", "iron"], prog="deploy")
                self.assertEqual(rc, 1)

            # 4. Dry-run on clean feature branch succeeds & prints force-with-lease when existing
            buf = io.StringIO()
            with (
                mock.patch.object(
                    fleet,
                    "run_cmd",
                    side_effect=make_runner(
                        porcelain="",
                        branch="feat/demo",
                        head_sha="abc1234000000",
                    ),
                ),
                mock.patch.object(
                    fleet,
                    "get_remote_git_refs",
                    return_value={
                        "refs/heads/main": "edd4ec0000000",
                        "refs/heads/host/iron": "9999999000000",
                    },
                ),
                contextlib.redirect_stdout(buf),
            ):
                rc = fleet.main(["test", "iron", "--dry-run"], prog="deploy")
                self.assertEqual(rc, 0)
                self.assertIn("--force-with-lease=refs/heads/host/iron:9999999000000", buf.getvalue())
                self.assertIn("HEAD:refs/heads/host/iron", buf.getvalue())

            # 5. Untest dry-run deletes :refs/heads/host/iron
            buf2 = io.StringIO()
            with (
                mock.patch.object(
                    fleet,
                    "run_cmd",
                    side_effect=make_runner(
                        porcelain="",
                        branch="feat/demo",
                        head_sha="abc1234000000",
                    ),
                ),
                mock.patch.object(
                    fleet,
                    "get_remote_git_refs",
                    return_value={"refs/heads/host/iron": "9999999000000"},
                ),
                contextlib.redirect_stdout(buf2),
            ):
                rc = fleet.main(["untest", "iron", "--dry-run"], prog="deploy")
                self.assertEqual(rc, 0)
                self.assertIn(":refs/heads/host/iron", buf2.getvalue())


# ===========================================================================
# Tests for tailnet-guard.py
# ===========================================================================


class TailnetGuardTests(unittest.TestCase):
    SAMPLE_SWITCH_LIST = (
        "ID    Tailnet                Account\n"
        "3200  alb1.hu                user@alb1.hu\n"
        "9999  secondary.example.net  user@secondary.example.net*\n"
    )

    def test_parse_switch_list(self) -> None:
        profiles = tg.parse_switch_list(self.SAMPLE_SWITCH_LIST)
        self.assertEqual(len(profiles), 2)
        self.assertEqual(profiles[0].profile_id, "3200")
        self.assertEqual(profiles[0].tailnet, "alb1.hu")
        self.assertFalse(profiles[0].active)
        self.assertEqual(profiles[1].profile_id, "9999")
        self.assertTrue(profiles[1].active)

    def test_bar_output_ok_vs_warning_vs_critical(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "XDG_STATE_HOME": tmp,
                "XDG_CONFIG_HOME": tmp,
                "TAILNET_GUARD_EXPECTED": "alb1.hu",
                "TAILNET_GUARD_NOTIFY_AFTER_MIN": "15",
            }
            with mock.patch.dict(os.environ, env, clear=False):
                # Case 1: OK -> empty text
                with mock.patch.object(
                    tg,
                    "query_tailscale_status",
                    return_value=tg.TailscaleStatus(
                        True, "Running", "alb1.hu", "tail.ts.net"
                    ),
                ):
                    buf = io.StringIO()
                    with contextlib.redirect_stdout(buf):
                        rc = tg.main(["bar"])
                    self.assertEqual(rc, 0)
                    payload = json.loads(buf.getvalue())
                    self.assertEqual(payload["text"], "")
                    self.assertEqual(payload["class"], "ok")

                # Case 2: Wrong tailnet for 5m -> warning
                now = 1_700_000_000.0
                tg.save_state(
                    tg.GuardState(
                        off_primary_tailnet="secondary.example.net",
                        off_primary_since=now - 5 * 60,
                    )
                )
                with (
                    mock.patch.object(tg.time, "time", return_value=now),
                    mock.patch.object(
                        tg,
                        "query_tailscale_status",
                        return_value=tg.TailscaleStatus(
                            True, "Running", "secondary.example.net", "other.ts.net"
                        ),
                    ),
                ):
                    buf = io.StringIO()
                    with contextlib.redirect_stdout(buf):
                        tg.main(["bar"])
                    payload = json.loads(buf.getvalue())
                    self.assertEqual(payload["class"], "warning")
                    self.assertIn("secondary.example.net", payload["text"])
                    self.assertIn("5m", payload["text"])

                # Case 3: Wrong tailnet for 20m -> critical
                with (
                    mock.patch.object(tg.time, "time", return_value=now + 15 * 60),
                    mock.patch.object(
                        tg,
                        "query_tailscale_status",
                        return_value=tg.TailscaleStatus(
                            True, "Running", "secondary.example.net", "other.ts.net"
                        ),
                    ),
                ):
                    buf = io.StringIO()
                    with contextlib.redirect_stdout(buf):
                        tg.main(["bar"])
                    payload = json.loads(buf.getvalue())
                    self.assertEqual(payload["class"], "critical")

    def test_check_notification_snooze_and_auto_switch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "XDG_STATE_HOME": tmp,
                "XDG_CONFIG_HOME": tmp,
                "TAILNET_GUARD_EXPECTED": "alb1.hu",
                "TAILNET_GUARD_NOTIFY_AFTER_MIN": "15",
                "TAILNET_GUARD_NOTIFY_REPEAT_MIN": "15",
                "TAILNET_GUARD_AUTO_SWITCH_MIN": "60",
            }
            wrong_ts = tg.TailscaleStatus(
                True, "Running", "secondary.example.net", "other.ts.net"
            )
            t0 = 1_700_000_000.0

            with (
                mock.patch.dict(os.environ, env, clear=False),
                mock.patch.object(tg, "query_tailscale_status", return_value=wrong_ts),
                mock.patch.object(tg, "send_notification", return_value=True) as m_notify,
            ):
                # t=0: first detection -> records state, does NOT notify yet
                with mock.patch.object(tg.time, "time", return_value=t0):
                    self.assertEqual(tg.main(["check"]), 0)
                m_notify.assert_not_called()

                # t=16m: past notify_after_minutes -> sends critical warning
                with mock.patch.object(tg.time, "time", return_value=t0 + 16 * 60):
                    self.assertEqual(tg.main(["check"]), 0)
                self.assertEqual(m_notify.call_count, 1)

                # t=20m: within repeat window -> no duplicate spam
                with mock.patch.object(tg.time, "time", return_value=t0 + 20 * 60):
                    self.assertEqual(tg.main(["check"]), 0)
                self.assertEqual(m_notify.call_count, 1)

                # Snooze for 60m at t=21m -> even at t=65m no auto-switch!
                with (
                    mock.patch.object(tg.time, "time", return_value=t0 + 21 * 60),
                    contextlib.redirect_stdout(io.StringIO()),
                ):
                    self.assertEqual(tg.main(["snooze", "60"]), 0)
                with (
                    mock.patch.object(tg.time, "time", return_value=t0 + 65 * 60),
                    mock.patch.object(tg.subprocess, "run") as m_sub,
                ):
                    self.assertEqual(tg.main(["check"]), 0)
                    m_sub.assert_not_called()

                # Clear snooze -> at t=66m (>= 60m), auto-switches back to profile 3200
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(tg.main(["snooze", "0"]), 0)
                with (
                    mock.patch.object(tg.time, "time", return_value=t0 + 66 * 60),
                    mock.patch.object(
                        tg,
                        "list_tailscale_profiles",
                        return_value=tg.parse_switch_list(self.SAMPLE_SWITCH_LIST),
                    ),
                    mock.patch.object(
                        tg.subprocess,
                        "run",
                        return_value=_completed(["tailscale", "switch", "3200"]),
                    ) as m_sub,
                ):
                    self.assertEqual(tg.main(["check"]), 0)
                    m_sub.assert_called_once()
                    self.assertEqual(
                        m_sub.call_args.args[0], ["tailscale", "switch", "3200"]
                    )
                    # State cleared after auto-switch
                    st = tg.load_state()
                    self.assertIsNone(st.off_primary_tailnet)

    def test_switch_back_dry_run_and_user_config_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg_dir = Path(tmp) / "tailnet-guard"
            cfg_dir.mkdir()
            (cfg_dir / "config.json").write_text(
                json.dumps({"expected_tailnet": "alb1.hu", "notify_after_minutes": 5}),
                encoding="utf-8",
            )
            env = {"XDG_STATE_HOME": tmp, "XDG_CONFIG_HOME": tmp}
            with (
                mock.patch.dict(os.environ, env, clear=False),
                mock.patch.object(
                    tg,
                    "query_tailscale_status",
                    return_value=tg.TailscaleStatus(
                        True, "Running", "secondary.example.net", "other.ts.net"
                    ),
                ),
                mock.patch.object(
                    tg,
                    "list_tailscale_profiles",
                    return_value=tg.parse_switch_list(self.SAMPLE_SWITCH_LIST),
                ),
                mock.patch.object(tg.subprocess, "run") as m_sub,
            ):
                cfg = tg.load_config()
                self.assertEqual(cfg.notify_after_minutes, 5)
                buf = io.StringIO()
                with contextlib.redirect_stdout(buf):
                    rc = tg.main(["switch-back", "--dry-run"])
                self.assertEqual(rc, 0)
                self.assertIn("tailscale switch 3200", buf.getvalue())
                m_sub.assert_not_called()


if __name__ == "__main__":
    unittest.main()
