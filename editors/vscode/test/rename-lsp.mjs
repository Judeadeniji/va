// Rename matrix test: spawns the real `va lsp` server and speaks
// JSON-RPC. Covers F2 rename for every declaration kind, [alias] keys
// in va.toml and their @import sites (both directions), module file
// rename through workspace/willRenameFiles, diagnostic tags, and the
// quick fixes for the control-flow lints.
// Usage: node test/rename-lsp.mjs [path-to-va-binary]
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");
const dir = mkdtempSync(join(tmpdir(), "va-rename-test-"));
mkdirSync(join(dir, "src", "deep"), { recursive: true });
mkdirSync(join(dir, "sub"), { recursive: true });
mkdirSync(join(dir, "subpkg"), { recursive: true });

const files = {
  "va.toml": [
    'name = "app"',
    'entry = "main.va"',
    "",
    "[alias]",
    'utils = "src/deep/utils"',
    'tools = "utils"',
    'memory = "mem"',
    "",
  ].join("\n"),
  "src/deep/utils.va": "pub fn helper_fn(x: i32): i32 { return x + 1 }\n",
  "lib.va": `pub struct Widget { pub width: i32, pub height: i32 }

pub fn Widget.area(self: *Widget): i32 { return self.width * self.height }

pub enum Tint { Crimson, Azure }

pub type Alias = Widget

pub fn combine(lhs: i32, rhs: i32): i32 { return lhs + rhs }

pub fn identity(T: type, value: T): T {
    const copy: T = value
    return copy
}

pub fn List(T: type): type { return struct { pub item: T } }

pub fn List(T).get(T: type, self: *List(T)): T { return self.item }

#[deprecated("use combine instead")]
pub fn old_fn(x: i32): i32 { return x }
`,
  "main.va": `const fmt = @import("fmt")
const lib = @import("./lib")
const u = @import("utils")
const t = @import("tools")

fn main(): i32 {
    var tally = lib.combine(lhs: 1, rhs: 2)
    const w: lib.Widget = lib.Widget { width: 3, height: 4 }
    const tint = lib.Tint.Crimson
    const a: lib.Alias = w
    tally += u.helper_fn(w.width) + t.helper_fn(1) + lib.identity(i32, 5)
    _ = fmt.println("{tally}")
    return tally + a.height + w.area() + i32(tint)
}
`,
  // Not opened: alias and relative import sites the server must find.
  "other.va": `const other_lib = @import("./lib")
const utils2 = @import("utils")

fn use_it(): i32 { return other_lib.combine(1, 2) + utils2.helper_fn(3) }
`,
  "sub/inner.va": `const inner_lib = @import("../lib")
const inner_utils = @import("utils")

fn use_it(): i32 { return inner_lib.combine(1, 2) + inner_utils.helper_fn(3) }
`,
  // A nested package with its own [alias] utils: renaming the root
  // alias must not touch this file's import string.
  "subpkg/va.toml": 'name = "subpkg"\nentry = "mod.va"\n\n[alias]\nutils = "thing"\n',
  "subpkg/thing.va": "pub fn helper_fn(x: i32): i32 { return x }\n",
  "subpkg/mod.va": `const u = @import("utils")

pub fn use_it(): i32 { return u.helper_fn(1) }
`,
  "lints.va": `#[deprecated("use new_fn instead")]
fn old_fn(x: i32): i32 { return x }

fn new_fn(x: i32): i32 { return x }

fn side(): i32 { return 7 }

pub fn linted(n: i32): i32 {
    var x = 1
    x = 2
    x = side()
    x = x
    switch n {
    case 0..10 => { x = x + 1 }
    case 2..5 => { x = x + 2 }
    else => { x = x + 3 }
    }
    return x + old_fn(n) + new_fn(n)
}
`,
  "style.va": `pub fn styled(n: i32): i32 {
    var x = 5
    const y = x * 1
    const z = unsafe { y }
    if z > 0 && z > 0 {
        return z + n
    } else {
        return 0
    }
}
fn helper(): i32 {
    pub const inner = 3
    const inner_lib = @import("./lib")
    _ = inner_lib
    return inner
}
`,
};
for (const [rel, text] of Object.entries(files)) {
  writeFileSync(join(dir, rel), text);
}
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
    const length = Number(
      /Content-Length: (\d+)/i.exec(buffer.slice(0, headerEnd).toString())[1]);
    if (buffer.length < headerEnd + 4 + length) return;
    const msg = JSON.parse(
      buffer.slice(headerEnd + 4, headerEnd + 4 + length).toString());
    buffer = buffer.slice(headerEnd + 4 + length);
    if (msg.id !== undefined && pending.has(msg.id)) {
      pending.get(msg.id)(msg);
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
  new Promise((res) => {
    const id = nextId++;
    pending.set(id, res);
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
function position(rel, needle, offsetInNeedle = 1, occurrence = 0) {
  const text = files[rel];
  let idx = -1;
  for (let i = 0; i <= occurrence; i += 1) {
    idx = text.indexOf(needle, idx + 1);
    if (idx < 0) throw new Error(`needle ${needle} not in ${rel}`);
  }
  const before = text.slice(0, idx + offsetInNeedle);
  return {
    line: before.split("\n").length - 1,
    character: before.length - before.lastIndexOf("\n") - 1,
  };
}
const at = (rel, needle, offset, occurrence) => ({
  textDocument: { uri: uri(rel) },
  position: position(rel, needle, offset, occurrence),
});
function editSet(edit) {
  const out = [];
  for (const [u, edits] of Object.entries(edit?.changes ?? {})) {
    const rel = decodeURIComponent(u.slice(pathToFileURL(dir).href.length + 1));
    for (const e of edits) {
      out.push(`${rel}:${e.range.start.line}:${e.range.start.character}:${e.newText}`);
    }
  }
  return out.sort();
}
async function checkRename(name, rel, needle, offset, newName, expected, occurrence) {
  const prepared = await request(
    "textDocument/prepareRename", at(rel, needle, offset, occurrence));
  check(`${name}: prepareRename`, Boolean(prepared.result?.range),
    JSON.stringify(prepared));
  const renamed = await request("textDocument/rename", {
    ...at(rel, needle, offset, occurrence), newName,
  });
  const got = editSet(renamed.result);
  check(name, JSON.stringify(got) === JSON.stringify([...expected].sort()),
    `got ${JSON.stringify(got)} want ${JSON.stringify([...expected].sort())}`);
}

const init = await request("initialize", {
  processId: null,
  rootUri: uri(""),
  capabilities: {},
  workspaceFolders: [{ uri: uri(""), name: "app" }],
});
const caps = init.result.capabilities;
check("renameProvider with prepare", caps.renameProvider?.prepareProvider === true);
check("willRenameFiles advertised for .va files",
  JSON.stringify(caps.workspace?.fileOperations?.willRename?.filters ?? [])
    .includes("**/*.va"),
  JSON.stringify(caps.workspace));
notify("initialized", {});
for (const rel of ["va.toml", "lib.va", "main.va", "lints.va", "style.va"]) {
  notify("textDocument/didOpen", {
    textDocument: {
      uri: uri(rel),
      languageId: rel.endsWith(".toml") ? "toml" : "va",
      version: 1,
      text: files[rel],
    },
  });
}
await sleep(1000);

// ---- Declaration-kind matrix ----
await checkRename("rename local", "main.va", "var tally", 5, "total", [
  "main.va:6:8:total", "main.va:10:4:total",
  "main.va:11:22:total", "main.va:12:11:total",
]);
await checkRename("rename parameter edits named argument", "lib.va",
  "combine(lhs", 9, "left", [
    "lib.va:8:15:left", "lib.va:8:49:left", "main.va:6:28:left",
  ]);
await checkRename("rename function across files", "main.va", "lib.combine", 5,
  "merge", [
    "lib.va:8:7:merge", "main.va:6:20:merge",
    "other.va:3:36:merge", "sub/inner.va:3:36:merge",
  ]);
await checkRename("rename method from call site", "main.va", "w.area()", 3,
  "surface", ["lib.va:2:14:surface", "main.va:12:32:surface"]);
await checkRename("rename struct", "main.va", "lib.Widget", 5, "Gadget", [
  "lib.va:0:11:Gadget", "lib.va:2:7:Gadget", "lib.va:2:26:Gadget",
  "lib.va:6:17:Gadget",
  "main.va:7:17:Gadget", "main.va:7:30:Gadget",
]);
await checkRename("rename type alias", "main.va", "lib.Alias", 5, "WidgetAlias", [
  "lib.va:6:9:WidgetAlias", "main.va:9:17:WidgetAlias",
]);
await checkRename("rename enum", "main.va", "lib.Tint", 5, "Hue", [
  "lib.va:4:9:Hue", "main.va:8:21:Hue",
]);
await checkRename("rename enum variant", "main.va", "Tint.Crimson", 6, "Scarlet", [
  "lib.va:4:16:Scarlet", "main.va:8:26:Scarlet",
]);
await checkRename("rename struct field", "main.va", "w.width", 3, "breadth", [
  "lib.va:0:24:breadth", "lib.va:2:53:breadth",
  "main.va:7:39:breadth", "main.va:10:27:breadth",
]);
await checkRename("rename import binding", "main.va", "const lib", 7, "library", [
  "main.va:1:6:library", "main.va:6:16:library", "main.va:7:13:library",
  "main.va:7:26:library", "main.va:8:17:library", "main.va:9:13:library",
  "main.va:10:53:library",
]);
await checkRename("rename generic type parameter", "lib.va", "identity(T:", 10,
  "Elem", [
    "lib.va:10:16:Elem", "lib.va:10:32:Elem",
    "lib.va:10:36:Elem", "lib.va:11:16:Elem",
  ]);
await checkRename("rename generic owner type parameter", "lib.va",
  "List(T).get(T:", 13, "Elem", [
    "lib.va:17:12:Elem", "lib.va:17:19:Elem",
    "lib.va:17:40:Elem", "lib.va:17:45:Elem",
  ]);

await checkRename("rename generic owner type parameter from the owner", "lib.va",
  "List(T).get", 6, "Elem", [
    "lib.va:17:12:Elem", "lib.va:17:19:Elem",
    "lib.va:17:40:Elem", "lib.va:17:45:Elem",
  ]);

// ---- [alias] rename, both directions ----
const aliasEdits = [
  "va.toml:4:0:helpers", "va.toml:5:9:helpers",
  "main.va:2:19:helpers", "other.va:1:24:helpers", "sub/inner.va:1:29:helpers",
];
await checkRename("rename [alias] key updates import sites", "va.toml",
  "utils =", 2, "helpers", aliasEdits);
await checkRename("rename alias from import string", "main.va", '"utils"', 3,
  "helpers", aliasEdits);

// ---- Refusals ----
const stdlibPrep = await request(
  "textDocument/prepareRename", at("main.va", "fmt.println", 5));
check("prepareRename refuses stdlib member", !stdlibPrep.result,
  JSON.stringify(stdlibPrep));
const relPrep = await request(
  "textDocument/prepareRename", at("main.va", '"./lib"', 4));
check("prepareRename on relative import string is refused (file rename covers it)",
  !relPrep.result, JSON.stringify(relPrep));
for (const bad of ["two words", "fn", "9lives", ""]) {
  const renamed = await request("textDocument/rename", {
    ...at("main.va", "var tally", 5), newName: bad,
  });
  check(`rename refuses invalid new name ${JSON.stringify(bad)}`,
    !renamed.result, JSON.stringify(renamed));
}
const aliasStdlib = await request("textDocument/rename", {
  ...at("va.toml", "utils =", 2), newName: "fmt",
});
check("alias rename refuses a stdlib name", !aliasStdlib.result,
  JSON.stringify(aliasStdlib));

// ---- Module file rename ----
async function checkWillRename(name, oldRel, newRel, expected) {
  const result = await request("workspace/willRenameFiles", {
    files: [{ oldUri: uri(oldRel), newUri: uri(newRel) }],
  });
  const got = editSet(result.result);
  check(name, JSON.stringify(got) === JSON.stringify([...expected].sort()),
    `got ${JSON.stringify(got)} want ${JSON.stringify([...expected].sort())} ${JSON.stringify(result.error ?? "")}`);
}
await checkWillRename("willRenameFiles rewrites relative imports",
  "lib.va", "library.va", [
    'main.va:1:20:"./library"', 'other.va:0:26:"./library"',
    'sub/inner.va:0:26:"../library"',
  ]);
await checkWillRename("willRenameFiles rewrites the [alias] target only",
  "src/deep/utils.va", "src/deep/tools.va", [
    'va.toml:4:8:"src/deep/tools"',
  ]);
await checkWillRename("willRenameFiles respells imports on a move",
  "lib.va", "sub/library.va", [
    'main.va:1:20:"./sub/library"', 'other.va:0:26:"./sub/library"',
    'sub/inner.va:0:26:"./library"',
  ]);
await checkWillRename("willRenameFiles rewrites the manifest entry",
  "main.va", "app.va", ['va.toml:1:8:"app.va"']);

// ---- Diagnostic tags and quick fixes ----
const lintDiags = notifications
  .filter((n) => n.method === "textDocument/publishDiagnostics"
    && n.params.uri === uri("lints.va"))
  .flatMap((n) => n.params.diagnostics);
const byCode = (code) => lintDiags.filter((d) => d.code === code);
check("W0002 deprecated tag", byCode("W0002").length === 1
  && JSON.stringify(byCode("W0002")[0].tags) === "[2]",
  JSON.stringify(byCode("W0002")));
check("W0008 unnecessary tag", byCode("W0008").length === 1
  && JSON.stringify(byCode("W0008")[0].tags) === "[1]",
  JSON.stringify(byCode("W0008")));
check("W0009 unnecessary tag", byCode("W0009").length === 1
  && JSON.stringify(byCode("W0009")[0].tags) === "[1]",
  JSON.stringify(byCode("W0009")));
check("W0004 unnecessary tag kept", byCode("W0004").length >= 1
  && byCode("W0004").every((d) => JSON.stringify(d.tags) === "[1]"),
  JSON.stringify(byCode("W0004")));

async function actionsOnLine(line, rel = "lints.va") {
  const result = await request("textDocument/codeAction", {
    textDocument: { uri: uri(rel) },
    range: {
      start: { line, character: 0 },
      end: { line, character: 40 },
    },
    context: { diagnostics: [] },
  });
  return result.result ?? [];
}
const selfAssign = await actionsOnLine(11);
check("W0009 quick fix removes the self-assignment",
  selfAssign.some((a) => a.title === "Remove self-assignment"
    && JSON.stringify(editSet(a.edit)) === JSON.stringify(["lints.va:11:0:"])),
  JSON.stringify(selfAssign.map((a) => a.title)));
const deadStore = await actionsOnLine(9);
check("W0004 quick fix removes a pure dead assignment",
  deadStore.some((a) => a.title === "Remove dead assignment"),
  JSON.stringify(deadStore.map((a) => a.title)));
const deadCall = await actionsOnLine(10);
check("W0004 offers no removal when the value comes from a call",
  !deadCall.some((a) => a.title === "Remove dead assignment"),
  JSON.stringify(deadCall.map((a) => a.title)));
const deadArm = await actionsOnLine(14);
check("W0008 quick fix removes the unreachable arm",
  deadArm.some((a) => a.title === "Remove unreachable switch arm"),
  JSON.stringify(deadArm.map((a) => a.title)));

const styleCases = [
  [1, "Change `var` to `const`", "W0022 needless var quick fix"],
  [2, "Remove identity operation", "W0015 identity quick fix"],
  [3, "Remove unnecessary `unsafe`", "W0025 unnecessary unsafe quick fix"],
  [4, "Remove duplicate condition", "W0014 duplicate condition quick fix"],
  [6, "Remove redundant `else`", "W0020 redundant else quick fix"],
  [11, "Remove redundant `pub`", "W0024 redundant pub quick fix"],
  [12, "Move import to the top of the file", "W0026 inline import quick fix"],
];
for (const [line, title, name] of styleCases) {
  const actions = await actionsOnLine(line, "style.va");
  check(name, actions.some((a) => a.title === title),
    JSON.stringify(actions.map((a) => a.title)));
}

await request("shutdown", null);
notify("exit", null);
console.log(`rename-lsp: ${passed} checks passed`);
process.exit(0);
