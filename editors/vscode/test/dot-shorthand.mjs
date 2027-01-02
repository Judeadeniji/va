// Leading-dot shorthand protocol test: shorthand resolves a member
// of the expected type (variant or type method) and needs that
// expected type. No target type means no completion guess, no
// inferred hint, and a diagnostic, including inside test and bench
// bodies, which va check prunes but the editor must still check.
// Reassignment carries the binding type, annotated or inferred.
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");
const dir = mkdtempSync(join(tmpdir(), "va-dot-test-"));
mkdirSync(dir, { recursive: true });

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
const uri = (name) => pathToFileURL(join(dir, name)).href;
const rootUri = pathToFileURL(dir).href;
await request("initialize", {
  processId: null,
  rootUri,
  capabilities: {},
  workspaceFolders: [{ uri: rootUri, name: "dot" }],
});
notify("initialized", {});

async function open(name, text) {
  writeFileSync(join(dir, name), text);
  const since = notifications.length;
  notify("textDocument/didOpen", {
    textDocument: { uri: uri(name), languageId: "va", version: 1, text },
  });
  for (let i = 0; i < 600; i += 1) {
    const published = notifications.slice(since).filter(
      (n) => n.method === "textDocument/publishDiagnostics"
        && n.params.uri === uri(name));
    if (published.length > 0) {
      return published[published.length - 1].params.diagnostics;
    }
    await sleep(100);
  }
  throw new Error(`no diagnostics published for ${name}`);
}
const posOf = (text, needle, offset = 0) => {
  const idx = text.indexOf(needle) + offset;
  const before = text.slice(0, idx);
  return {
    line: before.split("\n").length - 1,
    character: idx - (before.lastIndexOf("\n") + 1),
  };
};
async function completionLabels(name, text, needle, offset) {
  const result = await request("textDocument/completion", {
    textDocument: { uri: uri(name) },
    position: posOf(text, needle, offset),
    context: { triggerKind: 1 },
  });
  const items = Array.isArray(result) ? result : result.items;
  return items.map((i) => i.label).sort();
}
async function hints(name) {
  const result = await request("textDocument/inlayHint", {
    textDocument: { uri: uri(name) },
    range: { start: { line: 0, character: 0 }, end: { line: 100, character: 0 } },
  });
  return result.map((h) => (typeof h.label === "string"
    ? h.label
    : h.label.map((p) => p.value).join("")));
}

const decls = `enum Color { Red, Green, Blue }
struct Point { pub x: i32, pub y: i32 }
pub fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
fn take(c: Color): void { _ = c }
fn pick(): Color { return .Green }
`;

// Diagnostics: method shorthand and unknown shorthand, annotated
// and not, in fn, test, and bench bodies.
const bad = `const collections = @import("collections")
${decls}
fn main(): void {
    var buf: [4]i32 = [0, 0, 0, 0]
    var xs = .on_buf(buf[0..4])
    var ys: collections.FixedList(i32) = .on_buf(buf[0..4])
    var p: Point = .make(1, 2)
    var c = .Green
    var d: Color = .Purple
    _ = xs
    _ = ys
    _ = p
    _ = c
    _ = d
}
test "shorthand" {
    var buf: [4]i32 = [0, 0, 0, 0]
    var xs = .on_buf(buf[0..4])
    var y = .unknown_method()
    _ = xs
    _ = y
}
bench "shorthand" {
    var y = .unknown_method()
    _ = y
}
`;
const badDiags = await open("bad.va", bad);
const messages = badDiags.map((d) => d.message);
check("unannotated .on_buf diagnosed",
  messages.some((m) => m.includes("dot shorthand `.on_buf` needs an expected type")),
  JSON.stringify(messages));
check("unknown method in test body diagnosed",
  messages.filter((m) => m.includes("`.unknown_method`")).length === 2,
  JSON.stringify(messages));
check("unannotated .Green diagnosed",
  messages.some((m) => m.includes("dot shorthand `.Green`")),
  JSON.stringify(messages));
check("unknown variant .Purple diagnosed",
  messages.some((m) => m.includes("`Purple` is not a variant of Color")),
  JSON.stringify(messages));
check("annotated method shorthand clean",
  !messages.some((m) => m.includes("`.make`") || m.includes("`.on_buf` is not")),
  JSON.stringify(messages));

// Valid shorthand stays clean.
const good = `const collections = @import("collections")
${decls}
fn main(): void {
    var c: Color = .Green
    c = .Red
    take(.Red)
    var d = pick()
    var p: Point = .make(1, 2)
    p = .make(3, 4)
    var q = Point.make(1, 1)
    q = .make(2, 2)
    var buf: [4]i32 = [0, 0, 0, 0]
    var xs: collections.FixedList(i32) = .on_buf(buf[0..4])
    xs = .on_buf(buf[0..2])
    var ys = collections.FixedList(i32).on_buf(buf[0..4])
    ys = .on_buf(buf[0..1])
    _ = c
    _ = d
    _ = p
    _ = q
    _ = xs
    _ = ys
}
test "valid" {
    var c: Color = .Blue
    var p: Point = .make(1, 2)
    p = .make(3, 4)
    _ = c
    _ = p
}
`;
const goodDiags = await open("good.va", good);
check("annotated and argument shorthand clean",
  goodDiags.length === 0, JSON.stringify(goodDiags));

// Completion: no expected type offers nothing; expected enum
// offers its variants; expected struct offers its type methods;
// reassignment offers the binding type members.
const comp = `${decls}
fn main(): void {
    var any = .
    var c: Color = .
    var p: Point = .
    take(.)
    _ = any
    _ = c
    _ = p
}
fn get(): Color {
    return .
}
`;
await open("comp.va", comp);
check("bare dot without target offers nothing",
  JSON.stringify(await completionLabels("comp.va", comp, "var any = .", 11)) === "[]");
check("bare dot with enum annotation offers variants",
  JSON.stringify(await completionLabels("comp.va", comp, "var c: Color = .", 16))
    === JSON.stringify(["Blue", "Green", "Red"]));
check("bare dot with struct annotation offers type methods",
  JSON.stringify(await completionLabels("comp.va", comp, "var p: Point = .", 16))
    === JSON.stringify(["make"]));
const compQ = `${decls}
fn main(): void {
    var q: Point = Point.make(1, 2)
    q = .
    _ = q
}
`;
await open("comp-q.va", compQ);
check("bare dot in annotated reassignment offers type methods",
  JSON.stringify(await completionLabels("comp-q.va", compQ, "q = .", 5))
    === JSON.stringify(["make"]));
const compR = `${decls}
fn main(): void {
    var r = Point.make(1, 2)
    r = .
    _ = r
}
`;
await open("comp-r.va", compR);
check("bare dot in inferred reassignment offers type methods",
  JSON.stringify(await completionLabels("comp-r.va", compR, "r = .", 5))
    === JSON.stringify(["make"]));
check("bare dot in argument offers parameter enum variants",
  JSON.stringify(await completionLabels("comp.va", comp, "take(.)", 6))
    === JSON.stringify(["Blue", "Green", "Red"]));
check("bare dot in return offers return enum variants",
  JSON.stringify(await completionLabels("comp.va", comp, "return .", 8))
    === JSON.stringify(["Blue", "Green", "Red"]));

async function hoverText(name, text, needle, offset) {
  const result = await request("textDocument/hover", {
    textDocument: { uri: uri(name) },
    position: posOf(text, needle, offset),
  });
  return result?.contents?.value ?? "";
}
check("hover on annotated shorthand method",
  (await hoverText("good.va", good, ".make(1, 2)", 2)).includes("make"),
  await hoverText("good.va", good, ".make(1, 2)", 2));
check("hover on reassignment shorthand method",
  (await hoverText("good.va", good, "p = .make(3, 4)", 7)).includes("make"),
  await hoverText("good.va", good, "p = .make(3, 4)", 7));
check("hover on inferred reassignment shorthand method",
  (await hoverText("good.va", good, "q = .make(2, 2)", 7)).includes("make"),
  await hoverText("good.va", good, "q = .make(2, 2)", 7));

await request("shutdown", null);
notify("exit", null);
await sleep(100);
server.kill();
console.log(`${passed} checks passed`);
