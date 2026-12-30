// Manifest intellisense test: spawns the real `va lsp` server and
// speaks JSON-RPC against va.toml buffers. The same assertions also
// live in lsp-integration.mjs; this file keeps them runnable on
// their own while the full suite catches up with stdlib changes.
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");
const dir = mkdtempSync(join(tmpdir(), "va-manifest-test-"));
mkdirSync(join(dir, "greeter"), { recursive: true });
writeFileSync(join(dir, "greeter", "va.toml"), 'name = "greeter"\nentry = "lib.va"\n');
writeFileSync(join(dir, "greeter", "lib.va"), "pub fn answer(): i32 { return 42 }\n");
const manifest = [
  'name = "app"',
  'entry = "main.va"',
  "",
  "[dependencies]",
  'greeter = { path = "greeter" }',
  "",
  "[alias]",
  'mem = "mem"',
  "",
  "[native]",
  'libs = ["m"]',
  "",
  "[targets]",
  'check = "al"',
  'bogus = "x"',
  "",
].join("\n");
writeFileSync(join(dir, "va.toml"), manifest);
const uri = (name) => pathToFileURL(join(dir, name)).href;

const server = spawn(vaBin, ["lsp"], { stdio: ["pipe", "pipe", "pipe"] });
let buffer = Buffer.alloc(0);
let nextId = 1;
const pending = new Map();
const notifications = [];
server.stdout.on("data", (chunk) => {
  buffer = Buffer.concat([buffer, chunk]);
  for (;;) {
    const headerEnd = buffer.indexOf("\r\n\r\n");
    if (headerEnd < 0) return;
    const header = buffer.slice(0, headerEnd).toString();
    const length = Number(/Content-Length: (\d+)/i.exec(header)[1]);
    if (buffer.length < headerEnd + 4 + length) return;
    const body = buffer.slice(headerEnd + 4, headerEnd + 4 + length).toString();
    buffer = buffer.slice(headerEnd + 4 + length);
    const msg = JSON.parse(body);
    if (msg.id !== undefined && pending.has(msg.id)) {
      pending.get(msg.id)(msg.result);
      pending.delete(msg.id);
    } else if (msg.method) {
      notifications.push(msg);
    }
  }
});
const send = (obj) => {
  const body = JSON.stringify(obj);
  server.stdin.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
};
const request = (method, params) =>
  new Promise((resolvePromise) => {
    const id = nextId++;
    pending.set(id, resolvePromise);
    send({ jsonrpc: "2.0", id, method, params });
  });
const notify = (method, params) => send({ jsonrpc: "2.0", method, params });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0;
function check(name, condition, detail = "") {
  if (!condition) throw new Error(`FAIL ${name} ${detail}`);
  passed += 1;
  console.log(`ok - ${name}`);
}
const at = (line, character) => ({
  textDocument: { uri: uri("va.toml") },
  position: { line, character },
});

try {
  await request("initialize", {
    processId: process.pid,
    rootUri: pathToFileURL(dir).href,
    capabilities: {},
  });
  notify("initialized", {});
  notify("textDocument/didOpen", {
    textDocument: { uri: uri("va.toml"), languageId: "toml", version: 1, text: manifest },
  });
  await sleep(300);
  const diag = [...notifications].reverse().find(
    (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("va.toml"),
  );
  const messages = (diag?.params.diagnostics ?? []).map((d) => d.message);
  check("diagnostics use resolver wording",
    messages.some((m) => m.includes("Rename the section to [link]"))
      && messages.some((m) => m.includes("standard library package"))
      && messages.some((m) => m.includes('must be "all", "host", or "none"'))
      && messages.some((m) => m.includes("unknown key `bogus` in [targets]")),
    JSON.stringify(messages));
  check("diagnostic codes are clean",
    diag.params.diagnostics.every((d) => d.code === "E0202"),
    JSON.stringify(diag.params.diagnostics));
  const nativeDiag = diag.params.diagnostics.find((d) => d.message.includes("[native]"));
  check("diagnostic points at the section",
    nativeDiag?.range.start.line === 9, JSON.stringify(nativeDiag));
  const hover = await request("textDocument/hover", at(0, 1));
  check("key hover shows example and doc",
    JSON.stringify(hover).includes("Package name"), JSON.stringify(hover));
  const sectionHover = await request("textDocument/hover", at(3, 2));
  check("section hover explains dependencies",
    JSON.stringify(sectionHover).includes("need no declaration"),
    JSON.stringify(sectionHover));
  const root = await request("textDocument/completion", at(0, 0));
  check("root completion offers keys and sections, not native",
    root.items.some((i) => i.label === "version")
      && root.items.some((i) => i.label === "[link]")
      && !root.items.some((i) => i.label === "[native]"),
    JSON.stringify(root.items.map((i) => i.label)));
  const enumCompletion = await request("textDocument/completion", at(13, 10));
  check("enum value completion",
    ["all", "host", "none"].every((v) => enumCompletion.items.some((i) => i.label === v)),
    JSON.stringify(enumCompletion.items.map((i) => i.label)));
  const depCompletion = await request("textDocument/completion", at(4, 12));
  check("dependency inline-table key completion",
    depCompletion.items.some((i) => i.label === "path")
      && depCompletion.items.some((i) => i.label === "sha256"),
    JSON.stringify(depCompletion.items.map((i) => i.label)));
  const symbols = await request("textDocument/documentSymbol",
    { textDocument: { uri: uri("va.toml") } });
  check("symbols nest keys under sections",
    symbols.some((s) => s.name === "dependencies"
      && s.children?.some((c) => c.name === "greeter")),
    JSON.stringify(symbols.map((s) => s.name)));
  const def = await request("textDocument/definition", at(4, 22));
  check("definition jumps into dependency package",
    (Array.isArray(def) ? def[0] : def)?.uri === uri("greeter/va.toml"),
    JSON.stringify(def));
  const actions = await request("textDocument/codeAction", {
    textDocument: { uri: uri("va.toml") },
    range: { start: { line: 9, character: 0 }, end: { line: 9, character: 8 } },
    context: { diagnostics: [] },
  });
  check("quick fix renames native to link",
    actions.some((a) => a.title === "Rename [native] to [link]"),
    JSON.stringify(actions.map((a) => a.title)));
  const aliasActions = await request("textDocument/codeAction", {
    textDocument: { uri: uri("va.toml") },
    range: { start: { line: 7, character: 0 }, end: { line: 7, character: 3 } },
    context: { diagnostics: [] },
  });
  check("quick fix renames shadowing alias",
    aliasActions.some((a) => a.title.includes("mem_alias")),
    JSON.stringify(aliasActions.map((a) => a.title)));
  notify("textDocument/didChange", {
    textDocument: { uri: uri("va.toml"), version: 2 },
    contentChanges: [{ text: 'name = "app"\n[tar' }],
  });
  await sleep(200);
  const half = await request("textDocument/completion", at(1, 4));
  check("half-typed section header still completes",
    half.items.some((i) => i.label === "targets"),
    JSON.stringify(half.items.map((i) => i.label)));
  await request("shutdown", null);
  notify("exit", null);
  await sleep(200);
  check("server exits cleanly", server.exitCode === 0, `exit=${server.exitCode}`);
  console.log(`\n${passed} checks passed`);
} catch (error) {
  server.kill();
  console.error(error.message);
  process.exit(1);
}
