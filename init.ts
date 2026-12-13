#!/usr/bin/env nix-shell
/*
#!nix-shell -i bun -p bun git gum neovim helix nixd nano
*/
import { $ } from "bun";

const runInteractive = (command: string[], cwd?: string) => {
  if (Bun.spawnSync(command, { cwd, stdio: ["inherit", "inherit", "inherit"] }).exitCode) process.exit(1);
};

const editorCommand = (await $`gum choose --header "EDITOR=" "hx" "nvim --clean" "nano"`.text()).trim().split(" ");

let hostName = "";
while (!/^[a-z]([a-z0-9-]*[a-z0-9])?$/.test(hostName))
  hostName = (await $`gum input --prompt "HOSTNAME=" --placeholder "diamond" --value ${hostName}`.text()).trim();

const configDirectory = `${process.env.HOME}/.config`;
const nixosFlakeDirectory = `${configDirectory}/nixos`;
const hostConfigDirectory = `${nixosFlakeDirectory}/hosts/${hostName}`;
const hostConfigFile = `${hostConfigDirectory}/configuration.nix`;

await $`rm -rf ${configDirectory}`;
await $`git clone --recurse-submodules https://github.com/albi005/.config.git ${configDirectory}`;

await $`mkdir -p ${hostConfigDirectory}`;
await $`cp /etc/nixos/hardware-configuration.nix ${hostConfigDirectory}/`;
if (!(await Bun.file(hostConfigFile).exists())) {
  const templateContent = await Bun.file(`${nixosFlakeDirectory}/template.nix`).text();
  await Bun.write(hostConfigFile, templateContent.replaceAll("HOSTNAME", hostName));
}

runInteractive([...editorCommand, "flake.nix", hostConfigFile], nixosFlakeDirectory);
await $`git -C ${nixosFlakeDirectory} add .`;
runInteractive(["sudo", "nixos-rebuild", "switch", "--flake", `${nixosFlakeDirectory}#${hostName}`]);
console.log(`Done! Push hosts/${hostName}/ + flake.nix to main (or run: comin suspend).`);
