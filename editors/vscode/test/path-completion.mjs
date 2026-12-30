// Path completion and [alias] resolution protocol test: spawns the
// real `va lsp` server against a fixture tree mirroring the stdlib
// layout, with partially typed buffers exactly as an editor sends
// them mid-keystroke. Asserts labels, kinds, replacement ranges,
// filter text, isIncomplete, and that no path items leak into
// ordinary strings or non-path manifest values.
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");
const dir = mkdtempSync(join(tmpdir(), "va-path-test-"));
const write = (rel, text) => {
  mkdirSync(join(dir, dirname(rel)), { recursive: true });
  writeFileSync(join(dir, rel), text);
};

// App package with a dependency, aliases, and nested folders.
write("app/va.toml", [
  'name = "app"',
  'version = "0.1.0"',
  'edition = "2026"',
  'entry = "src/main.va"',
  "",
  "[dependencies]",
  'greeter = { path = "../lib/greeter" }',
  "",
  "[alias]",
  'helper = "src/helpers"',
  'memory = "mem"',
  "",
].join("\n"));
write("app/src/main.va", "pub fn main(): void {\n    return\n}\n");
write("app/src/util.va", "pub fn util(): i64 { return 1 }\n");
write("app/src/helpers/index.va", "pub fn answer(): i64 { return 42 }\n");
write("app/src/helpers/deep.va", "pub fn deep(): i64 { return 2 }\n");
write("app/src/deep/nested.va", "pub fn nested(): i64 { return 3 }\n");
write("lib/greeter/va.toml", 'name = "greeter"\nversion = "0.1.0"\nentry = "lib.va"\n');
write("lib/greeter/lib.va", "pub fn greet(): i64 { return 7 }\n");
write("lib/greeter/extra.va", "pub fn extra(): i64 { return 8 }\n");

// Stdlib-shaped fixture: the exact manifest from the bug report.
write("stdlib/fmt/va.toml", [
  'name = "fmt"',
  'version = "0.1.0"',
  'edition = "2026"',
  'entry = "lib.va"',
  "",
  "[alias]",
  'helper = "../collections/lib.va"',
  "",
].join("\n"));
write("stdlib/fmt/lib.va", [
  'const helper = @import("helper")',
  'const collections = @import("collections")',
  "pub fn get(b: helper.Box): collections.Box { return b }",
  "pub fn answer(): i64 { return helper.answer() }",
  "",
].join("\n"));
write("stdlib/collections/va.toml",
  'name = "collections"\nversion = "0.1.0"\nedition = "2026"\nentry = "lib.va"\n');
write("stdlib/collections/lib.va",
  "pub struct Box { pub x: i64 }\npub fn answer(): i64 { return 42 }\n");
write("stdlib/mem/va.toml", 'name = "mem"\nversion = "0.1.0"\nentry = "lib.va"\n');
write("stdlib/mem/lib.va", "pub fn x(): i64 { return 1 }\n");

const uri = (rel) => pathToFileURL(join(dir, rel)).href;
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

const open = async (rel, languageId, text) => {
  notify("textDocument/didOpen", {
    textDocument: { uri: uri(rel), languageId, version: 1, text },
  });
  await sleep(120);
};
// Completion at the end of a one-line buffer, as typed so far.
const completeLine = async (rel, languageId, line, triggerCharacter) => {
  notify("textDocument/didChange", {
    textDocument: { uri: uri(rel), version: 99 },
    contentChanges: [{ text: line }],
  });
  await sleep(60);
  const params = {
    textDocument: { uri: uri(rel) },
    position: { line: 0, character: line.length },
  };
  if (triggerCharacter) {
    params.context = { triggerKind: 2, triggerCharacter };
  }
  return request("textDocument/completion", params);
};
const labels = (result) => (result?.items ?? []).map((i) => i.label);
const find = (result, label) => (result?.items ?? []).find((i) => i.label === label);

try {
  const init = await request("initialize", {
    processId: process.pid,
    rootUri: pathToFileURL(dir).href,
    capabilities: {},
  });
  notify("initialized", {});
  const triggers =
    init.capabilities.completionProvider.triggerCharacters;
  check("slash is a completion trigger character",
    triggers.includes("/") && triggers.includes('"'),
    JSON.stringify(triggers));

  // ---- [alias] in a stdlib package: editor diagnostics parity ----
  const fmtText = [
    'const helper = @import("helper")',
    'const collections = @import("collections")',
    "pub fn get(b: helper.Box): collections.Box { return b }",
    "pub fn answer(): i64 { return helper.answer() }",
    "",
  ].join("\n");
  await open("stdlib/fmt/lib.va", "va", fmtText);
  await sleep(400);
  const fmtDiag = [...notifications].reverse().find(
    (n) => n.method === "textDocument/publishDiagnostics"
      && n.params.uri === uri("stdlib/fmt/lib.va"),
  );
  const fmtMessages = (fmtDiag?.params.diagnostics ?? []).map((d) => d.message);
  check("alias to sibling package entry resolves in the editor",
    !fmtMessages.some((m) => m.includes("unknown import")
      || m.includes("no member") || m.includes("Box")),
    JSON.stringify(fmtMessages));

  // ---- @import path completion ----
  await open("app/src/main.va", "va", "pub fn main(): void {\n    return\n}\n");

  let result = await completeLine("app/src/main.va", "va",
    'const x = @import("', '"');
  check("import completion is incomplete (re-queries while typing)",
    result.isIncomplete === true, JSON.stringify(result.isIncomplete));
  check("import completion lists stdlib, dependency, and alias names",
    ["fmt", "mem", "greeter", "helper", "memory"].every(
      (name) => labels(result).includes(name)),
    JSON.stringify(labels(result)));
  check("import completion lists sibling modules and folders",
    labels(result).includes("util")
      && labels(result).includes("helpers/")
      && labels(result).includes("./")
      && labels(result).includes("../"),
    JSON.stringify(labels(result)));
  const helpersItem = find(result, "helpers/");
  check("folder item kind, filter, edit range, and retrigger command",
    helpersItem.kind === 19
      && helpersItem.filterText === "helpers/"
      && helpersItem.textEdit.newText === "helpers/"
      && helpersItem.textEdit.range.start.character === 19
      && helpersItem.textEdit.range.end.character === 19
      && helpersItem.command?.command === "editor.action.triggerSuggest",
    JSON.stringify(helpersItem));
  check("alias item names its target in the detail",
    find(result, "helper")?.detail === "alias of src/helpers"
      && find(result, "greeter")?.detail === "dependency",
    JSON.stringify(result.items.filter((i) => ["helper", "greeter"].includes(i.label))));

  result = await completeLine("app/src/main.va", "va",
    'const x = @import("he');
  check("partial name still offers the alias with a full-range edit",
    find(result, "helper")?.textEdit.range.start.character === 19
      && find(result, "helper")?.textEdit.range.end.character === 21,
    JSON.stringify(find(result, "helper")));

  result = await completeLine("app/src/main.va", "va",
    'const x = @import("helpers/', "/");
  check("drilling into a folder lists its modules by full path",
    labels(result).includes("helpers/index")
      && labels(result).includes("helpers/deep")
      && !labels(result).includes("fmt"),
    JSON.stringify(labels(result)));
  check("drilled item replaces the whole typed path",
    find(result, "helpers/deep")?.textEdit.newText === "helpers/deep"
      && find(result, "helpers/deep")?.textEdit.range.start.character === 19
      && find(result, "helpers/deep")?.textEdit.range.end.character === 27,
    JSON.stringify(find(result, "helpers/deep")));

  result = await completeLine("app/src/main.va", "va",
    'const x = @import("./', "/");
  check("./ completion lists files and folders with the prefix kept",
    labels(result).includes("./util")
      && labels(result).includes("./helpers/")
      && labels(result).includes("./deep/"),
    JSON.stringify(labels(result)));

  result = await completeLine("app/src/main.va", "va",
    'const x = @import("../', "/");
  check("../ completion lists the parent folder",
    labels(result).includes("../src/")
      && labels(result).includes("../va.toml") === false,
    JSON.stringify(labels(result)));

  result = await completeLine("app/src/main.va", "va",
    'const x = @import("helper/', "/");
  check("alias subpath completes inside the alias target",
    labels(result).includes("helper/deep")
      && labels(result).includes("helper/index"),
    JSON.stringify(labels(result)));

  result = await completeLine("app/src/main.va", "va",
    'const x = @import("greeter/', "/");
  check("dependency subpath completes inside the dependency",
    labels(result).includes("greeter/lib")
      && labels(result).includes("greeter/extra"),
    JSON.stringify(labels(result)));

  result = await completeLine("app/src/main.va", "va",
    'const s = "helpers/', "/");
  check("no path items inside an ordinary string",
    (result.items ?? []).length === 0, JSON.stringify(labels(result)));

  result = await completeLine("app/src/main.va", "va",
    "pub fn f(a: i64, b: i64): i64 { return a /", "/");
  check("slash in code pops no completion list",
    (result.items ?? []).length === 0, JSON.stringify(labels(result)));

  // ---- va.toml path completion ----
  await open("app/va.toml", "toml", 'name = "app"\n');

  result = await completeLine("app/va.toml", "toml", 'entry = "sr');
  check("entry completion lists folders and .va files, incomplete",
    result.isIncomplete === true
      && labels(result).includes("src/")
      && !labels(result).some((l) => l.endsWith(".toml")),
    JSON.stringify(labels(result)));
  check("entry item replaces the typed text inside the quotes",
    find(result, "src/")?.textEdit.range.start.character === 9
      && find(result, "src/")?.textEdit.range.end.character === 11
      && find(result, "src/")?.kind === 19
      && find(result, "src/")?.command?.command
        === "editor.action.triggerSuggest",
    JSON.stringify(find(result, "src/")));

  result = await completeLine("app/va.toml", "toml", 'entry = "src/', "/");
  check("entry drilling lists .va files with full names",
    labels(result).includes("src/main.va")
      && labels(result).includes("src/util.va")
      && labels(result).includes("src/helpers/"),
    JSON.stringify(labels(result)));

  // Section-aware buffers need the cursor on the last line.
  const completeBuffer = async (rel, languageId, text, triggerCharacter) => {
    notify("textDocument/didChange", {
      textDocument: { uri: uri(rel), version: 100 },
      contentChanges: [{ text }],
    });
    await sleep(60);
    const lines = text.split("\n");
    const params = {
      textDocument: { uri: uri(rel) },
      position: {
        line: lines.length - 1,
        character: lines[lines.length - 1].length,
      },
    };
    if (triggerCharacter) {
      params.context = { triggerKind: 2, triggerCharacter };
    }
    return request("textDocument/completion", params);
  };

  result = await completeBuffer("app/va.toml", "toml",
    '[alias]\nhelper = "src/he');
  check("alias target in [alias] completes paths",
    labels(result).includes("src/helpers/")
      && result.isIncomplete === true,
    JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    '[alias]\nmemory = "co');
  check("alias target also offers standard library names",
    labels(result).includes("collections")
      && find(result, "collections")?.detail === "standard library package",
    JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    '[alias]\nhelper = "../lib/greeter/li');
  check("alias target drills into a sibling folder by full path",
    labels(result).includes("../lib/greeter/lib.va"),
    JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    '[dependencies]\ngreeter = { path = "../li');
  check("dependency path value completes folders, not keys",
    labels(result).includes("../lib/")
      && !labels(result).includes("sha256"),
    JSON.stringify(labels(result)));
  check("dependency path item replaces the typed text",
    find(result, "../lib/")?.textEdit.newText === "../lib/"
      && find(result, "../lib/")?.filterText === "../lib/",
    JSON.stringify(find(result, "../lib/")));

  result = await completeBuffer("app/va.toml", "toml",
    '[dependencies]\ngreeter = { path = "../lib/', "/");
  check("dependency path drilling keeps the typed prefix",
    labels(result).includes("../lib/greeter/"),
    JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    '[dependencies]\ngreeter = { version = "^1');
  check("no path items in a version value",
    (result.items ?? []).length === 0, JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    '[link]\nlibs = ["m');
  check("no path items in [link] libs (library names)",
    (result.items ?? []).length === 0, JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    'name = "sr');
  check("no path items in a plain string value",
    (result.items ?? []).length === 0, JSON.stringify(labels(result)));

  result = await completeBuffer("app/va.toml", "toml",
    '[targets]\ncheck = "al');
  check("enum value completion still works with a full-range edit",
    labels(result).includes("all")
      && find(result, "all")?.textEdit.newText === "all",
    JSON.stringify(labels(result)));

  console.log(`path-completion: ${passed} checks passed`);
} finally {
  server.kill();
}
