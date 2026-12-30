import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import { execFile } from "child_process";
import * as vscode from "vscode";
import {
  LanguageClient,
  LanguageClientOptions,
  ServerOptions,
  State,
  Trace,
} from "vscode-languageclient/node";
import {
  auditCapabilities,
  expandPathValue,
  folderForPath,
  joinFeatures,
  SettingsCache,
} from "./clientLogic";

type VaTaskKind = "build" | "check" | "test" | "bench" | "run";

interface VaTaskDefinition extends vscode.TaskDefinition {
  type: "va";
  task: VaTaskKind;
  file?: string;
  args?: string[];
}

let client: LanguageClient | undefined;
let output: vscode.OutputChannel;
let statusBar: vscode.StatusBarItem;
let serverBinary: string | undefined;
/** Capabilities the running server failed to advertise, if it looks stale. */
let staleMissingCapabilities: string[] | undefined;
let starting: Promise<void> | undefined;
/** Set by deactivate, so a start still in flight stays quiet. */
let deactivated = false;
/**
 * The watched-file watchers, created once and reused across server
 * restarts. The language client hooks its listeners onto these and
 * disposes the listeners when it stops, but it never disposes the
 * watcher objects it was handed, so creating fresh ones per start
 * leaked three watchers (and their OS registrations) per restart.
 */
let fileWatchers: vscode.FileSystemWatcher[] | undefined;

function watchedFiles(): vscode.FileSystemWatcher[] {
  fileWatchers ??= [
    vscode.workspace.createFileSystemWatcher("**/*.va"),
    vscode.workspace.createFileSystemWatcher("**/va.toml"),
    vscode.workspace.createFileSystemWatcher("**/va.lock"),
  ];
  return fileWatchers;
}

/**
 * The va settings the per-request paths consult, read once per
 * document and cached (see SettingsCache in clientLogic.ts).
 * Semantic token and inlay hint middleware run on every edit and
 * scroll, and code lens filtering used to re-read the configuration
 * once per lens. The cache is cleared whenever va configuration or
 * the workspace folders change, so toggles still apply immediately
 * with no restart, exactly as the settings descriptions promise.
 */
interface VaFeatureSettings {
  semanticHighlighting: boolean;
  inlayHints: boolean;
  inlayParameterNames: boolean;
  codeLens: boolean;
  codeLensRun: boolean;
  codeLensTest: boolean;
  codeLensReferences: boolean;
  formatOnSave: boolean;
  checkOnSave: boolean;
}

const featureSettingsCache = new SettingsCache<VaFeatureSettings>();

function featureSettings(
  document: vscode.TextDocument,
): VaFeatureSettings {
  return featureSettingsCache.get(
    document.uri.toString(),
    document.languageId,
    () => {
      const settings = vscode.workspace.getConfiguration(
        "va",
        document.uri,
      );
      return {
        semanticHighlighting: settings.get<boolean>(
          "semanticHighlighting.enabled",
          true,
        ),
        inlayHints: settings.get<boolean>("inlayHints.enabled", true),
        inlayParameterNames: settings.get<boolean>(
          "inlayHints.parameterNames",
          true,
        ),
        codeLens: settings.get<boolean>("codeLens.enabled", true),
        codeLensRun: settings.get<boolean>("codeLens.run", true),
        codeLensTest: settings.get<boolean>("codeLens.test", true),
        codeLensReferences: settings.get<boolean>(
          "codeLens.references",
          true,
        ),
        formatOnSave: settings.get<boolean>("format.onSave", false),
        checkOnSave: settings.get<boolean>("check.onSave", false),
      };
    },
  );
}

function config(
  folder?: vscode.WorkspaceFolder,
): vscode.WorkspaceConfiguration {
  return vscode.workspace.getConfiguration("va", folder?.uri);
}

/**
 * Expand a configured path for one workspace folder. In a multi-root
 * window ${workspaceFolder} means the folder the file or task belongs
 * to, not whichever folder happens to be first.
 */
function expandPath(raw: string, folder?: vscode.WorkspaceFolder): string {
  const folderPath =
    folder?.uri.fsPath ?? vscode.workspace.workspaceFolders?.[0]?.uri.fsPath;
  return expandPathValue(raw, folderPath, os.homedir());
}

/** Names of the workspace folders, for status and output lines. */
function folderNames(): string {
  return (vscode.workspace.workspaceFolders ?? [])
    .map((folder) => folder.name)
    .join(", ");
}

/** Status detail suffix naming the roots one server serves. */
function rootsDetail(): string {
  const folders = vscode.workspace.workspaceFolders ?? [];
  if (folders.length <= 1) {
    return "";
  }
  return `\nWorkspace folders: ${folderNames()} (one server for the window).`;
}

function isExecutableFile(candidate: string): boolean {
  try {
    const stat = fs.statSync(candidate);
    if (!stat.isFile()) {
      return false;
    }
    if (process.platform !== "win32") {
      fs.accessSync(candidate, fs.constants.X_OK);
    }
    return true;
  } catch {
    return false;
  }
}

function findOnPath(name: string): string | undefined {
  const pathEnv = process.env.PATH ?? "";
  const extensions =
    process.platform === "win32"
      ? (process.env.PATHEXT ?? ".EXE;.CMD;.BAT").split(";")
      : [""];
  for (const dir of pathEnv.split(path.delimiter)) {
    if (!dir) {
      continue;
    }
    for (const ext of extensions) {
      const candidate = path.join(dir, name + ext.toLowerCase());
      if (isExecutableFile(candidate)) {
        return candidate;
      }
      const candidateUpper = path.join(dir, name + ext.toUpperCase());
      if (candidateUpper !== candidate && isExecutableFile(candidateUpper)) {
        return candidateUpper;
      }
    }
  }
  return undefined;
}

interface DiscoveryResult {
  binary?: string;
  /** How the binary was found, for the output channel and status tooltip. */
  source?: string;
  problem?: string;
  problemKind?: "not-found" | "invalid-setting";
  /** Locations checked, logged to the output channel when nothing is found. */
  searched?: string[];
}

/**
 * Build output names to look for under _build/default/src. Dune names the
 * VA compiler main.exe on every platform; the other names cover a binary
 * copied or renamed by hand.
 */
const BUILD_BINARY_NAMES =
  process.platform === "win32"
    ? ["main.exe", "va.exe"]
    : ["main.exe", "va.exe", "main", "va"];

/** Names for a va binary sitting directly in a workspace folder or ancestor. */
const ROOT_BINARY_NAMES =
  process.platform === "win32" ? ["va.exe"] : ["va.exe", "va"];

/** The folder itself, then each parent up to the filesystem root. */
function selfAndAncestors(folderPath: string): string[] {
  const dirs: string[] = [];
  let current = path.resolve(folderPath);
  for (;;) {
    dirs.push(current);
    const parent = path.dirname(current);
    if (parent === current) {
      return dirs;
    }
    current = parent;
  }
}

/**
 * Server discovery order:
 * 1. The explicit va.server.path setting. If it is set but does not point
 *    at an executable file, that is an error: we do not silently fall back,
 *    because the user asked for that binary on purpose.
 * 2. A build at _build/default/src/main.exe (or the va.exe/main/va name
 *    variants) in a workspace folder or any ancestor of one, nearest
 *    first, then a va binary directly in one of those folders. The
 *    ancestor search matters when the user opens a subfolder of the VA
 *    repository, such as editors/vscode or stdlib/fmt, instead of the
 *    repository root: the build output lives at the root, above the
 *    opened folder.
 * 3. A `va` binary on PATH.
 *
 * The extension package does not bundle a server binary, so discovery
 * failing, or finding a stale binary, leaves only TextMate highlighting
 * and snippets. Callers must surface that, never degrade silently.
 */
function discoverServer(folder?: vscode.WorkspaceFolder): DiscoveryResult {
  const configured = expandPath(
    config(folder).get<string>("server.path", ""),
    folder,
  );
  if (configured) {
    if (isExecutableFile(configured)) {
      return { binary: configured, source: "va.server.path setting" };
    }
    return {
      problemKind: "invalid-setting",
      problem:
        `va.server.path is set to "${configured}", but that is not an ` +
        `executable file. Fix the setting or clear it to auto-discover the va binary.`,
    };
  }

  const searched: string[] = [];
  const seenDirs = new Set<string>();
  const foldersToSearch = folder
    ? [folder]
    : (vscode.workspace.workspaceFolders ?? []);
  for (const folder of foldersToSearch) {
    for (const dir of selfAndAncestors(folder.uri.fsPath)) {
      if (seenDirs.has(dir)) {
        continue;
      }
      seenDirs.add(dir);
      const isWorkspaceFolder = dir === path.resolve(folder.uri.fsPath);
      for (const name of BUILD_BINARY_NAMES) {
        const candidate = path.join(dir, "_build", "default", "src", name);
        if (name === "main.exe") {
          searched.push(candidate);
        }
        if (isExecutableFile(candidate)) {
          return {
            binary: candidate,
            source: isWorkspaceFolder
              ? "workspace build"
              : `build in an ancestor of workspace folder ${folder.uri.fsPath}`,
          };
        }
      }
      for (const name of ROOT_BINARY_NAMES) {
        const candidate = path.join(dir, name);
        if (isExecutableFile(candidate)) {
          return {
            binary: candidate,
            source: isWorkspaceFolder
              ? "va binary in the workspace folder"
              : `va binary in an ancestor of workspace folder ${folder.uri.fsPath}`,
          };
        }
      }
    }
  }

  const onPath = findOnPath("va");
  if (onPath) {
    return { binary: onPath, source: "va on PATH" };
  }
  searched.push("va on PATH");

  return {
    problemKind: "not-found",
    searched,
    problem:
      "Could not find the va binary, so the language server is not " +
      "running: go to definition (ctrl-click), hover, completion, and " +
      "semantic highlighting are unavailable, and only basic syntax " +
      "highlighting and snippets work. Build the VA repository with " +
      "\"dune build\" so _build/default/src/main.exe exists at its root, " +
      "set va.server.path to a va binary, or install va on your PATH, " +
      "then run \"VA: Restart Language Server\".",
  };
}

type ServerStatus =
  | "starting"
  | "running"
  | "stale"
  | "not-found"
  | "stopped"
  | "error";

/**
 * The status bar must say plainly which state the server is in and which
 * binary is in use. Without that, a missing or stale server looks exactly
 * like a working one until ctrl-click and semantic highlighting quietly
 * do nothing.
 */
const STATUS_LABELS: Record<ServerStatus, string> = {
  starting: "$(sync~spin) VA",
  running: "$(check) VA",
  stale: "$(warning) VA stale",
  "not-found": "$(circle-slash) VA not found",
  stopped: "$(circle-slash) VA",
  error: "$(error) VA",
};

const STATUS_DESCRIPTIONS: Record<ServerStatus, string> = {
  starting: "starting",
  running: "running",
  stale: "running but too old (missing advertised capabilities)",
  "not-found": "not found, language features unavailable",
  stopped: "stopped",
  error: "failed to start",
};

function setStatus(state: ServerStatus, detail?: string): void {
  statusBar.text = STATUS_LABELS[state];
  const lines = [`VA language server: ${STATUS_DESCRIPTIONS[state]}.`];
  if (detail) {
    lines.push(detail);
  }
  lines.push("Click to show output.");
  statusBar.tooltip = lines.join("\n");
  statusBar.show();
}

async function reportMissingServer(
  problem: string,
  kind: DiscoveryResult["problemKind"] = "not-found",
  searched?: string[],
): Promise<void> {
  output.appendLine(problem);
  if (searched && searched.length > 0) {
    output.appendLine("Server discovery searched:");
    for (const location of searched) {
      output.appendLine(`  ${location}`);
    }
  }
  setStatus(kind === "invalid-setting" ? "error" : "not-found", problem);
  if (deactivated) {
    return;
  }
  const choice = await vscode.window.showErrorMessage(
    `VA: ${problem}`,
    "Open Settings",
    "Show Output",
  );
  if (choice === "Open Settings") {
    await vscode.commands.executeCommand(
      "workbench.action.openSettings",
      "va.server.path",
    );
  } else if (choice === "Show Output") {
    output.show(true);
  }
}

/**
 * Check the running server's advertised capabilities against what a
 * current va server provides (auditCapabilities in clientLogic.ts).
 * A stale binary starts fine and answers initialize, but the gated
 * features silently do nothing, so say so out loud, naming only the
 * features actually missing: a server missing only inlay hints still
 * does ctrl-click, hover, completion, and semantic highlighting, and
 * the warning says that too.
 */
async function checkServerCapabilities(binary: string): Promise<void> {
  const audit = auditCapabilities(client?.initializeResult?.capabilities);
  output.appendLine(`Server capabilities (${binary}): ${audit.summary}.`);
  if (audit.missing.length === 0) {
    staleMissingCapabilities = undefined;
    setStatus("running", `Binary: ${binary}${rootsDetail()}`);
    return;
  }

  const missing = audit.missing.map((entry) => entry.id);
  staleMissingCapabilities = [...missing];
  const affected = audit.missing.map((entry) => entry.feature);
  const coreMissing = audit.missing.some((entry) => entry.core);
  const message =
    `The VA language server at ${binary} is older than this ` +
    `extension: it did not advertise ${missing.join(", ")}, so ` +
    `${joinFeatures(affected)} will not work. ` +
    (coreMissing
      ? `Highlighting falls back to basic syntax colors where ` +
        `semantic highlighting is missing. `
      : audit.working.length > 0
        ? `Everything else (${joinFeatures(audit.working)}) still works. `
        : ``) +
    `Pull the latest VA and run "dune build" in the VA repository. ` +
    `If ${binary} is a copy outside the repository (for example ` +
    `~/.local/bin/va), dune build alone does not update it: replace ` +
    `or symlink it to the fresh _build/default/src/main.exe, or set ` +
    `va.server.path to that file. Then run ` +
    `"VA: Restart Language Server".`;
  output.appendLine(message);
  setStatus(
    "stale",
    `Binary: ${binary}\nMissing capabilities: ${missing.join(", ")}.` +
      `\nRebuild VA with "dune build", then run "VA: Restart Language Server".` +
      rootsDetail(),
  );
  const choice = await vscode.window.showWarningMessage(
    `VA: ${message}`,
    "Show Output",
    "Open Settings",
  );
  if (choice === "Show Output") {
    output.show(true);
  } else if (choice === "Open Settings") {
    await vscode.commands.executeCommand(
      "workbench.action.openSettings",
      "va.server.path",
    );
  }
}

function traceFromSetting(): Trace {
  switch (config().get<string>("trace.server", "off")) {
    case "messages":
      return Trace.Messages;
    case "verbose":
      return Trace.Verbose;
    default:
      return Trace.Off;
  }
}

async function startServer(): Promise<void> {
  if (starting) {
    return starting;
  }
  starting = (async () => {
    // One server process serves the whole window, including every
    // folder of a multi-root workspace: the client sends all roots
    // at initialize and folder changes after that, and the server
    // resolves standard library sources per root. The binary comes
    // from the first folder's settings and discovery; tasks resolve
    // their own folder's binary, so a folder pinned to a different
    // va still builds and tests with it. A per-folder server process
    // is not supported, and the output channel says so when the
    // folders disagree instead of silently picking one.
    const folders = vscode.workspace.workspaceFolders ?? [];
    const { binary, source, problem, problemKind, searched } =
      discoverServer(folders[0]);
    if (!binary) {
      serverBinary = undefined;
      staleMissingCapabilities = undefined;
      await reportMissingServer(
        problem ?? "Could not find the va binary.",
        problemKind,
        searched,
      );
      return;
    }
    serverBinary = binary;
    staleMissingCapabilities = undefined;
    const args = config(folders[0]).get<string[]>("server.args", ["lsp"]);
    output.appendLine(
      `Server discovery: using ${binary} (${source ?? "discovered"}).`,
    );
    if (folders.length > 1) {
      output.appendLine(
        `Multi-root window: one server serves all ${folders.length} ` +
          `folders (${folderNames()}).`,
      );
      for (const folder of folders.slice(1)) {
        const other = discoverServer(folder);
        if (other.binary && other.binary !== binary) {
          output.appendLine(
            `Folder ${folder.name} resolves a different va binary ` +
              `(${other.binary}); its tasks use that binary, but the ` +
              `language server for the window stays ${binary}.`,
          );
        } else if (!other.binary) {
          output.appendLine(
            `Folder ${folder.name} has no va binary of its own; the ` +
              `window server (${binary}) still serves its files.`,
          );
        }
      }
    }
    output.appendLine(`Starting VA language server: ${binary} ${args.join(" ")}`);

    const serverOptions: ServerOptions = {
      run: { command: binary, args },
      debug: { command: binary, args },
    };

    const clientOptions: LanguageClientOptions = {
      documentSelector: [
        { scheme: "file", language: "va" },
        // Manifest intellisense, scoped to va.toml only: other
        // TOML files belong to whatever TOML extension the user
        // has, and this server never sees them.
        { scheme: "file", language: "toml", pattern: "**/va.toml" },
      ],
      outputChannel: output,
      traceOutputChannel: output,
      initializationOptions: {
        semanticHighlighting: config().get<boolean>(
          "semanticHighlighting.enabled",
          true,
        ),
      },
      synchronize: {
        // The server handles workspace/didChangeWatchedFiles:
        // external edits to a dependency republish its open
        // importers, and a manifest or lockfile change republishes
        // everything, since resolution itself may have moved.
        // Reused across restarts; see watchedFiles. File events
        // are already debounced by the language client before
        // they are sent to the server.
        fileEvents: watchedFiles(),
      },
      middleware: {
        // The semantic highlighting toggle is enforced here, in the
        // client, so it takes effect immediately without a restart.
        // When disabled we return no tokens and TextMate highlighting
        // remains. When enabled we pass through to the server, which
        // advertises semantic tokens (full, delta, and range).
        provideDocumentSemanticTokens: (document, token, next) => {
          if (
            document.languageId !== "va" ||
            !featureSettings(document).semanticHighlighting
          ) {
            return null;
          }
          return next(document, token);
        },
        // Range tokens bypass the full-document middleware above,
        // so the same toggle has to gate them here or turning
        // semantic highlighting off would leave the visible range
        // colored.
        provideDocumentRangeSemanticTokens: (document, range, token, next) => {
          if (
            document.languageId !== "va" ||
            !featureSettings(document).semanticHighlighting
          ) {
            return null;
          }
          return next(document, range, token);
        },
        // Code lenses come from our own provider (registered in
        // activate), which applies the va.codeLens settings and can
        // refresh live when they change. The language client's own
        // provider would duplicate every lens, so it returns none.
        provideCodeLenses: () => [],
        // Same pattern for inlay hints: the settings for this
        // document come from the cache cleared on any va
        // configuration change, so toggling them takes effect
        // without a restart. When va.inlayHints.enabled is off we
        // return no hints and never ask the server. The server
        // answers textDocument/inlayHint with type hints (kind 1)
        // for declarations that do not write a type and parameter
        // name hints (kind 2) before call arguments;
        // va.inlayHints.parameterNames filters the second kind out
        // here. VS Code's own editor.inlayHints.enabled setting
        // still applies on top.
        provideInlayHints: async (document, viewPort, token, next) => {
          if (document.languageId !== "va") {
            return [];
          }
          const settings = featureSettings(document);
          if (!settings.inlayHints) {
            return [];
          }
          const hints = await next(document, viewPort, token);
          if (!hints || settings.inlayParameterNames) {
            return hints;
          }
          return hints.filter(
            (hint) => hint.kind !== vscode.InlayHintKind.Parameter,
          );
        },
      },
    };

    client = new LanguageClient(
      "va",
      "VA Language Server",
      serverOptions,
      clientOptions,
    );
    client.onDidChangeState((event) => {
      if (event.newState === State.Starting) {
        setStatus("starting", `Binary: ${binary}`);
      } else if (event.newState === State.Running) {
        // Keep the stale warning if the capability check already ran:
        // an internal restart of the same old binary must not flip the
        // status bar back to a plain "running".
        if (staleMissingCapabilities) {
          setStatus(
            "stale",
            `Binary: ${binary}\nMissing capabilities: ` +
              `${staleMissingCapabilities.join(", ")}.`,
          );
        } else {
          setStatus("running", `Binary: ${binary}${rootsDetail()}`);
        }
        output.appendLine(`VA language server is running (${binary}).`);
      } else if (event.newState === State.Stopped) {
        setStatus("stopped", `Binary: ${binary}`);
      }
    });

    setStatus("starting", `Binary: ${binary}`);
    try {
      await client.start();
      await client.setTrace(traceFromSetting());
      // Activation no longer waits for the server, so lenses asked
      // for before it was ready came back empty; ask again now.
      codeLensChanged.fire();
      // Not awaited: the stale-server warning waits for the user, and
      // activation should not block on dismissing it. The status bar
      // and output lines are set before the warning is shown.
      void checkServerCapabilities(binary);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      output.appendLine(
        `VA language server failed to start (${binary}): ${message}`,
      );
      if (deactivated) {
        return;
      }
      setStatus("error", `Binary: ${binary}\n${message}`);
      const choice = await vscode.window.showErrorMessage(
        `VA language server failed to start: ${message}`,
        "Show Output",
        "Open Settings",
      );
      if (choice === "Show Output") {
        output.show(true);
      } else if (choice === "Open Settings") {
        await vscode.commands.executeCommand(
          "workbench.action.openSettings",
          "va.server.path",
        );
      }
    }
  })();
  try {
    await starting;
  } finally {
    starting = undefined;
  }
}

async function stopServer(): Promise<void> {
  if (client) {
    const current = client;
    client = undefined;
    try {
      await current.stop();
    } catch (error) {
      output.appendLine(
        `Error while stopping the VA language server: ${String(error)}`,
      );
    }
  }
  setStatus("stopped");
}

async function restartServer(): Promise<void> {
  output.appendLine(
    "Restarting VA language server (re-running server discovery).",
  );
  if (starting) {
    // Let an in-flight start finish first, so stop does not race it.
    await starting.catch(() => undefined);
  }
  await stopServer();
  // startServer re-runs discovery from scratch, so a binary built or a
  // va.server.path change made since the last start is picked up here.
  await startServer();
}

function workspaceFolderFor(uri?: vscode.Uri): vscode.WorkspaceFolder | undefined {
  const folders = vscode.workspace.workspaceFolders ?? [];
  if (uri && uri.scheme === "file") {
    const match = folderForPath(
      folders.map((folder) => folder.uri.fsPath),
      uri.fsPath,
    );
    const folder = folders.find(
      (candidate) => path.resolve(candidate.uri.fsPath) === match,
    );
    if (folder) {
      return folder;
    }
  }
  return folders[0];
}

function activeVaFile(): vscode.Uri | undefined {
  const editor = vscode.window.activeTextEditor;
  if (editor && editor.document.languageId === "va" && editor.document.uri.scheme === "file") {
    return editor.document.uri;
  }
  return undefined;
}

/**
 * The compiler is the one place that knows how a package resolves:
 * declared entry/bin in va.toml, the convention entry beside it,
 * library-only packages, and which nested package a file belongs to.
 * The extension asks `va package --json [path]` instead of mirroring
 * that logic, so the editor and the CLI cannot drift apart.
 */
export interface VaPackageInfo {
  root?: string | null;
  manifest?: string | null;
  name?: string | null;
  entry?: string | null;
  bin?: string | null;
  library_only?: boolean;
  diagnostics?: unknown;
  nested?: unknown;
}

export function parseVaPackageInfo(stdout: string): VaPackageInfo | undefined {
  try {
    const parsed: unknown = JSON.parse(stdout.trim());
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as VaPackageInfo;
    }
  } catch {
    return undefined;
  }
  return undefined;
}

function packageDiagnostics(info: VaPackageInfo): string[] {
  const raw = info.diagnostics;
  if (typeof raw === "string") {
    return raw ? [raw] : [];
  }
  if (!Array.isArray(raw)) {
    return [];
  }
  return raw.flatMap((entry) => {
    if (typeof entry === "string") {
      return [entry];
    }
    if (entry && typeof entry === "object") {
      const record = entry as Record<string, unknown>;
      const text = record.message ?? record.text ?? record.diagnostic;
      if (typeof text === "string") {
        return [text];
      }
    }
    return [];
  });
}

function packageFile(info: VaPackageInfo, value?: string | null): string | undefined {
  if (!value) {
    return undefined;
  }
  if (path.isAbsolute(value)) {
    return value;
  }
  return info.root ? path.join(info.root, value) : value;
}

/** Which resolved file a task kind operates on, per the package model. */
export function selectVaPackageFile(
  kind: VaTaskKind,
  info: VaPackageInfo,
): string | undefined {
  const entry = packageFile(info, info.entry);
  const bin = packageFile(info, info.bin);
  if (kind === "build" || kind === "run") {
    return bin ?? (info.library_only ? undefined : entry);
  }
  return entry ?? bin;
}

function isNestedPackage(info: VaPackageInfo): boolean {
  const nested = info.nested;
  return (
    nested === true ||
    (Array.isArray(nested) && nested.length > 0) ||
    (typeof nested === "string" && nested.length > 0)
  );
}

async function queryPackage(
  folder: vscode.WorkspaceFolder | undefined,
  targetPath: string | undefined,
  // A discovery the caller already ran for this folder. Discovery
  // stats every ancestor folder and the PATH synchronously, so a
  // flow that needs the binary more than once (the task picker ran
  // it once for the package query and again per task) passes its
  // one result along instead of rescanning.
  known?: DiscoveryResult,
): Promise<{
  info?: VaPackageInfo;
  missingBinary?: boolean;
  discovery: DiscoveryResult;
}> {
  const discovery = known ?? discoverServer(folder);
  const { binary, problem, problemKind, searched } = discovery;
  if (!binary) {
    void reportMissingServer(
      problem ?? "Could not find the va binary.",
      problemKind,
      searched,
    );
    return { missingBinary: true, discovery };
  }
  serverBinary = binary;
  const args = ["package", "--json", ...(targetPath ? [targetPath] : [])];
  const result = await new Promise<{ stdout: string; stderr: string }>(
    (resolve) => {
      execFile(
        binary,
        args,
        { timeout: 15000, cwd: folder?.uri.fsPath },
        (_error, stdout, stderr) => {
          // A package with diagnostics may exit nonzero while still
          // printing the JSON answer; the JSON is what we consume.
          resolve({ stdout: stdout ?? "", stderr: stderr ?? "" });
        },
      );
    },
  );
  const info = parseVaPackageInfo(result.stdout);
  if (!info) {
    const noPackage = result.stderr.includes("no va.toml");
    output.appendLine(
      noPackage
        ? `Package query: no va.toml for ${targetPath ?? "the workspace"}; ` +
            `treating it as a loose file.`
        : `$ va package --json${targetPath ? ` ${targetPath}` : ""} did not ` +
            `return package JSON (the binary at ${binary} may predate the ` +
            `query); falling back to a plain va task invocation.` +
            (result.stderr.trim() ? `\n${result.stderr.trim()}` : ""),
    );
    return { discovery };
  }
  const diagnostics = packageDiagnostics(info);
  output.appendLine(
    `Package query: ${info.name ?? "(unnamed)"} at ${info.root ?? "(no root)"}` +
      ` entry=${info.entry ?? "none"} bin=${info.bin ?? "none"}` +
      `${info.library_only ? " library-only" : ""}` +
      `${isNestedPackage(info) ? " (nested package)" : ""}.`,
  );
  for (const diagnostic of diagnostics) {
    output.appendLine(`  ${diagnostic}`);
  }
  return { info, discovery };
}

function makeTask(
  kind: VaTaskKind,
  file: string | undefined,
  extraArgs: string[],
  folder: vscode.WorkspaceFolder | undefined,
  label?: string,
  cwdOverride?: string,
  known?: DiscoveryResult,
): vscode.Task | undefined {
  const { binary, problem, problemKind, searched } =
    known ?? discoverServer(folder);
  if (!binary) {
    void reportMissingServer(
      problem ?? "Could not find the va binary.",
      problemKind,
      searched,
    );
    return undefined;
  }
  serverBinary = binary;
  const args = [kind, ...(file ? [file] : []), ...extraArgs];
  const cwd =
    cwdOverride ?? folder?.uri.fsPath ?? (file ? path.dirname(file) : os.homedir());
  const execution = new vscode.ShellExecution(binary, args, { cwd });
  const definition: VaTaskDefinition = {
    type: "va",
    task: kind,
    ...(file ? { file } : {}),
    ...(extraArgs.length > 0 ? { args: extraArgs } : {}),
  };
  const task = new vscode.Task(
    definition,
    folder ?? vscode.TaskScope.Workspace,
    label ?? `va ${kind}`,
    "va",
    execution,
    ["$va"],
  );
  task.presentationOptions = {
    reveal: vscode.TaskRevealKind.Always,
    panel: vscode.TaskPanelKind.Dedicated,
    clear: true,
  };
  if (kind === "build" || kind === "check") {
    task.group = vscode.TaskGroup.Build;
  } else if (kind === "test" || kind === "bench") {
    task.group = vscode.TaskGroup.Test;
  }
  task.detail = `${binary} ${args.join(" ")}`;
  return task;
}

/**
 * Build a task for a package, asking the compiler which file the
 * package resolves to. [targetPath] is a file inside the package (the
 * query finds its nearest, possibly nested, package) or the package
 * directory itself. When the query cannot answer (an older binary),
 * fall back to [fallbackFile], or to omitting the file so the CLI
 * applies its own defaults.
 */
async function makePackageTask(
  kind: VaTaskKind,
  folder: vscode.WorkspaceFolder | undefined,
  targetPath: string | undefined,
  extraArgs: string[],
  label?: string,
  fallbackFile?: string,
): Promise<vscode.Task | undefined> {
  const { info, missingBinary, discovery } = await queryPackage(
    folder,
    targetPath,
  );
  if (missingBinary) {
    return undefined;
  }
  if (!info || (!info.root && !info.entry && !info.bin)) {
    return makeTask(
      kind,
      fallbackFile,
      extraArgs,
      folder,
      label,
      undefined,
      discovery,
    );
  }
  const file = selectVaPackageFile(kind, info);
  if (!file) {
    const diagnostics = packageDiagnostics(info);
    const message = info.library_only
      ? `${info.name ?? "This package"} at ${info.root ?? targetPath} is ` +
        `library-only (no bin), so there is nothing to ${kind}. ` +
        `Use check or test, or set bin in va.toml.`
      : `The package at ${info.root ?? targetPath} has no ` +
        `${kind === "build" || kind === "run" ? "bin" : "entry"} file ` +
        `for va ${kind}.` +
        (diagnostics.length > 0 ? ` ${diagnostics.join(" ")}` : "");
    output.appendLine(message);
    void vscode.window.showErrorMessage(`VA: ${message}`, "Show Output").then(
      (choice) => {
        if (choice === "Show Output") {
          output.show(true);
        }
      },
    );
    return undefined;
  }
  return makeTask(
    kind,
    file,
    extraArgs,
    folder,
    label,
    info.root ?? undefined,
    discovery,
  );
}

async function runVaTask(
  kind: VaTaskKind,
  uri?: vscode.Uri,
  extraArgs: string[] = [],
  label?: string,
): Promise<void> {
  if (uri && uri.scheme === "file") {
    // The user pointed at a specific file (explorer, editor title, or
    // a code lens): run exactly that file.
    const folder = workspaceFolderFor(uri);
    const task = makeTask(kind, uri.fsPath, extraArgs, folder, label);
    if (task) {
      await vscode.tasks.executeTask(task);
    }
    return;
  }
  // A package command: ask the compiler which package the active file
  // (or the workspace folder) belongs to and which entry/bin file the
  // task should use. No entry logic is mirrored here.
  const active = activeVaFile();
  const folder = workspaceFolderFor(active);
  const targetPath = active?.fsPath ?? folder?.uri.fsPath;
  const task = await makePackageTask(
    kind,
    folder,
    targetPath,
    extraArgs,
    label,
    active?.fsPath,
  );
  if (task) {
    await vscode.tasks.executeTask(task);
  }
}

class VaTaskProvider implements vscode.TaskProvider {
  async provideTasks(): Promise<vscode.Task[]> {
    // One task set per workspace folder, each scoped to its folder
    // so a multi-root window builds the package the user picked,
    // with that folder's binary. The compiler query decides each
    // folder's entry/bin file and whether it is library-only (no
    // build/run tasks then). No folder means one workspace task set.
    const folders = vscode.workspace.workspaceFolders ?? [];
    const scopes: (vscode.WorkspaceFolder | undefined)[] =
      folders.length > 0 ? [...folders] : [undefined];
    const kinds: VaTaskKind[] = ["build", "check", "test", "bench", "run"];
    const tasks: vscode.Task[] = [];
    for (const folder of scopes) {
      // One discovery per folder for the package query and every
      // task below, instead of one synchronous rescan per task.
      const discovery = discoverServer(folder);
      const { info, missingBinary } = await queryPackage(
        folder,
        folder?.uri.fsPath,
        discovery,
      );
      if (missingBinary) {
        continue;
      }
      for (const kind of kinds) {
        if (!info || (!info.root && !info.entry && !info.bin)) {
          const task = makeTask(
            kind,
            undefined,
            [],
            folder,
            undefined,
            undefined,
            discovery,
          );
          if (task) {
            tasks.push(task);
          }
          continue;
        }
        const file = selectVaPackageFile(kind, info);
        if (!file) {
          continue;
        }
        const task = makeTask(
          kind,
          file,
          [],
          folder,
          undefined,
          info.root ?? undefined,
          discovery,
        );
        if (task) {
          tasks.push(task);
        }
      }
    }
    return tasks;
  }

  async resolveTask(task: vscode.Task): Promise<vscode.Task | undefined> {
    const definition = task.definition as VaTaskDefinition;
    const kind = definition.task;
    if (!kind || !["build", "check", "test", "bench", "run"].includes(kind)) {
      return undefined;
    }
    const folder =
      task.scope && typeof task.scope === "object"
        ? (task.scope as vscode.WorkspaceFolder)
        : workspaceFolderFor(undefined);
    let file = definition.file;
    if (file && folder && !path.isAbsolute(file)) {
      file = path.join(folder.uri.fsPath, file);
    }
    // A tasks.json entry naming a file runs that file; one without
    // resolves through the compiler's package query.
    const resolved = file
      ? makeTask(kind, file, definition.args ?? [], folder)
      : await makePackageTask(
          kind,
          folder,
          folder?.uri.fsPath,
          definition.args ?? [],
        );
    if (!resolved) {
      return undefined;
    }
    resolved.name = task.name || resolved.name;
    return resolved;
  }
}

function runBinary(args: string[]): Promise<{ stdout: string; stderr: string }> {
  return new Promise((resolve, reject) => {
    const { binary, problem } = discoverServer(
      workspaceFolderFor(activeVaFile()),
    );
    if (!binary) {
      reject(new Error(problem ?? "Could not find the va binary."));
      return;
    }
    serverBinary = binary;
    execFile(binary, args, { timeout: 15000 }, (error, stdout, stderr) => {
      if (error && !stdout) {
        reject(error);
      } else {
        resolve({ stdout: stdout ?? "", stderr: stderr ?? "" });
      }
    });
  });
}

async function showVersion(): Promise<void> {
  try {
    // Verified against the current binary: `va --version` prints
    // "va 0.1.0". `va version` and `va -V` print the same line.
    const { stdout } = await runBinary(["--version"]);
    const line = stdout.trim().split(/\r?\n/)[0] ?? "";
    output.appendLine(`$ va --version`);
    output.appendLine(line);
    if (serverBinary) {
      output.appendLine(`Binary: ${serverBinary}`);
    }
    void vscode.window.showInformationMessage(line || "va (unknown version)");
  } catch {
    try {
      const { stdout } = await runBinary(["--help"]);
      const line = stdout.trim().split(/\r?\n/)[0] ?? "";
      output.appendLine("$ va --help (fallback, --version failed)");
      output.appendLine(line);
      output.show(true);
      void vscode.window.showInformationMessage(
        line || "va (version unavailable, see VA output)",
      );
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      await reportMissingServer(message);
    }
  }
}

// ---- Code lenses ----
//
// The server computes lenses (Run above main, Run test or bench above
// those blocks, reference counts above declarations, resolved lazily
// so opening a file does not scan the workspace). This provider owns
// presentation policy: the va.codeLens settings filter by lens kind,
// and changing them refreshes lenses immediately through the emitter
// below. VS Code's own editor.codeLens setting still applies on top:
// with it off, VS Code shows no lenses from any provider.

interface ProtocolRange {
  start: { line: number; character: number };
  end: { line: number; character: number };
}

interface ProtocolCodeLens {
  range: ProtocolRange;
  command?: { title: string; command: string; arguments?: unknown[] };
  data?: { vaLens?: string; uri?: string; name?: string; start?: number };
}

type VaCodeLens = vscode.CodeLens & { data?: ProtocolCodeLens["data"] };

const codeLensChanged = new vscode.EventEmitter<void>();

function lensKindEnabled(
  kind: string | undefined,
  settings: VaFeatureSettings,
): boolean {
  if (!settings.codeLens) {
    return false;
  }
  switch (kind) {
    case "run":
      return settings.codeLensRun;
    case "test":
    case "bench":
      return settings.codeLensTest;
    case "references":
      return settings.codeLensReferences;
    default:
      return true;
  }
}

function toVsCodeLens(lens: ProtocolCodeLens): VaCodeLens {
  const range = new vscode.Range(
    lens.range.start.line,
    lens.range.start.character,
    lens.range.end.line,
    lens.range.end.character,
  );
  const result = new vscode.CodeLens(
    range,
    lens.command
      ? {
          title: lens.command.title,
          command: lens.command.command,
          arguments: lens.command.arguments,
        }
      : undefined,
  ) as VaCodeLens;
  result.data = lens.data;
  return result;
}

class VaCodeLensProvider implements vscode.CodeLensProvider {
  readonly onDidChangeCodeLenses = codeLensChanged.event;

  async provideCodeLenses(
    document: vscode.TextDocument,
  ): Promise<vscode.CodeLens[]> {
    const settings = featureSettings(document);
    if (
      !settings.codeLens ||
      (!settings.codeLensRun &&
        !settings.codeLensTest &&
        !settings.codeLensReferences)
    ) {
      // Every lens kind is off: do not ask the server to compute
      // lenses that would all be filtered out here.
      return [];
    }
    if (!client?.initializeResult?.capabilities?.codeLensProvider) {
      return [];
    }
    try {
      const lenses = await client.sendRequest<ProtocolCodeLens[] | null>(
        "textDocument/codeLens",
        { textDocument: { uri: document.uri.toString() } },
      );
      return (lenses ?? [])
        .filter((lens) => lensKindEnabled(lens.data?.vaLens, settings))
        .map(toVsCodeLens);
    } catch {
      return [];
    }
  }

  async resolveCodeLens(
    lens: vscode.CodeLens,
  ): Promise<vscode.CodeLens> {
    if (!client || lens.command) {
      return lens;
    }
    try {
      const resolved = await client.sendRequest<ProtocolCodeLens>(
        "codeLens/resolve",
        {
          range: {
            start: {
              line: lens.range.start.line,
              character: lens.range.start.character,
            },
            end: {
              line: lens.range.end.line,
              character: lens.range.end.character,
            },
          },
          data: (lens as VaCodeLens).data,
        },
      );
      return toVsCodeLens(resolved);
    } catch {
      return lens;
    }
  }
}

/** Save the file a lens points at first, so the task runs what is on screen. */
async function saveIfDirty(uri: vscode.Uri): Promise<void> {
  const document = vscode.workspace.textDocuments.find(
    (doc) => doc.uri.toString() === uri.toString(),
  );
  if (document?.isDirty) {
    await document.save();
  }
}

function lensFileUri(raw: unknown): vscode.Uri | undefined {
  if (typeof raw === "string" && raw) {
    return vscode.Uri.parse(raw);
  }
  if (raw instanceof vscode.Uri) {
    return raw;
  }
  return activeVaFile();
}

async function runLensTask(
  kind: VaTaskKind,
  rawUri: unknown,
  filter?: unknown,
): Promise<void> {
  const uri = lensFileUri(rawUri);
  if (uri) {
    await saveIfDirty(uri);
  }
  const name = typeof filter === "string" && filter ? filter : undefined;
  const extraArgs = name ? ["--filter", name] : [];
  const label = name ? `va ${kind} "${name}"` : undefined;
  await runVaTask(kind, uri, extraArgs, label);
}

interface ReferenceLocation {
  uri: string;
  range: ProtocolRange;
}

async function showReferences(
  rawUri: unknown,
  rawPosition: unknown,
  rawLocations: unknown,
): Promise<void> {
  const uri = lensFileUri(rawUri);
  if (!uri) {
    return;
  }
  const position = rawPosition as { line?: number; character?: number };
  const locations = (Array.isArray(rawLocations) ? rawLocations : [])
    .filter(
      (loc): loc is ReferenceLocation =>
        typeof loc?.uri === "string" && Boolean(loc?.range),
    )
    .map(
      (loc) =>
        new vscode.Location(
          vscode.Uri.parse(loc.uri),
          new vscode.Range(
            loc.range.start.line,
            loc.range.start.character,
            loc.range.end.line,
            loc.range.end.character,
          ),
        ),
    );
  await vscode.commands.executeCommand(
    "editor.action.showReferences",
    uri,
    new vscode.Position(position?.line ?? 0, position?.character ?? 0),
    locations,
  );
}

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  output = vscode.window.createOutputChannel("VA");
  statusBar = vscode.window.createStatusBarItem(
    vscode.StatusBarAlignment.Left,
    100,
  );
  statusBar.command = "va.showServerOutput";
  statusBar.name = "VA Language Server";
  setStatus("stopped");
  context.subscriptions.push(output, statusBar);

  context.subscriptions.push(
    vscode.commands.registerCommand("va.restartServer", restartServer),
    vscode.commands.registerCommand("va.build", (uri?: vscode.Uri) =>
      runVaTask("build", uri),
    ),
    vscode.commands.registerCommand("va.run", (uri?: vscode.Uri) =>
      runVaTask("run", uri),
    ),
    vscode.commands.registerCommand("va.check", (uri?: vscode.Uri) =>
      runVaTask("check", uri),
    ),
    vscode.commands.registerCommand("va.test", (uri?: vscode.Uri) =>
      runVaTask("test", uri),
    ),
    vscode.commands.registerCommand("va.bench", (uri?: vscode.Uri) =>
      runVaTask("bench", uri),
    ),
    vscode.commands.registerCommand("va.runFile", (uri?: unknown) =>
      runLensTask("run", uri),
    ),
    vscode.commands.registerCommand(
      "va.runTest",
      (uri?: unknown, filter?: unknown) => runLensTask("test", uri, filter),
    ),
    vscode.commands.registerCommand(
      "va.runBench",
      (uri?: unknown, filter?: unknown) => runLensTask("bench", uri, filter),
    ),
    vscode.commands.registerCommand(
      "va.showReferences",
      (uri?: unknown, position?: unknown, locations?: unknown) =>
        showReferences(uri, position, locations),
    ),
    vscode.languages.registerCodeLensProvider(
      { scheme: "file", language: "va" },
      new VaCodeLensProvider(),
    ),
    vscode.commands.registerCommand("va.formatDocument", async () => {
      // Formatting is provided by the language server (va fmt rules).
      // This command is a thin, honest wrapper around the editor action.
      await vscode.commands.executeCommand("editor.action.formatDocument");
    }),
    vscode.commands.registerCommand("va.quickFix", async () => {
      await vscode.commands.executeCommand("editor.action.quickFix");
    }),
    vscode.commands.registerCommand("va.refactor", async () => {
      await vscode.commands.executeCommand("editor.action.refactor");
    }),
    vscode.commands.registerCommand("va.sourceAction", async () => {
      await vscode.commands.executeCommand("editor.action.sourceAction");
    }),
    vscode.commands.registerCommand("va.showServerOutput", () => {
      output.show(true);
    }),
    vscode.commands.registerCommand("va.showVersion", showVersion),
    vscode.tasks.registerTaskProvider("va", new VaTaskProvider()),
  );

  context.subscriptions.push(
    vscode.workspace.onDidChangeWorkspaceFolders(async (event) => {
      // Resource-scoped settings may resolve differently against
      // the new folder set.
      featureSettingsCache.clear();
      const added = event.added.map((folder) => folder.name).join(", ");
      const removed = event.removed.map((folder) => folder.name).join(", ");
      output.appendLine(
        `Workspace folders changed` +
          `${added ? `, added: ${added}` : ""}` +
          `${removed ? `, removed: ${removed}` : ""}. ` +
          `Now: ${folderNames() || "(none)"}.`,
      );
      if (!client) {
        // No server was running (for example no binary was found for
        // the old folders); the new folder may have one.
        await startServer();
      }
      // With a server running, the language client forwards the
      // folder change to it (the server advertises workspace folder
      // change notifications), and it republishes open documents
      // against the new roots. No restart needed.
    }),
    vscode.workspace.onWillSaveTextDocument((event) => {
      if (event.document.languageId !== "va") {
        return;
      }
      if (!featureSettings(event.document).formatOnSave) {
        return;
      }
      const options: vscode.FormattingOptions = {
        tabSize: 4,
        insertSpaces: true,
      };
      event.waitUntil(
        Promise.resolve(
          vscode.commands.executeCommand<vscode.TextEdit[]>(
            "vscode.executeFormatDocumentProvider",
            event.document.uri,
            options,
          ),
        ).then((edits) => edits ?? []),
      );
    }),
    vscode.workspace.onDidSaveTextDocument((document) => {
      if (document.languageId !== "va" || document.uri.scheme !== "file") {
        return;
      }
      if (!featureSettings(document).checkOnSave) {
        return;
      }
      const folder = workspaceFolderFor(document.uri);
      const task = makeTask("check", document.uri.fsPath, [], folder);
      if (task) {
        // Keep the panel from stealing focus on every save.
        task.presentationOptions = {
          reveal: vscode.TaskRevealKind.Silent,
          panel: vscode.TaskPanelKind.Dedicated,
          clear: true,
        };
        void vscode.tasks.executeTask(task);
      }
    }),
    vscode.workspace.onDidCloseTextDocument((document) => {
      featureSettingsCache.delete(document.uri.toString());
    }),
    vscode.workspace.onDidChangeConfiguration(async (event) => {
      if (event.affectsConfiguration("va")) {
        // The next semantic token, inlay hint, or code lens
        // request re-reads the toggles, so they still apply
        // immediately with no restart.
        featureSettingsCache.clear();
      }
      if (event.affectsConfiguration("va.trace.server") && client) {
        await client.setTrace(traceFromSetting());
      }
      if (
        event.affectsConfiguration("va.server.path") ||
        event.affectsConfiguration("va.server.args")
      ) {
        output.appendLine(
          "Server configuration changed, restarting the VA language server.",
        );
        await restartServer();
      }
      if (
        event.affectsConfiguration("va.codeLens") ||
        event.affectsConfiguration("editor.codeLens")
      ) {
        codeLensChanged.fire();
      }
      // va.format.onSave, va.check.onSave,
      // va.semanticHighlighting.enabled, and va.inlayHints.enabled are
      // read live where they are used (through the cache cleared
      // above), so they need no restart.
    }),
  );

  // Activation finishes without waiting for the server process:
  // commands, tasks, and the status bar are already registered,
  // and the status bar says "starting" until the server answers.
  // A command that needs the server (restart) awaits the same
  // in-flight start, and code lenses refresh when it is ready.
  void startServer();
}

export async function deactivate(): Promise<void> {
  deactivated = true;
  await stopServer();
  for (const watcher of fileWatchers ?? []) {
    watcher.dispose();
  }
  fileWatchers = undefined;
  featureSettingsCache.clear();
}
