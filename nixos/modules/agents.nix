# Declarative management for personal AI agent skills (~/.agents).
# Imported by desktop.nix (redstone, netherite, water) — never on servers (iron, slime).
#
# The skills themselves live in a separate private repo (albi005/agent-skills)
# so personal/private context never lands in public albi005/.config.
# Nix manages everything else: auto-cloning, boot/resume sync, peer sync CLI,
# Antigravity skills.json, and harness symlinks.
{
  config,
  pkgs,
  ...
}:
let
  repoUrl = "https://github.com/albi005/agent-skills.git";
  peers = [
    "redstone"
    "netherite"
    "water"
  ];

  agents-sync = pkgs.writeShellApplication {
    name = "agents-sync";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.gh
      config.programs.ssh.package
    ];
    text = ''
      repo="$HOME/.agents"
      skills_dir="$repo/skills"

      link_skills() {
        [ -d "$skills_dir" ] || return 0
        local targets=(
          "$HOME/.claude/skills"
          "$HOME/.codex/skills"
          "$HOME/.config/opencode/skills"
        )
        for target in "''${targets[@]}"; do
          mkdir -p "$target"
          # Prune broken symlinks that pointed into ~/.agents/skills.
          for existing in "$target"/*; do
            [ -L "$existing" ] || continue
            case "$(readlink "$existing")" in
              "$skills_dir"/*)
                [ -e "$existing" ] || rm -f "$existing"
                ;;
            esac
          done
          # Symlink each skill directory without touching unrelated skills.
          for skill in "$skills_dir"/*/; do
            [ -f "''${skill}SKILL.md" ] || continue
            ln -sfn "''${skill%/}" "$target/$(basename "$skill")"
          done
        done
      }

      pull_repo() {
        export GIT_TERMINAL_PROMPT=0
        if [ ! -d "$repo/.git" ]; then
          gh auth status >/dev/null 2>&1 || return 1
          git clone --quiet "${repoUrl}" "$repo" || return 1
        else
          git -C "$repo" pull --ff-only || return 1
        fi
        link_skills
      }

      case "''${1:-sync}" in
        --link)
          link_skills
          ;;
        --pull)
          pull_repo
          ;;
        sync)
          if [ ! -d "$repo/.git" ]; then
            pull_repo
            exit 0
          fi
          if ! git -C "$repo" diff --quiet \
            || ! git -C "$repo" diff --cached --quiet \
            || [ -n "$(git -C "$repo" ls-files --others --exclude-standard)" ]; then
            echo "Uncommitted changes in $repo — commit first, then re-run agents-sync." >&2
            git -C "$repo" status -s >&2
            exit 1
          fi
          echo "Syncing $repo with origin..."
          git -C "$repo" pull --rebase
          git -C "$repo" push
          link_skills

          self="$(uname -n)"
          for peer in ${builtins.concatStringsSep " " peers}; do
            [ "$peer" = "$self" ] && continue
            echo "Updating $peer..."
            ssh -o ConnectTimeout=3 -o BatchMode=yes "$peer" \
              'if command -v agents-sync >/dev/null 2>&1; then agents-sync --pull; elif [ -d ~/.agents/.git ]; then git -C ~/.agents pull --ff-only; fi' \
              || echo "  ($peer unreachable, skipped — will catch up on next boot/resume)"
          done
          ;;
        *)
          echo "Usage: agents-sync [--pull | --link]" >&2
          exit 2
          ;;
      esac
    '';
  };
in
{
  environment.systemPackages = [ agents-sync ];

  # Pull (or auto-clone on a fresh desktop) once on boot and after suspend/resume.
  # Zero polling; exits cleanly when offline or not authenticated to gh yet.
  systemd.services.agents-sync = {
    description = "Sync personal AI agent skills (~/.agents)";
    wantedBy = [
      "multi-user.target"
      "suspend.target"
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "suspend.target"
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    environment = {
      HOME = "/home/albi";
    };
    serviceConfig = {
      Type = "oneshot";
      User = "albi";
      Group = "users";
      ExecStart = pkgs.writeShellScript "agents-sync-boot" ''
        set -euo pipefail
        for _ in 1 2 3; do
          if ${agents-sync}/bin/agents-sync --pull; then
            exit 0
          fi
          ${pkgs.coreutils}/bin/sleep 5
        done
        echo "agents-sync: offline, unauthenticated, or fast-forward pull failed; skipping" >&2
      '';
    };
  };

  home-manager.users.albi =
    { lib, ... }:
    {
      # Point Antigravity (used by T3 Code) at personal skills in ~/.agents/skills.
      home.file.".gemini/config/skills.json" = {
        force = true;
        text = ''
          {
            "entries": [
              { "path": "~/.agents/skills" }
            ]
          }
        '';
      };

      # Keep Claude/Codex/OpenCode skill symlinks in sync on every NixOS switch.
      home.activation.linkAgentSkills = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${agents-sync}/bin/agents-sync --link
      '';
    };
}
