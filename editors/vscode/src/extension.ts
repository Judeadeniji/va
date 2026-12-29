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

type VaTaskKind = "build" | "check" | "test" | "run";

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
let starting: Promise<void> | undefined;

function config(): vscode.WorkspaceConfiguration {
  return vscode.workspace.getConfiguration("va");
}

function expandPath(raw: string): string {
  let value = raw.trim();
  const folders = vscode.workspace.workspaceFolders;
  if (folders && folders.length > 0) {
    value = value.replace(/\$\{workspaceFolder\}/g, folders[0].uri.fsPath);
  }
  if (value === "~" || value.startsWith("~/") || value.startsWith("~\\")) {
    value = path.join(os.homedir(), value.slice(1));
  }
  return value;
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

/**
 * Server discovery order:
 * 1. The explicit va.server.path setting. If it is set but does not point
 *    at an executable file, that is an error: we do not silently fall back,
 *    because the user asked for that binary on purpose.
 * 2. A workspace build at _build/default/src/main.exe, which is where the
 *    VA repository itself puts the compiler.
 * 3. A `va` binary on PATH.
 */
function discoverServer(): { binary?: string; problem?: string } {
  const configured = expandPath(config().get<string>("server.path", ""));
  if (configured) {
    if (isExecutableFile(configured)) {
      return { binary: configured };
    }
    return {
      problem:
        `va.server.path is set to "${configured}", but that is not an ` +
        `executable file. Fix the setting or clear it to auto-discover the va binary.`,
    };
  }

  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    const candidate = path.join(
      folder.uri.fsPath,
      "_build",
      "default",
      "src",
      process.platform === "win32" ? "main.exe" : "main.exe",
    );
    if (isExecutableFile(candidate)) {
      return { binary: candidate };
    }
  }

  const onPath = findOnPath("va");
  if (onPath) {
    return { binary: onPath };
  }

  return {
    problem:
      "Could not find the va binary. Set va.server.path, build the VA " +
      "repository so _build/default/src/main.exe exists in the workspace, " +
      "or install va on your PATH. Syntax highlighting and snippets work " +
      "without it, but diagnostics and other language features need the server.",
  };
}

function setStatus(state: "starting" | "running" | "stopped" | "error", detail?: string): void {
  const labels = {
    starting: "$(sync~spin) VA",
    running: "$(check) VA",
    stopped: "$(circle-slash) VA",
    error: "$(error) VA",
  } as const;
  statusBar.text = labels[state];
  statusBar.tooltip = detail
    ? `VA language server: ${state}. ${detail} Click to show output.`
    : `VA language server: ${state}. Click to show output.`;
  statusBar.show();
}

async function reportMissingServer(problem: string): Promise<void> {
  output.appendLine(problem);
  setStatus("error", problem);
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
    const { binary, problem } = discoverServer();
    if (!binary) {
      serverBinary = undefined;
      await reportMissingServer(problem ?? "Could not find the va binary.");
      return;
    }
    serverBinary = binary;
    const args = config().get<string[]>("server.args", ["lsp"]);
    output.appendLine(`Starting VA language server: ${binary} ${args.join(" ")}`);

    const serverOptions: ServerOptions = {
      run: { command: binary, args },
      debug: { command: binary, args },
    };

    const clientOptions: LanguageClientOptions = {
      documentSelector: [{ scheme: "file", language: "va" }],
      outputChannel: output,
      traceOutputChannel: output,
      initializationOptions: {
        semanticHighlighting: config().get<boolean>(
          "semanticHighlighting.enabled",
          true,
        ),
      },
      synchronize: {
        fileEvents: [
          vscode.workspace.createFileSystemWatcher("**/*.va"),
          vscode.workspace.createFileSystemWatcher("**/va.toml"),
        ],
      },
      middleware: {
        // The semantic highlighting toggle is enforced here, in the
        // client, so it takes effect immediately without a restart.
        // When disabled we return no tokens and TextMate highlighting
        // remains. When enabled we pass through to the server, which
        // advertises semanticTokens/full.
        provideDocumentSemanticTokens: (document, token, next) => {
          const enabled = vscode.workspace
            .getConfiguration("va", document.uri)
            .get<boolean>("semanticHighlighting.enabled", true);
          if (!enabled) {
            return null;
          }
          return next(document, token);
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
        setStatus("starting", binary);
      } else if (event.newState === State.Running) {
        setStatus("running", binary);
        output.appendLine("VA language server is running.");
      } else if (event.newState === State.Stopped) {
        setStatus("stopped", binary);
      }
    });

    setStatus("starting", binary);
    try {
      await client.start();
      await client.setTrace(traceFromSetting());
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      output.appendLine(`VA language server failed to start: ${message}`);
      setStatus("error", message);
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
  output.appendLine("Restarting VA language server.");
  await stopServer();
  await startServer();
}

function workspaceFolderFor(uri?: vscode.Uri): vscode.WorkspaceFolder | undefined {
  if (uri) {
    const folder = vscode.workspace.getWorkspaceFolder(uri);
    if (folder) {
      return folder;
    }
  }
  return vscode.workspace.workspaceFolders?.[0];
}

function activeVaFile(): vscode.Uri | undefined {
  const editor = vscode.window.activeTextEditor;
  if (editor && editor.document.languageId === "va" && editor.document.uri.scheme === "file") {
    return editor.document.uri;
  }
  return undefined;
}

function makeTask(
  kind: VaTaskKind,
  file: string | undefined,
  extraArgs: string[],
  folder: vscode.WorkspaceFolder | undefined,
): vscode.Task | undefined {
  const { binary, problem } = discoverServer();
  if (!binary) {
    void reportMissingServer(problem ?? "Could not find the va binary.");
    return undefined;
  }
  serverBinary = binary;
  const args = [kind, ...(file ? [file] : []), ...extraArgs];
  const cwd = folder?.uri.fsPath ?? (file ? path.dirname(file) : os.homedir());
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
    `va ${kind}`,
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
  } else if (kind === "test") {
    task.group = vscode.TaskGroup.Test;
  }
  task.detail = `${binary} ${args.join(" ")}`;
  return task;
}

async function runVaTask(kind: VaTaskKind, uri?: vscode.Uri): Promise<void> {
  const fileUri =
    uri && uri.scheme === "file" ? uri : activeVaFile();
  const folder = workspaceFolderFor(fileUri);
  // With no VA file in focus, omit the entry file so va uses the package
  // entry from va.toml, else src/main.va. That matches the CLI exactly.
  const file = fileUri?.fsPath;
  const task = makeTask(kind, file, [], folder);
  if (task) {
    await vscode.tasks.executeTask(task);
  }
}

class VaTaskProvider implements vscode.TaskProvider {
  provideTasks(): vscode.ProviderResult<vscode.Task[]> {
    const folder = workspaceFolderFor(activeVaFile());
    const kinds: VaTaskKind[] = ["build", "check", "test", "run"];
    const tasks: vscode.Task[] = [];
    for (const kind of kinds) {
      const task = makeTask(kind, undefined, [], folder);
      if (task) {
        tasks.push(task);
      }
    }
    return tasks;
  }

  resolveTask(task: vscode.Task): vscode.ProviderResult<vscode.Task> {
    const definition = task.definition as VaTaskDefinition;
    const kind = definition.task;
    if (!kind || !["build", "check", "test", "run"].includes(kind)) {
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
    const resolved = makeTask(kind, file, definition.args ?? [], folder);
    if (!resolved) {
      return undefined;
    }
    resolved.name = task.name || resolved.name;
    return resolved;
  }
}

function runBinary(args: string[]): Promise<{ stdout: string; stderr: string }> {
  return new Promise((resolve, reject) => {
    const { binary, problem } = discoverServer();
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
    vscode.commands.registerCommand("va.formatDocument", async () => {
      // Formatting is provided by the language server (va fmt rules).
      // This command is a thin, honest wrapper around the editor action.
      await vscode.commands.executeCommand("editor.action.formatDocument");
    }),
    vscode.commands.registerCommand("va.showServerOutput", () => {
      output.show(true);
    }),
    vscode.commands.registerCommand("va.showVersion", showVersion),
    vscode.tasks.registerTaskProvider("va", new VaTaskProvider()),
  );

  context.subscriptions.push(
    vscode.workspace.onWillSaveTextDocument((event) => {
      if (event.document.languageId !== "va") {
        return;
      }
      const enabled = vscode.workspace
        .getConfiguration("va", event.document.uri)
        .get<boolean>("format.onSave", false);
      if (!enabled) {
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
      const enabled = vscode.workspace
        .getConfiguration("va", document.uri)
        .get<boolean>("check.onSave", false);
      if (!enabled) {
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
    vscode.workspace.onDidChangeConfiguration(async (event) => {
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
      // va.format.onSave, va.check.onSave, and
      // va.semanticHighlighting.enabled are read live where they are
      // used, so they need no restart.
    }),
  );

  await startServer();
}

export async function deactivate(): Promise<void> {
  await stopServer();
}
