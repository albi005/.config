# Reusable Restic backup & REST server module with failure alerting and status CLI.
#
# Failure notifications (`restic-backup-failed@.service`) are wired automatically to
# every `services.restic.backups.<name>` service via `OnFailure`.
#
# Optional notification channels are configured outside git in
# `/home/albi/secrets/backup-notify.env` (mode 0600, root:root). Supported variables:
#   NTFY_URL=https://ntfy.example.com/backups
#   NTFY_TOKEN=...                       # optional Bearer token for ntfy
#   HA_URL=http://home.alb1.hu           # Home Assistant base URL
#   HA_TOKEN=...                         # Long-lived access token
#   HA_NOTIFY_SERVICE=notify/notify      # optional, default: persistent_notification/create
#   WEBHOOK_URL=https://...              # generic JSON webhook (Discord/Slack/etc.)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.backups;

  # Normalize either "/path/to/file" or { path = "..."; optional = true; } into a record.
  normalizeEntry =
    entry:
    if builtins.isString entry then
      {
        path = entry;
        optional = false;
      }
    else
      entry;

  sourceEntryType = lib.types.either lib.types.str (
    lib.types.submodule {
      options = {
        path = lib.mkOption {
          type = lib.types.str;
          description = "Absolute path to source file or directory.";
        };
        optional = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Skip with a warning if the source does not exist instead of failing the backup.";
        };
      };
    }
  );

  hasStaging =
    job:
    job.sqliteDbs != { }
    || job.postgresDbs != [ ]
    || job.extraCopyFiles != { }
    || job.extraCopyDirs != { };

  mkPrepareScript =
    name: job:
    let
      staging = hasStaging job;

      waitTailscaleCmd = lib.optionalString job.waitForTailscale ''
        # Wait up to 60s for Tailscale to come up (avoids boot-time DNS races when
        # NetworkManager-wait-online is disabled and a Persistent=true timer fires early).
        ts_ready=0
        for _ in $(${pkgs.coreutils}/bin/seq 1 60); do
          if ${config.services.tailscale.package}/bin/tailscale status --peers=false >/dev/null 2>&1; then
            ts_ready=1
            break
          fi
          ${pkgs.coreutils}/bin/sleep 1
        done
        if [ "$ts_ready" -ne 1 ]; then
          echo "ERROR: Tailscale did not become ready within 60s before backup '${name}'" >&2
          exit 1
        fi
      '';

      initStagingCmd = lib.optionalString staging ''
        ${pkgs.coreutils}/bin/rm -rf ${lib.escapeShellArg job.stagingDir}
        ${pkgs.coreutils}/bin/install -d -m 700 -o root -g root ${lib.escapeShellArg job.stagingDir}
      '';

      sqliteCmds = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          relDest: rawEntry:
          let
            entry = normalizeEntry rawEntry;
            dest = "${job.stagingDir}/${relDest}";
          in
          ''
            if [ -f ${lib.escapeShellArg entry.path} ]; then
              ${pkgs.coreutils}/bin/install -d -m 700 "$(${pkgs.coreutils}/bin/dirname ${lib.escapeShellArg dest})"
              ${pkgs.sqlite}/bin/sqlite3 -cmd ".timeout 30000" ${lib.escapeShellArg entry.path} ".backup '${dest}'"
              if [ ! -s ${lib.escapeShellArg dest} ]; then
                echo "ERROR: SQLite backup produced empty file: ${dest}" >&2
                exit 1
              fi
            else
              ${
                if entry.optional then
                  ''echo "WARNING: Optional SQLite DB missing, skipping: ${entry.path}" >&2''
                else
                  ''
                    echo "ERROR: Required SQLite DB missing: ${entry.path}" >&2
                    exit 1
                  ''
              }
            fi
          ''
        ) job.sqliteDbs
      );

      postgresCmds = lib.concatStringsSep "\n" (
        map (
          db:
          let
            destDir = "${job.stagingDir}/${db}";
            dest = "${destDir}/${db}.sql";
            tmp = "${dest}.tmp";
          in
          ''
            ${pkgs.coreutils}/bin/install -d -m 700 ${lib.escapeShellArg destDir}
            ${pkgs.util-linux}/bin/runuser -u postgres -- ${config.services.postgresql.package}/bin/pg_dump ${lib.escapeShellArg db} > ${lib.escapeShellArg tmp}
            if [ ! -s ${lib.escapeShellArg tmp} ]; then
              echo "ERROR: pg_dump produced empty file for database '${db}'" >&2
              exit 1
            fi
            ${pkgs.coreutils}/bin/mv ${lib.escapeShellArg tmp} ${lib.escapeShellArg dest}
          ''
        ) job.postgresDbs
      );

      copyFileCmds = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          relDest: rawEntry:
          let
            entry = normalizeEntry rawEntry;
            dest = "${job.stagingDir}/${relDest}";
          in
          ''
            if [ -f ${lib.escapeShellArg entry.path} ]; then
              ${pkgs.coreutils}/bin/install -d -m 700 "$(${pkgs.coreutils}/bin/dirname ${lib.escapeShellArg dest})"
              ${pkgs.coreutils}/bin/cp -p ${lib.escapeShellArg entry.path} ${lib.escapeShellArg dest}
            else
              ${
                if entry.optional then
                  ''echo "WARNING: Optional file missing, skipping: ${entry.path}" >&2''
                else
                  ''
                    echo "ERROR: Required file missing: ${entry.path}" >&2
                    exit 1
                  ''
              }
            fi
          ''
        ) job.extraCopyFiles
      );

      copyDirCmds = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          relDest: rawEntry:
          let
            entry = normalizeEntry rawEntry;
            dest = "${job.stagingDir}/${relDest}";
          in
          ''
            if [ -d ${lib.escapeShellArg entry.path} ]; then
              ${pkgs.coreutils}/bin/install -d -m 700 "$(${pkgs.coreutils}/bin/dirname ${lib.escapeShellArg dest})"
              # -aL dereferences symlinked state dirs (e.g. /var/lib/matter-server -> private/matter-server)
              ${pkgs.coreutils}/bin/cp -aL ${lib.escapeShellArg entry.path} ${lib.escapeShellArg dest}
            else
              ${
                if entry.optional then
                  ''echo "WARNING: Optional directory missing, skipping: ${entry.path}" >&2''
                else
                  ''
                    echo "ERROR: Required directory missing: ${entry.path}" >&2
                    exit 1
                  ''
              }
            fi
          ''
        ) job.extraCopyDirs
      );
    in
    ''
      #!${pkgs.bash}/bin/bash
      set -euo pipefail
      umask 077
      ${waitTailscaleCmd}
      ${initStagingCmd}
      ${sqliteCmds}
      ${postgresCmds}
      ${copyFileCmds}
      ${copyDirCmds}
      ${job.extraPrepareCommands}
    '';

  notifyScript = pkgs.writeShellScript "restic-backup-notify" ''
    set -euo pipefail

    unit="''${1:-unknown}"
    host="$(${pkgs.nettools}/bin/hostname 2>/dev/null || ${pkgs.coreutils}/bin/uname -n)"
    timestamp="$(${pkgs.coreutils}/bin/date -Is)"
    env_file="''${BACKUP_NOTIFY_ENV_FILE:-${cfg.notifyEnvFile}}"

    logs="$(${pkgs.systemd}/bin/journalctl -u "$unit" -n 25 --no-pager --output=short-iso 2>/dev/null || true)"
    title="Backup failed on $host: $unit"
    body="$(printf '%s\nTime: %s\n\nRecent logs:\n%s\n' "$title" "$timestamp" "$logs")"

    ${pkgs.util-linux}/bin/logger -t backup-notify -p user.err "$title"

    rc=0
    if [ -r "$env_file" ]; then
      set -a
      # shellcheck disable=SC1090
      source "$env_file"
      set +a

      if [ -n "''${NTFY_URL:-}" ]; then
        ntfy_args=(
          -fsS --max-time 15
          -H "Title: $title"
          -H "Priority: high"
          -H "Tags: warning,rotating_light"
          --data-binary "$body"
        )
        if [ -n "''${NTFY_TOKEN:-}" ]; then
          ntfy_args+=(-H "Authorization: Bearer $NTFY_TOKEN")
        fi
        if ! ${pkgs.curl}/bin/curl "''${ntfy_args[@]}" "$NTFY_URL" >/dev/null; then
          ${pkgs.util-linux}/bin/logger -t backup-notify -p user.err "Failed sending ntfy alert for $unit"
          rc=1
        fi
      fi

      if [ -n "''${HA_URL:-}" ] && [ -n "''${HA_TOKEN:-}" ]; then
        ha_service="''${HA_NOTIFY_SERVICE:-persistent_notification/create}"
        ha_payload="$(${pkgs.jq}/bin/jq -nc --arg title "$title" --arg message "$body" '{title: $title, message: $message}')"
        if ! ${pkgs.curl}/bin/curl -fsS --max-time 15 \
          -H "Authorization: Bearer $HA_TOKEN" \
          -H "Content-Type: application/json" \
          -d "$ha_payload" \
          "''${HA_URL%/}/api/services/$ha_service" >/dev/null; then
          ${pkgs.util-linux}/bin/logger -t backup-notify -p user.err "Failed sending Home Assistant alert for $unit"
          rc=1
        fi
      fi

      if [ -n "''${WEBHOOK_URL:-}" ]; then
        wh_payload="$(${pkgs.jq}/bin/jq -nc \
          --arg content "$body" \
          --arg text "$body" \
          --arg host "$host" \
          --arg unit "$unit" \
          '{content: $content, text: $text, host: $host, unit: $unit}')"
        if ! ${pkgs.curl}/bin/curl -fsS --max-time 15 \
          -H "Content-Type: application/json" \
          -d "$wh_payload" \
          "$WEBHOOK_URL" >/dev/null; then
          ${pkgs.util-linux}/bin/logger -t backup-notify -p user.err "Failed sending webhook alert for $unit"
          rc=1
        fi
      fi
    else
      ${pkgs.util-linux}/bin/logger -t backup-notify -p user.notice "No $env_file present; logged failure locally only"
    fi

    # Best-effort desktop notification for logged-in desktop sessions (no libnotify closure on headless servers).
    if uid="$(${pkgs.coreutils}/bin/id -u albi 2>/dev/null)" && [ -S "/run/user/$uid/bus" ]; then
      if [ -x /run/current-system/sw/bin/notify-send ]; then
        ${pkgs.util-linux}/bin/runuser -u albi -- \
          env "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
          /run/current-system/sw/bin/notify-send -u critical "$title" "Run 'journalctl -u $unit -n 40' for details." \
          >/dev/null 2>&1 || true
      fi
    fi

    exit "$rc"
  '';

  backupStatusScript = pkgs.writeShellScriptBin "backup-status" ''
    set -euo pipefail
    export LC_ALL=C

    host="$(${pkgs.nettools}/bin/hostname 2>/dev/null || ${pkgs.coreutils}/bin/uname -n)"
    now="$(${pkgs.coreutils}/bin/date +%s)"
    exit_code=0

    format_age() {
      local ts="$1"
      if [ -z "$ts" ] || [ "$ts" = "0" ] || [ "$ts" = "n/a" ]; then
        echo "never"
        return
      fi
      local epoch
      if ! epoch="$(${pkgs.coreutils}/bin/date -d "$ts" +%s 2>/dev/null)"; then
        echo "$ts"
        return
      fi
      local diff=$(( now - epoch ))
      if [ "$diff" -lt 60 ]; then
        echo "''${diff}s ago"
      elif [ "$diff" -lt 3600 ]; then
        echo "$(( diff / 60 ))m ago"
      elif [ "$diff" -lt 86400 ]; then
        echo "$(( diff / 3600 ))h ago"
      else
        echo "$(( diff / 86400 ))d $(( (diff % 86400) / 3600 ))h ago"
      fi
    }

    echo "=== Backup status on $host ==="

    mapfile -t units < <(${pkgs.systemd}/bin/systemctl list-unit-files 'restic-backups-*.service' --no-legend --no-pager | ${pkgs.gawk}/bin/awk '{print $1}')

    if [ "''${#units[@]}" -eq 0 ]; then
      echo "No restic backup jobs configured on this host."
    else
      for unit in "''${units[@]}"; do
        name="''${unit#restic-backups-}"
        name="''${name%.service}"

        active="$(${pkgs.systemd}/bin/systemctl show -p ActiveState --value "$unit")"
        result="$(${pkgs.systemd}/bin/systemctl show -p Result --value "$unit")"
        status="$(${pkgs.systemd}/bin/systemctl show -p ExecMainStatus --value "$unit")"
        last_ts="$(${pkgs.systemd}/bin/systemctl show -p ExecMainExitTimestamp --value "$unit")"
        if [ -z "$last_ts" ] && [ "$active" = "failed" ]; then
          last_ts="$(${pkgs.systemd}/bin/systemctl show -p StateChangeTimestamp --value "$unit")"
        fi
        next_ts="$(${pkgs.systemd}/bin/systemctl show -p NextElapseUSecRealtime --value "restic-backups-$name.timer" 2>/dev/null || true)"

        last_age="$(format_age "$last_ts")"
        state_label="OK"
        if [ "$active" = "failed" ] || { [ -n "$last_ts" ] && [ "$result" != "success" ]; }; then
          if [ "$status" != "0" ]; then
            state_label="FAILED (result=$result, exit=$status)"
          else
            state_label="FAILED (result=$result)"
          fi
          exit_code=1
        elif [ -z "$last_ts" ]; then
          state_label="NEVER RUN"
        fi

        printf '\n[%s] %s\n' "$name" "$state_label"
        printf '  Last run: %s (%s)\n' "''${last_ts:-never}" "$last_age"
        printf '  Next run: %s\n' "''${next_ts:-manual}"

        wrapper="restic-$name"
        if command -v "$wrapper" >/dev/null 2>&1; then
          if snap_json="$("$wrapper" snapshots --latest 1 --no-lock --json 2>/dev/null)"; then
            snap_id="$(printf '%s' "$snap_json" | ${pkgs.jq}/bin/jq -r '.[0].short_id // "none"')"
            snap_time="$(printf '%s' "$snap_json" | ${pkgs.jq}/bin/jq -r '.[0].time // ""')"
            if [ "$snap_id" != "none" ] && [ -n "$snap_time" ]; then
              printf '  Latest snapshot: %s (%s, %s)\n' "$snap_id" "$snap_time" "$(format_age "$snap_time")"
            else
              printf '  Latest snapshot: none\n'
            fi
          else
            printf '  Latest snapshot: unavailable (run with sudo or check connectivity)\n'
          fi
        fi
      done
    fi

    if ${pkgs.systemd}/bin/systemctl list-unit-files restic-rest-server.service --no-legend --no-pager | ${pkgs.gnugrep}/bin/grep -q restic-rest-server; then
      srv_state="$(${pkgs.systemd}/bin/systemctl is-active restic-rest-server.service 2>/dev/null || true)"
      sock_listen="$(${pkgs.systemd}/bin/systemctl show -p Listen --value restic-rest-server.socket 2>/dev/null || true)"
      printf '\n[restic-rest-server] %s (listen: %s)\n' "$srv_state" "''${sock_listen:-unknown}"
    fi

    exit "$exit_code"
  '';

  allBackupNames = builtins.attrNames config.services.restic.backups;
  stagingJobs = lib.filterAttrs (_: hasStaging) cfg.jobs;
  stagingDirs = lib.mapAttrsToList (_: job: job.stagingDir) stagingJobs;
in
{
  options.backups = {
    notifyEnvFile = lib.mkOption {
      type = lib.types.str;
      default = "/home/albi/secrets/backup-notify.env";
      description = "Optional environment file with alert credentials (ntfy, Home Assistant, or webhook).";
    };

    server = {
      enable = lib.mkEnableOption "append-only Restic REST server";

      listenAddress = lib.mkOption {
        type = lib.types.str;
        example = "100.69.0.2:31415";
        description = "Address and port for restic-rest-server socket activation (bind to Tailscale IP for defense in depth).";
      };

      dataDir = lib.mkOption {
        type = lib.types.path;
        default = "/var/lib/restic";
        description = "Directory for storing restic repositories.";
      };

      appendOnly = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run rest-server in append-only mode so compromised clients cannot delete snapshots.";
      };

      extraFlags = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "--no-auth" ];
        description = "Extra flags passed to restic-rest-server.";
      };
    };

    jobs = lib.mkOption {
      default = { };
      description = "Declarative Restic backup jobs with safe staging, strict error handling, and Tailscale ordering.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            repository = lib.mkOption {
              type = lib.types.str;
              description = "Target Restic repository URL or path.";
            };

            passwordFile = lib.mkOption {
              type = lib.types.str;
              default = "/home/albi/secrets/restic.key";
              description = "Path to the Restic repository password file.";
            };

            paths = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Paths to include in the backup.";
            };

            exclude = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Exclude patterns passed to restic.";
            };

            stagingDir = lib.mkOption {
              type = lib.types.str;
              default = "/var/lib/backup";
              description = "Temporary root-only staging directory for DB dumps and copied files.";
            };

            sqliteDbs = lib.mkOption {
              type = lib.types.attrsOf sourceEntryType;
              default = { };
              description = "SQLite databases to snapshot atomically into stagingDir (attrName is relative path inside stagingDir).";
            };

            postgresDbs = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "PostgreSQL databases to dump via pg_dump into stagingDir/<db>/<db>.sql.";
            };

            extraCopyFiles = lib.mkOption {
              type = lib.types.attrsOf sourceEntryType;
              default = { };
              description = "Individual files to copy into stagingDir (attrName is relative path inside stagingDir).";
            };

            extraCopyDirs = lib.mkOption {
              type = lib.types.attrsOf sourceEntryType;
              default = { };
              description = "Directories to copy (dereferencing symlinks) into stagingDir (attrName is relative path inside stagingDir).";
            };

            extraPrepareCommands = lib.mkOption {
              type = lib.types.lines;
              default = "";
              description = "Additional bash commands appended to backupPrepareCommand (runs under set -euo pipefail).";
            };

            waitForTailscale = lib.mkOption {
              type = lib.types.bool;
              default = config.services.tailscale.enable;
              description = "Wait up to 60s for Tailscale to reach Running state before running the backup.";
            };

            inhibitsSleep = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Prevent the host from sleeping while a backup is in progress.";
            };

            initialize = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Initialize the Restic repository if it does not exist yet.";
            };

            appendOnlyTarget = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Set true when targeting an --append-only restic-rest-server (blocks incompatible pruneOpts and requires --no-lock checks).";
            };

            pruneOpts = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Options for `restic forget --prune` (only valid when appendOnlyTarget = false).";
            };

            runCheck = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Run `restic check` after each backup.";
            };

            checkOpts = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [
                "--no-lock"
                "--with-cache"
              ];
              description = "Arguments passed to `restic check`.";
            };

            extraBackupArgs = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Extra arguments passed to `restic backup`.";
            };

            timerConfig = lib.mkOption {
              type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
              default = {
                OnCalendar = "daily";
                Persistent = true;
                RandomizedDelaySec = "30m";
              };
              description = "systemd timer configuration for the backup job.";
            };

            after = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Additional systemd units this backup service should run after.";
            };

            wants = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Additional systemd units this backup service wants.";
            };
          };
        }
      );
    };
  };

  config = {
    assertions =
      (lib.flatten (
        lib.mapAttrsToList (name: job: [
          {
            assertion = !(job.appendOnlyTarget && job.pruneOpts != [ ]);
            message = "backups.jobs.${name}: cannot set pruneOpts when appendOnlyTarget = true (restic-rest-server --append-only rejects deletes with 403 Forbidden).";
          }
          {
            assertion = !(job.appendOnlyTarget && job.runCheck && !(lib.elem "--no-lock" job.checkOpts));
            message = "backups.jobs.${name}: checkOpts must include \"--no-lock\" when appendOnlyTarget = true and runCheck = true.";
          }
          {
            assertion = (job.postgresDbs == [ ]) || config.services.postgresql.enable;
            message = "backups.jobs.${name}: postgresDbs is set but services.postgresql.enable is false.";
          }
        ]) cfg.jobs
      ))
      ++ [
        {
          assertion = builtins.length stagingDirs == builtins.length (lib.unique stagingDirs);
          message = "backups.jobs: multiple jobs with staging steps share the same stagingDir; give each a unique stagingDir.";
        }
      ];

    environment.systemPackages = [ backupStatusScript ];

    services.restic.server = lib.mkIf cfg.server.enable {
      enable = true;
      inherit (cfg.server)
        listenAddress
        dataDir
        appendOnly
        extraFlags
        ;
    };

    services.restic.backups = lib.mapAttrs (
      name: job:
      let
        staging = hasStaging job;
      in
      {
        inherit (job)
          repository
          passwordFile
          exclude
          inhibitsSleep
          initialize
          pruneOpts
          runCheck
          checkOpts
          extraBackupArgs
          timerConfig
          ;
        paths = job.paths ++ lib.optional staging "${job.stagingDir}/";
        backupPrepareCommand = mkPrepareScript name job;
        backupCleanupCommand = lib.mkIf staging ''
          #!${pkgs.bash}/bin/bash
          set -euo pipefail
          ${pkgs.coreutils}/bin/rm -rf ${lib.escapeShellArg job.stagingDir}
        '';
      }
    ) cfg.jobs;

    systemd.services = {
      "restic-backup-failed@" = {
        description = "Send alert for failed restic backup (%i)";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${notifyScript} %i";
        };
      };
    }
    // lib.listToAttrs (
      map (
        name:
        let
          job = cfg.jobs.${name} or null;
          extraAfter = if job != null then job.after else [ ];
          extraWants = if job != null then job.wants else [ ];
        in
        lib.nameValuePair "restic-backups-${name}" {
          after = lib.optional config.services.tailscale.enable "tailscaled.service" ++ extraAfter;
          wants = lib.optional config.services.tailscale.enable "tailscaled.service" ++ extraWants;
          unitConfig.OnFailure = [ "restic-backup-failed@%n.service" ];
        }
      ) allBackupNames
    );
  };
}
