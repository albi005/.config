#!/usr/bin/env nix-shell
/*
#!nix-shell -i bun
#!nix-shell -p bun git gum neovim helix nixd nano
*/

import { copyFileSync, existsSync, mkdirSync, mkdtempSync, renameSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";

const run = (cmd: string[], cwd?: string) => {
  const { exitCode } = Bun.spawnSync(cmd, { cwd, stdio: ["inherit", "inherit", "inherit"] });
  if (exitCode !== 0) process.exit(exitCode || 1);
};

const capture = (cmd: string[]) => {
  const res = Bun.spawnSync(cmd, { stdin: "inherit", stdout: "pipe", stderr: "inherit" });
  if (res.exitCode !== 0) process.exit(res.exitCode || 1);
  return res.stdout.toString().trim();
};

const configDir = process.env.CONFIG_DIR || join(process.env.HOME!, ".config");
const repoUrl = process.env.REPO_URL || "https://github.com/albi005/.config.git";
const hwConfig = process.env.HARDWARE_CONFIG || "/etc/nixos/hardware-configuration.nix";
const rebuildCmd = (process.env.NIXOS_REBUILD || "sudo nixos-rebuild").split(" ");

if (!existsSync(hwConfig)) {
  console.error(`Error: ${hwConfig} not found.`);
  process.exit(1);
}

const editor = capture(["gum", "choose", "--header", "EDITOR=", "hx", "nvim --clean", "nano"]).split(" ");

let hostname = "";
while (true) {
  hostname = capture(["gum", "input", "--prompt", "HOSTNAME=", "--placeholder", "e.g. diamond", "--value", hostname]);
  if (/^[a-z]([a-z0-9-]*[a-z0-9])?$/.test(hostname)) break;
  console.error(`Invalid hostname '${hostname}' (use lowercase letters, digits, hyphens; start with a letter).`);
}

mkdirSync(dirname(configDir), { recursive: true });
const tmpConfig = mkdtempSync(join(dirname(configDir), ".config.init."));
process.on("exit", () => rmSync(tmpConfig, { recursive: true, force: true }));

run(["git", "clone", "--recurse-submodules", repoUrl, tmpConfig]);

if (existsSync(configDir)) {
  const stamp = new Date().toISOString().replace(/[:.]/g, "-").slice(0, 19);
  const backup = `${configDir}.bak.${stamp}`;
  console.log(`Backing up ${configDir} -> ${backup}`);
  renameSync(configDir, backup);
}
renameSync(tmpConfig, configDir);

const nixosDir = join(configDir, "nixos");
const hostDir = join(nixosDir, "hosts", hostname);
const hostCfg = join(hostDir, "configuration.nix");

mkdirSync(hostDir, { recursive: true });
copyFileSync(hwConfig, join(hostDir, "hardware-configuration.nix"));

if (!existsSync(hostCfg)) {
  const template = await Bun.file(join(nixosDir, "template.nix")).text();
  await Bun.write(hostCfg, template.replaceAll("HOSTNAME", hostname));
}

console.log(`Add \`${hostname} = mkHost "${hostname}";\` to nixosConfigurations in flake.nix, then review hosts/${hostname}/configuration.nix.`);
run([...editor, "flake.nix", hostCfg], nixosDir);

run(["git", "add", "flake.nix", hostDir], nixosDir);
run([...rebuildCmd, "switch", "--flake", `${nixosDir}#${hostname}`]);

console.log(`
Switch complete!

Next steps (comin GitOps):
  comin polls 'origin/main' every 60s and will fail until '${hostname}' is pushed to main.
  1. Commit and push hosts/${hostname}/ and flake.nix to main, OR
  2. Pause comin in the meantime with: comin suspend (resume later with: comin resume)
`);
