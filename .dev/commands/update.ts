import { $ } from "bun";
import { Effect } from "effect";
import { Argument, Command, Flag } from "effect/cli";
import { runInteractive } from "../lib/proc.ts";

type FlakeLock = {
  nodes: Record<string, { inputs?: Record<string, string | string[]>; locked?: { rev?: string; narHash?: string } }>;
};

const readInputRevisions = async (flakeLockFile: string): Promise<Record<string, string>> => {
  const lockData = (await Bun.file(flakeLockFile).json()) as FlakeLock;
  const rootInputs = lockData.nodes.root?.inputs ?? {};
  const revisions: Record<string, string> = {};
  for (const [inputName, nodeReference] of Object.entries(rootInputs)) {
    const nodeName = Array.isArray(nodeReference) ? nodeReference[0] : nodeReference;
    const locked = nodeName ? lockData.nodes[nodeName]?.locked : undefined;
    revisions[inputName] = (locked?.rev ?? locked?.narHash ?? "?").slice(0, 7);
  }
  return revisions;
};

const flakeInputsArgument = Argument.String("inputs").pipe(
  Argument.variadic(),
  Argument.withDescription("Flake inputs to update (default: all)"),
);

const skipPushFlag = Flag.Boolean("no-push").pipe(
  Flag.withDescription("Commit locally without pushing or triggering comin"),
  Flag.withoutNegation,
  Flag.withDefault(false),
);

const skipWatchFlag = Flag.Boolean("no-watch").pipe(
  Flag.withDescription("Skip opening comin watch after triggering fetch"),
  Flag.withoutNegation,
  Flag.withDefault(false),
);

const dryRunFlag = Flag.Boolean("dry-run").pipe(
  Flag.withDescription("Print planned steps without modifying files, committing, or pushing"),
  Flag.withDefault(false),
);

export const updateCommand = Command.make("update", {
  inputs: flakeInputsArgument,
  skipPush: skipPushFlag,
  skipWatch: skipWatchFlag,
  dryRun: dryRunFlag,
}).pipe(
  Command.withDescription("Update NixOS flake inputs, commit, push, fetch, and watch comin"),
  Command.withHandler(({ inputs, skipPush, skipWatch, dryRun }) =>
    Effect.promise(async () => {
      const configDirectory = process.env.XDG_CONFIG_HOME || `${process.env.HOME}/.config`;
      const nixosFlakeDirectory = `${configDirectory}/nixos`;
      const flakeLockFile = `${nixosFlakeDirectory}/flake.lock`;

      if (!(await Bun.file(flakeLockFile).exists())) {
        console.error(`Error: ${flakeLockFile} not found.`);
        process.exit(1);
      }

      const currentBranch = (await $`git -C ${configDirectory} branch --show-current`.text()).trim();
      if (currentBranch !== "main") {
        console.error(`Refusing to update: ${configDirectory} is on '${currentBranch || "detached HEAD"}', expected 'main'.`);
        process.exit(1);
      }

      const flakeLockStatus = (await $`git -C ${configDirectory} status --porcelain -- nixos/flake.lock`.text()).trim();
      if (flakeLockStatus) {
        console.error("Refusing to update: nixos/flake.lock already has uncommitted changes.");
        process.exit(1);
      }

      const commitMessage = inputs.length > 0 ? `Update ${inputs.join(" ")}` : "Update flake.lock";
      const updateCommandArgs = ["nix", "flake", "update", "--flake", nixosFlakeDirectory, ...inputs];

      if (dryRun) {
        console.log("Dry run — planned steps:");
        console.log(`  1. ${updateCommandArgs.join(" ")}`);
        console.log(`  2. git -C ${configDirectory} commit --only -m "${commitMessage}" -- nixos/flake.lock`);
        if (!skipPush) {
          console.log(`  3. git -C ${configDirectory} push origin main`);
          console.log("  4. comin fetch");
          if (!skipWatch) console.log("  5. comin watch");
        }
        return;
      }

      const revisionsBefore = await readInputRevisions(flakeLockFile);
      runInteractive(updateCommandArgs);

      const lockDiff = await $`git -C ${configDirectory} diff --quiet -- nixos/flake.lock`.nothrow();
      if (lockDiff.exitCode === 0) {
        console.log("Already up to date (nixos/flake.lock unchanged).");
        return;
      }

      const revisionsAfter = await readInputRevisions(flakeLockFile);
      const changedLines = Object.keys(revisionsAfter)
        .filter((inputName) => revisionsBefore[inputName] !== revisionsAfter[inputName])
        .map((inputName) => `  - ${inputName}: ${revisionsBefore[inputName] ?? "new"} -> ${revisionsAfter[inputName]}`);

      console.log(changedLines.length > 0 ? `\nUpdated inputs:\n${changedLines.join("\n")}\n` : "\nUpdated transitive inputs in nixos/flake.lock.\n");

      await $`git -C ${configDirectory} commit --only -m ${commitMessage} -- nixos/flake.lock`;
      if (skipPush) {
        console.log("Committed locally (--no-push).");
        return;
      }

      runInteractive(["git", "-C", configDirectory, "push", "origin", "main"]);
      runInteractive(["comin", "fetch"]);

      if (skipWatch) return;
      if (!process.stdin.isTTY || !process.stdout.isTTY) {
        console.log("Non-interactive terminal; skipping comin watch (check with: comin status).");
        return;
      }

      Bun.spawnSync(["comin", "watch"], { stdio: ["inherit", "inherit", "inherit"] });
    }),
  ),
);
