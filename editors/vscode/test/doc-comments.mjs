// Doc comment protocol test: struct docs on every surface, plus
// the sibling declaration kinds that share the doc path. A doc
// block at the top of a file separated by a blank line documents
// the module; payload field docs attach in the parser; markdown
// structure (paragraphs, lists, block docs) survives rendering;
// a struct literal gets signature help with field docs.
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");
const dir = mkdtempSync(join(tmpdir(), "va-doc-test-"));
mkdirSync(dir, { recursive: true });

const helper = `/// Helper module docs.
/// Second module line.

/// A point in the plane.
///
/// Second paragraph with **bold** and a list:
/// - first item
/// - second item
pub struct Point {
    /// Horizontal coordinate.
    pub x: i32,
    /// Vertical coordinate.
    pub y: i32
}

/**
 * Block documented struct.
 *
 * With a second paragraph.
 */
pub struct Block {
    pub x: i32
}

/// Makes a point.
pub fn make_point(): Point {
    return Point { x: 1, y: 2 }
}

/// A shade.
pub enum Shade {
    /// Dark shade.
    Dark,
    Light
}

/// A shape.
pub enum Shape {
    /// A circle.
    Circle(
        /// The radius.
        radius: f64
    ),
    Unit
}

/// Alias docs.
pub type PointAlias = Point

/// Answer docs.
pub const answer: i32 = 42

/// Generic box docs.
pub fn Box(T: type): type {
    return struct {
        /// Boxed value.
        pub value: T
    }
}

/// Makes a box.
pub fn make_box(): Box(i32) {
    return { value: 3 }
}

/// Meter struct docs.
pub struct Meter {
    pub value: i32
}

/// Meter constructor docs.
pub fn Meter(v: i32): Meter {
    return Meter { value: v }
}
`;
const main = `const helper = @import("./helper")
const collections = @import("collections")

fn main(): i32 {
    var p: helper.Point = helper.Point { x: 1, y: 2 }
    var b: helper.Box(i32) = helper.make_box()
    var m: helper.Meter = helper.Meter(42)
    var n = helper.Meter { value: 1 }
    var s = helper.Shape.Circle(radius: 1.5)
    var buf: [4]i32 = [1, 2, 3, 4]
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    return p.x + b.value + m.value
}
`;
const texts = { "helper.va": helper, "main.va": main };
for (const [name, text] of Object.entries(texts)) {
  writeFileSync(join(dir, name), text);
}

const server = spawn(vaBin, ["lsp"], { stdio: ["pipe", "pipe", "pipe"] });
let buffer = Buffer.alloc(0);
let nextId = 1;
const pending = new Map();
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
  workspaceFolders: [{ uri: rootUri, name: "doc" }],
});
notify("initialized", {});
for (const [name, text] of Object.entries(texts)) {
  notify("textDocument/didOpen", {
    textDocument: { uri: uri(name), languageId: "va", version: 1, text },
  });
}
await sleep(300);

const posOf = (file, needle, offset = 0) => {
  const idx = texts[file].indexOf(needle) + offset;
  if (idx < offset) throw new Error(`needle not found: ${needle}`);
  const before = texts[file].slice(0, idx);
  const lines = before.split("\n");
  return {
    textDocument: { uri: uri(file) },
    position: { line: lines.length - 1, character: lines[lines.length - 1].length },
  };
};
const hover = async (file, needle, offset) =>
  (await request("textDocument/hover", posOf(file, needle, offset)))
    ?.contents?.value ?? "";

const pointDoc =
  "A point in the plane.\n\nSecond paragraph with **bold** and a list:\n- first item\n- second item";
check("struct declaration hover shows shape then doc",
  (await hover("helper.va", "struct Point", 8)) ===
    "```va\npub struct Point {\n    pub x: i32,\n    pub y: i32,\n}\n```\n\n" + pointDoc);
check("module doc does not pollute first declaration",
  !(await hover("helper.va", "struct Point", 8)).includes("Helper module docs"));
check("import hover shows module doc",
  (await hover("main.va", "const helper", 7)).includes(
    "Helper module docs.\nSecond module line."));
check("struct annotation hover shows doc",
  (await hover("main.va", "helper.Point =", 8)).endsWith(pointDoc));
check("struct literal hover shows doc",
  (await hover("main.va", "= helper.Point {", 10)).endsWith(pointDoc));
check("block doc hover strips markers and keeps paragraphs",
  (await hover("helper.va", "struct Block", 8)).endsWith(
    "Block documented struct.\n\nWith a second paragraph."));
check("field declaration hover shows doc",
  (await hover("helper.va", "pub x: i32", 4)) ===
    "```va\nx: i32\n```\n\nHorizontal coordinate.");
check("field access hover shows doc",
  (await hover("main.va", "return p.x", 9)).endsWith("Horizontal coordinate."));
check("fn hover shows doc",
  (await hover("helper.va", "fn make_point", 4)).endsWith("Makes a point."));
check("enum hover shows doc",
  (await hover("helper.va", "enum Shade", 6)).endsWith("A shade."));
check("variant hover shows doc",
  (await hover("helper.va", "Dark,", 1)).endsWith("Dark shade."));
check("payload field hover shows doc",
  (await hover("helper.va", "radius: f64", 2)).endsWith("The radius."));
check("payload field use hover shows doc",
  (await hover("main.va", "radius: 1.5", 2)).endsWith("The radius."));
check("alias hover shows doc",
  (await hover("helper.va", "type PointAlias", 6)).endsWith("Alias docs."));
check("const hover shows doc",
  (await hover("helper.va", "const answer", 7)).endsWith("Answer docs."));
check("generic struct hover shows doc",
  (await hover("main.va", "helper.Box(i32) =", 8)).endsWith("Generic box docs."));
check("generic field access hover shows doc",
  (await hover("main.va", "b.value", 3)).endsWith("Boxed value."));
check("collections.FixedList hover shows doc",
  (await hover("main.va", "collections.FixedList(i32)", 13)).includes("A fixed-storage list"));

// Completion resolve carries the same documentation.
const compText = main + "\nfn probe(): i32 {\n    const a = helper.\n    return 0\n}\n";
notify("textDocument/didChange", {
  textDocument: { uri: uri("main.va"), version: 2 },
  contentChanges: [{ text: compText }],
});
texts["main.va"] = compText;
await sleep(200);
const comp = await request("textDocument/completion", posOf("main.va", "helper.\n", 7));
const items = Array.isArray(comp) ? comp : comp?.items ?? [];
const pointItem = items.find((item) => item.label === "Point");
check("member completion offers struct", Boolean(pointItem), JSON.stringify(items.map((i) => i.label)));
const resolved = await request("completionItem/resolve", pointItem);
check("completion resolve shows struct doc",
  (resolved?.documentation?.value ?? "").endsWith(pointDoc),
  JSON.stringify(resolved?.documentation));

// Signature help: struct literal fields and payload fields carry docs.
const sig = async (needle, offset) =>
  request("textDocument/signatureHelp", posOf("main.va", needle, offset));
const literalSig = await sig("Point { x:", 10);
check("struct literal signature help label and doc",
  literalSig?.signatures?.[0]?.label === "Point { x: i32, y: i32 }" &&
    literalSig.signatures[0].documentation?.value === pointDoc,
  JSON.stringify(literalSig));
check("struct literal parameter docs",
  literalSig?.signatures?.[0]?.parameters?.[0]?.documentation?.value ===
    "Horizontal coordinate." &&
    literalSig.signatures[0].parameters[1].documentation?.value ===
      "Vertical coordinate.",
  JSON.stringify(literalSig));
check("struct literal active parameter follows named field",
  (await sig("Point { x: 1, y:", 16))?.activeParameter === 1);
const circleSig = await sig("Circle(radius:", 14);
check("payload signature help parameter doc",
  circleSig?.signatures?.[0]?.parameters?.[0]?.documentation?.value ===
    "The radius.",
  JSON.stringify(circleSig));
const meterSig = await sig("Meter(42)", 6);
check("same-name constructor call signature help shows fn doc",
  meterSig?.signatures?.[0]?.documentation?.value ===
    "Meter constructor docs.",
  JSON.stringify(meterSig));
const meterLiteralSig = await sig("Meter { value:", 14);
check("same-name struct literal signature help shows struct doc",
  meterLiteralSig?.signatures?.[0]?.documentation?.value ===
    "Meter struct docs.",
  JSON.stringify(meterLiteralSig));

await request("shutdown", null);
notify("exit", null);
await sleep(200);
server.kill();
console.log(`\n${passed} checks passed`);
