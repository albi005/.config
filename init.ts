#!/usr/bin/env nix-shell
/*
#!nix-shell -i bun
#!nix-shell -p bun git gum neovim helix nixd nano
*/

import { $ } from "bun";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, renameSync, rmSync } from "node:fs";
import { join } from "node:path";

const runInteractive = (command: string[], cwd?: string) => {
  const { exitCode } = Bun.spawnSync(command, { cwd, stdio: ["inherit", "inherit", "inherit"] });
  if (exitCode !== 0) process.exit(exitCode || 1);
};

const prompt = (command: string[]) => {
  const result = Bun.spawnSync(command, { stdin: "inherit", stdout: "pipe", stderr: "inherit" });
  if (result.exitCode !== 0) process.exit(result.exitCode || 1);
  return result.stdout.toString().trim();
};

const homeDirectory = process.env.HOME!;
const configDirectory = join(homeDirectory, ".config");
const hardwareConfigFile = "/etc/nixos/hardware-configuration.nix";
if (!existsSync(hardwareConfigFile)) throw new Error(`${hardwareConfigFile} not found`);

const editorCommand = prompt(["gum", "choose", "--header", "EDITOR=", "hx", "nvim --clean", "nano"]).split(" ");

let hostName = "";
while (!/^[a-z]([a-z0-9-]*[a-z0-9])?$/.test(hostName)) {
  if (hostName) console.error(`Invalid hostname: '${hostName}'`);
  hostName = prompt(["gum", "input", "--prompt", "HOSTNAME=", "--placeholder", "diamond", "--value", hostName]);
}

const stagingDirectory = mkdtempSync(join(homeDirectory, ".config.init."));
process.on("exit", () => rmSync(stagingDirectory, { recursive: true, force: true }));

await $`git clone --recurse-submodules https://github.com/albi005/.config.git ${stagingDirectory}`;
if (existsSync(configDirectory)) renameSync(configDirectory, `${configDirectory}.bak.${Date.now()}`);
renameSync(stagingDirectory, configDirectory);

const nixosFlakeDirectory = join(configDirectory, "nixos");
const hostConfigDirectory = join(nixosFlakeDirectory, "hosts", hostName);
const hostConfigFile = join(hostConfigDirectory, "configuration.nix");

mkdirSync(hostConfigDirectory, { recursive: true });
copyFileSync(hardwareConfigFile, join(hostConfigDirectory, "hardware-configuration.nix"));
if (!existsSync(hostConfigFile)) {
  const templateContent = await Bun.file(join(nixosFlakeDirectory, "template.nix")).text();
  await Bun.write(hostConfigFile, templateContent.replaceAll("HOSTNAME", hostName));
}

runInteractive([...editorCommand, "flake.nix", hostConfigFile], nixosFlakeDirectory);

await $`git -C ${nixosFlakeDirectory} add flake.nix ${hostConfigDirectory}`;
runInteractive(["sudo", "nixos-rebuild", "switch", "--flake", `${nixosFlakeDirectory}#${hostName}`]);

console.log(`Done! Push hosts/${hostName}/ + flake.nix to main (or pause comin with: comin suspend).`);
