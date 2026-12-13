#!/usr/bin/env nix-shell
/*
#!nix-shell -i "bun --install=fallback" -p bun git neovim helix nixd nano
*/
import { $ } from "bun";
import { BunRuntime, BunServices } from "@effect/platform-bun";
import { Effect } from "effect";
import { Command, Flag, Prompt } from "effect/cli";

const editorChoices = ["hx", "nvim --clean", "nano"] as const;
const hostNamePattern = /^[a-z]([a-z0-9-]*[a-z0-9])?$/;
const hostNameError = "Use lowercase letters, digits, and hyphens (start with a letter)";

const editorFlag = Flag.Literals("editor", editorChoices).pipe(
  Flag.withDescription("Editor to open flake.nix and configuration.nix"),
  Flag.withFallbackPrompt(
    Prompt.Select({
      message: "Editor",
      choices: editorChoices.map((value) => ({ title: value, value })),
    }),
  ),
);

const hostNameFlag = Flag.String("hostname").pipe(
  Flag.withDescription("NixOS host name (default: nixos)"),
  Flag.filter((value) => hostNamePattern.test(value), () => hostNameError),
  Flag.withFallbackPrompt(
    Prompt.String({
      message: "Hostname (default: nixos)",
      validate: (value) => {
        const resolved = value || "nixos";
        return hostNamePattern.test(resolved) ? Effect.succeed(resolved) : Effect.fail(hostNameError);
      },
    }),
  ),
  Flag.withDefault("nixos"),
);

const skipEditorFlag = Flag.Boolean("no-edit").pipe(
  Flag.withDescription("Skip opening editor before rebuild"),
  Flag.withDefault(false),
);

const skipRebuildFlag = Flag.Boolean("no-rebuild").pipe(
  Flag.withDescription("Skip running nixos-rebuild switch"),
  Flag.withDefault(false),
);

const runInteractive = (command: string[], cwd?: string) => {
  if (Bun.spawnSync(command, { cwd, stdio: ["inherit", "inherit", "inherit"] }).exitCode) process.exit(1);
};

const initCommand = Command.make("init", {
  editor: editorFlag,
  hostName: hostNameFlag,
  skipEditor: skipEditorFlag,
  skipRebuild: skipRebuildFlag,
}).pipe(
  Command.withDescription("Initialize a NixOS host from albi005/.config"),
  Command.withHandler(({ editor, hostName, skipEditor, skipRebuild }) =>
    Effect.promise(async () => {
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

      if (!skipEditor) runInteractive([...editor.split(" "), "flake.nix", hostConfigFile], nixosFlakeDirectory);
      await $`git -C ${nixosFlakeDirectory} add .`;
      if (!skipRebuild) runInteractive(["sudo", "nixos-rebuild", "switch", "--flake", `${nixosFlakeDirectory}#${hostName}`]);
      console.log(`Done! Push hosts/${hostName}/ + flake.nix to main (or run: comin suspend).`);
    }),
  ),
);

Command.run(initCommand, { version: "1.0.0" }).pipe(
  Effect.provide(BunServices.layer),
  BunRuntime.runMain,
);
