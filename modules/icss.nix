{ pkgs, ... }:
{
  systemd.services.fetch-icss = {
    description = "Fetch daily ICS file from URL";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = with pkgs; [
      curl
      coreutils
    ];

    script = ''
      set -euo pipefail

      DIR="/home/albi/icss"
      URL_FILE="$DIR/url.txt"

      if [ ! -f "$URL_FILE" ]; then
        echo "Error: $URL_FILE does not exist." >&2
        exit 1
      fi

      URL=$(tr -d '\n\r' < "$URL_FILE")
      if [ -z "$URL" ]; then
        echo "Error: $URL_FILE is empty." >&2
        exit 1
      fi

      OUTPUT_FILE="$DIR/$(date -I).ics"
      TMP_FILE=$(mktemp "$DIR/.fetch-icss.XXXXXX")
      trap 'rm -f "$TMP_FILE"' EXIT

      curl -fsSL --max-time 60 "$URL" -o "$TMP_FILE"
      mv -f "$TMP_FILE" "$OUTPUT_FILE"
      trap - EXIT

      echo "Successfully downloaded to $OUTPUT_FILE"
    '';

    serviceConfig = {
      Type = "oneshot";
      User = "albi";
      Group = "users";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ "-/home/albi/icss" ];
    };
  };

  systemd.timers.fetch-icss = {
    description = "Timer to fetch ICS file daily";
    wantedBy = [ "timers.target" ];

    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
    };
  };
}
