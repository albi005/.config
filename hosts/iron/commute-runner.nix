# NixOS service for commute-runner (.NET 10 Blazor Server)
{
  pkgs,
  inputs,
  ...
}:
let
  commute-runner = inputs.commute-runner.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  systemd.services.commute-runner = {
    description = "Commute Runner (Schönherz <-> Alpha-Vet)";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      ASPNETCORE_URLS = "http://127.0.0.1:10008";
      ASPNETCORE_ENVIRONMENT = "Production";
      DOTNET_gcServer = "0"; # keep RAM usage within MemoryMax
      HOME = "/var/lib/commute-runner"; # persist ASP.NET Core DataProtection keys
    };
    serviceConfig = {
      ExecStart = "${commute-runner}/bin/CommuteApp";
      User = "commute-runner";
      Group = "commute-runner";
      StateDirectory = "commute-runner";
      StateDirectoryMode = "0700";
      Restart = "on-failure";
      RestartSec = "5s";
      MemoryMax = "512M";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
    };
  };

  users.users.commute-runner = {
    group = "commute-runner";
    isSystemUser = true;
  };
  users.groups.commute-runner = { };
}
