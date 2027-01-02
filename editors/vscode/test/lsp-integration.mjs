// Integration test: spawns the real `va lsp` server and speaks JSON-RPC.
// Usage: node test/lsp-integration.mjs [path-to-va-binary]
// Default binary: ../../_build/default/src/main.exe relative to this file.
import { spawn } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");

// Grammar and manifest sanity: every JSON contribution must parse.
for (const rel of [
  "../package.json",
  "../language-configuration.json",
  "../syntaxes/va.tmLanguage.json",
  "../snippets/va.json",
]) {
  JSON.parse(readFileSync(join(here, rel), "utf8"));
}
console.log("ok - extension JSON files parse");

const dir = mkdtempSync(join(tmpdir(), "va-lsp-test-"));
const helper = [
  "/// Adds two numbers.",
  "pub fn add(a: i32, b: i32): i32 {",
  "    return a + b",
  "}",
  "",
  "pub struct Point {",
  "    pub x: i32",
  "    pub y: i32",
  "}",
  "",
].join("\n");
const main = [
  'const helper = @import("./helper")',
  "",
  "fn main(): i32 {",
  "    const p: helper.Point = helper.Point { x: 1, y: 2 }",
  "    const total = helper.add(p.x, p.y)",
  "    return total",
  "}",
  "",
].join("\n");
// Scratch buffer for completion probes that are not valid finished code.
const scratch = [
  'const helper = @import("./helper")',
  'const fmt = @import("',
  "",
  "fn probe(): i32 {",
  "    const member = helper.",
  "    return 0",
  "}",
  "",
].join("\n");
const broken = "fn main(): i32 {\n    return missing_name + true\n}\n";
writeFileSync(join(dir, "helper.va"), helper);
writeFileSync(join(dir, "main.va"), main);
writeFileSync(join(dir, "broken.va"), broken);
writeFileSync(join(dir, "scratch.va"), scratch);

// Must-consume fixture: hover names the finishers, completion marks
// them, rename rewrites the using list, and a forgotten handle
// publishes the same E0501 va check reports.
const mustConsume = `#[must_consume(using = [close, detach])]
pub struct Conn {
    pub fd: i32
}

pub fn Conn.close(self: Conn): void {
    return
}

pub fn Conn.detach(self: Conn): void {
    return
}

pub fn Conn.ping(self: Conn): i32 {
    return self.fd
}

fn use_it(conn: Conn): i32 {
    const n = conn.ping()
    conn.close()
    return n
}

fn forget(conn: Conn): void {
    return
}
`;
writeFileSync(join(dir, "must_consume.va"), mustConsume);
const imports = 'const fmt = @import("fmt")\nconst helper = @import("./helper")\n\nfn main(): i32 {\n    return helper.add(1, 2)\n}\n';
writeFileSync(join(dir, "imports.va"), imports);
// Definition matrix fixtures: repeated names across functions, inferred
// receiver types, re-exports, shorthand variants, and a folder whose
// name needs percent-encoding in its URI.
const defsHelper = `pub struct Point {
    pub x: i32,
    pub y: i32
}

pub fn make_point(): Point {
    return Point { x: 1, y: 2 }
}

pub fn sum(self: *Point): i32 {
    return self.x + self.y
}

pub enum Shade { Dark, Light }

pub const answer: i32 = 42

pub type PointAlias = Point
`;
const defsText = `const fmt = @import("fmt")
const collections = @import("collections")
const helper = @import("./defs_helper")
const mid = @import("./mid")

struct Local {
    pub x: i32,
    pub y: i32
}

struct Rect {
    pub origin: Local,
    pub w: i32
}

enum Color { Red, Green, Blue }

enum Mood { Green, Calm }

enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Unit
}

type LocalAlias = Local

const top_value: i32 = 7

fn local_fn(v: i32): i32 {
    return v + top_value
}

fn scaled(factor: i32): i32 {
    return factor * 2
}

fn make_local(): Local {
    return Local { x: 1, y: 2 }
}

fn sum_local(self: *Local): i32 {
    return self.x + self.y
}

fn first(value: i32): i32 {
    const shared = value + 1
    return shared
}

fn second(value: i32): i32 {
    const shared = value + 2
    return shared
}

fn shadow(): i32 {
    const top_value = 1
    return top_value
}

fn pick(): Color {
    return .Green
}

fn boom(): void {
    panic("boom")
}

fn main(): i32 {
    var p = Local { x: 40, y: 2 }
    const q: Local = Local { x: 1, y: 2 }
    const r = make_local()
    const hp = helper.make_point()
    const hp2: helper.Point = helper.Point { x: 3, y: 4 }
    const rect = Rect { origin: Local { x: 5, y: 6 }, w: 7 }
    const alias_p: LocalAlias = Local { x: 5, y: 6 }
    const anon: Local = { x: 9, y: 10 }
    const locals_list = [Local { x: 1, y: 2 }]
    const maybe_p: ?Local = p
    const c = Color.Red
    const c2: Color = .Green
    const c3: Mood = .Calm
    const shade = helper.Shade.Dark
    var total = local_fn(p.x) + q.y + r.x + hp.y + hp2.x
    total += p.sum_local()
    total += hp.sum()
    total += rect.origin.x + alias_p.x + helper.answer + top_value
    total += scaled(factor: 3)
    total += make_local().x + locals_list[0].y + (p).x + maybe_p.?.x
    total += anon.x + mid.inner.answer
    const rp = mid.inner.make_point()
    total += rp.x
    const named = Local { x: total, y: 1 }
    for item in 0..3 {
        total += item
    }
    const shape = Shape.Rect(w: 2.0, h: 3.0)
    switch shape {
        case Shape.Rect => |w, h| { total += i32(w) }
        case Shape.Circle => |radius| { total += i32(radius) }
        case Shape.Unit { total += 0 }
    }
    switch total {
        case n if n > 0 { total += n }
        case 0 { total += 0 }
        else { total += 1 }
    }
    switch p {
        case Local { x: px, y: py } { total += px + py }
    }
    const maybe: ?i32 = 5
    if (maybe) |present| {
        total += present
    }
    var maybe2: ?i32 = 3
    while (maybe2) |wv| {
        total += wv
        maybe2 = null
    }
    const add = fn(delta: i32): i32 {
        return delta + total
    }
    total += add(1)
    var buf: [4]i32
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    _ = xs.push(1)
    total += i32(xs.len())
    const off = @offset_of(Local, y)
    const size = @size_of(Local)
    const raw: *u8 = unsafe { @ptr_cast(&p) }
    _ = fmt.println("{} {} {}", [total, size, c])
    _ = collections.List
    return total + named.x + i32(c2) + i32(c3) + i32(shade) + i32(off)
}
`;
const mid = 'pub const inner = @import("./defs_helper")\n';
const badIntrinsic = "fn main(): i32 {\n    return @frobnicate(1)\n}\n";
const rejectedIntrinsic = "fn main(): usize {\n    return @atomic_lock_free(i32)\n}\n";
writeFileSync(join(dir, "defs_helper.va"), defsHelper);
writeFileSync(join(dir, "defs.va"), defsText);
writeFileSync(join(dir, "mid.va"), mid);

// Inferred-type fixture: unannotated bindings of every common shape,
// annotated arrays with literal and comptime-const lengths, and an
// unknown binding that must not produce a bogus hint.
const typesText = `const fmt = @import("fmt")
const collections = @import("collections")
const helper = @import("./helper")

enum(error) ParseError { Bad }

comptime const size = 3
const top = 42
const greeting = "hello"
const scores = [10, 20, 12]
const grid = [[1, 2], [3, 4]]
const fixed: [3]i32 = [1, 2, 3]
const sized: [size]i32 = [1, 2, 3]
const annotated: i32 = 7

fn maybe(): ?i32 { return 1 }
fn parse(): i32 | ParseError { return 1 }
fn inferred() { return 1 }

fn main(): i32 {
    var total = 0
    const point = helper.Point { x: 1, y: 2 }
    const made = helper.add(point.x, point.y)
    const opt = maybe()
    const parsed = parse()
    const slice = scores[0..2]
    var buf: [4]i32 = [0, 0, 0, 0]
    const xs = collections.FixedList(i32).on_buf(buf[0..4])
    const pair = [1, "a"]
    const [first, second] = pair
    const add_base = fn(x: i32): i32 { return x + total }
    const rec = { x: 1, y: "a" }
    const span = 0..3
    for value in scores { total += value }
    fmt.println("{total} {greeting} {first} {second}")
    return total + made + annotated + fixed[0] + sized[0] + grid[0][0] + inferred()
}
`;
writeFileSync(join(dir, "types.va"), typesText);
// Parameter-name hint fixture: local, imported, stdlib, method, generic,
// closure, and fmt calls, plus the shapes that must stay hint-free.
const argsText = `const fmt = @import("fmt")
const io = @import("io")
const backdrop = @import("backdrop")
const collections = @import("collections")
const helper = @import("./helper")

struct Counter {
    pub n: i32
}

fn bump(self: *Counter, by: i32): i32 {
    self.n += by
    return self.n
}

fn area(Point { x, y }: helper.Point): i32 {
    return x * y
}

fn clamp(value: i32, lo: i32, hi: i32): i32 {
    if value < lo { return lo }
    if value > hi { return hi }
    return value
}

fn total(base: i32, ...xs: i32): i32 {
    var sum = base
    for x in xs { sum += x }
    return sum
}

fn only_rest(...values: str): i32 {
    return i32(values.len)
}

fn sum_generic(T: type, ...xs: T): T {
    return xs[0]
}

fn pattern_total(...Point { x, y }: helper.Point): i32 {
    return x + y
}

fn add_all(self: *Counter, ...amounts: i32): i32 {
    for amount in amounts { self.n += amount }
    return self.n
}

fn apply_rest(f: fn(...nums: i32): i32): i32 {
    return f(1, 2)
}

fn same_name_rest(): i32 {
    const xs = 9
    return total(100, xs, 2)
}

fn spread_same_name(): i32 {
    const xs: []i32 = [1]
    return total(100, ...xs)
}

extern "c" fn va_printf(format: [*:0]u8, ...): i32

enum Tint { Crimson, Azure }

enum(error) LoadError { Missing, Denied }

fn tint_count(...tints: Tint): i32 {
    return i32(tints.len)
}

fn error_count(...errors: LoadError): i32 {
    return i32(errors.len)
}

fn apply(f: fn(amount: i32): i32, amount: i32): i32 {
    return f(amount)
}

fn main(): i32 {
    var buf: [4]i32 = [0, 0, 0, 0]
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    var counter = Counter { n: 40 }
    const bumped = counter.bump(3)
    _ = xs.push(42)
    const a = 1
    const b = 2
    const c = helper.add(a, b)
    const d = helper.add(10, 20)
    const e = helper.add(b: 30, a: 40)
    const f = clamp(15, 0, 10)
    const g = total(100, 1, 2, 3)
    const h = clamp(helper.add(1, 2), 0, 10)
    const p = helper.Point { x: 3, y: 4 }
    const s = area(p)
    fmt.println("{}", [d])
    _ = fmt.write(backdrop.root(), io.stdout(), "{}", [d])
    const inc = fn(amount: i32): i32 { return amount + 1 }
    const i = apply(inc, 5)
    const j = inc(6)
    const inc2 = fn(amount: i32) { return amount + 2 }
    const k = inc2(7)
    const ys: []i32 = [7, 8]
    const spread = total(100, ...ys)
    const only = only_rest("x", "y")
    const named_rest = total(base: 100, 4, 5)
    const interleaved = total(4, base: 100, 5)
    const generic_rest = sum_generic(i32, 3, 4)
    const pattern_rest = pattern_total(p, p)
    const method_rest = counter.add_all(10, 20)
    const closure_rest = fn(...nums: i32): i32 { return nums[0] }
    const closure_call = closure_rest(11, 22)
    const applied_rest = apply_rest(closure_rest)
    unsafe { _ = va_printf("hi", 1, 2) }
    const qualified_tints = tint_count(Tint.Crimson, Tint.Azure)
    const shorthand_tints = tint_count(.Crimson, .Azure)
    const error_values = error_count(LoadError.Missing, .Denied)
    return k + bumped + c + d + e + f + g + h + s + i + j + i32(xs.len) + spread + only + named_rest + interleaved + generic_rest + pattern_rest + method_rest + closure_call + applied_rest + same_name_rest() + spread_same_name() + qualified_tints + shorthand_tints + error_values
}

fn inferred_ret() {
    return 7
}

fn array_ret() {
    return [1, 2, 3]
}

fn point_ret() {
    return helper.Point { x: 1, y: 2 }
}

enum(error) RetError { Bad }

fn union_ret() {
    const value: i32 | RetError = 1
    return value
}

fn void_ret() {
    _ = fmt.println("done")
}

fn annotated_ret(): i32 {
    return 9
}
`;
writeFileSync(join(dir, "args.va"), argsText);
writeFileSync(join(dir, "bad_intrinsic.va"), badIntrinsic);
writeFileSync(join(dir, "rejected_intrinsic.va"), rejectedIntrinsic);
mkdirSync(join(dir, "sub dir"));
writeFileSync(join(dir, "sub dir", "helper2.va"),
  "pub fn add(a: i32, b: i32): i32 {\n    return a + b\n}\n");
const spacedMainText = 'const helper2 = @import("./helper2")\n\nfn main(): i32 {\n    return helper2.add(1, 2)\n}\n';
writeFileSync(join(dir, "sub dir", "main2.va"), spacedMainText);

// Workspace references/rename fixture: a small package under ws/ where
// only lib.va and main.va are opened. unopened.va imports lib under a
// different alias, transitive.va reaches it through a re-export, and
// ignored.va / _build/stale.va must never be searched.
const wsLib = `pub struct Widget {
    pub width: i32,
    pub height: i32
}

pub struct Gadget {
    pub width: i32
}

pub enum Tint { Crimson, Azure }

pub fn combine(lhs: i32, rhs: i32): i32 {
    return lhs + rhs
}

pub fn make_widget(): Widget {
    return Widget { width: 1, height: 2 }
}

pub fn destructure(widget: Widget): i32 {
    switch widget {
        case Widget { width: w2, height } { return w2 + height }
    }
}
`;
const wsMid = 'pub const inner = @import("./lib")\n';
const wsUnopened = `const w = @import("./lib")

fn use_it(): i32 {
    const widget = w.Widget { width: 3, height: 4 }
    const gadget = w.Gadget { width: 9 }
    const tint = w.Tint.Crimson
    return w.combine(lhs: widget.width, rhs: gadget.width) + i32(tint)
}
`;
const wsTransitive = `const mid = @import("./mid")

fn use_it(): i32 {
    const widget = mid.inner.make_widget()
    return mid.inner.combine(widget.width, widget.height)
}
`;
const wsMain = `const fmt = @import("fmt")
const lib = @import("./lib")

fn main(): i32 {
    var tally = lib.combine(1, 2)
    const width = 5
    const widget = lib.Widget { width, height: 2 }
    {
        const tally = 99
        _ = fmt.println("{tally}")
    }
    _ = fmt.println("{tally}")
    tally += widget.height
    return tally + widget.width
}
`;
const wsIgnored = `const lib = @import("./lib")

fn use_it(): i32 {
    return lib.combine(1, 2)
}
`;
mkdirSync(join(dir, "ws", "_build"), { recursive: true });
writeFileSync(join(dir, "ws", "lib.va"), wsLib);
writeFileSync(join(dir, "ws", "mid.va"), wsMid);
writeFileSync(join(dir, "ws", "unopened.va"), wsUnopened);
writeFileSync(join(dir, "ws", "transitive.va"), wsTransitive);
writeFileSync(join(dir, "ws", "main.va"), wsMain);
writeFileSync(join(dir, "ws", "ignored.va"), wsIgnored);
writeFileSync(join(dir, "ws", "_build", "stale.va"), wsIgnored);
writeFileSync(join(dir, "ws", ".gitignore"), "ignored.va\n");


// Enum and error-enum fixture: payload and unit variants, explicit
// discriminants, a backing type, shorthand uses, switch patterns with
// payload bindings, error unions, and imported enums. The scratch
// file holds shorthand payload constructors, which the editor must
// still resolve while the user is typing them.
const enumsHelper = `/// A shade.
pub enum Shade {
    /// Dark shade.
    Dark,
    Light
}

pub enum(error) LoadError { Missing, Denied }
`;
const enumsText = `const helper = @import("./enums_helper")
const thread = @import("thread")

/// Colors.
enum Color {
    Red,
    /// The green one.
    Green = 5,
    Blue
}

enum Mood { Green, Calm }

enum Shape {
    /// A circle.
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Unit
}

enum Backed : u8 { Low = 1, High = 9 }

enum(error) ParseError { Empty, TooBig }

fn pick(): Color { return .Green }

fn take(c: Color): i32 { return i32(c) }

fn parse(n: i32): i32 | ParseError {
    if n == 0 { return ParseError.Empty }
    return n
}

fn joined(): i32 | thread.PanicError { return 1 }

fn main(): i32 {
    const a = Color.Green
    const b: Color = .Blue
    const err: ParseError = .TooBig
    const s = Shape.Circle(radius: 2.0)
    const rect = Shape.Rect(h: 2.0, w: 1.0)
    const u = Shape.Unit
    const shade = helper.Shade.Dark
    const load = helper.LoadError.Missing
    const result = parse(0)
    const j = joined()
    var total = take(.Red)
    switch s {
        case Shape.Circle => |radius| { total += i32(radius) }
        case Shape.Rect => |w, h| { total += i32(w + h) }
        case Shape.Unit { total += 0 }
    }
    switch a {
        case Color.Red { total += 1 }
        case Color.Green { total += 2 }
        case Color.Blue { total += 3 }
    }
    const maybe: ?Color = Color.Green
    if (maybe) |present| { total += i32(present) }
    switch total {
        case n if n > 0 { total += n }
        else { total += 1 }
    }
    if @is_error(result) {
        switch result {
            case ParseError.Empty { total += 10 }
            case ParseError.TooBig { total += 20 }
        }
    }
    const rect_total = switch rect {
        case Shape.Rect => |rw, rh| { i32(rw + rh) }
        case Shape.Circle => |rr| { i32(rr) }
        case Shape.Unit { 0 }
    }
    return total + rect_total + i32(b) + i32(err) + i32(u) + i32(shade) + i32(load)
}
`;
const enumsScratch = `enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Unit
}

fn make(): Shape { return .Circle(radius: 1.0) }

fn probe(): i32 {
    const member = Shape.
    return 0
}
`;
writeFileSync(join(dir, "enums_helper.va"), enumsHelper);
writeFileSync(join(dir, "enums.va"), enumsText);
writeFileSync(join(dir, "enums_scratch.va"), enumsScratch);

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
    const header = buffer.subarray(0, headerEnd).toString("ascii");
    const match = /Content-Length: (\d+)/i.exec(header);
    if (!match) throw new Error(`bad LSP header: ${header}`);
    const length = Number(match[1]);
    if (buffer.length < headerEnd + 4 + length) return;
    const body = buffer
      .subarray(headerEnd + 4, headerEnd + 4 + length)
      .toString("utf8");
    buffer = buffer.subarray(headerEnd + 4 + length);
    const msg = JSON.parse(body);
    if (msg.id !== undefined && pending.has(msg.id)) {
      pending.get(msg.id)(msg);
      pending.delete(msg.id);
    } else {
      notifications.push(msg);
    }
  }
});
let stderr = "";
server.stderr.on("data", (c) => (stderr += c));

function send(msg) {
  const body = JSON.stringify(msg);
  server.stdin.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
}
function request(method, params) {
  const id = nextId++;
  return new Promise((resolvePromise, reject) => {
    const timer = setTimeout(
      () => reject(new Error(`timeout waiting for ${method}`)), 15000);
    pending.set(id, (msg) => {
      clearTimeout(timer);
      if (msg.error) reject(new Error(`${method}: ${JSON.stringify(msg.error)}`));
      else resolvePromise(msg.result);
    });
    send({ jsonrpc: "2.0", id, method, params });
  });
}
const notify = (method, params) => send({ jsonrpc: "2.0", method, params });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let passed = 0;
function check(name, condition, detail = "") {
  if (!condition) throw new Error(`FAIL ${name} ${detail}`);
  passed += 1;
  console.log(`ok - ${name}`);
}
const pos = (line, character) => ({ line, character });
const at = (textDocument, line, character, extra = {}) => ({
  textDocument,
  position: pos(line, character),
  ...extra,
});

try {
  const init = await request("initialize", {
    processId: process.pid,
    rootUri: pathToFileURL(dir).href,
    capabilities: {},
  });
  const caps = init.capabilities;
  for (const key of [
    "hoverProvider", "definitionProvider", "typeDefinitionProvider",
    "referencesProvider", "renameProvider", "completionProvider",
    "signatureHelpProvider", "documentSymbolProvider",
    "workspaceSymbolProvider", "documentHighlightProvider",
    "foldingRangeProvider", "selectionRangeProvider",
    "semanticTokensProvider", "documentFormattingProvider",
    "codeActionProvider", "inlayHintProvider",
  ]) {
    check(`capability ${key}`, Boolean(caps[key]), JSON.stringify(caps[key]));
  }
  check("completion trigger dot", caps.completionProvider.triggerCharacters.includes("."));
  check(
    "semantic legend",
    caps.semanticTokensProvider.legend.tokenTypes[0] === "keyword" &&
      caps.semanticTokensProvider.legend.tokenTypes.includes("namespace"),
  );
  check("prepareRename advertised", caps.renameProvider.prepareProvider === true);
  // Capability audit: the advertised set is exactly the handled set.
  // No fake capabilities, and nothing handled goes unadvertised.
  const expectedCaps = [
    "callHierarchyProvider", "codeActionProvider", "codeLensProvider",
    "completionProvider", "declarationProvider", "definitionProvider",
    "documentFormattingProvider", "documentHighlightProvider",
    "documentLinkProvider", "documentOnTypeFormattingProvider",
    "documentRangeFormattingProvider", "documentSymbolProvider",
    "foldingRangeProvider", "hoverProvider", "implementationProvider",
    "inlayHintProvider", "positionEncoding", "referencesProvider",
    "renameProvider", "selectionRangeProvider", "semanticTokensProvider",
    "signatureHelpProvider", "textDocumentSync", "typeDefinitionProvider",
    "workspace", "workspaceSymbolProvider",
  ];
  check("advertised capabilities are exactly the handled set",
    JSON.stringify(Object.keys(caps).sort()) === JSON.stringify(expectedCaps),
    Object.keys(caps).sort().join(","));
  check("incremental sync advertised", caps.textDocumentSync.change === 2);
  check("completion resolve advertised", caps.completionProvider.resolveProvider === true);
  check("code lens resolve advertised", caps.codeLensProvider.resolveProvider === true);
  check("semantic range and delta advertised",
    caps.semanticTokensProvider.range === true &&
      caps.semanticTokensProvider.full.delta === true);
  check("code action kinds advertised",
    ["quickfix", "refactor.extract", "refactor.inline", "source.fixAll",
     "source.format", "source.organizeImports"].every(
      (kind) => caps.codeActionProvider.codeActionKinds.includes(kind)),
    JSON.stringify(caps.codeActionProvider.codeActionKinds));
  check("workspace folder changes advertised",
    caps.workspace.workspaceFolders.supported === true &&
      caps.workspace.workspaceFolders.changeNotifications === true);
  notify("initialized", {});

  for (const [name, text] of [["helper.va", helper], ["main.va", main], ["broken.va", broken], ["scratch.va", scratch], ["imports.va", imports], ["defs_helper.va", defsHelper], ["defs.va", defsText], ["mid.va", mid], ["types.va", typesText], ["args.va", argsText], ["bad_intrinsic.va", badIntrinsic], ["rejected_intrinsic.va", rejectedIntrinsic], ["sub dir/helper2.va", readFileSync(join(dir, "sub dir", "helper2.va"), "utf8")], ["sub dir/main2.va", spacedMainText], ["ws/lib.va", wsLib], ["ws/main.va", wsMain], ["enums_helper.va", enumsHelper], ["enums.va", enumsText], ["enums_scratch.va", enumsScratch], ["must_consume.va", mustConsume]]) {
    notify("textDocument/didOpen", {
      textDocument: { uri: uri(name), languageId: "va", version: 1, text },
    });
  }
  await sleep(500);
  const brokenDiag = notifications.find(
    (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("broken.va"),
  );
  check("diagnostics on broken file", brokenDiag?.params.diagnostics.length > 0,
    JSON.stringify(brokenDiag));


  const mcDoc = { uri: uri("must_consume.va") };
  // Diagnostics are debounced and this file type-checks slower than
  // the broken one; wait for its E0501 rather than a fixed sleep.
  for (let waited = 0; waited < 10000; waited += 100) {
    const ready = notifications.some(
      (n) => n.method === "textDocument/publishDiagnostics" &&
        n.params.uri === uri("must_consume.va") &&
        n.params.diagnostics.some((d) => d.code === "E0501"),
    );
    if (ready) break;
    await sleep(100);
  }
  const mcDiag = notifications.find(
    (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("must_consume.va"),
  );
  check("must-consume forgotten handle publishes E0501",
    mcDiag?.params.diagnostics.some((d) => d.code === "E0501"),
    JSON.stringify(mcDiag));
  const mcHover = await request("textDocument/hover", at(mcDoc, 1, 13));
  check("must-consume hover lists finishers",
    JSON.stringify(mcHover).includes("Must-consume") &&
      JSON.stringify(mcHover).includes("`close`") &&
      JSON.stringify(mcHover).includes("`detach`"),
    JSON.stringify(mcHover));
  const finisherHover = await request("textDocument/hover", at(mcDoc, 5, 14));
  check("finisher hover names the type it finishes",
    JSON.stringify(finisherHover).includes("Finishes a must-consume `Conn`"),
    JSON.stringify(finisherHover));
  const mcCompletion = await request("textDocument/completion", at(mcDoc, 19, 9));
  const mcItems = mcCompletion?.items ?? mcCompletion ?? [];
  check("completion offers finishers marked as such",
    mcItems.some((i) => i.label === "close" && i.detail.includes("finishes must-consume Conn")) &&
      mcItems.some((i) => i.label === "detach" && i.detail.includes("finishes must-consume Conn")) &&
      mcItems.some((i) => i.label === "ping" && !i.detail.includes("finishes must-consume")),
    JSON.stringify(mcItems));
  const mcRename = await request("textDocument/rename",
    at(mcDoc, 5, 14, { newName: "shutdown" }));
  const mcEdits = mcRename?.changes?.[uri("must_consume.va")] ?? [];
  check("renaming a finisher rewrites the using list",
    mcEdits.some((e) => e.range.start.line === 0 && e.newText === "shutdown") &&
      mcEdits.some((e) => e.range.start.line === 5 && e.newText === "shutdown") &&
      mcEdits.some((e) => e.range.start.line === 19 && e.newText === "shutdown"),
    JSON.stringify(mcRename));

  const mainDoc = { uri: uri("main.va") };
  // Line 4 (0-based): "    const total = helper.add(p.x, p.y)"; add starts col 25.
  const hover = await request("textDocument/hover", at(mainDoc, 4, 26));
  check("hover shows signature and doc",
    JSON.stringify(hover).includes("add") && JSON.stringify(hover).includes("Adds two numbers"),
    JSON.stringify(hover));

  const definition = await request("textDocument/definition", at(mainDoc, 4, 26));
  const defs = Array.isArray(definition) ? definition : [definition];
  check("definition jumps cross-file to helper.va",
    defs[0]?.uri === uri("helper.va") && defs[0]?.range.start.line === 1,
    JSON.stringify(definition));

  // Cursor on p in "helper.add(p.x, p.y)": type is helper.Point.
  const typeDef = await request("textDocument/typeDefinition", at(mainDoc, 4, 29));
  const typeDefs = Array.isArray(typeDef) ? typeDef : [typeDef];
  check("type definition resolves", typeDefs[0]?.uri === uri("helper.va"),
    JSON.stringify(typeDef));

  const plain = await request("textDocument/completion", at(mainDoc, 4, 11));
  const plainItems = Array.isArray(plain) ? plain : plain.items;
  check("plain completion has keywords with snippets",
    plainItems.some((i) => i.label === "fn" && i.insertTextFormat === 2),
    JSON.stringify(plainItems.slice(0, 5)));

  // Scratch line 4 ends "helper." (length 27): member completion.
  const member = await request("textDocument/completion", at({ uri: uri("scratch.va") }, 4, 27));
  const memberItems = Array.isArray(member) ? member : member.items;
  check("member completion after dot lists module members",
    memberItems.some((i) => i.label === "add") && memberItems.some((i) => i.label === "Point"),
    JSON.stringify(memberItems.map((i) => i.label)));

  // Scratch line 1: 'const fmt = @import("' ends col 21: import-path completion.
  const importPath = await request("textDocument/completion", at({ uri: uri("scratch.va") }, 1, 21));
  const importItems = Array.isArray(importPath) ? importPath : importPath.items;
  check("import-path completion lists stdlib packages",
    importItems.some((i) => i.label === "fmt") && importItems.some((i) => i.label === "mem"),
    JSON.stringify(importItems.map((i) => i.label)));

  // Inside helper.add( ... after first comma: line 4 col 34 is inside args.
  const signature = await request("textDocument/signatureHelp", at(mainDoc, 4, 34));
  check("signature help for imported function",
    signature?.signatures?.[0]?.label?.includes("add") &&
      signature.signatures[0].parameters.length === 2,
    JSON.stringify(signature));

  const symbols = await request("textDocument/documentSymbol", { textDocument: { uri: uri("helper.va") } });
  check("document symbols include fn and struct with fields",
    symbols.some((s) => s.name === "add") &&
      symbols.some((s) => s.name === "Point" && s.children?.some((c) => c.name === "x")),
    JSON.stringify(symbols.map((s) => s.name)));

  const workspace = await request("workspace/symbol", { query: "add" });
  check("workspace symbols find add", workspace.some((s) => s.name === "add"),
    JSON.stringify(workspace));

  const tokens = await request("textDocument/semanticTokens/full", { textDocument: mainDoc });
  check("semantic tokens non-empty, delta quintuples",
    tokens.data.length > 0 && tokens.data.length % 5 === 0,
    String(tokens.data.length));

  const folding = await request("textDocument/foldingRange", { textDocument: mainDoc });
  check("folding ranges present", Array.isArray(folding) && folding.length > 0);

  const highlight = await request("textDocument/documentHighlight", at(mainDoc, 4, 11));
  check("document highlight finds occurrences", Array.isArray(highlight) && highlight.length >= 2,
    JSON.stringify(highlight));

  const references = await request("textDocument/references",
    at({ uri: uri("helper.va") }, 1, 8, { context: { includeDeclaration: true } }));
  check("references span defining file and open importer",
    references.some((r) => r.uri === uri("helper.va")) &&
      references.some((r) => r.uri === uri("main.va")),
    JSON.stringify(references));

  const prepared = await request("textDocument/prepareRename", at(mainDoc, 4, 26));
  check("prepareRename returns a range", Boolean(prepared?.range ?? prepared?.start),
    JSON.stringify(prepared));

  const rename = await request("textDocument/rename",
    at(mainDoc, 4, 26, { newName: "sum" }));
  const changedUris = Object.keys(rename?.changes ?? {});
  check("rename edits both files",
    changedUris.includes(uri("helper.va")) && changedUris.includes(uri("main.va")),
    JSON.stringify(rename));

  const formatting = await request("textDocument/formatting", {
    textDocument: { uri: uri("helper.va") },
    options: { tabSize: 4, insertSpaces: true },
  });
  check("formatting returns edits array", Array.isArray(formatting));

  const actions = await request("textDocument/codeAction", {
    textDocument: { uri: uri("imports.va") },
    range: { start: pos(0, 0), end: pos(0, 0) },
    context: { diagnostics: [] },
  });
  check("code actions include organize imports",
    actions.some((a) => a.kind === "source.organizeImports"),
    JSON.stringify(actions.map((a) => a.kind)));


  // ---- Go-to-definition matrix ----
  // Each case clicks a needle in defs.va and expects the definition
  // in a named file on a line containing the expected text. The
  // fixture deliberately repeats names across functions and infers
  // most receiver types, which is where ctrl-click used to fail.
  const defsHelperText = readFileSync(join(dir, "defs_helper.va"), "utf8");
  const defTexts = { "defs.va": defsText, "defs_helper.va": defsHelperText };
  async function definitionAt(file, needle, offsetInNeedle) {
    const text = defTexts[file];
    const idx = text.indexOf(needle);
    if (idx < 0) throw new Error(`fixture needle not found: ${needle}`);
    const atOffset = idx + offsetInNeedle;
    const before = text.slice(0, atOffset);
    const line = before.split("\n").length - 1;
    const character = atOffset - (before.lastIndexOf("\n") + 1);
    const result = await request("textDocument/definition",
      at({ uri: uri(file) }, line, character));
    return Array.isArray(result) ? result[0] : result;
  }
  async function checkDef(name, needle, offsetInNeedle, expFile, expLine) {
    const def = await definitionAt("defs.va", needle, offsetInNeedle);
    if (expFile === null) {
      check(`definition ${name}`, !def, JSON.stringify(def));
      return;
    }
    if (!def) throw new Error(`FAIL definition ${name}: got null, want ${expFile} ${expLine ?? ""}`);
    const gotPath = decodeURIComponent(new URL(def.uri).pathname);
    let lineOk = true;
    let gotLine = "";
    if (expLine && defTexts[expFile]) {
      gotLine = defTexts[expFile].split("\n")[def.range.start.line] ?? "";
      lineOk = gotLine.includes(expLine);
    }
    check(`definition ${name}`,
      gotPath.endsWith("/" + expFile) && lineOk,
      `got ${def.uri}:${def.range.start.line} ${gotLine.trim()}`);
  }
  const defCases = [
    ["local var use", "return total + named", 7, "defs.va", "var total"],
    ["local const use", "named.x", 0, "defs.va", "const named"],
    ["parameter use", "return v + top_value", 7, "defs.va", "fn local_fn"],
    ["parameter scope in second fn", "const shared = value + 2", 15, "defs.va", "fn second"],
    ["local scope in second fn", "return shared\n}\n\nfn shadow", 7, "defs.va", "shared = value + 2"],
    ["local shadows top-level", "return top_value\n}\n\nfn pick", 7, "defs.va", "const top_value = 1"],
    ["for-loop variable", "total += item", 9, "defs.va", "for item"],
    ["switch payload binding", "i32(w)", 4, "defs.va", "|w, h|"],
    ["switch pattern binding", "total += n }", 9, "defs.va", "case n"],
    ["if capture binding", "total += present", 9, "defs.va", "|present|"],
    ["while capture binding", "total += wv", 9, "defs.va", "|wv|"],
    ["closure parameter", "return delta", 7, "defs.va", "fn(delta"],
    ["record pattern binding", "total += px", 9, "defs.va", "x: px"],
    ["record pattern field", "case Local { x: px", 13, "defs.va", "pub x"],
    ["top-level fn use", "local_fn(p.x)", 0, "defs.va", "fn local_fn"],
    ["top-level struct use", "var p = Local", 8, "defs.va", "struct Local"],
    ["top-level enum use", "Color.Red", 0, "defs.va", "enum Color"],
    ["type alias annotation", "alias_p: LocalAlias", 9, "defs.va", "type LocalAlias"],
    ["top-level const use", "+ top_value\n", 2, "defs.va", "const top_value: i32"],
    ["imported fn", "helper.make_point()", 7, "defs_helper.va", "fn make_point"],
    ["imported const", "helper.answer", 7, "defs_helper.va", "const answer"],
    ["imported type annotation", "hp2: helper.Point", 12, "defs_helper.va", "struct Point"],
    ["re-exported fn", "mid.inner.make_point()", 10, "defs_helper.va", "fn make_point"],
    ["re-exported const", "mid.inner.answer", 10, "defs_helper.va", "const answer"],
    ["import binding use goes to binding line", "helper.make_point()", 0, "defs.va", "const helper ="],
    ["import binding goes to binding line", "const helper =", 6, "defs.va", "const helper ="],
    ["import string opens file", '"./defs_helper"', 3, "defs_helper.va", null],
    ["stdlib import string opens file", '"fmt"', 1, "stdlib/fmt/lib.va", null],
    ["field access annotated", "q.y", 2, "defs.va", "pub y"],
    ["field access inferred record", "local_fn(p.x)", 11, "defs.va", "pub x"],
    ["field access inferred call", "r.x", 2, "defs.va", "pub x"],
    ["field access imported inferred", "hp.y", 3, "defs_helper.va", "pub y"],
    ["field access imported annotated", "hp2.x", 4, "defs_helper.va", "pub x"],
    ["nested field origin", "rect.origin.x", 5, "defs.va", "pub origin"],
    ["nested field leaf", "rect.origin.x", 12, "defs.va", "pub x"],
    ["field through type alias", "alias_p.x", 8, "defs.va", "pub x"],
    ["field of call result", "make_local().x", 13, "defs.va", "pub x"],
    ["field of indexed element", "locals_list[0].y", 15, "defs.va", "pub y"],
    ["field of parenthesized receiver", "(p).x", 4, "defs.va", "pub x"],
    ["field after assert-present", "maybe_p.?.x", 10, "defs.va", "pub x"],
    ["record literal field", "Local { x: 40", 8, "defs.va", "pub x"],
    ["record literal field imported", "helper.Point { x: 3", 15, "defs_helper.va", "pub x"],
    ["anonymous record field via annotation", "anon: Local = { x: 9", 16, "defs.va", "pub x"],
    ["enum variant", "Color.Red", 6, "defs.va", "enum Color"],
    ["enum variant imported", "helper.Shade.Dark", 13, "defs_helper.va", "enum Shade"],
    ["enum shorthand annotated", ".Green", 1, "defs.va", "enum Color"],
    ["enum shorthand return type", "return .Green", 8, "defs.va", "enum Color"],
    ["enum shorthand annotated Mood", "= .Calm", 3, "defs.va", "enum Mood"],
    ["variant payload field name", "Shape.Rect(w:", 11, "defs.va", "Rect(w:"],
    ["method call inferred", "p.sum_local()", 2, "defs.va", "fn sum_local"],
    ["method call imported inferred", "hp.sum()", 3, "defs_helper.va", "fn sum"],
    ["self field in method", "return self.x", 12, "defs.va", "pub x"],
    ["type annotation name", "const q: Local", 9, "defs.va", "struct Local"],
    ["named argument", "scaled(factor: 3)", 7, "defs.va", "fn scaled"],
    ["offset_of field name", "@offset_of(Local, y)", 18, "defs.va", "pub y"],
    ["generic list method", "xs.push(1)", 3, "stdlib/collections/src/list.va", null],
    ["generic list method len", "xs.len()", 3, "stdlib/collections/src/list.va", null],
    ["stdlib fmt.println", "fmt.println", 4, "stdlib/fmt/lib.va", null],
    ["stdlib collections.List", "collections.List", 12, "stdlib/collections/src/list.va", null],
    ["panic has no definition", 'panic("boom")', 0, null, null],
    ["intrinsic definition is null", "@size_of(Local)", 1, null, null],
    ["cursor at word start", "local_fn(p.x)", 0, "defs.va", "fn local_fn"],
    ["cursor at word end", "local_fn(p.x)", 8, "defs.va", "fn local_fn"],
    ["cursor at member start", "helper.answer", 7, "defs_helper.va", "const answer"],
    ["cursor at member end", "helper.answer", 13, "defs_helper.va", "const answer"],
  ];
  for (const [name, needle, off, expFile, expLine] of defCases) {
    await checkDef(name, needle, off, expFile, expLine);
  }
  // The stdlib definition URI must be normalized, with no .. segments
  // for the editor to trip over.
  const pushDef = await definitionAt("defs.va", "collections.List", 12);
  check("stdlib definition URI normalized",
    pushDef.uri.endsWith("/stdlib/collections/src/list.va") && !pushDef.uri.includes(".."),
    pushDef.uri);

  // Aliased module identification: hover names the alias target and
  // its [alias] declaration, inlay stays plain ": module", and
  // ctrl-click splits three ways: binding use to the binding line,
  // import string to the module file, member to its definition.
  {
    mkdirSync(join(dir, "aliaspkg", "src", "helpers"), { recursive: true });
    mkdirSync(join(dir, "aliaspkg", "greeter"), { recursive: true });
    writeFileSync(join(dir, "aliaspkg", "greeter", "va.toml"),
      'name = "greeter"\nentry = "lib.va"\n');
    writeFileSync(join(dir, "aliaspkg", "greeter", "lib.va"),
      "pub fn answer(): i32 { return 42 }\n");
    writeFileSync(join(dir, "aliaspkg", "src", "helpers", "index.va"),
      "pub const answer: i32 = 42\n");
    writeFileSync(join(dir, "aliaspkg", "va.toml"), [
      'name = "aliaspkg"',
      'entry = "main.va"',
      "",
      "[dependencies]",
      'greeter = { path = "greeter" }',
      "",
      "[alias]",
      'helpers = "backdrop"',
      'local = "src/helpers"',
      'greet = "greeter"',
      "",
    ].join("\n"));
    const aliasMain = [
      'const h = @import("helpers")',
      'const local = @import("local")',
      'const greet = @import("greet")',
      'const backdrop = @import("backdrop")',
      'const mid = @import("./mid")',
      "",
      "fn main(): i32 {",
      "    const bd: h.Backdrop = h.root()",
      "    const bd2: mid.inner.Backdrop = mid.inner.root()",
      "    return local.answer + greet.answer()",
      "}",
      "",
    ].join("\n");
    writeFileSync(join(dir, "aliaspkg", "main.va"), aliasMain);
    writeFileSync(join(dir, "aliaspkg", "mid.va"),
      'pub const inner = @import("helpers")\n');
    const aliasUri = uri("aliaspkg/main.va");
    notify("textDocument/didOpen", {
      textDocument: { uri: aliasUri, languageId: "va", version: 1, text: aliasMain },
    });
    await sleep(300);
    const aliasPos = (needle, off = 0) => {
      const idx = aliasMain.indexOf(needle) + off;
      const before = aliasMain.slice(0, idx);
      return [before.split("\n").length - 1, idx - (before.lastIndexOf("\n") + 1)];
    };
    const aliasHover = async (needle, off = 0) => {
      const [line, character] = aliasPos(needle, off);
      const result = await request("textDocument/hover",
        at({ uri: aliasUri }, line, character));
      return result?.contents?.value ?? "";
    };
    const aliasDef = async (needle, off = 0) => {
      const [line, character] = aliasPos(needle, off);
      const result = await request("textDocument/definition",
        at({ uri: aliasUri }, line, character));
      return Array.isArray(result) ? result[0] : result;
    };
    const expectedHoverStart = "```va\nconst h = @import(\"helpers\")\n```\n\n"
      + "Alias for `backdrop`, declared in `va.toml` `[alias]`: "
      + "`helpers = \"backdrop\"`\n\n";
    const expectedMembers =
      "Backdrop, BackdropError, CancelSource, OwnedBackdrop, root, with_cancel";
    const isAliasHover = (value) => value.startsWith(expectedHoverStart)
      && value.endsWith(expectedMembers);
    check("aliased module hover identifies alias at binding",
      isAliasHover(await aliasHover("const h", 6)),
      await aliasHover("const h", 6));
    check("aliased module hover identifies alias at use",
      isAliasHover(await aliasHover("h.Backdrop", 0)));
    check("aliased module hover identifies alias at import string",
      isAliasHover(await aliasHover('"helpers"', 2)));
    check("local folder alias hover names written target",
      (await aliasHover("const local", 6)).includes(
        "Alias for `src/helpers`, declared in `va.toml` `[alias]`: "
        + "`local = \"src/helpers\"`"));
    check("dependency alias hover names dependency",
      (await aliasHover("const greet", 6)).includes(
        "Alias for `greeter`, declared in `va.toml` `[alias]`: "
        + "`greet = \"greeter\"`"));
    check("non-aliased module hover has no alias line",
      !(await aliasHover("const backdrop", 6)).includes("Alias for"));
    check("re-exported aliased module hover identifies alias",
      (await aliasHover("mid.inner.Backdrop", 4)).includes(
        "Alias for `backdrop`"));
    const useDef = await aliasDef("h.Backdrop", 0);
    check("ctrl-click binding use goes to binding line",
      useDef?.uri === aliasUri && useDef.range.start.line === 0
        && useDef.range.start.character === 6,
      JSON.stringify(useDef));
    const stringDef = await aliasDef('"helpers"', 2);
    check("ctrl-click import string goes to module file",
      stringDef?.uri.endsWith("/stdlib/backdrop/lib.va")
        && stringDef.range.start.line === 0,
      JSON.stringify(stringDef));
    const memberDef = await aliasDef("h.Backdrop", 3);
    check("ctrl-click member goes to member definition",
      memberDef?.uri.endsWith("/stdlib/backdrop/src/backdrop.va"),
      JSON.stringify(memberDef));
    const aliasHints = await request("textDocument/inlayHint", {
      textDocument: { uri: aliasUri },
      range: { start: pos(0, 0), end: pos(11, 0) },
    });
    check("aliased import inlay stays plain module",
      aliasHints.filter((hint) => hint.position.line < 5)
        .every((hint) => hint.label === ": module")
        && aliasHints.some((hint) => hint.position.line === 0),
      JSON.stringify(aliasHints));
    const aliasScratch = 'const x = @import("';
    writeFileSync(join(dir, "aliaspkg", "scratch.va"), aliasScratch);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("aliaspkg/scratch.va"), languageId: "va",
        version: 1, text: aliasScratch },
    });
    await sleep(200);
    const aliasCompletion = await request("textDocument/completion",
      at({ uri: uri("aliaspkg/scratch.va") }, 0, aliasScratch.length));
    const aliasItems = aliasCompletion.items ?? aliasCompletion;
    check("import completion alias detail names target",
      aliasItems.find((i) => i.label === "helpers")?.detail === "alias of backdrop"
        && aliasItems.find((i) => i.label === "local")?.detail === "alias of src/helpers"
        && aliasItems.find((i) => i.label === "greet")?.detail === "alias of greeter",
      JSON.stringify(aliasItems.filter((i) =>
        ["helpers", "local", "greet"].includes(i.label))));
  }
  // Rename may start from a record field name: occurrence search
  // covers record literal fields.
  {
    const text = defsText;
    const idx = text.indexOf("Local { x: 40") + 8;
    const before = text.slice(0, idx);
    const line = before.split("\n").length - 1;
    const character = idx - (before.lastIndexOf("\n") + 1);
    const preparedField = await request("textDocument/prepareRename",
      at({ uri: uri("defs.va") }, line, character));
    check("prepareRename accepts record field name",
      preparedField?.placeholder === "x" &&
        preparedField?.range?.start?.line === line &&
        preparedField?.range?.start?.character === character,
      JSON.stringify(preparedField));
  }

  // Imported function from a folder whose name needs percent-encoding.
  {
    const spacedMain = readFileSync(join(dir, "sub dir", "main2.va"), "utf8");
    const idx = spacedMain.indexOf("helper2.add") + 8;
    const before = spacedMain.slice(0, idx);
    const line = before.split("\n").length - 1;
    const character = idx - (before.lastIndexOf("\n") + 1);
    const spacedDef = await request("textDocument/definition",
      at({ uri: uri("sub dir/main2.va") }, line, character));
    const spaced = Array.isArray(spacedDef) ? spacedDef[0] : spacedDef;
    check("definition in percent-encoded path",
      spaced?.uri === uri("sub dir/helper2.va") && spaced?.range.start.line === 0,
      JSON.stringify(spacedDef));
  }

  // ---- Intrinsics ----
  check("completion trigger @", caps.completionProvider.triggerCharacters.includes("@"));
  const expectedIntrinsics = [
    "align_cast", "align_of", "bit_cast", "byte_swap", "clz", "ctz",
    "import", "int_cast", "is_any_bits_valid", "is_error",
    "is_zero_valid", "name_of", "offset_of", "pop_count",
    "ptr_cast", "reduce_add", "reduce_and", "reduce_max", "reduce_min",
    "reduce_mul", "reduce_or", "reduce_xor", "rotate_left",
    "rotate_right", "select", "shuffle",
    "size_of", "splat",
    "truncate", "type_info", "unaligned_load", "unaligned_store",
    "unchecked_index", "variant_of", "vec_load", "vec_store",
    "volatile_load", "volatile_store",
  ];
  {
    // Cross-check the catalogue against the type checker source of
    // truth, when the test runs inside the repository.
    const opsPath = resolve(here, "..", "..", "..", "src", "hir", "typeck", "typeck_ops.ml");
    let ops = "";
    try { ops = readFileSync(opsPath, "utf8"); } catch { ops = ""; }
    if (ops) {
      check("intrinsic catalogue matches type checker source",
        expectedIntrinsics.every((name) => ops.includes(`"${name}"`)),
        "a catalogued intrinsic is not named in typeck_ops.ml");
    }
  }
  {
    const text = defsText;
    const idx = text.indexOf("const size = @") + "const size = @".length;
    const before = text.slice(0, idx);
    const line = before.split("\n").length - 1;
    const character = idx - (before.lastIndexOf("\n") + 1);
    const items = await request("textDocument/completion",
      at({ uri: uri("defs.va") }, line, character));
    const list = Array.isArray(items) ? items : items.items;
    const labels = list.map((i) => i.label).sort();
    check("intrinsic completion lists the closed set",
      JSON.stringify(labels) === JSON.stringify(expectedIntrinsics),
      JSON.stringify(labels));
    check("intrinsic completion is lean with signature and snippet",
      list.every((i) => i.detail.includes("@" + i.label)
        && i.documentation === undefined
        && i.insertTextFormat === 2 && i.insertText.includes("$1")),
      JSON.stringify(list[0]));
    const ptrCast = list.find((i) => i.label === "ptr_cast");
    const resolvedPtrCast = await request("completionItem/resolve", ptrCast);
    check("unsafe intrinsic resolve documentation says unsafe",
      resolvedPtrCast.documentation.value.includes("unsafe")
        && resolvedPtrCast.detail === ptrCast.detail,
      JSON.stringify(resolvedPtrCast));
  }
  async function hoverAt(needle, offsetInNeedle) {
    const text = defsText;
    const idx = text.indexOf(needle) + offsetInNeedle;
    const before = text.slice(0, idx);
    const line = before.split("\n").length - 1;
    const character = idx - (before.lastIndexOf("\n") + 1);
    return request("textDocument/hover", at({ uri: uri("defs.va") }, line, character));
  }
  const sizeHover = await hoverAt("@size_of(Local)", 2);
  check("hover on @size_of", JSON.stringify(sizeHover).includes("@size_of(T: type): usize"),
    JSON.stringify(sizeHover));
  const ptrHover = await hoverAt("@ptr_cast(&p)", 2);
  check("hover on unsafe @ptr_cast",
    JSON.stringify(ptrHover).includes("@ptr_cast") &&
      JSON.stringify(ptrHover).includes("unsafe"),
    JSON.stringify(ptrHover));
  const importHover = await hoverAt('@import("fmt")', 2);
  check("hover on @import", JSON.stringify(importHover).includes("@import"),
    JSON.stringify(importHover));
  {
    const text = defsText;
    const idx = text.indexOf("@offset_of(Local, ") + "@offset_of(Local, ".length;
    const before = text.slice(0, idx);
    const line = before.split("\n").length - 1;
    const character = idx - (before.lastIndexOf("\n") + 1);
    const sig = await request("textDocument/signatureHelp",
      at({ uri: uri("defs.va") }, line, character));
    check("signature help inside intrinsic call",
      sig?.signatures?.[0]?.label?.includes("@offset_of") &&
        sig.signatures[0].parameters.length === 2 &&
        sig.activeParameter === 1,
      JSON.stringify(sig));
  }
  const badDiag = notifications.find(
    (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("bad_intrinsic.va"),
  );
  check("unknown intrinsic diagnostic",
    badDiag?.params.diagnostics.some((d) => d.message.includes("unknown intrinsic")),
    JSON.stringify(badDiag));
  const rejectedDiag = notifications.find(
    (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("rejected_intrinsic.va"),
  );
  check("rejected intrinsic diagnostic",
    rejectedDiag?.params.diagnostics.some((d) => d.message.includes("unknown intrinsic")),
    JSON.stringify(rejectedDiag));

  // Intrinsic signatures are complete: typed parameters and an
  // explicit return type on every catalogue entry, in completion
  // detail, hover, and signature help alike.
  {
    const cataloguePath = resolve(here, "..", "..", "..", "src", "driver",
      "driver_lsp_intrinsics.ml");
    let catalogue = "";
    try { catalogue = readFileSync(cataloguePath, "utf8"); } catch { catalogue = ""; }
    if (catalogue) {
      const signatures = [...catalogue.matchAll(/~signature:\s*"([^"]+)"/g)]
        .map((m) => m[1]);
      check("every intrinsic signature has typed params and a return type",
        signatures.length === expectedIntrinsics.length
          && signatures.every((sig) => /^@[a-z_]+\(.*: .+\): .+$/.test(sig)),
        JSON.stringify(signatures));
    }
    const text = defsText;
    const idx = text.indexOf("const size = @") + "const size = @".length;
    const before = text.slice(0, idx);
    const line = before.split("\n").length - 1;
    const character = idx - (before.lastIndexOf("\n") + 1);
    const items = await request("textDocument/completion",
      at({ uri: uri("defs.va") }, line, character));
    const list = Array.isArray(items) ? items : items.items;
    check("intrinsic completion detail shows typed signature with return type",
      list.every((i) => /^@[a-z_]+\(.*: .+\): .+$/.test(i.detail)),
      JSON.stringify(list.map((i) => i.detail)));
    const clzItem = list.find((i) => i.label === "clz");
    check("clz signature is typed with return type",
      clzItem?.detail === "@clz(x: T): T", JSON.stringify(clzItem));
    const typeInfoItem = list.find((i) => i.label === "type_info");
    check("type_info signature names its record result",
      typeInfoItem?.detail === "@type_info(T: type): { size: usize, align: usize }",
      JSON.stringify(typeInfoItem));
    const sizeHover2 = await hoverAt("@size_of(Local)", 2);
    check("hover on @size_of shows typed parameter",
      JSON.stringify(sizeHover2).includes("@size_of(T: type): usize"),
      JSON.stringify(sizeHover2));

    const hintsText = 'const fmt = @import("fmt")\n\nenum Color { Red, Green, Blue }\n\nstruct Point {\n    pub x: i32,\n    pub y: i32\n}\n\nfn main(): i32 {\n    const value: u32 = 5\n    const rotated = @rotate_left(value, 3)\n    const color = Color.Green\n    const name = @name_of(color)\n    const off = @offset_of(Point, y)\n    const x: u32 = 1\n    const zeros = @clz(x)\n    _ = fmt.println("{} {} {}", [rotated, name, off])\n    return i32(zeros)\n}\n';
    writeFileSync(join(dir, "intrinsics_hints.va"), hintsText);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("intrinsics_hints.va"), languageId: "va", version: 1, text: hintsText },
    });
    await sleep(300);
    const hintList = await request("textDocument/inlayHint", {
      textDocument: { uri: uri("intrinsics_hints.va") },
      range: { start: pos(0, 0), end: pos(30, 0) },
    });
    const hintAt = (needle, offsetInNeedle) => {
      const index = hintsText.indexOf(needle) + offsetInNeedle;
      const beforeText = hintsText.slice(0, index);
      const line = beforeText.split("\n").length - 1;
      const character = index - (beforeText.lastIndexOf("\n") + 1);
      return hintList.find((h) => h.position.line === line
        && h.position.character === character);
    };
    check("intrinsic inlay hint names first rotate_left parameter",
      hintAt("@rotate_left(value", 13)?.label === "x:"
        && hintAt("@rotate_left(value", 13)?.kind === 2,
      JSON.stringify(hintList));
    check("intrinsic inlay hint names second rotate_left parameter",
      hintAt("value, 3)", 7)?.label === "n:", JSON.stringify(hintList));
    check("intrinsic inlay hint names name_of parameter",
      hintAt("@name_of(color)", 9)?.label === "decl:",
      JSON.stringify(hintList));
    check("intrinsic inlay hints name offset_of type and field",
      hintAt("@offset_of(Point", 11)?.label === "T:"
        && hintAt("Point, y)", 7)?.label === "field:",
      JSON.stringify(hintList));
    check("no intrinsic inlay hint for @import path",
      hintAt('@import("fmt")', 8) === undefined, JSON.stringify(hintList));
    check("no intrinsic inlay hint when argument spells parameter name",
      hintAt("@clz(x)", 5) === undefined, JSON.stringify(hintList));
    const rotateIdx = hintsText.indexOf("@rotate_left(value, ") + "@rotate_left(value, ".length;
    const rotateBefore = hintsText.slice(0, rotateIdx);
    const rotateSig = await request("textDocument/signatureHelp",
      at({ uri: uri("intrinsics_hints.va") },
        rotateBefore.split("\n").length - 1,
        rotateIdx - (rotateBefore.lastIndexOf("\n") + 1)));
    check("signature help shows typed intrinsic parameters",
      rotateSig?.signatures?.[0]?.label === "@rotate_left(x: T, n: integer): T"
        && rotateSig.signatures[0].parameters.map((p) => p.label).join(",")
          === "x: T,n: integer"
        && rotateSig.activeParameter === 1,
      JSON.stringify(rotateSig));
    const nameIdx = hintsText.indexOf("@name_of(color)") + 2;
    const nameBefore = hintsText.slice(0, nameIdx);
    const nameHover = await request("textDocument/hover",
      at({ uri: uri("intrinsics_hints.va") },
        nameBefore.split("\n").length - 1,
        nameIdx - (nameBefore.lastIndexOf("\n") + 1)));
    check("hover on @name_of shows typed signature",
      JSON.stringify(nameHover).includes("@name_of(decl: declaration): str"),
      JSON.stringify(nameHover));
  }

  // The panic family: compiler-known, no declaration, no import.
  // Hover, signature help, and completion come from the catalogue;
  // definition stays null, and a user declaration shadows the name.
  {
    const panicText = [
      "fn check(ok: bool): i32 {",
      '    assert(ok, "must hold")',
      '    debug_assert(ok, "debug only")',
      '    if (!ok) { panic("broken") }',
      "    return 0",
      "}",
      "fn impossible(): i32 {",
      "    unreachable",
      "}",
      'test "asserts" {',
      '    assert(1 + 1 == 2, "math")',
      "}",
      "struct Holder {",
      "    pub assert: i32",
      "}",
      "fn field(h: Holder): i32 {",
      "    return h.assert",
      "}",
      "",
    ].join("\n");
    writeFileSync(join(dir, "panic_family.va"), panicText);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("panic_family.va"), languageId: "va", version: 1, text: panicText },
    });
    await sleep(300);
    const panicAt = (needle, offsetInNeedle) => {
      const index = panicText.indexOf(needle) + offsetInNeedle;
      const before = panicText.slice(0, index);
      return at({ uri: uri("panic_family.va") },
        before.split("\n").length - 1,
        index - (before.lastIndexOf("\n") + 1));
    };
    const hoverCases = [
      ["hover on assert shows signature", "assert(ok", 1,
        "fn assert(cond: bool, msg: str): void"],
      ["hover on debug_assert shows signature", "debug_assert(ok", 1,
        "fn debug_assert(cond: bool, msg: str): void"],
      ["hover on panic shows signature", 'panic("broken")', 1,
        "fn panic(msg: str): never"],
      ["hover on unreachable shows type", "    unreachable", 5,
        "unreachable: never"],
      ["hover on assert in test body", "assert(1 + 1", 1,
        "fn assert(cond: bool, msg: str): void"],
    ];
    for (const [name, needle, off, signature] of hoverCases) {
      const hover = await request("textDocument/hover", panicAt(needle, off));
      check(name,
        hover?.contents?.value?.includes("```va\n" + signature + "\n```"),
        JSON.stringify(hover));
    }
    const fieldHover = await request("textDocument/hover",
      panicAt("return h.assert", 10));
    check("hover on field named assert is not the builtin",
      !JSON.stringify(fieldHover).includes("fn assert(cond"),
      JSON.stringify(fieldHover));
    const assertSig = await request("textDocument/signatureHelp",
      panicAt("assert(ok, ", 11));
    check("signature help inside assert call",
      assertSig?.signatures?.[0]?.label
        === "fn assert(cond: bool, msg: str): void"
        && assertSig.signatures[0].parameters.map((p) => p.label).join(",")
          === "cond: bool,msg: str"
        && assertSig.activeParameter === 1,
      JSON.stringify(assertSig));
    const panicHints = await request("textDocument/inlayHint", {
      textDocument: { uri: uri("panic_family.va") },
      range: { start: pos(0, 0), end: pos(20, 0) },
    });
    check("parameter hints at assert call site",
      panicHints.some((h) => h.label === "cond:" && h.kind === 2)
        && panicHints.some((h) => h.label === "msg:" && h.kind === 2),
      JSON.stringify(panicHints));
    const panicCompletion = await request("textDocument/completion",
      panicAt("assert(ok", 3));
    const panicItems = panicCompletion.items ?? panicCompletion;
    for (const label of ["assert", "debug_assert", "panic", "unreachable"]) {
      check(`completion offers ${label}`,
        panicItems.some((item) => item.label === label),
        JSON.stringify(panicItems.map((item) => item.label)));
    }
    const assertItem = panicItems.find((item) => item.label === "assert");
    check("assert completion detail is its signature",
      assertItem?.detail === "fn assert(cond: bool, msg: str): void",
      JSON.stringify(assertItem));
    const assertResolved = await request("completionItem/resolve", assertItem);
    check("assert completion resolves documentation",
      JSON.stringify(assertResolved).includes("Always checked"),
      JSON.stringify(assertResolved));

    // A user declaration with the same name shadows the builtin:
    // hover and definition go to the declaration, and completion
    // offers the name once.
    const shadowText = [
      "/// Mine, not the builtin.",
      "fn assert(x: i32): i32 {",
      "    return x + 1",
      "}",
      "fn main(): i32 {",
      "    return assert(1)",
      "}",
      "",
    ].join("\n");
    writeFileSync(join(dir, "shadow_assert.va"), shadowText);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("shadow_assert.va"), languageId: "va", version: 1, text: shadowText },
    });
    await sleep(300);
    const shadowIndex = shadowText.indexOf("return assert(1)") + 8;
    const shadowBefore = shadowText.slice(0, shadowIndex);
    const shadowAt = at({ uri: uri("shadow_assert.va") },
      shadowBefore.split("\n").length - 1,
      shadowIndex - (shadowBefore.lastIndexOf("\n") + 1));
    const shadowHover = await request("textDocument/hover", shadowAt);
    check("hover on shadowing assert shows the declaration",
      JSON.stringify(shadowHover).includes("fn assert(x: i32): i32")
        && JSON.stringify(shadowHover).includes("Mine, not the builtin."),
      JSON.stringify(shadowHover));
    const shadowDef = await request("textDocument/definition", shadowAt);
    check("definition on shadowing assert lands on declaration",
      (Array.isArray(shadowDef) ? shadowDef[0] : shadowDef)?.uri
        === uri("shadow_assert.va"),
      JSON.stringify(shadowDef));
    const shadowCompletion = await request("textDocument/completion", shadowAt);
    const shadowItems = shadowCompletion.items ?? shadowCompletion;
    check("completion offers shadowed assert once",
      shadowItems.filter((item) => item.label === "assert").length === 1,
      JSON.stringify(shadowItems.map((item) => item.label)));
  }

  // Inferred types: hover, inlay hints, completion detail, symbols.
  {
    const typesDoc = { uri: uri("types.va") };
    const hintRequest = (startLine, endLine) => request("textDocument/inlayHint", {
      textDocument: typesDoc,
      range: { start: pos(startLine, 0), end: pos(endLine, 0) },
    });
    const hints = await hintRequest(0, 100);
    const hintMap = new Map();
    for (const hint of hints.filter((h) => h.kind === 1)) {
      const lineText = typesText.split("\n")[hint.position.line];
      const before = lineText.slice(0, hint.position.character);
      const name = /([A-Za-z_][A-Za-z0-9_]*)$/.exec(before)?.[1];
      hintMap.set(name, hint.label);
      check(`inlay hint has no tooltip for ${name}`, hint.tooltip === undefined,
        JSON.stringify(hint));
    }
    const expectedHints = {
      size: ": i32",
      top: ": i32",
      greeting: ": str",
      scores: ": [3]i32",
      grid: ": [2][2]i32",
      total: ": i32",
      point: ": helper.Point",
      made: ": i32",
      opt: ": ?i32",
      parsed: ": i32 | ParseError",
      slice: ": []const i32",
      xs: ": collections.List(i32)",
      pair: ": [i32, str]",
      first: ": i32",
      second: ": str",
      value: ": i32",
      add_base: ": fn(x: i32): i32",
      rec: ": { x: i32, y: str }",
      span: ": range(i32)",
    };
    for (const [name, label] of Object.entries(expectedHints)) {
      check(`inlay hint ${name} ${label}`, hintMap.get(name) === label,
        `got ${hintMap.get(name)} from ${JSON.stringify([...hintMap])}`);
    }
    for (const name of ["fixed", "sized", "annotated", "buf"]) {
      check(`no inlay hint for ${name}`, !hintMap.has(name),
        JSON.stringify([...hintMap]));
    }
    for (const name of ["fmt", "collections", "helper"]) {
      check(`import inlay hint ${name}`, hintMap.get(name) === ": module",
        `got ${hintMap.get(name)}`);
    }
    const ranged = await hintRequest(7, 9);
    check("inlay hints respect requested range",
      ranged.length > 0 && ranged.every((h) => h.position.line >= 7 && h.position.line <= 9) &&
        !ranged.some((h) => h.position.line > 9),
      JSON.stringify(ranged));
    async function typeHover(needle, offsetInNeedle) {
      const idx = typesText.indexOf(needle) + offsetInNeedle;
      const before = typesText.slice(0, idx);
      const line = before.split("\n").length - 1;
      const character = idx - (before.lastIndexOf("\n") + 1);
      const result = await request("textDocument/hover", at(typesDoc, line, character));
      return result?.contents?.value ?? "";
    }
    check("hover inferred const", (await typeHover("const top", 7)).includes("const top: i32"));
    check("hover inferred var", (await typeHover("var total", 5)).includes("var total: i32"));
    check("hover array literal length", (await typeHover("const scores", 7)).includes("const scores: [3]i32"));
    check("hover annotated array length", (await typeHover("const fixed", 7)).includes("const fixed: [3]i32"));
    check("hover comptime-const array length resolves",
      (await typeHover("const sized", 7)).includes("const sized: [3]i32"));
    check("hover generic list type",
      (await typeHover("const xs", 7)).includes("const xs: collections.List(i32)"));
    check("hover inferred return type",
      (await typeHover("fn inferred", 4)).includes("fn inferred(): i32"));
    check("hover use of inferred binding",
      (await typeHover("return total", 8)).includes("var total: i32"));
    const parsedHover = await typeHover("const parsed", 8);
    check("hover inferred error union is just the signature",
      parsedHover === "```va\nconst parsed: i32 | ParseError\n```",
      JSON.stringify(parsedHover));
    const typeSymbols = await request("textDocument/documentSymbol", { textDocument: typesDoc });
    check("document symbol detail shows inferred type",
      typeSymbols.some((s) => s.name === "scores" && s.detail === "const scores: [3]i32"),
      JSON.stringify(typeSymbols.map((s) => [s.name, s.detail])));
    const typeCompletion = await request("textDocument/completion", at(typesDoc, 35, 11));
    const typeItems = Array.isArray(typeCompletion) ? typeCompletion : typeCompletion.items;
    check("completion detail shows inferred type",
      typeItems.some((i) => i.label === "total" && i.detail === "var total: i32") &&
        typeItems.some((i) => i.label === "scores" && i.detail === "const scores: [3]i32"),
      JSON.stringify(typeItems.filter((i) => ["total", "scores"].includes(i.label))));
    // Tuple members and the wider inferred-type matrix: every shape
    // shows its type in hover, hints, completion, and symbols, with
    // no bare `const name` fallback.
    const matrixText = `const collections = @import("collections")
const backdrop = @import("backdrop")
const mem = @import("mem")

enum Color { Red, Green }
enum(error) ParseError { Empty, Bad }
enum Shape { Circle(radius: f64), Unit }
struct Point { pub x: i32, pub y: i32 }

fn make_pair(): [i32, str] { return [1, "x"] }
fn fallible(): i32 | ParseError { return 3 }

fn run(): i32 | error {
    var storage: [512]u8
    var fixed = mem.heap.fixed(storage[0..512])
    const i = 42
    const f = 1.5
    const b = true
    const s = "hello"
    const p = Point { x: 1, y: 2 }
    const c = Color.Green
    const e = ParseError.Empty
    const eu = fallible()
    const arr = [1, 2, 3]
    const sl = arr[0..2]
    var mp = p
    const ptr = &mp
    const tup = make_pair()
    const pair = backdrop.with_cancel(fixed.allocator())?
    const nested = [tup, 9]
    const one = [7]
    const ann: [i32, str] = make_pair()
    var buf = [0, 0, 0, 0]
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    const Ints = collections.List(i32)
    comptime const cap = 16
    const [da, db] = tup
    var total = 0
    for item in arr { total += item }
    for n in 0..3 { total += n }
    const shape = Shape.Circle(radius: 2.0)
    switch (shape) {
        case Shape.Circle => |radius| { total += i32(radius) }
        case Shape.Unit => { total += 0 }
    }
    switch (eu) {
        case i32 => |ok| { total += ok }
        case ParseError => |err| { total += 0 }
    }
    const m0 = tup.0
    const m1 = tup.1
    pair.0.close()
    pair.1.close()
    return total + i + da + m0 + ann.0 + cap
}
`;
    writeFileSync(join(dir, "matrix.va"), matrixText);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("matrix.va"), languageId: "va", version: 1, text: matrixText },
    });
    await sleep(300);
    const matrixDoc = { uri: uri("matrix.va") };
    async function matrixHover(needle, offsetInNeedle) {
      const idx = matrixText.indexOf(needle) + offsetInNeedle;
      const before = matrixText.slice(0, idx);
      const line = before.split("\n").length - 1;
      const character = idx - (before.lastIndexOf("\n") + 1);
      const result = await request("textDocument/hover", at(matrixDoc, line, character));
      return result?.contents?.value ?? "";
    }
    const matrixHovers = [
      ["const pair", 7, "const pair: [backdrop.OwnedBackdrop, backdrop.CancelSource]"],
      ["const tup", 7, "const tup: [i32, str]"],
      ["const nested", 7, "const nested: [[i32, str], i32]"],
      ["const one", 7, "const one: [i32]"],
      ["const ann", 7, "const ann: [i32, str]"],
      ["const Ints", 7, "const Ints = collections.List(i32)"],
      ["const i =", 7, "const i: i32"],
      ["const f =", 7, "const f: f64"],
      ["const b =", 7, "const b: bool"],
      ["const s =", 7, "const s: str"],
      ["const p =", 7, "const p: Point"],
      ["const c =", 7, "const c: Color"],
      ["const e =", 7, "const e: ParseError"],
      ["const eu", 7, "const eu: i32 | ParseError"],
      ["const arr", 7, "const arr: [3]i32"],
      ["const sl", 7, "const sl: []const i32"],
      ["const ptr", 7, "const ptr: *Point"],
      ["var xs", 5, "var xs: collections.List(i32)"],
      ["comptime const cap", 16, "comptime const cap: i32"],
      ["const [da", 8, "const da: i32"],
      ["db] = tup", 1, "const db: str"],
      ["for item", 5, "item: i32"],
      ["for n in", 5, "n: i32"],
      ["|radius|", 2, "radius: f64"],
      ["|ok|", 2, "ok: i32"],
      ["|err|", 2, "err: ParseError"],
      ["tup.0", 4, "tup.0: i32"],
      ["tup.1", 4, "tup.1: str"],
      ["pair.1.close", 5, "pair.1: backdrop.CancelSource"],
      ["ann.0", 4, "ann.0: i32"],
      ["arr[0..2]", 4, "arr[0..2]: []const i32"],
      ["fn make_pair", 4, "fn make_pair(): [i32, str]"],
      ["backdrop.with_cancel", 10, "fn with_cancel(alloc: mem.Allocator): [OwnedBackdrop, CancelSource] | mem.AllocError"],
    ];
    for (const [needle, offset, expected] of matrixHovers) {
      const hover = await matrixHover(needle, offset);
      check(`matrix hover ${expected}`, hover.includes(expected),
        `needle ${needle} got ${JSON.stringify(hover)}`);
    }
    const pairHover = await matrixHover("const pair", 7);
    check("matrix pair hover is exact",
      pairHover === "```va\nconst pair: [backdrop.OwnedBackdrop, backdrop.CancelSource]\n```",
      JSON.stringify(pairHover));
    const tup0Hover = await matrixHover("tup.0", 4);
    check("matrix tup.0 hover is exact",
      tup0Hover === "```va\ntup.0: i32\n```", JSON.stringify(tup0Hover));
    const matrixHints = await request("textDocument/inlayHint", {
      textDocument: matrixDoc,
      range: { start: pos(0, 0), end: pos(80, 0) },
    });
    const matrixHintMap = new Map();
    for (const hint of matrixHints.filter((h) => h.kind === 1)) {
      const lineText = matrixText.split("\n")[hint.position.line];
      const name = /([A-Za-z_][A-Za-z0-9_]*)$/.exec(lineText.slice(0, hint.position.character))?.[1];
      if (!matrixHintMap.has(name)) matrixHintMap.set(name, hint.label);
    }
    for (const [name, label] of Object.entries({
      pair: ": [backdrop.OwnedBackdrop, backdrop.CancelSource]",
      tup: ": [i32, str]",
      nested: ": [[i32, str], i32]",
      one: ": [i32]",
      da: ": i32",
      db: ": str",
      ok: ": i32",
      err: ": ParseError",
      m0: ": i32",
      m1: ": str",
    })) {
      check(`matrix inlay hint ${name} ${label}`,
        matrixHintMap.get(name) === label,
        `got ${matrixHintMap.get(name)}`);
    }
    const matrixSymbols = await request("textDocument/documentSymbol", { textDocument: matrixDoc });
    check("matrix symbol detail tuple return",
      matrixSymbols.some((s) => s.name === "make_pair" && s.detail === "fn make_pair(): [i32, str]"),
      JSON.stringify(matrixSymbols.map((s) => [s.name, s.detail])));
    const tupDotIdx = matrixText.indexOf("tup.0") + 4;
    const tupDotBefore = matrixText.slice(0, tupDotIdx);
    const tupCompletion = await request("textDocument/completion",
      at(matrixDoc, tupDotBefore.split("\n").length - 1,
        tupDotIdx - (tupDotBefore.lastIndexOf("\n") + 1)));
    const tupItems = Array.isArray(tupCompletion) ? tupCompletion : tupCompletion.items;
    check("tuple index completion offers members with types",
      tupItems.some((i) => i.label === "0" && i.detail === "0: i32") &&
        tupItems.some((i) => i.label === "1" && i.detail === "1: str"),
      JSON.stringify(tupItems));
    const matrixReturnIdx = matrixText.indexOf("return total") + 7;
    const matrixReturnBefore = matrixText.slice(0, matrixReturnIdx);
    const matrixCompletion = await request("textDocument/completion",
      at(matrixDoc, matrixReturnBefore.split("\n").length - 1,
        matrixReturnIdx - (matrixReturnBefore.lastIndexOf("\n") + 1)));
    const matrixItems = Array.isArray(matrixCompletion) ? matrixCompletion : matrixCompletion.items;
    check("matrix completion detail tuple and type value",
      matrixItems.some((i) => i.label === "pair" &&
        i.detail === "const pair: [backdrop.OwnedBackdrop, backdrop.CancelSource]") &&
        matrixItems.some((i) => i.label === "Ints" &&
          i.detail === "const Ints = collections.List(i32)") &&
        matrixItems.some((i) => i.label === "ok" && i.detail === "ok: i32"),
      JSON.stringify(matrixItems.filter((i) => ["pair", "Ints", "ok"].includes(i.label))));
    const matrixSem = await request("textDocument/semanticTokens/full", { textDocument: matrixDoc });
    const semData = matrixSem.data;
    let semLine = 0, semChar = 0, tupleIndexProperty = false;
    const tup0Line = matrixText.slice(0, matrixText.indexOf("tup.0")).split("\n").length - 1;
    for (let k = 0; k + 4 < semData.length; k += 5) {
      semLine += semData[k];
      semChar = semData[k] === 0 ? semChar + semData[k + 1] : semData[k + 1];
      if (semLine === tup0Line && semData[k + 3] === 8) tupleIndexProperty = true;
    }
    check("tuple index semantic token is property", tupleIndexProperty,
      JSON.stringify(semData.slice(0, 50)));
    const pointHover = await matrixHover("struct Point", 8);
    check("struct hover shows shape",
      pointHover === "```va\nstruct Point {\n    pub x: i32,\n    pub y: i32,\n}\n```",
      JSON.stringify(pointHover));
    const pointUseHover = await matrixHover("const p = Point", 11);
    check("struct constructor hover shows shape",
      pointUseHover.includes("struct Point {") &&
        pointUseHover.includes("pub x: i32"),
      JSON.stringify(pointUseHover));
    const shapeHover = await matrixHover("enum Shape", 6);
    check("enum hover lists variants with payloads",
      shapeHover.includes("enum Shape {") &&
        shapeHover.includes("Circle(radius: f64)") &&
        shapeHover.includes("Unit"),
      JSON.stringify(shapeHover));
    const parseHover = await matrixHover("enum(error) ParseError", 13);
    check("error enum hover lists variants",
      parseHover.includes("enum(error) ParseError {") &&
        parseHover.includes("Empty") && parseHover.includes("Bad"),
      JSON.stringify(parseHover));
    check("import inlay hint stdlib",
      matrixHintMap.get("collections") === ": module",
      JSON.stringify([...matrixHintMap]));
    check("import inlay hint backdrop",
      matrixHintMap.get("backdrop") === ": module",
      JSON.stringify([...matrixHintMap]));
    const importHover = await matrixHover("const collections", 7);
    check("import binding hover shows module and members",
      importHover.includes('const collections = @import("collections")') &&
        importHover.includes("List"),
      JSON.stringify(importHover));
    const helperHover = await typeHover("const helper", 7);
    check("relative import binding hover shows members",
      helperHover.includes('const helper = @import("./helper")') &&
        helperHover.includes("Point"),
      JSON.stringify(helperHover));
    const bogusText = "fn main(): i32 {\n    const bogus = missing_name\n    const also = missing_fn(1)\n    return 0\n}\n\nfn bad(x) {\n    return x\n}\n";
    writeFileSync(join(dir, "bogus.va"), bogusText);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("bogus.va"), languageId: "va", version: 1, text: bogusText },
    });
    await sleep(300);
    const bogusHints = await request("textDocument/inlayHint", {
      textDocument: { uri: uri("bogus.va") },
      range: { start: pos(0, 0), end: pos(10, 0) },
    });
    check("no bogus inlay hint for unknown binding",
      !bogusHints.some((h) => h.label.includes("invalid")),
      JSON.stringify(bogusHints));
    check("no parameter hint for unresolved callee or unannotated param",
      !bogusHints.some((h) => h.kind === 2),
      JSON.stringify(bogusHints));
  }

  // Parameter name hints at call sites, and type hints for
  // destructuring parameter names.
  {
    const argsDoc = { uri: uri("args.va") };
    const argsHints = await request("textDocument/inlayHint", {
      textDocument: argsDoc,
      range: { start: pos(0, 0), end: pos(200, 0) },
    });
    const argsLines = argsText.split("\n");
    const labelsOn = (needle, kind = 2) => {
      const line = argsLines.findIndex((l) => l.includes(needle));
      return argsHints
        .filter((h) => h.kind === kind && h.position.line === line)
        .sort((x, y) => x.position.character - y.position.character)
        .map((h) => h.label);
    };
    const expectLabels = (name, needle, expected) =>
      check(`parameter hints ${name}`,
        JSON.stringify(labelsOn(needle)) === JSON.stringify(expected),
        `got ${JSON.stringify(labelsOn(needle))} want ${JSON.stringify(expected)}`);
    expectLabels("stdlib buffer, type argument unhinted", "collections.FixedList(i32).on_buf",
      ["buf:"]);
    expectLabels("method receiver skipped", "counter.bump", ["by:"]);
    expectLabels("generic method receiver skipped", "xs.push(42)",
      ["value:"]);
    expectLabels("same-name identifiers skipped", "helper.add(a, b)", []);
    expectLabels("imported function", "helper.add(10, 20)", ["a:", "b:"]);
    expectLabels("named arguments skipped", "helper.add(b: 30", []);
    expectLabels("local function", "clamp(15", ["value:", "lo:", "hi:"]);
    expectLabels("first rest element labelled, later elements quiet",
      "total(100, 1, 2, 3)", ["base:", "...xs:"]);
    expectLabels("spread fills the rest parameter",
      "total(100, ...ys)", ["base:", "xs:"]);
    expectLabels("spread that spells the parameter name stays quiet",
      "total(100, ...xs)", ["base:"]);
    expectLabels("same-name first rest element still labelled",
      "total(100, xs, 2)", ["base:", "...xs:"]);
    expectLabels("rest-only function", 'only_rest("x"', ["...values:"]);
    expectLabels("named fixed argument before rest elements",
      "total(base: 100, 4, 5)", ["...xs:"]);
    expectLabels("named fixed argument between rest elements",
      "total(4, base: 100, 5)", ["...xs:"]);
    expectLabels("generic rest, type argument unhinted",
      "sum_generic(i32, 3, 4)", ["...xs:"]);
    expectLabels("pattern rest parameter has no name to show",
      "pattern_total(p, p)", []);
    expectLabels("method rest, receiver skipped",
      "counter.add_all(10, 20)", ["...amounts:"]);
    expectLabels("closure rest call", "closure_rest(11, 22)", ["...nums:"]);
    expectLabels("function-typed rest parameter call",
      "return f(1, 2)", ["...nums:"]);
    expectLabels("extern variadic arguments have no name to show",
      'va_printf("hi"', ["format:"]);
    expectLabels("qualified enum values in rest position",
      "tint_count(Tint.Crimson", ["...tints:"]);
    expectLabels("shorthand enum values in rest position",
      "tint_count(.Crimson", ["...tints:"]);
    expectLabels("error enum values in rest position",
      "error_count(LoadError.Missing", ["...errors:"]);
    expectLabels("nested calls", "clamp(helper.add",
      ["value:", "a:", "b:", "lo:", "hi:"]);
    expectLabels("pattern parameter call", "area(p)", []);
    expectLabels("fmt template skipped", "fmt.println", []);
    expectLabels("fmt backdrop and writer named", "fmt.write", ["bd:", "writer:"]);
    expectLabels("closure parameter", "apply(inc, 5)", ["f:", "amount:"]);
    expectLabels("closure call", "inc(6)", ["amount:"]);
    expectLabels("same-name parameter use skipped", "return f(amount)", []);
    const paramHints = argsHints.filter((h) => h.kind === 2);
    check("parameter hints carry padding and no tooltip",
      paramHints.length > 0 &&
        paramHints.every((h) => h.paddingRight === true && h.tooltip === undefined),
      JSON.stringify(paramHints.slice(0, 3)));
    const areaLine = argsLines.findIndex((l) => l.includes("fn area"));
    const patternHints = argsHints
      .filter((h) => h.kind === 1 && h.position.line === areaLine)
      .sort((x, y) => x.position.character - y.position.character);
    check("destructuring parameter names get type hints",
      JSON.stringify(patternHints.map((h) => h.label)) ===
        JSON.stringify([": i32", ": i32"]) &&
        argsLines[areaLine].slice(0, patternHints[0].position.character)
          .endsWith("x") &&
        argsLines[areaLine].slice(0, patternHints[1].position.character)
          .endsWith("y"),
      JSON.stringify(patternHints));
    const returnLabelsOn = (needle) => labelsOn(needle, 1);
    const expectReturn = (name, needle, expected) =>
      check(`return hint ${name}`,
        JSON.stringify(returnLabelsOn(needle)) === JSON.stringify(expected),
        `got ${JSON.stringify(returnLabelsOn(needle))} want ${JSON.stringify(expected)}`);
    expectReturn("literal", "fn inferred_ret", [": i32"]);
    expectReturn("array", "fn array_ret", [": [3]i32"]);
    expectReturn("struct", "fn point_ret", [": helper.Point"]);
    expectReturn("error union", "fn union_ret", [": i32 | RetError"]);
    expectReturn("void skipped", "fn void_ret", []);
    expectReturn("annotated skipped", "fn annotated_ret", []);
    expectReturn("closure", "const inc2", [": fn(amount: i32): i32", ": i32"]);
    const inferredLine = argsLines.findIndex((l) => l.includes("fn inferred_ret"));
    const inferredHint = argsHints.find(
      (h) => h.kind === 1 && h.position.line === inferredLine);
    check("return hint sits after the closing paren",
      argsLines[inferredLine].slice(0, inferredHint.position.character)
        .endsWith("fn inferred_ret()"),
      JSON.stringify(inferredHint));
    const clampLine = argsLines.findIndex((l) => l.includes("clamp(15"));
    const rangedArgs = await request("textDocument/inlayHint", {
      textDocument: argsDoc,
      range: { start: pos(clampLine, 0), end: pos(clampLine + 1, 0) },
    });
    check("parameter hints respect requested range",
      rangedArgs.length > 0 &&
        rangedArgs.every((h) => h.position.line === clampLine),
      JSON.stringify(rangedArgs));
    const applyLine = argsLines.findIndex((l) => l.includes("fn apply("));
    const amountHover = await request("textDocument/hover",
      at(argsDoc, applyLine, argsLines[applyLine].lastIndexOf("amount: i32") + 2));
    check("parameter hover is just the signature",
      (amountHover?.contents?.value ?? "") === "```va\namount: i32\n```",
      JSON.stringify(amountHover));
    // Variadic declaration side: the annotation is required and already
    // written, so no type hint; hover renders the element type the way
    // VA writes it, not the slice the name binds inside the body.
    const totalDeclLine = argsLines.findIndex((l) => l.includes("fn total("));
    check("annotated rest parameter gets no type hint",
      !argsHints.some((h) => h.kind === 1 && h.position.line === totalDeclLine),
      JSON.stringify(argsHints.filter((h) => h.position.line === totalDeclLine)));
    const restHover = await request("textDocument/hover",
      at(argsDoc, totalDeclLine, argsLines[totalDeclLine].indexOf("...xs") + 4));
    check("rest parameter hover renders the element type",
      (restHover?.contents?.value ?? "") === "```va\n...xs: i32\n```",
      JSON.stringify(restHover));
    const patternRestLine = argsLines.findIndex(
      (l) => l.includes("fn pattern_total"));
    const patternRestHints = argsHints
      .filter((h) => h.kind === 1 && h.position.line === patternRestLine)
      .sort((x, y) => x.position.character - y.position.character);
    check("pattern rest parameter names get type hints",
      JSON.stringify(patternRestHints.map((h) => h.label)) ===
        JSON.stringify([": i32", ": i32"]) &&
        argsLines[patternRestLine]
          .slice(0, patternRestHints[0].position.character).endsWith("x") &&
        argsLines[patternRestLine]
          .slice(0, patternRestHints[1].position.character).endsWith("y"),
      JSON.stringify(patternRestHints));
    check("closure rest type hint renders the element type",
      JSON.stringify(labelsOn("const closure_rest", 1)) ===
        JSON.stringify([": fn(...nums: i32): i32"]),
      JSON.stringify(labelsOn("const closure_rest", 1)));
    const hintsAt = (needle) => {
      const line = argsLines.findIndex((l) => l.includes(needle));
      return argsHints
        .filter((h) => h.kind === 2 && h.position.line === line)
        .sort((x, y) => x.position.character - y.position.character)
        .map((h) => [h.label, argsLines[line].slice(h.position.character)]);
    };
    check("rest hint positions sit before the argument values",
      JSON.stringify(hintsAt("total(100, 1, 2, 3)")) ===
        JSON.stringify([["base:", "100, 1, 2, 3)"], ["...xs:", "1, 2, 3)"]]) &&
        JSON.stringify(hintsAt("total(100, ...ys)")) ===
          JSON.stringify([["base:", "100, ...ys)"], ["xs:", "...ys)"]]) &&
        JSON.stringify(hintsAt('only_rest("x"')) ===
          JSON.stringify([["...values:", "\"x\", \"y\")"]]) &&
        JSON.stringify(hintsAt("tint_count(.Crimson")) ===
          JSON.stringify([["...tints:", ".Crimson, .Azure)"]]) &&
        JSON.stringify(hintsAt("error_count(LoadError.Missing")) ===
          JSON.stringify([["...errors:", "LoadError.Missing, .Denied)"]]),
      JSON.stringify([
        hintsAt("total(100, 1, 2, 3)"), hintsAt("total(100, ...ys)"),
        hintsAt('only_rest("x"'), hintsAt("tint_count(.Crimson"),
        hintsAt("error_count(LoadError.Missing"),
      ]));
    // Imported rest function, in its own pair of files.
    const variadicHelperText =
      "pub fn total_from(base: i32, ...xs: i32): i32 {\n" +
      "    var sum = base\n    for x in xs { sum += x }\n    return sum\n}\n";
    const variadicMainText =
      'const variadic_helper = @import("./variadic_helper")\n\n' +
      "fn main(): i32 {\n    return variadic_helper.total_from(100, 1, 2)\n}\n";
    writeFileSync(join(dir, "variadic_helper.va"), variadicHelperText);
    writeFileSync(join(dir, "variadic_main.va"), variadicMainText);
    notify("textDocument/didOpen", {
      textDocument: {
        uri: uri("variadic_main.va"), languageId: "va", version: 1,
        text: variadicMainText,
      },
    });
    await sleep(300);
    const importedHints = await request("textDocument/inlayHint", {
      textDocument: { uri: uri("variadic_main.va") },
      range: { start: pos(0, 0), end: pos(10, 0) },
    });
    const importedLine = variadicMainText.split("\n")[3];
    check("imported rest function hints",
      JSON.stringify(importedHints
        .filter((h) => h.kind === 2)
        .sort((x, y) => x.position.character - y.position.character)
        .map((h) => [h.label, importedLine.slice(h.position.character)])) ===
        JSON.stringify([["base:", "100, 1, 2)"], ["...xs:", "1, 2)"]]),
      JSON.stringify(importedHints));
    const manifest = JSON.parse(
      readFileSync(join(here, "..", "package.json"), "utf8"));
    const clientSource = readFileSync(
      join(here, "..", "src", "extension.ts"), "utf8");
    check("parameterNames setting exists and filters parameter hints",
      manifest.contributes.configuration.properties[
        "va.inlayHints.parameterNames"]?.default === true &&
        clientSource.includes("inlayHints.parameterNames") &&
        clientSource.includes("InlayHintKind.Parameter"));
  }


  // ---- Generic inlay hints ----
  // Every generic shape: concrete instantiations, generic calls,
  // method receivers, destructuring and payload bindings, inferred
  // returns, and the inside of template bodies, where hints name
  // the type parameter ([copy: T], [items: collections.FixedList(T)])
  // whether or not any call instantiates the template, and never
  // repeat per instantiation. A type-value binding
  // ([const Ints = collections.List(i32)]) deliberately gets no
  // hint; its initializer already spells the type.
  {
    const genericsText = `const collections = @import("collections")
const mem = @import("mem")

fn id(T: type, value: T): T {
    return value
}

fn max(T: type, a: T, b: T): T {
    if a > b {
        return a
    }
    return b
}

fn Box(T: type): type {
    return struct { value: T }
}

fn Box(T: type).get(self: Box(T)) {
    const held = self.value
    return held
}

fn wrap_id(T: type, value: T) {
    return value
}

fn never_called(T: type, value: T) {
    const copy = value
    var storage: [2]T
    var items = collections.FixedList(T).on_buf(storage[0..2])
    _ = items.push(copy)
    const first = items.get(0)
    return first
}

fn twice(T: type, value: T): T {
    const copy = value
    var storage: [2]T
    var items = collections.FixedList(T).on_buf(storage[0..2])
    _ = items.push(copy)
    return copy
}

struct Counter {
    pub n: i32
}

fn Counter.make(start: i32) {
    const made = Counter { n: start }
    return made
}

enum Wrap {
    One(inner: Box(i32)),
    None
}

fn run_generics(): i32 | error {
    var storage: [8192]u8
    var fixed = mem.heap.fixed(storage[0..8192])
    var alloc = fixed.allocator()
    var xs = collections.List(i32).init(alloc)
    defer unsafe { xs.deinit() }
    var buf: [4]i32
    var ys = collections.FixedList(i32).on_buf(buf[0..4])
    var entries: [16]collections.Entry(str, i32)
    var m = collections.FixedMap(str, i32).str_on_buf(entries[0..16])
    const Ints = collections.List(i32)
    const IntBox = Box(i32)
    const bx = IntBox { value: 42 }
    const v = id(i32, 42)
    const w = max(i32, 40, 2)
    const chained = max(i32, id(i32, 1), 2)
    xs.push(1)?
    ys.push(2)?
    m.put("answer", 42)?
    const got = xs.get(0)
    const [dlist, dnum] = [ys, 9]
    var total = 0
    for item in ys.view() {
        total += item
    }
    for entry in m.entries() {
        if entry.used {
            total += entry.value
        }
    }
    const wrapped = Wrap.One(inner: bx)
    switch (wrapped) {
        case Wrap.One => |inner| { total += inner.value }
        case Wrap.None => { total += 0 }
    }
    const pick = fn(x: i32) {
        return max(i32, x, 2)
    }
    const boxed = bx.get()
    const counter = Counter.make(3)
    const a = twice(i32, 1)
    const b = twice(str, "x")
    const wrapped_id = wrap_id(i32, 3)
    _ = dlist
    return total + v + w + chained + got.? + dnum + pick(5) + boxed + counter.n + a + i32(b.len) + wrapped_id
}
`;
    writeFileSync(join(dir, "generics.va"), genericsText);
    notify("textDocument/didOpen", {
      textDocument: {
        uri: uri("generics.va"), languageId: "va", version: 1,
        text: genericsText,
      },
    });
    await sleep(300);
    const genericsDoc = { uri: uri("generics.va") };
    const genericsLines = genericsText.split("\n");
    const genericsHints = await request("textDocument/inlayHint", {
      textDocument: genericsDoc,
      range: { start: pos(0, 0), end: pos(genericsLines.length, 0) },
    });
    // Exact assertions: kind, label, and the source text the hint
    // sits immediately after, so a hint at the wrong offset fails.
    const expectHint = (name, needle, kind, label, after) => {
      const line = genericsLines.findIndex((l) => l.includes(needle));
      const found = genericsHints.filter(
        (h) => h.kind === kind && h.position.line === line
          && h.label === label
          && genericsLines[line].slice(0, h.position.character).endsWith(after));
      check(`generic hint ${name}`, found.length === 1,
        `line ${line} got ${JSON.stringify(genericsHints.filter((h) => h.position.line === line))}`);
    };
    const expectNoHint = (name, needle, after) => {
      const line = genericsLines.findIndex((l) => l.includes(needle));
      check(`generic no hint ${name}`,
        !genericsHints.some((h) => h.kind === 1
          && h.position.line === line
          && genericsLines[line].slice(0, h.position.character).endsWith(after)),
        JSON.stringify(genericsHints.filter((h) => h.position.line === line)));
    };
    // Concrete generic constructions and calls.
    expectHint("List init binding", "var xs = collections.List(i32).init",
      1, ": collections.List(i32)", "xs");
    expectHint("FixedList on_buf binding", "var ys = collections.FixedList(i32).on_buf",
      1, ": collections.FixedList(i32)", "ys");
    expectHint("FixedList on_buf buf parameter", "var ys = collections.FixedList(i32).on_buf",
      2, "buf:", "on_buf(");
    expectHint("FixedMap str_on_buf binding", "var m = collections.FixedMap",
      1, ": collections.FixedMap(str, i32)", "m");
    expectHint("FixedMap entries parameter", "var m = collections.FixedMap",
      2, "entries:", "str_on_buf(");
    expectHint("local generic struct binding", "const bx = IntBox",
      1, ": Box(i32)", "bx");
    expectHint("generic call binding", "const v = id(i32, 42)",
      1, ": i32", "v");
    expectHint("generic call value parameter, type argument unhinted",
      "const v = id(i32, 42)", 2, "value:", "id(i32, ");
    expectHint("generic max binding", "const w = max(i32, 40, 2)",
      1, ": i32", "w");
    expectHint("generic max a parameter", "const w = max(i32, 40, 2)",
      2, "a:", "max(i32, ");
    expectHint("generic max b parameter", "const w = max(i32, 40, 2)",
      2, "b:", "40, ");
    expectHint("chained generic binding", "const chained = max",
      1, ": i32", "chained");
    expectHint("chained generic inner parameter", "const chained = max",
      2, "value:", "id(i32, ");
    expectHint("generic method push parameter", "xs.push(1)",
      2, "value:", "push(");
    expectHint("generic method get binding", "const got = xs.get(0)",
      1, ": ?i32", "got");
    expectHint("generic method get index parameter", "const got = xs.get(0)",
      2, "index:", "get(");
    expectHint("map put key parameter", "m.put(",
      2, "key:", "put(");
    expectHint("map put value parameter", "m.put(",
      2, "value:", '"answer", ');
    expectHint("destructured generic binding", "const [dlist, dnum]",
      1, ": collections.List(i32)", "dlist");
    expectHint("for-loop over generic view", "for item in ys.view()",
      1, ": i32", "item");
    expectHint("for-loop over map entries", "for entry in m.entries()",
      1, ": collections.Entry(str, i32)", "entry");
    expectHint("switch payload generic binding", "case Wrap.One => |inner|",
      1, ": Box(i32)", "inner");
    expectHint("closure returning generic call", "const pick = fn(x: i32)",
      1, ": i32", "fn(x: i32)");
    expectHint("generic method call binding", "const boxed = bx.get()",
      1, ": i32", "boxed");
    expectHint("struct method binding", "const counter = Counter.make(3)",
      1, ": Counter", "counter");
    expectHint("struct method start parameter", "const counter = Counter.make(3)",
      2, "start:", "make(");
    expectNoHint("type-value binding", "const Ints = collections.List(i32)", "Ints");
    expectNoHint("local type-value binding", "const IntBox = Box(i32)", "IntBox");
    // Inside template bodies: abstract T forms, instantiated or not.
    expectHint("generic method inferred return", "fn Box(T: type).get",
      1, ": T", "self: Box(T))");
    expectHint("generic method body binding", "const held = self.value",
      1, ": T", "held");
    expectHint("generic inferred return", "fn wrap_id(T: type, value: T)",
      1, ": T", "value: T)");
    expectHint("uninstantiated template inferred return",
      "fn never_called(T: type, value: T)", 1, ": ?T", "value: T)");
    // The copy/items/first lines appear in two templates; assert on
    // every occurrence by checking the full hint list instead.
    const labelsAt = (after, label) => genericsHints.filter(
      (h) => h.label === label
        && genericsLines[h.position.line]
          .slice(0, h.position.character).endsWith(after)).length;
    check("template body List(T) hint in both templates",
      labelsAt("items", ": collections.FixedList(T)") === 2,
      JSON.stringify(genericsHints.filter((h) => h.label.includes("List(T)"))));
    check("template body ?T hint",
      labelsAt("first", ": ?T") === 1,
      JSON.stringify(genericsHints.filter((h) => h.label === ": ?T")));
    check("template body copy: T in both templates",
      labelsAt("copy", ": T") === 2,
      JSON.stringify(genericsHints.filter((h) => h.label === ": T")));
    check("template body parameter hints not duplicated per instantiation",
      labelsAt("on_buf(", "buf:") === 3
        && labelsAt("push(", "value:") === 4,
      JSON.stringify(genericsHints.filter((h) => h.kind === 2)));
    check("no placeholder type leaks into hints",
      !genericsHints.some((h) => h.label.includes("VaHint")),
      JSON.stringify(genericsHints));
    const seenHints = new Set();
    check("no duplicate hints at one position",
      genericsHints.every((h) => {
        const key = `${h.position.line}:${h.position.character}:${h.kind}:${h.label}`;
        if (seenHints.has(key)) return false;
        seenHints.add(key);
        return true;
      }),
      JSON.stringify(genericsHints));
    // Hover agrees with the hints, including on a generic method.
    async function genericsHover(needle, offsetInNeedle) {
      const idx = genericsText.indexOf(needle) + offsetInNeedle;
      const before = genericsText.slice(0, idx);
      const line = before.split("\n").length - 1;
      const character = idx - (before.lastIndexOf("\n") + 1);
      const result = await request("textDocument/hover",
        at(genericsDoc, line, character));
      return result?.contents?.value ?? "";
    }
    check("hover generic on_buf binding",
      (await genericsHover("var ys", 5)).includes("var ys: collections.FixedList(i32)"));
    check("hover generic method push",
      (await genericsHover("xs.push", 4))
        .includes("fn List(T: type).push(self: *List(T), value: T)"));
    check("hover template body binding",
      (await genericsHover("const copy", 7)).includes("const copy: T"));
    check("hover generic inferred return",
      (await genericsHover("fn wrap_id", 4))
        .includes("fn wrap_id(T: type, value: T): T"));
    check("hover struct method inferred return",
      (await genericsHover("fn Counter.make", 12))
        .includes("fn Counter.make(start: i32): Counter"));
    // Repeated requests reuse the cached analysis: the second
    // inlay-hint and hover requests on an unchanged file must not
    // re-run the import-graph analysis, which measured over a
    // second per request before the cache. The bound is generous
    // so a slow machine does not flake; an uncached request on a
    // collections-importing file is the thing being guarded.
    const repeatStart = Date.now();
    await request("textDocument/inlayHint", {
      textDocument: genericsDoc,
      range: { start: pos(0, 0), end: pos(genericsLines.length, 0) },
    });
    await genericsHover("xs.push", 4);
    check("repeated hint and hover requests reuse cached analysis",
      Date.now() - repeatStart < 1000,
      `${Date.now() - repeatStart}ms`);
    // An edit invalidates the cache: the same binding with a new
    // initializer shows its new type, not the cached one.
    const editedGenerics = genericsText.replace(
      "const v = id(i32, 42)", 'const v = id(str, "x")');
    notify("textDocument/didChange", {
      textDocument: { uri: uri("generics.va"), version: 2 },
      contentChanges: [{ text: editedGenerics }],
    });
    await sleep(300);
    const editedHints = await request("textDocument/inlayHint", {
      textDocument: genericsDoc,
      range: { start: pos(0, 0), end: pos(genericsLines.length, 0) },
    });
    const vLine = genericsLines.findIndex((l) => l.includes("const v = id"));
    check("hint updates after edit, no stale cached type",
      editedHints.some((h) => h.kind === 1 && h.position.line === vLine
        && h.label === ": str"),
      JSON.stringify(editedHints.filter((h) => h.position.line === vLine)));
  }


  // ---- Inlay hints inside test and bench bodies ----
  // va check prunes test bodies; the editor analyzes them anyway or
  // struct method calls in tests get neither type nor parameter
  // hints, and a broken test body would publish nothing even though
  // va test rejects it.
  {
    const testText = `const collections = @import("collections")
struct Point { pub x: i32, pub y: i32 }
fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
test "struct methods" {
    var buf: [4]i32
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    var p = Point.make(1, 2)
    _ = xs.len() + p.x
}
bench "struct methods" {
    var p = Point.make(3, 4)
    _ = p.y
}
test "broken" {
    var q = undefined_thing.make(1)
    _ = q
}
`;
    writeFileSync(join(dir, "testhints.va"), testText);
    notify("textDocument/didOpen", {
      textDocument: {
        uri: uri("testhints.va"), languageId: "va", version: 1,
        text: testText,
      },
    });
    await sleep(300);
    const testLines = testText.split("\n");
    const testHints = await request("textDocument/inlayHint", {
      textDocument: { uri: uri("testhints.va") },
      range: { start: pos(0, 0), end: pos(testLines.length, 0) },
    });
    const expectTestHint = (name, needle, kind, label, after) => {
      const line = testLines.findIndex((l) => l.includes(needle));
      const found = testHints.filter(
        (h) => h.kind === kind && h.position.line === line
          && h.label === label
          && testLines[line].slice(0, h.position.character).endsWith(after));
      check(`test body hint ${name}`, found.length === 1,
        `line ${line} got ${JSON.stringify(testHints.filter((h) => h.position.line === line))}`);
    };
    expectTestHint("FixedList on_buf binding", "var xs = collections.FixedList(i32).on_buf",
      1, ": collections.FixedList(i32)", "xs");
    expectTestHint("FixedList on_buf buf parameter",
      "var xs = collections.FixedList(i32).on_buf", 2, "buf:", "on_buf(");
    expectTestHint("normal struct binding", "var p = Point.make(1, 2)",
      1, ": Point", "p");
    expectTestHint("normal struct x parameter", "var p = Point.make(1, 2)",
      2, "x:", "make(");
    expectTestHint("normal struct y parameter", "var p = Point.make(1, 2)",
      2, "y:", "make(1, ");
    expectTestHint("bench struct binding", "var p = Point.make(3, 4)",
      1, ": Point", "p");
    const brokenLine = testLines.findIndex((l) => l.includes("undefined_thing"));
    check("broken test body gets no invented hint",
      !testHints.some((h) => h.position.line === brokenLine),
      JSON.stringify(testHints.filter((h) => h.position.line === brokenLine)));
    const testDiags = notifications
      .filter((n) => n.method === "textDocument/publishDiagnostics"
        && n.params.uri === uri("testhints.va"))
      .at(-1)?.params.diagnostics ?? [];
    check("broken test body publishes diagnostics, va test parity",
      testDiags.some((d) => d.message.includes("`undefined_thing` is not defined")),
      JSON.stringify(testDiags));
  }


  // ---- Workspace references and rename ----
  // Exact locations and edits across open, unopened, and transitive
  // files. ws/unopened.va and ws/transitive.va are never didOpen-ed.
  {
    const wsTexts = {
      "ws/lib.va": wsLib, "ws/mid.va": wsMid, "ws/unopened.va": wsUnopened,
      "ws/transitive.va": wsTransitive, "ws/main.va": wsMain,
    };
    const rangeOf = (file, needle, offset, length, occurrence = 1) => {
      const text = wsTexts[file];
      let idx = -1;
      for (let i = 0; i < occurrence; i += 1) idx = text.indexOf(needle, idx + 1);
      if (idx < 0) throw new Error(`ws fixture needle not found: ${file} ${needle}`);
      idx += offset;
      const before = text.slice(0, idx);
      const line = before.split("\n").length - 1;
      const character = idx - (before.lastIndexOf("\n") + 1);
      return {
        start: { line, character },
        end: { line, character: character + length },
      };
    };
    const loc = (file, needle, offset, length, occurrence) =>
      ({ uri: uri(file), range: rangeOf(file, needle, offset, length, occurrence) });
    const canon = (value) => JSON.stringify(value, Object.keys(value ?? {}).sort());
    const sortJson = (arr) =>
      [...arr].sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)));
    const checkLocs = (name, got, want) =>
      check(name,
        JSON.stringify(sortJson(got)) === JSON.stringify(sortJson(want)),
        `got ${JSON.stringify(got)} want ${JSON.stringify(want)}`);
    const checkEdits = (name, got, want) => {
      const normalize = (changes) => Object.fromEntries(
        Object.entries(changes ?? {}).sort(([a], [b]) => a.localeCompare(b))
          .map(([u, edits]) => [u, sortJson(edits)]));
      check(name,
        JSON.stringify(normalize(got?.changes)) ===
          JSON.stringify(normalize(want)),
        `got ${JSON.stringify(got)} want ${JSON.stringify(want)}`);
    };
    const edit = (file, needle, offset, length, newText, occurrence) =>
      ({ range: rangeOf(file, needle, offset, length, occurrence), newText });
    const requestAt = (method, file, needle, offset, extra = {}, occurrence = 1) => {
      const range = rangeOf(file, needle, offset, 1, occurrence);
      return request(method, at({ uri: uri(file) },
        range.start.line, range.start.character, extra));
    };
    const combineLocs = [
      loc("ws/lib.va", "fn combine", 3, 7),
      loc("ws/main.va", "lib.combine", 4, 7),
      loc("ws/transitive.va", "mid.inner.combine", 10, 7),
      loc("ws/unopened.va", "w.combine", 2, 7),
    ];
    checkLocs("references combine cover unopened and transitive importers",
      await requestAt("textDocument/references", "ws/lib.va", "fn combine", 3,
        { context: { includeDeclaration: true } }),
      combineLocs);
    checkLocs("references combine without declaration",
      await requestAt("textDocument/references", "ws/lib.va", "fn combine", 3,
        { context: { includeDeclaration: false } }),
      combineLocs.slice(1));
    checkEdits("rename combine edits unopened and transitive files",
      await requestAt("textDocument/rename", "ws/main.va", "lib.combine", 4,
        { newName: "merge_values" }),
      {
        [uri("ws/lib.va")]: [edit("ws/lib.va", "fn combine", 3, 7, "merge_values")],
        [uri("ws/main.va")]: [edit("ws/main.va", "lib.combine", 4, 7, "merge_values")],
        [uri("ws/transitive.va")]: [edit("ws/transitive.va", "mid.inner.combine", 10, 7, "merge_values")],
        [uri("ws/unopened.va")]: [edit("ws/unopened.va", "w.combine", 2, 7, "merge_values")],
      });
    const widthLocs = [
      loc("ws/lib.va", "pub width", 4, 5),
      loc("ws/lib.va", "Widget { width: 1", 9, 5),
      loc("ws/lib.va", "case Widget { width: w2", 14, 5),
      loc("ws/main.va", "lib.Widget { width,", 13, 5),
      loc("ws/main.va", "widget.width", 7, 5),
      loc("ws/transitive.va", "widget.width", 7, 5),
      loc("ws/unopened.va", "w.Widget { width: 3", 11, 5),
      loc("ws/unopened.va", "widget.width", 7, 5),
    ];
    checkLocs("references Widget.width skip Gadget.width and cover literals",
      await requestAt("textDocument/references", "ws/lib.va", "pub width", 4,
        { context: { includeDeclaration: true } }),
      widthLocs);
    checkEdits("rename Widget.width expands record shorthand",
      await requestAt("textDocument/rename", "ws/main.va", "widget.width", 7,
        { newName: "breadth" }),
      {
        [uri("ws/lib.va")]: [
          edit("ws/lib.va", "pub width", 4, 5, "breadth"),
          edit("ws/lib.va", "Widget { width: 1", 9, 5, "breadth"),
          edit("ws/lib.va", "case Widget { width: w2", 14, 5, "breadth"),
        ],
        [uri("ws/main.va")]: [
          edit("ws/main.va", "lib.Widget { width,", 13, 5, "breadth: width"),
          edit("ws/main.va", "widget.width", 7, 5, "breadth"),
        ],
        [uri("ws/transitive.va")]: [
          edit("ws/transitive.va", "widget.width", 7, 5, "breadth"),
        ],
        [uri("ws/unopened.va")]: [
          edit("ws/unopened.va", "w.Widget { width: 3", 11, 5, "breadth"),
          edit("ws/unopened.va", "widget.width", 7, 5, "breadth"),
        ],
      });
    checkEdits("rename local width expands record shorthand the other way",
      await requestAt("textDocument/rename", "ws/main.va", "const width", 6,
        { newName: "local_width" }),
      {
        [uri("ws/main.va")]: [
          edit("ws/main.va", "const width", 6, 5, "local_width"),
          edit("ws/main.va", "lib.Widget { width,", 13, 5, "width: local_width"),
        ],
      });
    const tallyLocs = [
      loc("ws/main.va", "var tally", 4, 5),
      loc("ws/main.va", "\"{tally}\"", 2, 5, 2),
      loc("ws/main.va", "tally += widget.height", 0, 5),
      loc("ws/main.va", "return tally", 7, 5),
    ];
    checkLocs("references tally include placeholder, skip shadow",
      await requestAt("textDocument/references", "ws/main.va", "var tally", 4,
        { context: { includeDeclaration: true } }),
      tallyLocs);
    const tallyEdits = {
      [uri("ws/main.va")]: tallyLocs.map((l) => ({ range: l.range, newText: "running" })),
    };
    checkEdits("rename tally from outer use skips shadowed binding",
      await requestAt("textDocument/rename", "ws/main.va", "return tally", 7,
        { newName: "running" }),
      tallyEdits);
    const preparedPlaceholder = await requestAt(
      "textDocument/prepareRename", "ws/main.va", "\"{tally}\"", 2, {}, 2);
    check("prepareRename on format placeholder",
      preparedPlaceholder?.placeholder === "tally" &&
        JSON.stringify(preparedPlaceholder?.range) ===
          JSON.stringify(rangeOf("ws/main.va", "\"{tally}\"", 2, 5, 2)),
      JSON.stringify(preparedPlaceholder));
    checkEdits("rename tally from format placeholder",
      await requestAt("textDocument/rename", "ws/main.va", "\"{tally}\"", 2,
        { newName: "running" }, 2),
      tallyEdits);
    checkLocs("references parameter lhs cover unopened named argument",
      await requestAt("textDocument/references", "ws/lib.va", "combine(lhs:", 8,
        { context: { includeDeclaration: true } }),
      [
        loc("ws/lib.va", "combine(lhs:", 8, 3),
        loc("ws/lib.va", "return lhs", 7, 3),
        loc("ws/unopened.va", "combine(lhs:", 8, 3),
      ]);
    checkEdits("rename parameter lhs edits unopened named argument",
      await requestAt("textDocument/rename", "ws/lib.va", "combine(lhs:", 8,
        { newName: "left" }),
      {
        [uri("ws/lib.va")]: [
          edit("ws/lib.va", "combine(lhs:", 8, 3, "left"),
          edit("ws/lib.va", "return lhs", 7, 3, "left"),
        ],
        [uri("ws/unopened.va")]: [
          edit("ws/unopened.va", "combine(lhs:", 8, 3, "left"),
        ],
      });
    checkLocs("references variant Crimson cover unopened importer",
      await requestAt("textDocument/references", "ws/lib.va", "Crimson", 0,
        { context: { includeDeclaration: true } }),
      [
        loc("ws/lib.va", "Crimson", 0, 7),
        loc("ws/unopened.va", "Tint.Crimson", 5, 7),
      ]);
    checkEdits("rename import alias lib covers its uses",
      await requestAt("textDocument/rename", "ws/main.va", "const lib", 6,
        { newName: "widgets" }),
      {
        [uri("ws/main.va")]: [
          edit("ws/main.va", "const lib", 6, 3, "widgets"),
          edit("ws/main.va", "lib.combine", 0, 3, "widgets"),
          edit("ws/main.va", "lib.Widget", 0, 3, "widgets"),
        ],
      });
    const preparedStdlib = await requestAt(
      "textDocument/prepareRename", "ws/main.va", "fmt.println", 4);
    check("prepareRename refuses stdlib member", !preparedStdlib,
      JSON.stringify(preparedStdlib));
    const renamedStdlib = await requestAt(
      "textDocument/rename", "ws/main.va", "fmt.println", 4,
      { newName: "say" });
    check("rename refuses stdlib member", !renamedStdlib,
      JSON.stringify(renamedStdlib));
  }


  // ---- Enums and error enums ----
  // Exact hover text, hints, tokens, symbols, and edits for variant
  // declarations and uses: qualified, shorthand, pattern, payload,
  // unit, error member, and imported.
  {
    const enumTexts = {
      "enums.va": enumsText, "enums_helper.va": enumsHelper,
      "enums_scratch.va": enumsScratch,
    };
    const enumPos = (file, needle, offset, occurrence = 1) => {
      const text = enumTexts[file];
      let idx = -1;
      for (let i = 0; i < occurrence; i += 1) idx = text.indexOf(needle, idx + 1);
      if (idx < 0) throw new Error(`enum fixture needle not found: ${file} ${needle}`);
      idx += offset;
      const before = text.slice(0, idx);
      return {
        line: before.split("\n").length - 1,
        character: idx - (before.lastIndexOf("\n") + 1),
      };
    };
    const enumRequest = (method, file, needle, offset, extra = {}, occurrence = 1) => {
      const position = enumPos(file, needle, offset, occurrence);
      return request(method, at({ uri: uri(file) },
        position.line, position.character, extra));
    };
    const hoverValue = async (file, needle, offset, occurrence = 1) => {
      const result = await enumRequest(
        "textDocument/hover", file, needle, offset, {}, occurrence);
      return result?.contents?.value ?? null;
    };
    const greenHover =
      "```va\nGreen: Color = 5\n```\n\nThe green one.";
    check("enum variant hover at declaration",
      (await hoverValue("enums.va", "Green = 5", 2)) === greenHover);
    check("enum variant hover at qualified use",
      (await hoverValue("enums.va", "Color.Green", 8)) === greenHover);
    check("enum variant hover at switch pattern",
      (await hoverValue("enums.va", "case Color.Green", 12)) === greenHover);
    check("enum variant hover at shorthand return, ambiguous name",
      (await hoverValue("enums.va", "return .Green", 9)) === greenHover);
    check("enum variant hover at shorthand binding counts discriminant on",
      (await hoverValue("enums.va", ".Blue", 2)) ===
        "```va\nBlue: Color = 6\n```");
    check("enum variant hover at shorthand argument",
      (await hoverValue("enums.va", "take(.Red)", 7)) ===
        "```va\nRed: Color = 0\n```");
    const circleHover =
      "```va\nCircle(radius: f64): Shape = 0\n```\n\nA circle.";
    check("payload variant hover at declaration",
      (await hoverValue("enums.va", "Circle(radius", 2)) === circleHover);
    check("payload variant hover at constructor call",
      (await hoverValue("enums.va", "Shape.Circle(radius: 2.0)", 8)) === circleHover);
    check("payload variant hover at switch pattern",
      (await hoverValue("enums.va", "case Shape.Circle", 12)) === circleHover);
    check("payload variant hover at shorthand constructor",
      (await hoverValue("enums_scratch.va", ".Circle(radius", 3)) ===
        "```va\nCircle(radius: f64): Shape = 0\n```");
    check("unit variant hover",
      (await hoverValue("enums.va", "Shape.Unit", 8)) ===
        "```va\nUnit: Shape = 2\n```");
    check("payload field hover at declaration",
      (await hoverValue("enums.va", "Circle(radius", 9)) ===
        "```va\nradius: f64\n```");
    check("payload field hover at named argument",
      (await hoverValue("enums.va", "Shape.Circle(radius: 2.0)", 15)) ===
        "```va\nradius: f64\n```");
    check("payload field hover at shorthand named argument",
      (await hoverValue("enums_scratch.va", ".Circle(radius", 10)) ===
        "```va\nradius: f64\n```");
    check("error enum member hover at qualified use",
      (await hoverValue("enums.va", "case ParseError.TooBig", 17)) ===
        "```va\nTooBig: ParseError = 1\n```");
    check("error enum member hover at shorthand binding",
      (await hoverValue("enums.va", ".TooBig", 3)) ===
        "```va\nTooBig: ParseError = 1\n```");
    check("imported enum variant hover",
      (await hoverValue("enums.va", "helper.Shade.Dark", 15)) ===
        "```va\nDark: Shade = 0\n```\n\nDark shade.");
    check("imported error enum member hover",
      (await hoverValue("enums.va", "helper.LoadError.Missing", 20)) ===
        "```va\nMissing: LoadError = 0\n```");
    check("enum hover lists variants",
      (await hoverValue("enums.va", "enum Color", 7)) ===
        "```va\nenum Color {\n    Red,\n    Green,\n    Blue,\n}\n```\n\nColors.");
    check("error enum hover says enum(error) and lists variants",
      (await hoverValue("enums.va", "ParseError { Empty", 3)) ===
        "```va\nenum(error) ParseError {\n    Empty,\n    TooBig,\n}\n```");
    check("backed enum hover shows backing type",
      (await hoverValue("enums.va", "enum Backed", 7)) ===
        "```va\nenum Backed : u8 {\n    Low,\n    High,\n}\n```");
    const radiusBindingHover = await hoverValue("enums.va", "|radius|", 3);
    check("payload binding hover shows payload type",
      radiusBindingHover === "```va\nradius: f64\n```",
      JSON.stringify(radiusBindingHover));
    check("error union binding hover",
      (await hoverValue("enums.va", "const result", 8)) ===
        "```va\nconst result: i32 | ParseError\n```");
    check("stdlib error union binding hover",
      (await hoverValue("enums.va", "const j", 7)) ===
        "```va\nconst j: i32 | thread.PanicError\n```");

    // Inlay hints: payload bindings, shorthand and qualified variant
    // bindings, and error-union bindings.
    const enumHints = await request("textDocument/inlayHint", {
      textDocument: { uri: uri("enums.va") },
      range: { start: pos(0, 0), end: pos(200, 0) },
    });
    const hintAt = (needle, offset) => {
      const position = enumPos("enums.va", needle, offset);
      return enumHints.find((h) => h.kind === 1 &&
        h.position.line === position.line &&
        h.position.character === position.character)?.label;
    };
    check("inlay hint for payload binding radius",
      hintAt("|radius|", 7) === ": f64", JSON.stringify(enumHints));
    check("inlay hint for payload binding w",
      hintAt("|w, h|", 2) === ": f64", JSON.stringify(enumHints));
    check("inlay hint for payload binding h",
      hintAt("|w, h|", 5) === ": f64", JSON.stringify(enumHints));
    check("inlay hint for qualified variant binding",
      hintAt("const a", 7) === ": Color", JSON.stringify(enumHints));
    check("inlay hint for payload constructor binding",
      hintAt("const s", 7) === ": Shape", JSON.stringify(enumHints));
    check("inlay hint for error union binding",
      hintAt("const result", 12) === ": i32 | ParseError",
      JSON.stringify(enumHints));
    check("inlay hint for stdlib error union binding",
      hintAt("const j", 7) === ": i32 | thread.PanicError",
      JSON.stringify(enumHints));
    check("inlay hint for optional capture of enum",
      hintAt("|present|", 8) === ": Color", JSON.stringify(enumHints));
    check("inlay hint for switch pattern binding",
      hintAt("case n if", 6) === ": i32", JSON.stringify(enumHints));
    check("parameter hint for shorthand enum argument",
      enumHints.some((h) => h.kind === 2 && h.label === "c:" &&
        h.position.line === enumPos("enums.va", "take(.Red)", 5).line),
      JSON.stringify(enumHints));

    // Definition and type definition.
    const defAt = async (method, file, needle, offset) => {
      const result = await enumRequest(method, file, needle, offset);
      return Array.isArray(result) ? result[0] : result;
    };
    const shorthandDef = await defAt(
      "textDocument/definition", "enums.va", ".Blue", 2);
    check("definition from shorthand variant",
      shorthandDef?.uri === uri("enums.va") &&
        shorthandDef.range.start.line === enumPos("enums.va", "Blue\n", 0).line,
      JSON.stringify(shorthandDef));
    const patternDef = await defAt(
      "textDocument/definition", "enums.va", "case Shape.Circle", 12);
    check("definition from switch pattern variant",
      patternDef?.uri === uri("enums.va") &&
        patternDef.range.start.line === enumPos("enums.va", "Circle(radius", 0).line,
      JSON.stringify(patternDef));
    const importedDef = await defAt(
      "textDocument/definition", "enums.va", "helper.Shade.Dark", 15);
    check("definition from imported variant",
      importedDef?.uri === uri("enums_helper.va") &&
        importedDef.range.start.line === enumPos("enums_helper.va", "Dark,", 0).line,
      JSON.stringify(importedDef));
    const shorthandFieldDef = await defAt(
      "textDocument/definition", "enums_scratch.va", ".Circle(radius", 10);
    check("definition from shorthand payload field",
      shorthandFieldDef?.uri === uri("enums_scratch.va") &&
        shorthandFieldDef.range.start.line ===
          enumPos("enums_scratch.va", "Circle(radius", 7).line,
      JSON.stringify(shorthandFieldDef));
    const variantTypeDef = await defAt(
      "textDocument/typeDefinition", "enums.va", "Color.Green", 8);
    check("type definition from variant use",
      variantTypeDef?.uri === uri("enums.va") &&
        variantTypeDef.range.start.line === enumPos("enums.va", "enum Color", 5).line,
      JSON.stringify(variantTypeDef));
    const errorTypeDef = await defAt(
      "textDocument/typeDefinition", "enums.va", "case ParseError.TooBig", 17);
    check("type definition from error enum member",
      errorTypeDef?.uri === uri("enums.va") &&
        errorTypeDef.range.start.line ===
          enumPos("enums.va", "ParseError { Empty", 0).line,
      JSON.stringify(errorTypeDef));
    const importedTypeDef = await defAt(
      "textDocument/typeDefinition", "enums.va", "helper.Shade.Dark", 15);
    check("type definition from imported variant",
      importedTypeDef?.uri === uri("enums_helper.va") &&
        importedTypeDef.range.start.line ===
          enumPos("enums_helper.va", "enum Shade", 5).line,
      JSON.stringify(importedTypeDef));

    // References and rename, exact edits.
    const enumRange = (file, needle, offset, length) => {
      const position = enumPos(file, needle, offset);
      return {
        start: position,
        end: { line: position.line, character: position.character + length },
      };
    };
    const sortJson = (arr) =>
      [...arr].sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)));
    const checkEnumLocs = (name, got, want) =>
      check(name,
        JSON.stringify(sortJson(got)) === JSON.stringify(sortJson(want)),
        `got ${JSON.stringify(got)} want ${JSON.stringify(want)}`);
    const checkEnumEdits = (name, got, want) => {
      const normalize = (changes) => Object.fromEntries(
        Object.entries(changes ?? {}).sort(([a], [b]) => a.localeCompare(b))
          .map(([u, edits]) => [u, sortJson(edits)]));
      check(name,
        JSON.stringify(normalize(got?.changes)) ===
          JSON.stringify(normalize(want)),
        `got ${JSON.stringify(got)} want ${JSON.stringify(want)}`);
    };
    const enumLoc = (file, needle, offset, length) =>
      ({ uri: uri(file), range: enumRange(file, needle, offset, length) });
    const enumEdit = (file, needle, offset, length, newText) =>
      ({ range: enumRange(file, needle, offset, length), newText });
    checkEnumLocs("references variant Green cover shorthand, qualified, pattern",
      await enumRequest("textDocument/references", "enums.va", "Green = 5", 2,
        { context: { includeDeclaration: true } }),
      [
        enumLoc("enums.va", "Green = 5", 0, 5),
        enumLoc("enums.va", "return .Green", 8, 5),
        enumLoc("enums.va", "Color.Green", 6, 5),
        enumLoc("enums.va", "case Color.Green", 11, 5),
        enumLoc("enums.va", "?Color = Color.Green", 15, 5),
      ]);
    checkEnumEdits("rename variant Green edits shorthand, qualified, pattern",
      await enumRequest("textDocument/rename", "enums.va", "Green = 5", 2,
        { newName: "Emerald" }),
      {
        [uri("enums.va")]: [
          enumEdit("enums.va", "Green = 5", 0, 5, "Emerald"),
          enumEdit("enums.va", "return .Green", 8, 5, "Emerald"),
          enumEdit("enums.va", "Color.Green", 6, 5, "Emerald"),
          enumEdit("enums.va", "case Color.Green", 11, 5, "Emerald"),
          enumEdit("enums.va", "?Color = Color.Green", 15, 5, "Emerald"),
        ],
      });
    checkEnumEdits("rename error member TooBig edits shorthand and pattern",
      await enumRequest("textDocument/rename", "enums.va", "Empty, TooBig", 9,
        { newName: "Huge" }),
      {
        [uri("enums.va")]: [
          enumEdit("enums.va", "Empty, TooBig", 7, 6, "Huge"),
          enumEdit("enums.va", ".TooBig", 1, 6, "Huge"),
          enumEdit("enums.va", "case ParseError.TooBig", 16, 6, "Huge"),
        ],
      });
    checkEnumEdits("rename error enum ParseError edits union annotations",
      await enumRequest("textDocument/rename", "enums.va",
        "ParseError { Empty", 3, { newName: "ParseFailure" }),
      {
        [uri("enums.va")]: [
          enumEdit("enums.va", "ParseError { Empty", 0, 10, "ParseFailure"),
          enumEdit("enums.va", "i32 | ParseError", 6, 10, "ParseFailure"),
          enumEdit("enums.va", "return ParseError.Empty", 7, 10, "ParseFailure"),
          enumEdit("enums.va", "err: ParseError", 5, 10, "ParseFailure"),
          enumEdit("enums.va", "case ParseError.Empty", 5, 10, "ParseFailure"),
          enumEdit("enums.va", "case ParseError.TooBig", 5, 10, "ParseFailure"),
        ],
      });
    checkEnumEdits("rename payload field radius edits qualified and shorthand",
      await enumRequest("textDocument/rename", "enums.va", "Circle(radius", 9,
        { newName: "r" }),
      {
        [uri("enums.va")]: [
          enumEdit("enums.va", "Circle(radius", 7, 6, "r"),
          enumEdit("enums.va", "Shape.Circle(radius: 2.0)", 13, 6, "r"),
        ],
      });

    // Signature help for payload constructors.
    const sigQualified = await enumRequest(
      "textDocument/signatureHelp", "enums.va", "Shape.Rect(h: 2.0", 16);
    check("signature help for payload constructor, named first argument",
      sigQualified?.signatures?.[0]?.label === "Shape.Rect(w: f64, h: f64)" &&
        JSON.stringify(sigQualified.signatures[0].parameters.map((p) => p.label)) ===
          JSON.stringify(["w: f64", "h: f64"]) &&
        sigQualified.activeParameter === 1,
      JSON.stringify(sigQualified));
    const sigNamedSecond = await enumRequest(
      "textDocument/signatureHelp", "enums.va", "w: 1.0", 3);
    check("signature help active parameter follows written name",
      sigNamedSecond?.activeParameter === 0, JSON.stringify(sigNamedSecond));
    const sigShorthand = await enumRequest(
      "textDocument/signatureHelp", "enums_scratch.va", ".Circle(radius: 1.0", 17);
    check("signature help for shorthand payload constructor",
      sigShorthand?.signatures?.[0]?.label === "Shape.Circle(radius: f64)" &&
        sigShorthand.activeParameter === 0,
      JSON.stringify(sigShorthand));

    // Completion detail for variants and error enums.
    const memberPos = enumPos("enums_scratch.va", "const member = Shape.", 21);
    const memberCompletion = await request("textDocument/completion",
      at({ uri: uri("enums_scratch.va") }, memberPos.line, memberPos.character));
    const memberItems = Array.isArray(memberCompletion)
      ? memberCompletion : memberCompletion.items;
    check("member completion lists variants with qualified detail",
      memberItems.some((i) => i.label === "Circle" && i.kind === 20 &&
        i.detail === "Shape.Circle(radius: f64)") &&
        memberItems.some((i) => i.label === "Unit" && i.detail === "Shape.Unit"),
      JSON.stringify(memberItems));

    // Document and workspace symbols.
    const enumSymbols = await request("textDocument/documentSymbol",
      { textDocument: { uri: uri("enums.va") } });
    const colorSym = enumSymbols.find((s) => s.name === "Color");
    check("document symbol enum with variant children",
      colorSym?.kind === 10 && colorSym.detail === "enum Color" &&
        JSON.stringify(colorSym.children.map((c) => [c.name, c.kind, c.detail])) ===
          JSON.stringify([
            ["Red", 22, "Color.Red"],
            ["Green", 22, "Color.Green"],
            ["Blue", 22, "Color.Blue"],
          ]),
      JSON.stringify(colorSym));
    const shapeSym = enumSymbols.find((s) => s.name === "Shape");
    check("document symbol payload variant with field children",
      shapeSym?.children?.[0]?.detail === "Shape.Circle(radius: f64)" &&
        JSON.stringify(shapeSym.children[0].children.map((c) => [c.name, c.kind, c.detail])) ===
          JSON.stringify([["radius", 8, "radius: f64"]]),
      JSON.stringify(shapeSym));
    const parseSym = enumSymbols.find((s) => s.name === "ParseError");
    check("document symbol error enum with member children",
      parseSym?.kind === 10 && parseSym.detail === "enum(error) ParseError" &&
        JSON.stringify(parseSym.children.map((c) => [c.name, c.kind, c.detail])) ===
          JSON.stringify([
            ["Empty", 22, "ParseError.Empty"],
            ["TooBig", 22, "ParseError.TooBig"],
          ]),
      JSON.stringify(parseSym));
    const backedSym = enumSymbols.find((s) => s.name === "Backed");
    check("document symbol backed enum detail",
      backedSym?.detail === "enum Backed : u8", JSON.stringify(backedSym));
    const greenSymbols = await request("workspace/symbol", { query: "Green" });
    check("workspace symbol variant carries container and qualified detail",
      greenSymbols.some((s) => s.name === "Green" && s.kind === 22 &&
        s.detail === "Color.Green" && s.containerName === "Color" &&
        s.location.uri === uri("enums.va")),
      JSON.stringify(greenSymbols));
    const parseSymbols = await request("workspace/symbol", { query: "ParseError" });
    check("workspace symbol error enum detail",
      parseSymbols.some((s) => s.name === "ParseError" && s.kind === 10 &&
        s.detail === "enum(error) ParseError" &&
        s.location.uri === uri("enums.va")),
      JSON.stringify(parseSymbols));

    // Semantic tokens: enum type, variant, error enum, shorthand.
    const legend = caps.semanticTokensProvider.legend;
    const decodeTokens = async (file) => {
      const result = await request("textDocument/semanticTokens/full",
        { textDocument: { uri: uri(file) } });
      const lines = enumTexts[file].split("\n");
      const out = [];
      let line = 0;
      let character = 0;
      for (let i = 0; i < result.data.length; i += 5) {
        const [dl, dc, length, type, mods] = result.data.slice(i, i + 5);
        line += dl;
        character = dl === 0 ? character + dc : dc;
        out.push({
          line, character,
          text: lines[line].slice(character, character + length),
          type: legend.tokenTypes[type],
          mods: legend.tokenModifiers.filter((_, bit) => mods & (1 << bit)),
        });
      }
      return out;
    };
    const enumTokens = await decodeTokens("enums.va");
    const tokenAt = (tokens, file, needle, offset) => {
      const position = enumPos(file, needle, offset);
      return tokens.find((t) => t.line === position.line &&
        t.character === position.character);
    };
    const declGreen = tokenAt(enumTokens, "enums.va", "Green = 5", 0);
    check("semantic token variant declaration",
      declGreen?.type === "enumMember" &&
        declGreen.mods.includes("declaration"), JSON.stringify(declGreen));
    const shorthandBlue = tokenAt(enumTokens, "enums.va", ".Blue", 1);
    check("semantic token shorthand variant",
      shorthandBlue?.type === "enumMember", JSON.stringify(shorthandBlue));
    const errorDecl = tokenAt(enumTokens, "enums.va", "ParseError { Empty", 0);
    check("semantic token error enum declaration",
      errorDecl?.type === "enum" && errorDecl.mods.includes("declaration"),
      JSON.stringify(errorDecl));
    const panicToken = tokenAt(enumTokens, "enums.va", "thread.PanicError", 7);
    check("semantic token stdlib error enum in union",
      panicToken?.type === "enum", JSON.stringify(panicToken));
    const radiusDecl = tokenAt(enumTokens, "enums.va", "Circle(radius", 7);
    check("semantic token payload field declaration",
      radiusDecl?.type === "property", JSON.stringify(radiusDecl));
    const radiusBinding = tokenAt(enumTokens, "enums.va", "|radius|", 1);
    check("semantic token payload binding",
      radiusBinding?.type === "variable" &&
        radiusBinding.mods.includes("declaration"),
      JSON.stringify(radiusBinding));
    const scratchTokens = await decodeTokens("enums_scratch.va");
    const shorthandCircle = tokenAt(scratchTokens, "enums_scratch.va", ".Circle", 1);
    check("semantic token shorthand payload constructor is enum member",
      shorthandCircle?.type === "enumMember", JSON.stringify(shorthandCircle));

    // Snippets for enum and error enum declarations.
    const snippets = JSON.parse(
      readFileSync(join(here, "../snippets/va.json"), "utf8"));
    check("enum snippet",
      snippets.Enum?.prefix === "enum" &&
        snippets.Enum.body.join("\n").includes("enum ${1:Name}"),
      JSON.stringify(snippets.Enum));
    check("error enum snippet",
      snippets["Error enum"]?.prefix === "enumerror" &&
        snippets["Error enum"].body.join("\n").includes("enum(error)"),
      JSON.stringify(snippets["Error enum"]));
  }


  // ---- Completion depth ----
  {
    const compTexts = {
      "comp_members.va": `const collections = @import("collections")
const mem = @import("mem")

struct Point {
    pub x: i32,
    pub y: i32
}

/// Adds the coordinates.
fn sum(self: Point): i32 { return self.x + self.y }

struct Inner { pub v: i32 }
struct Outer { pub inner: Inner }

enum Color { Red, Green }
fn is_red(self: Color): bool { return self == Color.Red }
enum(error) ParseError { Empty, TooBig }

fn make(): Point { return Point { x: 1, y: 2 } }
fn pair(): [Point, i32] { return [Point { x: 1, y: 2 }, 3] }
fn parse(): i32 | ParseError { return 1 }

fn main(): i32 {
    const p = make()
    const q = p
    const o = Outer { inner: Inner { v: 1 } }
    const s = "hello"
    const xs = [1, 2, 3]
    const ps: []Point = [Point { x: 1, y: 2 }]
    const maybe: ?Point = Point { x: 1, y: 2 }
    const result = parse()
    const c = Color.Green
    const anon = { x: 1, y: 2 }
    var storage: [64]u8
    var fixed = mem.heap.fixed(storage[0..64])
    var alloc = fixed.allocator()
    var list: collections.List(i32) = collections.List(i32).init(alloc)
    defer unsafe { list.deinit() }
    var inferred = collections.List(i32).init(alloc)
    defer unsafe { inferred.deinit() }
    var total = q.x + o.inner.v + i32(s.len) + i32(xs.len)
    total += make().x + ps[0].x + anon.x + i32(list.len()) + i32(inferred.len())
    for item in ps {
        total += item.x
    }
    const [first, n] = pair()
    total += first.x + n
    if c.is_red() { total += 1 }
    return total
}
`,
      "comp_shorthand.va": `enum Color { Red, Green = 5, Blue }
enum Mood { Green, Calm }
enum Shape {
    /// A circle.
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Unit
}
enum(error) ParseError { Empty, TooBig }
struct Holder { pub c: Color }

fn take(c: Color): i32 { return i32(c) }
fn take_err(x: i32 | ParseError): i32 { return 1 }
fn pick(): Color { return .Green }
fn parse(): i32 | ParseError { return .TooBig }

fn main(): i32 {
    var c: Color = .Red
    c = .Green
    const annotated: Color = .Blue
    const holder = Holder { c: .Red }
    const shape: Shape = .Unit
    var total = take(.Green) + take_err(.Empty)
    total += i32(annotated) + i32(holder.c) + i32(shape)
    return total
}
`,
      "comp_scratch.va": `enum Color { Red, Green, Blue }
enum Mood { Green, Calm }
enum Shape { Circle(radius: f64), Rect(w: f64, h: f64), Unit }
enum(error) ParseError { Empty, TooBig }
struct Point { pub x: i32, pub y: i32 }

fn add(a: i32, b: i32): i32 { return a + b }
fn pick(): Color { return Color.Green }
fn parse(): i32 | ParseError { return 1 }

fn probe(): i32 {
    const any = .
    const shape: Shape = .
    const qualified = Shape.
    const unknown = zzz.
    const fn_name = add.
    return 0
}

fn cases(c: Color): i32 {
    switch c {
        case Color.Red { return 1 }

    }
    switch pick() {
        case 
    }
    switch c {
        case .Gre
    }
    const s = Shape.Unit
    switch s {
        case Shape.Unit { return 2 }

    }
    const result = parse()
    switch result {
        case ParseError.Empty { return 3 }

    }
    switch c {
        case Color.Red { return 1 }
        case Color.Green { return 2 }
        case Color.Blue { return 3 }
        else { return 0 }

    }
    return 0
}

fn fields(): i32 {
    const named = add(b: 2, )
    const record = Point { x: 1, }
    const payload = Shape.Rect(w: 1.0, )
    const p = Point { x: 1, y: 2 }
    switch p {
        case Point { x: px, } { return px }
        else { return 0 }
    }
}
`,
      "comp_phantom.va": `const fs = @import("fs")
const backdrop = @import("backdrop")
const time = @import("time")
const collections = @import("collections")

struct Widget { pub shown: i32, hidden: i32 }
fn Widget.open(self: Widget): i32 { return self.shown }
fn Widget.make(): Widget { return Widget { shown: 1, hidden: 2 } }
fn poke(self: Widget): i32 { return 1 }
fn scaled(factor: i32, self: Widget): i32 { return factor }
fn double(w: Widget): i32 { return w.shown * 2 }

fn probe(): void | error {
    const bd = backdrop.root()
    const f = fs.open(bd, "./x")?
    const file_members = f.
    const d = time.Duration.from_seconds(2)
    const duration_members = d.
    var buf: [4]i32 = [0, 0, 0, 0]
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    const list_members = xs.
    const w = Widget.make()
    const widget_members = w.
    const duration_type = time.Duration.
    const widget_type = Widget.
}
`,
      "comp_auto.va": `const fmt = @import("fmt")

fn main(): i32 {
    const x = Lis
    return 0
}
`,
      "comp_auto_alias.va": `const cols = @import("collections")

fn main(): i32 {
    const x = Lis
    return 0
}
`,
      "comp_auto_collision.va": `const collections = 1

fn main(): i32 {
    const x = Lis
    return collections
}
`,
      "autohelper.va": `/// Frobnicates.
pub fn frobnicate(n: i32): i32 { return n * 2 }
`,
      "comp_receivers.va": `struct Point { pub x: i32, pub y: i32 }
enum(error) ParseError { Empty, TooBig }
fn parse(): i32 | ParseError { return 1 }
fn probe(maybe: ?Point, xs: []Point): i32 {
    const a = maybe.
    const b = xs.
    const result = parse()
    const c = result.
    const d = maybe.?.x
    const text = "hello wor"
    return d
}
`,
      "comp_misc.va": `struct Point { pub x: i32, pub y: i32 }

#[in
fn f(): i32 { return 1 }

fn main(): i32 {
    const annotated: 
    return f()
}
`,
    };
    for (const [name, text] of Object.entries(compTexts)) {
      writeFileSync(join(dir, name), text);
      notify("textDocument/didOpen", {
        textDocument: { uri: uri(name), languageId: "va", version: 1, text },
      });
    }
    await sleep(500);
    const compPos = (file, needle, offset, occurrence = 1) => {
      const text = compTexts[file];
      let idx = -1;
      for (let i = 0; i < occurrence; i += 1) idx = text.indexOf(needle, idx + 1);
      if (idx < 0) throw new Error(`completion fixture needle not found: ${file} ${needle}`);
      idx += offset;
      const before = text.slice(0, idx);
      return {
        line: before.split("\n").length - 1,
        character: idx - (before.lastIndexOf("\n") + 1),
      };
    };
    const completionAt = async (file, needle, offset, occurrence = 1) => {
      const position = compPos(file, needle, offset, occurrence);
      const result = await request("textDocument/completion",
        at({ uri: uri(file) }, position.line, position.character));
      return Array.isArray(result) ? result : result.items;
    };
    const labels = (items) => items.map((i) => i.label);
    const findItem = (items, label) => items.find((i) => i.label === label);

    check("completion resolve provider advertised",
      caps.completionProvider.resolveProvider === true,
      JSON.stringify(caps.completionProvider));
    check("completion trigger characters cover contexts",
      [".", "@", "#", "(", ",", "{"].every(
        (c) => caps.completionProvider.triggerCharacters.includes(c)),
      JSON.stringify(caps.completionProvider.triggerCharacters));

    // Inferred receivers.
    const qItems = await completionAt("comp_members.va", "q.x", 2);
    check("member completion for inferred copy receiver",
      labels(qItems).includes("x") && labels(qItems).includes("y")
        && findItem(qItems, "sum")?.kind === 2
        && findItem(qItems, "sum")?.detail === "fn sum(self: Point): i32",
      JSON.stringify(qItems));
    check("member items are lean until resolved",
      qItems.every((i) => i.documentation === undefined && i.data !== undefined),
      JSON.stringify(qItems[0]));
    const resolvedSum = await request("completionItem/resolve",
      findItem(qItems, "sum"));
    check("resolve adds signature and doc comment",
      resolvedSum.detail === "fn sum(self: Point): i32"
        && resolvedSum.documentation?.value ===
          "```va\nfn sum(self: Point): i32\n```\n\nAdds the coordinates.",
      JSON.stringify(resolvedSum));
    const chainItems = await completionAt("comp_members.va", "o.inner.v", 8);
    check("member completion for chained receiver",
      JSON.stringify(labels(chainItems)) === JSON.stringify(["v"]),
      JSON.stringify(chainItems));
    const outerItems = await completionAt("comp_members.va", "o.inner.v", 2);
    check("member completion for outer receiver",
      labels(outerItems).includes("inner"), JSON.stringify(outerItems));
    const strItems = await completionAt("comp_members.va", "s.len", 2);
    check("string receiver completes len only",
      JSON.stringify(labels(strItems)) === JSON.stringify(["len"])
        && strItems[0].detail === "len: usize",
      JSON.stringify(strItems));
    const resolvedLen = await request("completionItem/resolve", strItems[0]);
    check("resolve documents builtin len",
      resolvedLen.documentation?.value.includes("len: usize"),
      JSON.stringify(resolvedLen));
    const arrayItems = await completionAt("comp_members.va", "xs.len", 3);
    check("array receiver completes len only",
      JSON.stringify(labels(arrayItems)) === JSON.stringify(["len"]),
      JSON.stringify(arrayItems));
    const callItems = await completionAt("comp_members.va", "make().x", 7);
    check("call receiver completes members",
      labels(callItems).includes("x") && labels(callItems).includes("sum"),
      JSON.stringify(callItems));
    const indexItems = await completionAt("comp_members.va", "ps[0].x", 6);
    check("index receiver completes element members",
      labels(indexItems).includes("x") && labels(indexItems).includes("sum"),
      JSON.stringify(indexItems));
    const anonItems = await completionAt("comp_members.va", "anon.x", 5);
    check("anonymous record receiver completes fields",
      JSON.stringify(labels(anonItems).sort()) === JSON.stringify(["x", "y"]),
      JSON.stringify(anonItems));
    const forItems = await completionAt("comp_members.va", "item.x", 5);
    check("for-loop receiver completes members",
      labels(forItems).includes("x") && labels(forItems).includes("sum"),
      JSON.stringify(forItems));
    const destructureItems = await completionAt("comp_members.va", "first.x", 6);
    check("destructured receiver completes members",
      labels(destructureItems).includes("x"), JSON.stringify(destructureItems));
    const maybeItems = await completionAt("comp_members.va", "maybe: ?Point", 0);
    check("general completion still works at binding",
      labels(maybeItems).includes("Point"), JSON.stringify(labels(maybeItems).slice(0, 5)));
    const enumValueItems = await completionAt("comp_members.va", "c.is_red", 2);
    check("enum value receiver completes methods and variants",
      labels(enumValueItems).includes("is_red")
        && labels(enumValueItems).includes("Green"),
      JSON.stringify(enumValueItems));
    // Member completion must match what the compiler accepts: plain
    // backdrop-first functions (fs.read/write/seek, self second) and
    // associated definitions (Duration.from_seconds, FixedList.on_buf) are
    // not value members; self-first and same-module receiver calls are.
    const phantomLabels = async (needle) =>
      labels(await completionAt("comp_phantom.va", needle, needle.length)).sort();
    check("file value completes only real File methods",
      JSON.stringify(await phantomLabels("const file_members = f."))
        === JSON.stringify(["close", "fd", "reader", "size", "writer"]),
      JSON.stringify(await phantomLabels("const file_members = f.")));
    check("duration value completes no associated constructors",
      JSON.stringify(await phantomLabels("const duration_members = d."))
        === JSON.stringify(["add", "is_zero", "micros", "millis", "nanos", "seconds", "sub"]),
      JSON.stringify(await phantomLabels("const duration_members = d.")));
    check("list value completes no associated constructors",
      !(await phantomLabels("const list_members = xs.")).includes("on_buf")
        && !(await phantomLabels("const list_members = xs.")).includes("init")
        && (await phantomLabels("const list_members = xs.")).includes("push"),
      JSON.stringify(await phantomLabels("const list_members = xs.")));
    check("widget value completes instance, self-first, and receiver calls only",
      JSON.stringify(await phantomLabels("const widget_members = w."))
        === JSON.stringify(["double", "hidden", "open", "poke", "shown"]),
      JSON.stringify(await phantomLabels("const widget_members = w.")));
    check("type name completes associated definitions",
      JSON.stringify(await phantomLabels("const duration_type = time.Duration."))
        === JSON.stringify(["from_micros", "from_millis", "from_nanos", "from_seconds"])
        && JSON.stringify(await phantomLabels("const widget_type = Widget."))
          === JSON.stringify(["make"]),
      JSON.stringify(await phantomLabels("const widget_type = Widget.")));
    const listItems = await completionAt("comp_members.va", "list.len", 5);
    check("generic receiver completes substituted methods, private fields hidden",
      findItem(listItems, "push")?.detail.includes("value: i32")
        && findItem(listItems, "push")?.detail.includes("self: *List(i32)")
        && findItem(listItems, "push")?.detail.includes("T: type")
        && labels(listItems).includes("len")
        && !labels(listItems).includes("items")
        && !labels(listItems).includes("alloc"),
      JSON.stringify(listItems));
    const inferredListItems = await completionAt("comp_members.va", "inferred.len", 9);
    check("inferred generic receiver completes methods",
      labels(inferredListItems).includes("push")
        && labels(inferredListItems).includes("is_empty"),
      JSON.stringify(inferredListItems));
    const unknownItems = await completionAt("comp_scratch.va", "zzz.", 4);
    check("unknown receiver completes nothing",
      unknownItems.length === 0, JSON.stringify(unknownItems));
    const fnNameItems = await completionAt("comp_scratch.va", "add.", 4);
    check("function name receiver completes nothing",
      fnNameItems.length === 0, JSON.stringify(fnNameItems));

    const optionalItems = await completionAt("comp_receivers.va", "maybe.\n", 6);
    check("optional receiver completes nothing, VA rejects member access",
      optionalItems.length === 0, JSON.stringify(optionalItems));
    const sliceItems = await completionAt("comp_receivers.va", "xs.\n", 3);
    check("slice receiver completes len only",
      JSON.stringify(labels(sliceItems)) === JSON.stringify(["len"]),
      JSON.stringify(sliceItems));
    const errorItems = await completionAt("comp_receivers.va", "result.\n", 7);
    check("error-union receiver completes nothing, VA rejects member access",
      errorItems.length === 0, JSON.stringify(errorItems));
    const unwrapItems = await completionAt("comp_receivers.va", "maybe.?.x", 8);
    check("assert-present receiver completes members",
      labels(unwrapItems).includes("x"), JSON.stringify(unwrapItems));
    const stringItems = await completionAt("comp_receivers.va", "hello wor", 9);
    check("completion inside a string offers nothing",
      stringItems.length === 0, JSON.stringify(stringItems));

    // Shorthand variants by expected type.
    const argItems = await completionAt("comp_shorthand.va", "take(.Green)", 6);
    check("shorthand completion in argument uses parameter type",
      JSON.stringify(labels(argItems).sort()) ===
        JSON.stringify(["Blue", "Green", "Red"]),
      JSON.stringify(argItems));
    const assignItems = await completionAt("comp_shorthand.va", "c = .Green", 5);
    check("shorthand completion in assignment uses target type",
      labels(assignItems).includes("Green")
        && !labels(assignItems).includes("Calm"),
      JSON.stringify(assignItems));
    const returnItems = await completionAt("comp_shorthand.va", "return .Green", 8);
    check("shorthand completion in return uses return type",
      labels(returnItems).includes("Green")
        && !labels(returnItems).includes("Calm"),
      JSON.stringify(returnItems));
    const annotatedItems = await completionAt("comp_shorthand.va", "annotated: Color = .Blue", 20);
    check("shorthand completion in annotated binding",
      labels(annotatedItems).includes("Blue")
        && !labels(annotatedItems).includes("Calm"),
      JSON.stringify(annotatedItems));
    const fieldItems2 = await completionAt("comp_shorthand.va", "Holder { c: .Red }", 13);
    check("shorthand completion in record field uses field type",
      labels(fieldItems2).includes("Red")
        && !labels(fieldItems2).includes("Calm"),
      JSON.stringify(fieldItems2));
    const errReturnItems = await completionAt("comp_shorthand.va", "return .TooBig", 8);
    check("shorthand completion in error-union return offers error variants",
      JSON.stringify(labels(errReturnItems).sort()) ===
        JSON.stringify(["Empty", "TooBig"]),
      JSON.stringify(errReturnItems));
    const errArgItems = await completionAt("comp_shorthand.va", "take_err(.Empty)", 10);
    check("shorthand completion in error-union argument offers error variants",
      JSON.stringify(labels(errArgItems).sort()) ===
        JSON.stringify(["Empty", "TooBig"]),
      JSON.stringify(errArgItems));
    const anyItems = await completionAt("comp_scratch.va", "const any = .", 13);
    check("shorthand completion without expected type offers nothing",
      anyItems.length === 0,
      JSON.stringify(anyItems));
    const shapeItems = await completionAt("comp_scratch.va", "const shape: Shape = .", 22);
    check("payload shorthand completion inserts field placeholders",
      findItem(shapeItems, "Circle")?.insertText === "Circle(radius: $1)"
        && findItem(shapeItems, "Circle")?.insertTextFormat === 2
        && findItem(shapeItems, "Rect")?.insertText === "Rect(w: $1, h: $2)",
      JSON.stringify(shapeItems));
    const qualifiedItems = await completionAt("comp_scratch.va", "const qualified = Shape.", 24);
    check("qualified payload completion inserts field placeholders",
      findItem(qualifiedItems, "Circle")?.insertText === "Circle(radius: $1)"
        && findItem(qualifiedItems, "Unit")?.detail === "Shape.Unit",
      JSON.stringify(qualifiedItems));
    const resolvedCircle = await request("completionItem/resolve",
      findItem(qualifiedItems, "Circle"));
    check("variant resolve documentation matches hover format",
      resolvedCircle.documentation?.value ===
        "```va\nCircle(radius: f64): Shape = 0\n```",
      JSON.stringify(resolvedCircle));
    const keywordItems2 = await completionAt("comp_auto.va", "const x = Lis", 10);
    check("enum(error) keyword completion item",
      findItem(keywordItems2, "enum(error)")?.insertText.includes("enum(error)")
        && findItem(keywordItems2, "enum(error)")?.filterText.includes("enumerror"),
      JSON.stringify(findItem(keywordItems2, "enum(error)")));

    // Auto-import.
    const autoItems = await completionAt("comp_auto.va", "const x = Lis", 13);
    const listInit = autoItems.find((i) => i.label === "List"
      && i.detail.includes("import collections"));
    check("auto-import offers stdlib member with import edit",
      listInit?.insertText === "collections.List"
        && listInit.additionalTextEdits?.[0]?.newText ===
          "const collections = @import(\"collections\")\n"
        && listInit.additionalTextEdits?.[0]?.range.start.line === 1,
      JSON.stringify(listInit));
    const resolvedAuto = await request("completionItem/resolve", listInit);
    check("auto-import resolve adds documentation and keeps edit",
      resolvedAuto.documentation?.value.includes("List")
        && resolvedAuto.additionalTextEdits?.length === 1,
      JSON.stringify(resolvedAuto));
    const frob = autoItems.find((i) => i.label === "frobnicate");
    check("auto-import offers workspace module member",
      frob?.insertText === "autohelper.frobnicate"
        && frob.additionalTextEdits?.[0]?.newText ===
          "const autohelper = @import(\"./autohelper\")\n",
      JSON.stringify(frob));
    const aliasItems = await completionAt("comp_auto_alias.va", "const x = Lis", 13);
    const aliased = aliasItems.find((i) => i.label === "cols.List");
    check("already imported module offered under existing alias, no edit",
      aliased !== undefined && aliased.additionalTextEdits === undefined
        && aliased.filterText === "List"
        && !aliasItems.some((i) => i.label === "List"
          && i.detail.includes("import collections")),
      JSON.stringify(aliased));
    const collisionItems = await completionAt("comp_auto_collision.va", "const x = Lis", 13);
    const collided = collisionItems.find((i) => i.label === "List"
      && i.detail.includes("import collections"));
    check("auto-import alias avoids taken name",
      collided?.insertText === "collections_pkg.List"
        && collided.additionalTextEdits?.[0]?.newText ===
          "const collections_pkg = @import(\"collections\")\n",
      JSON.stringify(collided));

    // Switch cases.
    const caseItems = await completionAt("comp_scratch.va", "case Color.Red { return 1 }\n", 29);
    check("case completion offers missing variants and else",
      labels(caseItems).includes("case Color.Green")
        && labels(caseItems).includes("case Color.Blue")
        && labels(caseItems).includes("else")
        && !labels(caseItems).includes("case Color.Red")
        && findItem(caseItems, "case Color.Green")?.insertText
          .startsWith("case Color.Green"),
      JSON.stringify(caseItems));
    const afterCaseItems = await completionAt("comp_scratch.va", "        case \n", 13);
    check("case completion after case keyword inserts qualified pattern",
      findItem(afterCaseItems, "case Color.Red")?.insertText
        .startsWith("Color.Red")
        && labels(afterCaseItems).includes("case Color.Green"),
      JSON.stringify(afterCaseItems));
    const shorthandCaseItems = await completionAt("comp_scratch.va", "case .Gre", 9);
    const greenCase = findItem(shorthandCaseItems, "case Color.Green");
    check("shorthand case completion replaces dot with qualified pattern",
      greenCase?.textEdit?.newText.startsWith("Color.Green")
        && greenCase.textEdit.range.start.character === 13
        && greenCase.textEdit.range.end.character === 17,
      JSON.stringify(greenCase));
    const payloadCaseItems = await completionAt("comp_scratch.va", "case Shape.Unit { return 2 }\n", 30);
    check("case completion offers payload pattern with bindings",
      findItem(payloadCaseItems, "case Shape.Circle")?.insertText
        .includes("case Shape.Circle => |radius|"),
      JSON.stringify(payloadCaseItems));
    const errCaseItems = await completionAt("comp_scratch.va", "case ParseError.Empty { return 3 }\n", 36);
    check("case completion on error union offers missing error variant",
      labels(errCaseItems).includes("case ParseError.TooBig")
        && !labels(errCaseItems).includes("case ParseError.Empty"),
      JSON.stringify(errCaseItems));
    const doneCaseItems = await completionAt("comp_scratch.va", "else { return 0 }\n", 19);
    check("case completion offers nothing when covered with else",
      doneCaseItems.length === 0, JSON.stringify(doneCaseItems));

    // Named arguments and record fields.
    const namedItems = await completionAt("comp_scratch.va", "add(b: 2, )", 10);
    check("named argument completion offers unused parameters",
      findItem(namedItems, "a")?.insertText === "a: $0"
        && !namedItems.some((i) => i.label === "b" && i.insertText === "b: $0"),
      JSON.stringify(namedItems.slice(0, 4)));
    const recordItems = await completionAt("comp_scratch.va", "Point { x: 1, }", 14);
    check("record field completion offers unused fields",
      findItem(recordItems, "y")?.insertText === "y: $0"
        && !recordItems.some((i) => i.label === "x" && i.insertText === "x: $0"),
      JSON.stringify(recordItems.slice(0, 4)));
    const payloadFieldItems = await completionAt("comp_scratch.va", "Shape.Rect(w: 1.0, )", 19);
    check("payload field completion offers unused fields",
      findItem(payloadFieldItems, "h")?.insertText === "h: $0",
      JSON.stringify(payloadFieldItems.slice(0, 4)));
    const patternItems = await completionAt("comp_scratch.va", "case Point { x: px, }", 20);
    check("pattern field completion offers unused fields",
      findItem(patternItems, "y")?.insertText === "y: $0",
      JSON.stringify(patternItems.slice(0, 4)));

    // Attributes and type positions.
    const attrItems = await completionAt("comp_misc.va", "#[in", 4);
    check("attribute completion offers implemented attributes only",
      labels(attrItems).includes("inline")
        && labels(attrItems).includes("deprecated")
        && !labels(attrItems).includes("blocking"),
      JSON.stringify(labels(attrItems)));
    const typeItems2 = await completionAt("comp_misc.va", "const annotated: ", 17);
    check("type position completion offers types, not keywords",
      labels(typeItems2).includes("i32")
        && labels(typeItems2).includes("Point")
        && !labels(typeItems2).includes("fn"),
      JSON.stringify(labels(typeItems2).slice(0, 8)));

    // Ambiguous shorthand hover resolves from expected type.
    const hoverAtComp = async (file, needle, offset) => {
      const position = compPos(file, needle, offset);
      const result = await request("textDocument/hover",
        at({ uri: uri(file) }, position.line, position.character));
      return result?.contents?.value ?? null;
    };
    check("ambiguous shorthand hover in argument uses parameter type",
      (await hoverAtComp("comp_shorthand.va", "take(.Green)", 8)) ===
        "```va\nGreen: Color = 5\n```");
    check("ambiguous shorthand hover in assignment uses target type",
      (await hoverAtComp("comp_shorthand.va", "c = .Green", 7)) ===
        "```va\nGreen: Color = 5\n```");
  }

  // ---- Code actions: quick fixes, refactors, source actions ----
  {
    check("code action kinds advertised",
      JSON.stringify(caps.codeActionProvider.codeActionKinds) ===
        JSON.stringify(["quickfix", "refactor", "refactor.extract",
          "refactor.inline", "source.fixAll", "source.format",
          "source.organizeImports"])
        && caps.codeActionProvider.resolveProvider === false,
      JSON.stringify(caps.codeActionProvider));

    const posOf = (text, index) => {
      const before = text.slice(0, index);
      return {
        line: before.split("\n").length - 1,
        character: index - (before.lastIndexOf("\n") + 1),
      };
    };
    const offsetOf = (text, position) => {
      const lines = text.split("\n");
      let offset = 0;
      for (let i = 0; i < position.line; i++) offset += lines[i].length + 1;
      return offset + position.character;
    };
    const applyAction = (text, file, action) => {
      const edits = [...(action.edit.changes[uri(file)] ?? [])]
        .sort((a, b) => offsetOf(text, b.range.start) - offsetOf(text, a.range.start));
      let result = text;
      for (const edit of edits) {
        result = result.slice(0, offsetOf(result, edit.range.start))
          + edit.newText + result.slice(offsetOf(result, edit.range.end));
      }
      return result;
    };
    let actionVersion = 100;
    const openActionDoc = async (file, text) => {
      const since = notifications.length;
      notify("textDocument/didOpen", {
        textDocument: { uri: uri(file), languageId: "va", version: 1, text },
      });
      await sleep(250);
      const published = notifications.slice(since).filter(
        (n) => n.method === "textDocument/publishDiagnostics"
          && n.params.uri === uri(file));
      return published[published.length - 1]?.params.diagnostics ?? [];
    };
    const changeActionDoc = async (file, text) => {
      const since = notifications.length;
      notify("textDocument/didChange", {
        textDocument: { uri: uri(file), version: ++actionVersion },
        contentChanges: [{ text }],
      });
      await sleep(250);
      const published = notifications.slice(since).filter(
        (n) => n.method === "textDocument/publishDiagnostics"
          && n.params.uri === uri(file));
      return published[published.length - 1]?.params.diagnostics ?? [];
    };
    const actionsAt = (file, text, needle, offsetInNeedle = 0, only) => {
      const index = text.indexOf(needle) + offsetInNeedle;
      const position = posOf(text, index);
      return request("textDocument/codeAction", {
        textDocument: { uri: uri(file) },
        range: { start: position, end: position },
        context: { diagnostics: [], ...(only ? { only } : {}) },
      });
    };
    const actionsForRange = (file, text, needle, only) => {
      const index = text.indexOf(needle);
      return request("textDocument/codeAction", {
        textDocument: { uri: uri(file) },
        range: { start: posOf(text, index), end: posOf(text, index + needle.length) },
        context: { diagnostics: [], ...(only ? { only } : {}) },
      });
    };
    const findAction = (actions, title) => actions.find((a) => a.title === title);

    // Unused import, constant, parameter, and function.
    const unusedText = 'const fmt = @import("fmt")\nconst helper = @import("./helper")\n\nconst unused_const = 2\n\nfn unused_fn(unused_param: i32): i32 {\n    return 3\n}\n\nfn main(): i32 {\n    return 0\n}\n';
    const unusedDiags = await openActionDoc("actions_unused.va", unusedText);
    check("unused diagnostics present for code actions",
      unusedDiags.filter((d) => d.code === "W0001").length === 5,
      JSON.stringify(unusedDiags));
    const unusedActions = await actionsAt("actions_unused.va", unusedText, "const fmt", 7);
    const removeImport = findAction(unusedActions, "Remove unused import `fmt`");
    check("quick fix removes unused import",
      removeImport?.kind === "quickfix"
        && applyAction(unusedText, "actions_unused.va", removeImport)
          === unusedText.replace('const fmt = @import("fmt")\n', ""),
      JSON.stringify(unusedActions.map((a) => a.title)));
    const constActions = await actionsAt("actions_unused.va", unusedText, "unused_const", 2);
    check("quick fix renames unused constant with underscore",
      applyAction(unusedText, "actions_unused.va",
        findAction(constActions, "Rename unused constant `unused_const` to `_unused_const`"))
        === unusedText.replace("unused_const", "_unused_const"),
      JSON.stringify(constActions.map((a) => a.title)));
    const paramActions = await actionsAt("actions_unused.va", unusedText, "unused_param", 2);
    check("quick fix renames unused parameter with underscore",
      Boolean(findAction(paramActions,
        "Rename unused parameter `unused_param` to `_unused_param`")),
      JSON.stringify(paramActions.map((a) => a.title)));
    const fnActions = await actionsAt("actions_unused.va", unusedText, "unused_fn", 2);
    check("quick fix removes unused function",
      applyAction(unusedText, "actions_unused.va",
        findAction(fnActions, "Remove unused function `unused_fn`"))
        === unusedText.replace("fn unused_fn(unused_param: i32): i32 {\n    return 3\n}\n", ""),
      JSON.stringify(fnActions.map((a) => a.title)));
    const fixAllActions = await request("textDocument/codeAction", {
      textDocument: { uri: uri("actions_unused.va") },
      range: { start: pos(0, 0), end: pos(0, 0) },
      context: { diagnostics: [], only: ["source.fixAll"] },
    });
    check("source.fixAll removes only the unused imports",
      fixAllActions.length === 1
        && fixAllActions[0].kind === "source.fixAll"
        && fixAllActions[0].title === "Fix all safe problems"
        && applyAction(unusedText, "actions_unused.va", fixAllActions[0])
          === unusedText
            .replace('const fmt = @import("fmt")\n', "")
            .replace('const helper = @import("./helper")\n', ""),
      JSON.stringify(fixAllActions.map((a) => a.title)));
    const afterFixAll = applyAction(unusedText, "actions_unused.va", fixAllActions[0]);
    const afterFixAllDiags = await changeActionDoc("actions_unused.va", afterFixAll);
    check("unused import diagnostics gone after fixAll",
      !afterFixAllDiags.some((d) => d.message.includes("unused import")),
      JSON.stringify(afterFixAllDiags));

    // Typo corrections and missing imports.
    const typoText = "fn main(): i32 {\n    const total = 41\n    return totl + 1\n}\n";
    await openActionDoc("actions_typo.va", typoText);
    const typoActions = await actionsAt("actions_typo.va", typoText, "totl", 1);
    const typoFix = findAction(typoActions, "Change `totl` to `total`");
    check("quick fix corrects unknown name typo",
      typoFix?.kind === "quickfix"
        && applyAction(typoText, "actions_typo.va", typoFix)
          === typoText.replace("totl", "total"),
      JSON.stringify(typoActions.map((a) => a.title)));
    const typoDiags = await changeActionDoc("actions_typo.va",
      applyAction(typoText, "actions_typo.va", typoFix));
    check("unknown name diagnostic gone after typo fix",
      !typoDiags.some((d) => d.code === "E0200"), JSON.stringify(typoDiags));

    const autoImportText = 'fn main(): i32 {\n    _ = println("hi")\n    return 0\n}\n';
    await openActionDoc("actions_autoimport.va", autoImportText);
    const autoImportActions = await actionsAt(
      "actions_autoimport.va", autoImportText, "println", 1);
    const autoImportFix = findAction(autoImportActions,
      'Import "fmt" and use `fmt.println`');
    check("quick fix imports module for unknown member name",
      Boolean(autoImportFix)
        && applyAction(autoImportText, "actions_autoimport.va", autoImportFix)
          === 'const fmt = @import("fmt")\nfn main(): i32 {\n    _ = fmt.println("hi")\n    return 0\n}\n',
      JSON.stringify(autoImportActions.map((a) => a.title)));
    const autoImportDiags = await changeActionDoc("actions_autoimport.va",
      applyAction(autoImportText, "actions_autoimport.va", autoImportFix));
    check("auto-import fix leaves no errors",
      !autoImportDiags.some((d) => d.severity === 1),
      JSON.stringify(autoImportDiags));

    const missingModuleText = "fn main(): i32 {\n    const xs = collections.list_init(i32)\n    return 0\n}\n";
    await openActionDoc("actions_module.va", missingModuleText);
    const moduleActions = await actionsAt(
      "actions_module.va", missingModuleText, "collections", 1);
    const moduleFix = findAction(moduleActions,
      'Add import `const collections = @import("collections")`');
    check("quick fix adds missing module import",
      Boolean(moduleFix)
        && applyAction(missingModuleText, "actions_module.va", moduleFix)
          .startsWith('const collections = @import("collections")\n'),
      JSON.stringify(moduleActions.map((a) => a.title)));

    const memberText = 'const fmt = @import("fmt")\n\nenum Color { Red, Green, Blue }\n\nstruct Point {\n    pub width: i32,\n    pub height: i32\n}\n\nfn main(): i32 {\n    fmt.printlin("hi")\n    const c = Color.Redd\n    const d: Color = .Gren\n    const p = Point { width: 1, height: 2 }\n    const z: Pooint = p\n    return p.widt + z.width\n}\n';
    await openActionDoc("actions_member.va", memberText);
    const memberActions = await actionsAt("actions_member.va", memberText, "printlin", 1);
    check("quick fix corrects module member typo",
      Boolean(findAction(memberActions, "Change `printlin` to `println`")),
      JSON.stringify(memberActions.map((a) => a.title)));
    const variantActions = await actionsAt("actions_member.va", memberText, "Redd", 1);
    check("quick fix corrects variant typo",
      Boolean(findAction(variantActions, "Change `Redd` to `Red`")),
      JSON.stringify(variantActions.map((a) => a.title)));
    const shorthandActions = await actionsAt("actions_member.va", memberText, ".Gren", 2);
    check("quick fix corrects shorthand variant typo",
      Boolean(findAction(shorthandActions, "Change `Gren` to `Green`")),
      JSON.stringify(shorthandActions.map((a) => a.title)));
    const fieldActions = await actionsAt("actions_member.va", memberText, "p.widt", 3);
    check("quick fix corrects field typo",
      Boolean(findAction(fieldActions, "Change `widt` to `width`")),
      JSON.stringify(fieldActions.map((a) => a.title)));
    const typeActions = await actionsAt("actions_member.va", memberText, "Pooint", 1);
    check("quick fix corrects unknown type typo",
      Boolean(findAction(typeActions, "Change `Pooint` to `Point`")),
      JSON.stringify(typeActions.map((a) => a.title)));

    // Missing switch arms: enum, payload enum, error enum, error
    // union, and optional.
    const switchText = 'enum Color { Red, Green, Blue }\n\nenum Shape {\n    Circle(radius: f64),\n    Unit\n}\n\nenum(error) LoadError { Missing, Denied }\n\nfn load(ok: bool): i32 | LoadError {\n    if ok { return 42 }\n    return LoadError.Missing\n}\n\nfn code(c: Color): i32 {\n    return switch c {\n        case Color.Red { 1 }\n        case Color.Green { 2 }\n    }\n}\n\nfn area(s: Shape): f64 {\n    return switch s {\n        case Shape.Unit { 0.0 }\n    }\n}\n\nfn describe(e: LoadError): i32 {\n    return switch e {\n        case LoadError.Missing { 1 }\n    }\n}\n\nfn optional_code(m: ?i32): i32 {\n    switch m {\n        case i32 => |v| { return v }\n    }\n}\n\nfn main(): i32 {\n    const r = load(true)\n    switch r {\n        case i32 => |v| { return v }\n    }\n    return code(Color.Red)\n}\n';
    await openActionDoc("actions_switch.va", switchText);
    const enumArmActions = await actionsAt("actions_switch.va", switchText, "switch c", 1);
    const enumArmFix = findAction(enumArmActions,
      "Add missing switch arms with `unreachable` placeholder");
    check("quick fix adds missing enum arm",
      Boolean(enumArmFix)
        && applyAction(switchText, "actions_switch.va", enumArmFix)
          .includes("        case Color.Blue { unreachable }\n"),
      JSON.stringify(enumArmActions.map((a) => a.title)));
    const payloadArmActions = await actionsAt("actions_switch.va", switchText, "switch s", 1);
    const payloadArmFix = findAction(payloadArmActions,
      "Add missing switch arms with `unreachable` placeholder");
    check("quick fix adds missing payload arm with binding",
      Boolean(payloadArmFix)
        && applyAction(switchText, "actions_switch.va", payloadArmFix)
          .includes("        case Shape.Circle => |_radius| { unreachable }\n"),
      JSON.stringify(payloadArmActions.map((a) => a.title)));
    const errorArmActions = await actionsAt("actions_switch.va", switchText, "switch e", 1);
    const errorArmFix = findAction(errorArmActions,
      "Add missing switch arms with `unreachable` placeholder");
    check("quick fix adds missing error-enum arm",
      Boolean(errorArmFix)
        && applyAction(switchText, "actions_switch.va", errorArmFix)
          .includes("        case LoadError.Denied { unreachable }\n"),
      JSON.stringify(errorArmActions.map((a) => a.title)));
    const unionArmActions = await actionsAt("actions_switch.va", switchText, "switch r", 1);
    const unionArmFix = findAction(unionArmActions,
      "Add missing switch arms with `unreachable` placeholder");
    check("quick fix adds missing error-union arm",
      Boolean(unionArmFix)
        && applyAction(switchText, "actions_switch.va", unionArmFix)
          .includes("        case LoadError => |_value| { unreachable }\n"),
      JSON.stringify(unionArmActions.map((a) => a.title)));
    const optionalArmActions = await actionsAt("actions_switch.va", switchText, "switch m", 1);
    const optionalArmFix = findAction(optionalArmActions,
      "Add else arm with `unreachable` placeholder");
    check("quick fix adds else arm for optional switch",
      Boolean(optionalArmFix)
        && applyAction(switchText, "actions_switch.va", optionalArmFix)
          .includes("        else { unreachable }\n"),
      JSON.stringify(optionalArmActions.map((a) => a.title)));
    let fixedSwitch = switchText;
    for (const fix of [optionalArmFix, unionArmFix, errorArmFix, payloadArmFix, enumArmFix]) {
      fixedSwitch = applyAction(fixedSwitch, "actions_switch.va", fix);
    }
    const switchDiags = await changeActionDoc("actions_switch.va", fixedSwitch);
    check("non-exhaustive diagnostics gone after arm fixes",
      !switchDiags.some((d) => d.code === "E0316"),
      JSON.stringify(switchDiags));

    // Return placeholders, unreachable statement, duplicate arm.
    const returnText = "fn f(x: i32): i32 {\n    if x > 0 { return x }\n}\n\nfn g(): i32 {\n    return\n}\n\nfn main(): i32 {\n    return f(1) + g()\n}\n";
    await openActionDoc("actions_return.va", returnText);
    const finishActions = await actionsAt("actions_return.va", returnText, "fn f", 3);
    const finishFix = findAction(finishActions,
      "Add placeholder `return unreachable` at the end");
    check("quick fix adds placeholder return at end of function",
      Boolean(finishFix)
        && applyAction(returnText, "actions_return.va", finishFix)
          .includes("    return unreachable\n}\n"),
      JSON.stringify(finishActions.map((a) => a.title)));
    const bareReturnActions = await actionsAt(
      "actions_return.va", returnText, "    return\n", 6);
    const bareReturnFix = findAction(bareReturnActions,
      "Add placeholder return value `unreachable`");
    check("quick fix adds placeholder return value",
      Boolean(bareReturnFix)
        && applyAction(returnText, "actions_return.va", bareReturnFix)
          .includes("    return unreachable\n"),
      JSON.stringify(bareReturnActions.map((a) => a.title)));
    const fixedReturn = applyAction(
      applyAction(returnText, "actions_return.va", bareReturnFix),
      "actions_return.va", finishFix);
    const returnDiags = await changeActionDoc("actions_return.va", fixedReturn);
    check("missing return diagnostics gone after placeholder fixes",
      !returnDiags.some((d) => d.code === "E0314"),
      JSON.stringify(returnDiags));

    const unreachableText = "fn main(): i32 {\n    return 0\n    const y = 1\n    return y\n}\n";
    await openActionDoc("actions_unreachable.va", unreachableText);
    const unreachableActions = await actionsAt(
      "actions_unreachable.va", unreachableText, "const y", 7);
    const unreachableFix = findAction(unreachableActions,
      "Remove unreachable statement");
    check("quick fix removes unreachable statement",
      Boolean(unreachableFix)
        && applyAction(unreachableText, "actions_unreachable.va", unreachableFix)
          === "fn main(): i32 {\n    return 0\n    return y\n}\n",
      JSON.stringify(unreachableActions.map((a) => a.title)));

    const panicDeadText = "fn f(c: bool): void {\n    if c {\n        panic(\"hrlo\")\n        var x = 1\n        assert(x == 1, \"y\")\n    }\n}\nfn main(): i32 { return 0 }\n";
    const panicDeadDiags = await openActionDoc("actions_panic_dead.va", panicDeadText);
    const panicDead = panicDeadDiags.find((d) => d.code === "W0503");
    check("unreachable after panic diagnosed greyed with cause",
      Boolean(panicDead)
        && panicDead.severity === 2
        && panicDead.message === "unreachable code: this can never run"
        && JSON.stringify(panicDead.tags) === "[1]"
        && panicDead.range.start.line === 3
        && panicDead.relatedInformation?.[0]?.message
          === "the expression above never returns, so nothing after it in this block runs"
        && panicDead.relatedInformation?.[0]?.location.range.start.line === 2,
      JSON.stringify(panicDeadDiags));
    const panicDeadActions = await actionsAt(
      "actions_panic_dead.va", panicDeadText, "var x", 4);
    const panicDeadFix = findAction(panicDeadActions,
      "Remove unreachable statement");
    check("quick fix removes statement after panic",
      Boolean(panicDeadFix)
        && applyAction(panicDeadText, "actions_panic_dead.va", panicDeadFix)
          === panicDeadText.replace("        var x = 1\n", ""),
      JSON.stringify(panicDeadActions.map((a) => a.title)));

    const duplicateText = "enum Color { Red, Green }\n\nfn code(c: Color): i32 {\n    return switch c {\n        case Color.Red { 1 }\n        case Color.Red { 2 }\n        case Color.Green { 3 }\n    }\n}\n\nfn main(): i32 {\n    return code(Color.Red)\n}\n";
    await openActionDoc("actions_duplicate.va", duplicateText);
    const duplicateActions = await actionsAt(
      "actions_duplicate.va", duplicateText, "case Color.Red { 2 }", 6);
    const duplicateFix = findAction(duplicateActions,
      "Remove duplicate switch arm");
    check("quick fix removes duplicate switch arm",
      Boolean(duplicateFix)
        && applyAction(duplicateText, "actions_duplicate.va", duplicateFix)
          === duplicateText.replace("        case Color.Red { 2 }\n", ""),
      JSON.stringify(duplicateActions.map((a) => a.title)));

    // Refactors: annotations, extract variable, inline variable.
    const refactorText = 'enum Color { Red, Green, Blue }\n\nenum(error) LoadError { Missing, Denied }\n\nfn load(ok: bool): i32 | LoadError {\n    if ok { return 42 }\n    return LoadError.Missing\n}\n\nfn divmod(a: i32, b: i32): [i32, i32] {\n    return [a / b, a % b]\n}\n\nfn add(a: i32, b: i32) {\n    return a + b\n}\n\nfn main(): i32 {\n    const total = 40 + 2\n    const color = Color.Green\n    const result = load(true)\n    const [q, r] = divmod(47, 5)\n    const annotated: i32 = 1\n    const widened: i64 = 1\n    return total + q + r + annotated + i32(widened) + add(1, 2)\n}\n';
    await openActionDoc("actions_refactor.va", refactorText);
    const annotateActions = await actionsAt(
      "actions_refactor.va", refactorText, "const total", 7, ["refactor"]);
    const annotateFix = findAction(annotateActions, "Add type annotation `: i32`");
    check("refactor adds inferred type annotation",
      annotateFix?.kind === "refactor"
        && applyAction(refactorText, "actions_refactor.va", annotateFix)
          .includes("const total: i32 = 40 + 2"),
      JSON.stringify(annotateActions.map((a) => a.title)));
    const enumAnnotateActions = await actionsAt(
      "actions_refactor.va", refactorText, "const color", 7, ["refactor"]);
    check("refactor adds enum type annotation",
      Boolean(findAction(enumAnnotateActions, "Add type annotation `: Color`")),
      JSON.stringify(enumAnnotateActions.map((a) => a.title)));
    const unionAnnotateActions = await actionsAt(
      "actions_refactor.va", refactorText, "const result", 7, ["refactor"]);
    check("refactor adds error-union type annotation",
      Boolean(findAction(unionAnnotateActions,
        "Add type annotation `: i32 | LoadError`")),
      JSON.stringify(unionAnnotateActions.map((a) => a.title)));
    const destructureActions = await actionsAt(
      "actions_refactor.va", refactorText, "const [q, r]", 8, ["refactor"]);
    const destructureFix = findAction(destructureActions,
      "Add type annotation `: [i32, i32]`");
    check("refactor annotates destructuring pattern as a whole",
      Boolean(destructureFix)
        && applyAction(refactorText, "actions_refactor.va", destructureFix)
          .includes("const [q, r]: [i32, i32] = divmod(47, 5)"),
      JSON.stringify(destructureActions.map((a) => a.title)));
    const returnTypeActions = await actionsAt(
      "actions_refactor.va", refactorText, "fn add", 3, ["refactor"]);
    const returnTypeFix = findAction(returnTypeActions, "Add return type `: i32`");
    check("refactor adds inferred return type",
      Boolean(returnTypeFix)
        && applyAction(refactorText, "actions_refactor.va", returnTypeFix)
          .includes("fn add(a: i32, b: i32): i32 {"),
      JSON.stringify(returnTypeActions.map((a) => a.title)));
    const redundantActions = await actionsAt(
      "actions_refactor.va", refactorText, "const annotated", 7, ["refactor"]);
    const redundantFix = findAction(redundantActions,
      "Remove redundant type annotation");
    check("refactor removes redundant annotation",
      Boolean(redundantFix)
        && applyAction(refactorText, "actions_refactor.va", redundantFix)
          .includes("const annotated = 1"),
      JSON.stringify(redundantActions.map((a) => a.title)));
    const widenedActions = await actionsAt(
      "actions_refactor.va", refactorText, "const widened", 7, ["refactor"]);
    check("refactor keeps annotation that determines the type",
      !findAction(widenedActions, "Remove redundant type annotation"),
      JSON.stringify(widenedActions.map((a) => a.title)));
    check("no extract function action is offered",
      ![...annotateActions, ...returnTypeActions]
        .some((a) => a.title.includes("Extract function")));

    const extractText = "fn compute(a: i32, b: i32, c: i32): i32 {\n    return (a + b) * c\n}\n\nfn main(): i32 {\n    return compute(1, 2, 3)\n}\n";
    await openActionDoc("actions_extract.va", extractText);
    const extractActions = await actionsForRange(
      "actions_extract.va", extractText, "a + b", ["refactor"]);
    const extractFix = findAction(extractActions, "Extract variable `extracted`");
    check("refactor extracts selected expression into a const",
      extractFix?.kind === "refactor.extract"
        && applyAction(extractText, "actions_extract.va", extractFix)
          === "fn compute(a: i32, b: i32, c: i32): i32 {\n    const extracted = a + b\n    return (extracted) * c\n}\n\nfn main(): i32 {\n    return compute(1, 2, 3)\n}\n",
      JSON.stringify(extractActions.map((a) => a.title)));
    const extractDiags = await changeActionDoc("actions_extract.va",
      applyAction(extractText, "actions_extract.va", extractFix));
    check("extract variable leaves no errors",
      !extractDiags.some((d) => d.severity === 1),
      JSON.stringify(extractDiags));

    const inlineText = "fn compute(a: i32, b: i32): i32 {\n    const total = a + b\n    return total * 2\n}\n\nfn main(): i32 {\n    return compute(1, 2)\n}\n";
    await openActionDoc("actions_inline.va", inlineText);
    const inlineActions = await actionsAt(
      "actions_inline.va", inlineText, "const total", 7, ["refactor"]);
    const inlineFix = findAction(inlineActions, "Inline variable `total`");
    check("refactor inlines single-use pure binding",
      inlineFix?.kind === "refactor.inline"
        && applyAction(inlineText, "actions_inline.va", inlineFix)
          === "fn compute(a: i32, b: i32): i32 {\n    return (a + b) * 2\n}\n\nfn main(): i32 {\n    return compute(1, 2)\n}\n",
      JSON.stringify(inlineActions.map((a) => a.title)));

    const onlyQuickfix = await actionsAt(
      "actions_refactor.va", refactorText, "const total", 7, ["quickfix"]);
    check("only filter keeps refactor actions out of quickfix requests",
      onlyQuickfix.every((a) => a.kind === "quickfix"),
      JSON.stringify(onlyQuickfix.map((a) => a.kind)));
  }


  // ---- Call hierarchy, declaration, implementation, document links ----
  {
    for (const key of ["callHierarchyProvider", "declarationProvider",
      "implementationProvider", "documentLinkProvider"]) {
      check(`capability ${key}`, Boolean(caps[key]), JSON.stringify(caps[key]));
    }
    check("document links resolve inline",
      caps.documentLinkProvider.resolveProvider === false,
      JSON.stringify(caps.documentLinkProvider));

    const navLib = [
      "pub struct Point {",
      "    pub x: i32,",
      "    pub y: i32",
      "}",
      "",
      "pub fn sum(self: *Point): i32 {",
      "    return self.x + self.y",
      "}",
      "",
      "pub fn helper(n: i32): i32 {",
      "    if n <= 0 { return 0 }",
      "    return helper(n - 1) + 1",
      "}",
      "",
      "pub fn ping(n: i32): i32 {",
      "    return pong(n)",
      "}",
      "",
      "pub fn pong(n: i32): i32 {",
      "    return ping(n)",
      "}",
      "",
      "pub enum Shape {",
      "    Circle(radius: f64),",
      "    Unit",
      "}",
      "",
      "pub enum(error) ParseError { Empty, TooBig }",
      "",
      "pub type PointAlias = Point",
      "",
      "pub fn twice(T: type, v: T): T {",
      "    return v",
      "}",
      "",
    ].join("\n");
    const navMain = [
      'const lib = @import("./nav_lib")',
      'const mid = @import("./nav_mid")',
      'const io = @import("io")',
      'const collections = @import("collections")',
      'const fmt = @import("fmt")',
      'const broken = @import("./nav_missing")',
      "",
      "/// Runs `lib.helper` over a `collections.List`; see https://example.com/docs.",
      "fn run(p: lib.Point): i32 {",
      "    const add = fn(x: i32): i32 { return lib.helper(x) }",
      "    const a = add(1)",
      "    const b = p.sum()",
      "    const c = lib.twice(i32, 3)",
      "    const s = lib.Shape.Circle(radius: 2.0)",
      '    fmt.println("{}", [a])',
      "    const n = @size_of(i32)",
      "    return a + b + c",
      "}",
      "",
      "fn caller(): i32 {",
      "    return run(lib.Point { x: 1, y: 2 })",
      "}",
      "",
      "type LocalAlias = lib.Point",
      "",
      "fn alias_user(p: LocalAlias): i32 {",
      "    return p.x",
      "}",
      "",
      "const helper_alias = lib.helper",
      "",
      "fn use_alias(): i32 {",
      "    return helper_alias(2)",
      "}",
      "",
      "fn via_mid(): i32 {",
      "    return mid.inner.helper(1)",
      "}",
      "",
      "fn writer_user(w: io.Writer): void {",
      "    return",
      "}",
      "",
      "fn list_user(xs: collections.List(i32)): void {",
      "    return",
      "}",
      "",
      "const empty_error = lib.ParseError.Empty",
      "",
    ].join("\n");
    writeFileSync(join(dir, "nav_lib.va"), navLib);
    writeFileSync(join(dir, "nav_main.va"), navMain);
    writeFileSync(join(dir, "nav_mid.va"), 'pub const inner = @import("./nav_lib")\n');
    // Deliberately not opened: incoming calls must still find it.
    writeFileSync(join(dir, "nav_unopened.va"),
      'const lib = @import("./nav_lib")\n\nfn sneaky(): i32 {\n    return lib.helper(9)\n}\n');
    for (const [name, text] of [["nav_lib.va", navLib], ["nav_main.va", navMain]]) {
      notify("textDocument/didOpen", {
        textDocument: { uri: uri(name), languageId: "va", version: 1, text },
      });
    }
    await sleep(300);

    const navPos = (text, needle, offsetInNeedle = 0) => {
      const index = text.indexOf(needle) + offsetInNeedle;
      const before = text.slice(0, index);
      return {
        line: before.split("\n").length - 1,
        character: index - (before.lastIndexOf("\n") + 1),
      };
    };
    const navAt = (file, text, needle, offsetInNeedle = 0) => ({
      textDocument: { uri: uri(file) },
      position: navPos(text, needle, offsetInNeedle),
    });
    const prepare = (file, text, needle, off = 0) =>
      request("textDocument/prepareCallHierarchy", navAt(file, text, needle, off));
    const incoming = (item) => request("callHierarchy/incomingCalls", { item });
    const outgoing = (item) => request("callHierarchy/outgoingCalls", { item });
    const names = (calls, key) => calls.map((c) => c[key].name).sort();

    const helperItems = await prepare("nav_lib.va", navLib, "fn helper", 4);
    check("prepare call hierarchy on function declaration",
      helperItems?.length === 1 && helperItems[0].name === "helper"
        && helperItems[0].kind === 12
        && helperItems[0].detail === "fn helper(n: i32): i32"
        && helperItems[0].uri === uri("nav_lib.va")
        && JSON.stringify(helperItems[0].selectionRange)
          === JSON.stringify({ start: { line: 9, character: 7 }, end: { line: 9, character: 13 } }),
      JSON.stringify(helperItems));
    const helperIncoming = await incoming(helperItems[0]);
    check("incoming calls include recursion, closure, and unopened file",
      JSON.stringify(names(helperIncoming, "from"))
        === JSON.stringify(["add", "helper", "sneaky", "via_mid"]),
      JSON.stringify(helperIncoming));
    const sneaky = helperIncoming.find((c) => c.from.name === "sneaky");
    check("incoming call from unopened file has exact range",
      sneaky.from.uri === uri("nav_unopened.va")
        && JSON.stringify(sneaky.fromRanges)
          === JSON.stringify([{ start: { line: 3, character: 15 }, end: { line: 3, character: 21 } }]),
      JSON.stringify(sneaky));
    const helperOutgoing = await outgoing(helperItems[0]);
    check("outgoing calls of recursive function is itself",
      JSON.stringify(names(helperOutgoing, "to")) === JSON.stringify(["helper"])
        && helperOutgoing[0].fromRanges.length === 1,
      JSON.stringify(helperOutgoing));

    const pingItems = await prepare("nav_lib.va", navLib, "fn ping", 4);
    const pingOutgoing = await outgoing(pingItems[0]);
    const pingIncoming = await incoming(pingItems[0]);
    check("mutual recursion outgoing and incoming",
      JSON.stringify(names(pingOutgoing, "to")) === JSON.stringify(["pong"])
        && JSON.stringify(names(pingIncoming, "from")) === JSON.stringify(["pong"]),
      JSON.stringify({ pingOutgoing, pingIncoming }));

    const runItems = await prepare("nav_main.va", navMain, "fn run", 4);
    const runOutgoing = await outgoing(runItems[0]);
    check("outgoing calls cover closure, method, generic, variant constructor",
      JSON.stringify(names(runOutgoing, "to"))
        === JSON.stringify(["Circle", "add", "sum", "twice"]),
      JSON.stringify(runOutgoing));
    const sumCall = runOutgoing.find((c) => c.to.name === "sum");
    check("method callee item is a method with exact call range",
      sumCall.to.kind === 6 && sumCall.to.uri === uri("nav_lib.va")
        && JSON.stringify(sumCall.fromRanges)
          === JSON.stringify([{ start: { line: 11, character: 16 }, end: { line: 11, character: 19 } }]),
      JSON.stringify(sumCall));
    const circleCall = runOutgoing.find((c) => c.to.name === "Circle");
    check("variant constructor callee item",
      circleCall.to.kind === 22 && circleCall.to.detail.includes("Shape.Circle"),
      JSON.stringify(circleCall));
    check("intrinsic and synthetic fmt calls have no outgoing item",
      !runOutgoing.some((c) => ["size_of", "println"].includes(c.to.name)),
      JSON.stringify(runOutgoing.map((c) => c.to.name)));
    const addCall = runOutgoing.find((c) => c.to.name === "add");
    const addOutgoing = await outgoing(addCall.to);
    check("expanding a closure item shows its own callees",
      JSON.stringify(names(addOutgoing, "to")) === JSON.stringify(["helper"]),
      JSON.stringify(addOutgoing));
    const runIncoming = await incoming(runItems[0]);
    check("incoming calls of run",
      JSON.stringify(names(runIncoming, "from")) === JSON.stringify(["caller"]),
      JSON.stringify(runIncoming));
    check("prepare on intrinsic is null",
      (await prepare("nav_main.va", navMain, "@size_of", 2)) === null);
    check("prepare on struct is null",
      (await prepare("nav_lib.va", navLib, "struct Point", 8)) === null);
    const circleItems = await prepare("nav_main.va", navMain, "Shape.Circle", 7);
    check("prepare on variant constructor use",
      circleItems?.[0]?.name === "Circle" && circleItems[0].kind === 22,
      JSON.stringify(circleItems));

    // Declaration follows aliases and re-exports to the original.
    const aliasDecl = await request("textDocument/declaration",
      navAt("nav_main.va", navMain, "p: LocalAlias", 4));
    check("declaration through type alias lands on concrete type",
      aliasDecl?.uri === uri("nav_lib.va") && aliasDecl.range.start.line === 0,
      JSON.stringify(aliasDecl));
    const fnAliasDecl = await request("textDocument/declaration",
      navAt("nav_main.va", navMain, "return helper_alias", 8));
    check("declaration through function alias lands on original function",
      fnAliasDecl?.uri === uri("nav_lib.va") && fnAliasDecl.range.start.line === 9,
      JSON.stringify(fnAliasDecl));
    const reexportDecl = await request("textDocument/declaration",
      navAt("nav_main.va", navMain, "mid.inner.helper", 5));
    check("declaration through re-export lands on imported file",
      reexportDecl?.uri === uri("nav_lib.va") && reexportDecl.range.start.line === 0,
      JSON.stringify(reexportDecl));
    check("declaration on intrinsic is null",
      (await request("textDocument/declaration",
        navAt("nav_main.va", navMain, "@size_of", 2))) === null);

    // Implementation: alias, enum and variant, error member, type
    // function template, vtable providers, and honest nulls.
    const aliasImpl = await request("textDocument/implementation",
      navAt("nav_main.va", navMain, "p: LocalAlias", 4));
    check("implementation of type alias is concrete type",
      aliasImpl?.length === 1 && aliasImpl[0].uri === uri("nav_lib.va")
        && aliasImpl[0].range.start.line === 0,
      JSON.stringify(aliasImpl));
    const shapeImpl = await request("textDocument/implementation",
      navAt("nav_main.va", navMain, "lib.Shape.Circle", 5));
    check("implementation of enum is its variants",
      shapeImpl?.length === 2
        && shapeImpl.every((l) => l.uri === uri("nav_lib.va"))
        && shapeImpl.map((l) => l.range.start.line).join(",") === "23,24",
      JSON.stringify(shapeImpl));
    const circleImpl = await request("textDocument/implementation",
      navAt("nav_main.va", navMain, "Shape.Circle", 7));
    check("implementation of variant is its enum",
      circleImpl?.length === 1 && circleImpl[0].range.start.line === 22,
      JSON.stringify(circleImpl));
    const errorImpl = await request("textDocument/implementation",
      navAt("nav_main.va", navMain, "ParseError.Empty", 12));
    check("implementation of error member is its error enum",
      errorImpl?.length === 1 && errorImpl[0].uri === uri("nav_lib.va")
        && errorImpl[0].range.start.line === 27,
      JSON.stringify(errorImpl));
    const listImpl = await request("textDocument/implementation",
      navAt("nav_main.va", navMain, "collections.List", 13));
    check("implementation of type function instantiation is its template",
      listImpl?.length === 1
        && listImpl[0].uri.endsWith("stdlib/collections/src/list.va"),
      JSON.stringify(listImpl));
    const writerImpl = await request("textDocument/implementation",
      navAt("nav_main.va", navMain, "w: io.Writer", 6));
    check("implementation of io.Writer lists its providers",
      writerImpl?.length >= 3
        && writerImpl.every((l) => l.uri.includes("stdlib/io/"))
        && writerImpl.some((l) =>
          readFileSync(new URL(l.uri), "utf8").split("\n")[l.range.start.line]
            .includes("fn stdout")),
      JSON.stringify(writerImpl));
    check("implementation of ordinary function is null",
      (await request("textDocument/implementation",
        navAt("nav_lib.va", navLib, "fn helper", 4))) === null);
    check("implementation of plain struct is null",
      (await request("textDocument/implementation",
        navAt("nav_lib.va", navLib, "struct Point", 8))) === null);


    // Semantic tokens: the error enum name is an enum declaration, and
    // no semantic token covers `enum` or `error`, so the grammar scopes
    // (keyword.declaration.enum, keyword.control.modifier.error) stay
    // distinct in resolved theme colors, not only in scope names.
    const navTokens = await request("textDocument/semanticTokens/full",
      { textDocument: { uri: uri("nav_lib.va") } });
    const decoded = [];
    let tokLine = 0, tokChar = 0;
    for (let i = 0; i < navTokens.data.length; i += 5) {
      const [dl, dc, len, type, mods] = navTokens.data.slice(i, i + 5);
      tokLine += dl;
      tokChar = dl === 0 ? tokChar + dc : dc;
      decoded.push({ line: tokLine, character: tokChar, len, type, mods });
    }
    const parseErrorTok = decoded.find((t) => t.line === 27 && t.character === 16);
    check("semantic token for error enum name is enum declaration",
      parseErrorTok?.type === 3 && (parseErrorTok.mods & 1) === 1
        && parseErrorTok.len === "ParseError".length,
      JSON.stringify(parseErrorTok));
    check("no semantic token flattens enum(error) keywords",
      !decoded.some((t) => t.line === 27 && t.character < 16),
      JSON.stringify(decoded.filter((t) => t.line === 27)));

    // Document links: imports, doc-comment names, URLs, broken import.
    const links = await request("textDocument/documentLink",
      { textDocument: { uri: uri("nav_main.va") } });
    const linkFor = (needle) => links.find((l) => l.tooltip === needle
      || l.target === needle);
    const libLink = links.find((l) => l.target === uri("nav_lib.va"));
    check("document link for relative import with exact range",
      JSON.stringify(libLink?.range)
        === JSON.stringify({ start: { line: 0, character: 21 }, end: { line: 0, character: 30 } }),
      JSON.stringify(links));
    check("document link for stdlib import",
      links.some((l) => l.target.endsWith("stdlib/io/lib.va")
        && l.tooltip === "io"),
      JSON.stringify(links));
    check("broken import gets no document link",
      !links.some((l) => l.tooltip === "nav_missing"
        || l.target.includes("nav_missing")),
      JSON.stringify(links));
    check("document link for doc-comment name",
      links.some((l) => l.target === `${uri("nav_lib.va")}#10`
        && l.tooltip === "fn helper(n: i32): i32"),
      JSON.stringify(links));
    check("document link for doc-comment stdlib name",
      links.some((l) => l.target.includes("stdlib/collections/src/list.va#")),
      JSON.stringify(links));
    check("document link for URL in comment",
      Boolean(linkFor("https://example.com/docs")),
      JSON.stringify(links));
  }

  // ---- Code lenses: run, test, bench, reference counts ----
  {
    check("capability codeLensProvider resolves lazily",
      caps.codeLensProvider?.resolveProvider === true,
      JSON.stringify(caps.codeLensProvider));
    const lensText = [
      "pub enum Color { Red, Green }",
      "",
      "pub enum(error) LoadError { Missing, Broken }",
      "",
      "pub const answer: i32 = 42",
      "",
      "fn unused_fn(): i32 { return 1 }",
      "",
      "fn twice(n: i32): i32 { return n * 2 }",
      "",
      "fn main(): i32 {",
      "    const c = Color.Red",
      "    const e = LoadError.Missing",
      "    _ = e",
      "    return twice(answer)",
      "}",
      "",
      'test "addition works" {',
      "    _ = twice(2)",
      "}",
      "",
      'test "addition works well" {',
      "    _ = twice(3)",
      "}",
      "",
      'test "unique case" {',
      "    _ = twice(4)",
      "}",
      "",
      'bench "add" {',
      "    _ = twice(5)",
      "}",
      "",
      'bench "add more" {',
      "    _ = twice(6)",
      "}",
      "",
    ].join("\n");
    writeFileSync(join(dir, "lens.va"), lensText);
    writeFileSync(join(dir, "lens_pub.va"), "pub fn main(): i32 { return 0 }\n");
    for (const [name, text] of [["lens.va", lensText],
      ["lens_pub.va", "pub fn main(): i32 { return 0 }\n"]]) {
      notify("textDocument/didOpen", {
        textDocument: { uri: uri(name), languageId: "va", version: 1, text },
      });
    }
    await sleep(300);
    const lenses = await request("textDocument/codeLens",
      { textDocument: { uri: uri("lens.va") } });
    const lensFor = (kind, name) => lenses.find(
      (l) => l.data?.vaLens === kind && l.data?.name === name);
    const runLens = lensFor("run", "main");
    check("run lens above main with exact command",
      runLens?.command?.title === "Run"
        && runLens.command.command === "va.runFile"
        && JSON.stringify(runLens.command.arguments) === JSON.stringify([uri("lens.va")])
        && runLens.range.start.line === 10,
      JSON.stringify(runLens));
    check("main gets no reference lens",
      !lensFor("references", "main"), JSON.stringify(lenses));
    const pubLenses = await request("textDocument/codeLens",
      { textDocument: { uri: uri("lens_pub.va") } });
    check("run lens above pub fn main",
      pubLenses.some((l) => l.data?.vaLens === "run"
        && l.command?.command === "va.runFile"),
      JSON.stringify(pubLenses));
    const uniqueTest = lensFor("test", "unique case");
    check("single test lens filters by full name",
      uniqueTest?.command?.title === "Run test"
        && uniqueTest.command.command === "va.runTest"
        && JSON.stringify(uniqueTest.command.arguments)
          === JSON.stringify([uri("lens.va"), "unique case"]),
      JSON.stringify(uniqueTest));
    check("substring filter lens says how many tests it runs",
      lensFor("test", "addition works")?.command?.title
        === 'Run 2 tests matching "addition works"',
      JSON.stringify(lensFor("test", "addition works")));
    check("substring filter lens says how many benches it runs",
      lensFor("bench", "add")?.command?.title
        === 'Run 2 benches matching "add"'
        && lensFor("bench", "add")?.command?.command === "va.runBench",
      JSON.stringify(lensFor("bench", "add")));
    check("reference lenses are unresolved with declaration data",
      ["Color", "Red", "Green", "LoadError", "Missing", "Broken",
        "answer", "unused_fn", "twice"].every((name) => {
        const lens = lensFor("references", name);
        return lens && !lens.command && lens.data.uri === uri("lens.va")
          && typeof lens.data.start === "number";
      }),
      JSON.stringify(lenses));
    check("variants get no run lens",
      !lenses.some((l) => l.data?.vaLens === "run" && l.data?.name !== "main"),
      JSON.stringify(lenses));
    const resolveLens = (lens) => request("codeLens/resolve", lens);
    const expectedCounts = {
      Color: "1 reference", Red: "1 reference", Green: "0 references",
      LoadError: "1 reference", Missing: "1 reference",
      Broken: "0 references", answer: "1 reference",
      unused_fn: "0 references", twice: "6 references",
    };
    for (const [name, title] of Object.entries(expectedCounts)) {
      const resolved = await resolveLens(lensFor("references", name));
      check(`reference lens count for ${name}`,
        resolved?.command?.title === title
          && resolved.command.command === "va.showReferences"
          && resolved.command.arguments[0] === uri("lens.va")
          && resolved.command.arguments[2].length
            === Number(title.split(" ")[0]),
        JSON.stringify(resolved));
    }
    const redResolved = await resolveLens(lensFor("references", "Red"));
    check("reference lens locations point at the use",
      JSON.stringify(redResolved.command.arguments[2]) === JSON.stringify([{
        uri: uri("lens.va"),
        range: { start: { line: 11, character: 20 },
          end: { line: 11, character: 23 } },
      }]),
      JSON.stringify(redResolved));
    const runResolved = await resolveLens(runLens);
    check("resolving a run lens returns it unchanged",
      JSON.stringify(runResolved) === JSON.stringify(runLens),
      JSON.stringify(runResolved));
    const stale = await resolveLens({
      range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } },
      data: { vaLens: "references", uri: uri("lens.va"), name: "gone", start: 999999 },
    });
    check("stale reference lens resolves to zero, not a guess",
      stale?.command?.title === "0 references"
        && stale.command.arguments[2].length === 0,
      JSON.stringify(stale));
    // Cache invalidation: a new use after an edit must change the count.
    const edited = lensText + "\nfn caller(): i32 { return unused_fn() }\n";
    notify("textDocument/didChange", {
      textDocument: { uri: uri("lens.va"), version: 2 },
      contentChanges: [{ text: edited }],
    });
    await sleep(300);
    const lensesAfter = await request("textDocument/codeLens",
      { textDocument: { uri: uri("lens.va") } });
    const unusedAfter = lensesAfter.find(
      (l) => l.data?.vaLens === "references" && l.data?.name === "unused_fn");
    const resolvedAfter = await resolveLens(unusedAfter);
    check("reference count updates after document change",
      resolvedAfter?.command?.title === "1 reference",
      JSON.stringify(resolvedAfter));
  }


  // ---- Formatting, tokens, sync, watched files ----
  {
    check("incremental sync advertised", caps.textDocumentSync.change === 2,
      JSON.stringify(caps.textDocumentSync));
    check("range formatting advertised",
      caps.documentRangeFormattingProvider === true);
    check("on-type formatting triggers are newline and closing brace",
      caps.documentOnTypeFormattingProvider?.firstTriggerCharacter === "\n" &&
        JSON.stringify(caps.documentOnTypeFormattingProvider?.moreTriggerCharacter) === '["}"]',
      JSON.stringify(caps.documentOnTypeFormattingProvider));
    check("semantic tokens range and delta advertised",
      caps.semanticTokensProvider.range === true &&
        caps.semanticTokensProvider.full?.delta === true,
      JSON.stringify(caps.semanticTokensProvider));
    // Diagnostics stay push-only: the server publishes on open,
    // change, save, and watched-file events, so a pull provider
    // would show every diagnostic twice in VS Code.
    check("no pull diagnostics provider alongside publish",
      caps.diagnosticProvider === undefined);

    const applyEdits = (text, edits) => {
      const lines = text.split("\n");
      const offset = ({ line, character }) =>
        lines.slice(0, line).reduce((n, l) => n + l.length + 1, 0) + character;
      return [...edits]
        .sort((a, b) => offset(b.range.start) - offset(a.range.start))
        .reduce((acc, e) =>
          acc.slice(0, offset(e.range.start)) + e.newText +
          acc.slice(offset(e.range.end)), text);
    };
    const decodeTokens = (data) => {
      const out = [];
      let line = 0, character = 0;
      for (let i = 0; i < data.length; i += 5) {
        if (data[i] === 0) character += data[i + 1];
        else { line += data[i]; character = data[i + 1]; }
        out.push({ line, character, length: data[i + 2], type: data[i + 3], mods: data[i + 4] });
      }
      return out;
    };
    const latestDiag = (name) => [...notifications].reverse().find(
      (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri(name));
    async function waitDiag(name, predicate, what) {
      for (let i = 0; i < 60; i++) {
        const found = latestDiag(name);
        if (found && predicate(found.params.diagnostics)) return found.params.diagnostics;
        await sleep(100);
      }
      throw new Error(`timeout waiting for diagnostics: ${what} ${JSON.stringify(latestDiag(name))}`);
    }
    let version = 100;
    const openDoc = async (name, text) => {
      notify("textDocument/didOpen", {
        textDocument: { uri: uri(name), languageId: "va", version: 1, text },
      });
      await sleep(200);
    };
    const changeDoc = async (name, changes, ver) => {
      notify("textDocument/didChange", {
        textDocument: { uri: uri(name), version: ver ?? ++version },
        contentChanges: changes,
      });
      await sleep(200);
    };
    const fmtOptions = { tabSize: 4, insertSpaces: true };

    // Range formatting formats the whole file and returns the one
    // changed region when it intersects the selection.
    const messy = "fn  a( ):i32{\nreturn 1\n}\n\nfn  b( ):i32{\nreturn 2\n}\n";
    const tidy = "fn a(): i32 {\n    return 1\n}\n\nfn b(): i32 {\n    return 2\n}\n";
    await openDoc("fmt.va", messy);
    const fullEdits = await request("textDocument/formatting",
      { textDocument: { uri: uri("fmt.va") }, options: fmtOptions });
    check("full formatting produces the tidy text",
      applyEdits(messy, fullEdits) === tidy, JSON.stringify(fullEdits));
    const wholeRange = await request("textDocument/rangeFormatting", {
      textDocument: { uri: uri("fmt.va") },
      range: { start: pos(0, 0), end: pos(6, 1) }, options: fmtOptions,
    });
    check("range formatting over the whole file equals full formatting",
      applyEdits(messy, wholeRange) === tidy, JSON.stringify(wholeRange));
    const firstFn = await request("textDocument/rangeFormatting", {
      textDocument: { uri: uri("fmt.va") },
      range: { start: pos(0, 0), end: pos(2, 1) }, options: fmtOptions,
    });
    check("range formatting edit is confined to the changed lines",
      firstFn.length === 1 && firstFn[0].range.start.line === 0 &&
        firstFn[0].range.end.line === 6 &&
        applyEdits(messy, firstFn) === tidy,
      JSON.stringify(firstFn));
    const halfTidy = "fn a(): i32 {\n    return 1\n}\n\nfn  b( ):i32{\nreturn 2\n}\n";
    await changeDoc("fmt.va", [{ text: halfTidy }]);
    const cleanSel = await request("textDocument/rangeFormatting", {
      textDocument: { uri: uri("fmt.va") },
      range: { start: pos(0, 0), end: pos(2, 1) }, options: fmtOptions,
    });
    check("range formatting leaves a clean selection alone",
      cleanSel.length === 0, JSON.stringify(cleanSel));
    const dirtySel = await request("textDocument/rangeFormatting", {
      textDocument: { uri: uri("fmt.va") },
      range: { start: pos(4, 0), end: pos(6, 1) }, options: fmtOptions,
    });
    check("range formatting fixes the selected function only",
      applyEdits(halfTidy, dirtySel) === tidy &&
        dirtySel[0].range.start.line === 4,
      JSON.stringify(dirtySel));
    await changeDoc("fmt.va", [{ text: tidy }]);
    const idempotent = await request("textDocument/rangeFormatting", {
      textDocument: { uri: uri("fmt.va") },
      range: { start: pos(0, 0), end: pos(6, 1) }, options: fmtOptions,
    });
    check("range formatting is idempotent", idempotent.length === 0,
      JSON.stringify(idempotent));

    // On-type formatting: newline indent and closing-brace dedent.
    await openDoc("ontype.va", "fn main(): i32 {\n\n}\n");
    async function onType(text, line, character, ch, options = fmtOptions) {
      await changeDoc("ontype.va", [{ text }]);
      const edits = await request("textDocument/onTypeFormatting", {
        textDocument: { uri: uri("ontype.va") },
        position: pos(line, character), ch, options,
      });
      return { edits, applied: applyEdits(text, edits) };
    }
    let probe = await onType("fn main(): i32 {\n\n}\n", 1, 0, "\n");
    check("on-type newline indents inside braces",
      probe.applied === "fn main(): i32 {\n    \n}\n", JSON.stringify(probe));
    probe = await onType("fn main(): i32 {\n}\n", 1, 0, "\n");
    check("on-type newline splits a brace pair",
      probe.applied === "fn main(): i32 {\n    \n}\n", JSON.stringify(probe));
    probe = await onType(
      "fn f(): i32 {\n    switch x {\n        case i32 =>\n\n    }\n}\n", 3, 0, "\n");
    check("on-type newline indents a case arm body",
      probe.applied ===
        "fn f(): i32 {\n    switch x {\n        case i32 =>\n            \n    }\n}\n",
      JSON.stringify(probe));
    probe = await onType("fn main(): i32 {\n        }\n", 1, 9, "}");
    check("on-type closing brace dedents its line",
      probe.applied === "fn main(): i32 {\n}\n", JSON.stringify(probe));
    probe = await onType("fn main(): i32 {\n}\n", 1, 1, "}");
    check("on-type closing brace already dedented is a no-op",
      probe.edits.length === 0, JSON.stringify(probe));
    probe = await onType("fn main(): i32 { return 1 }\n", 0, 27, "}");
    check("on-type closing brace after code is a no-op",
      probe.edits.length === 0, JSON.stringify(probe));
    probe = await onType("fn main(): i32 {\n    /* comment\n\n    */\n}\n", 2, 0, "\n");
    check("on-type newline inside a block comment is a no-op",
      probe.edits.length === 0, JSON.stringify(probe));
    probe = await onType("fn main(): i32 {\n\n}\n", 1, 0, "\n",
      { tabSize: 4, insertSpaces: false });
    check("on-type newline honors tab indentation",
      probe.applied === "fn main(): i32 {\n\t\n}\n", JSON.stringify(probe));
    probe = await onType("fn main(): i32 {\n    return 1;\n}\n", 1, 13, ";");
    check("on-type unsupported trigger is a no-op",
      probe.edits.length === 0, JSON.stringify(probe));

    // Semantic tokens: range subset, delta edits, modifiers.
    const enumText = "enum Color { Red, Green }\n\nfn f(): Color { return Color.Red }\n";
    await openDoc("tokens.va", enumText);
    const semFull = await request("textDocument/semanticTokens/full",
      { textDocument: { uri: uri("tokens.va") } });
    check("semantic full carries a result id",
      typeof semFull.resultId === "string" && semFull.data.length % 5 === 0,
      JSON.stringify(semFull));
    const decoded = decodeTokens(semFull.data);
    const redDecl = decoded.find((t) => t.line === 0 && t.character === 13);
    check("enum variant declaration is enumMember with declaration and readonly",
      redDecl?.type === 9 && redDecl?.mods === 3, JSON.stringify(redDecl));
    const redUse = decoded.find((t) => t.line === 2 && t.character === 29);
    check("enum variant use is enumMember with readonly",
      redUse?.type === 9 && redUse?.mods === 2, JSON.stringify(redUse));
    const semRange = await request("textDocument/semanticTokens/range", {
      textDocument: { uri: uri("tokens.va") },
      range: { start: pos(2, 0), end: pos(2, 40) },
    });
    check("semantic range is exactly the full tokens on those lines",
      JSON.stringify(decodeTokens(semRange.data)) ===
        JSON.stringify(decoded.filter((t) => t.line === 2)),
      JSON.stringify(semRange));
    const semRangeEmpty = await request("textDocument/semanticTokens/range", {
      textDocument: { uri: uri("tokens.va") },
      range: { start: pos(1, 0), end: pos(1, 0) },
    });
    check("semantic range over a blank line is empty",
      semRangeEmpty.data.length === 0, JSON.stringify(semRangeEmpty));
    await changeDoc("tokens.va", [{
      range: { start: pos(0, 18), end: pos(0, 23) }, text: "Blue",
    }]);
    const semDelta = await request("textDocument/semanticTokens/full/delta", {
      textDocument: { uri: uri("tokens.va") },
      previousResultId: semFull.resultId,
    });
    const appliedDelta = [...semFull.data];
    for (const edit of semDelta.edits ?? []) {
      appliedDelta.splice(edit.start, edit.deleteCount, ...(edit.data ?? []));
    }
    const semFullAfter = await request("textDocument/semanticTokens/full",
      { textDocument: { uri: uri("tokens.va") } });
    check("semantic delta applied to previous data equals new full data",
      Array.isArray(semDelta.edits) &&
        JSON.stringify(appliedDelta) === JSON.stringify(semFullAfter.data),
      JSON.stringify(semDelta));
    const semDeltaSame = await request("textDocument/semanticTokens/full/delta", {
      textDocument: { uri: uri("tokens.va") },
      previousResultId: semFullAfter.resultId,
    });
    check("semantic delta with no change has no edits",
      Array.isArray(semDeltaSame.edits) && semDeltaSame.edits.length === 0,
      JSON.stringify(semDeltaSame));
    const semDeltaBogus = await request("textDocument/semanticTokens/full/delta", {
      textDocument: { uri: uri("tokens.va") }, previousResultId: "bogus",
    });
    check("semantic delta with unknown id falls back to full data",
      JSON.stringify(semDeltaBogus.data) === JSON.stringify(semFullAfter.data),
      JSON.stringify(semDeltaBogus));
    // Standard library members carry defaultLibrary; local imports do not.
    const defsTokens = decodeTokens((await request(
      "textDocument/semanticTokens/full",
      { textDocument: { uri: uri("defs.va") } })).data);
    const printlnIdx = defsText.indexOf("fmt.println") + 4;
    const printlnLine = defsText.slice(0, printlnIdx).split("\n").length - 1;
    const printlnChar = printlnIdx - (defsText.lastIndexOf("\n", printlnIdx) + 1);
    const printlnTok = defsTokens.find(
      (t) => t.line === printlnLine && t.character === printlnChar);
    check("stdlib member token carries defaultLibrary",
      (printlnTok?.mods & 4) === 4, JSON.stringify(printlnTok));
    const mainTokens = decodeTokens((await request(
      "textDocument/semanticTokens/full",
      { textDocument: { uri: mainDoc.uri } })).data);
    const addTok = mainTokens.find((t) => t.line === 4 && t.character === 25);
    check("local import member token has no defaultLibrary",
      addTok !== undefined && (addTok.mods & 4) === 0, JSON.stringify(addTok));

    // Incremental sync: range edits, multi-edit, unicode, CRLF,
    // boundaries, stale versions, diagnostics parity with full sync.
    await openDoc("sync.va", "fn main(): i32 {\n    return 1\n}\n");
    await changeDoc("sync.va", [{
      range: { start: pos(1, 11), end: pos(1, 12) }, text: "missing_name",
    }]);
    let diags = await waitDiag("sync.va", (d) => d.length > 0,
      "incremental edit breaks the file");
    check("diagnostics after incremental edit", diags.length > 0);
    await changeDoc("sync.va", [
      { range: { start: pos(0, 0), end: pos(0, 0) }, text: "// header\n" },
      { range: { start: pos(2, 11), end: pos(2, 23) }, text: "2" },
    ]);
    diags = await waitDiag("sync.va", (d) => d.length === 0,
      "multi-edit fixes the file");
    check("multi-edit change applies edits in order", diags.length === 0);
    const syncFmt = await request("textDocument/formatting",
      { textDocument: { uri: uri("sync.va") }, options: fmtOptions });
    check("stored text after multi-edit is exact",
      applyEdits("// header\nfn main(): i32 {\n    return 2\n}\n", syncFmt) ===
        "// header\nfn main(): i32 {\n    return 2\n}\n",
      JSON.stringify(syncFmt));
    await changeDoc("sync.va",
      [{ text: "fn main(): i32 {\n    // \u{1F600} ok\n    return 1\n}\n" }]);
    await changeDoc("sync.va", [{
      range: { start: pos(1, 10), end: pos(1, 12) }, text: "done",
    }]);
    const emojiFmt = await request("textDocument/formatting",
      { textDocument: { uri: uri("sync.va") }, options: fmtOptions });
    check("incremental edit after an emoji uses UTF-16 positions",
      applyEdits("fn main(): i32 {\n    // \u{1F600} done\n    return 1\n}\n",
        emojiFmt).includes("// \u{1F600} done"),
      JSON.stringify(emojiFmt));
    await changeDoc("sync.va",
      [{ text: "fn main(): i32 {\r\n    return 1\r\n}\r\n" }]);
    await changeDoc("sync.va", [{
      range: { start: pos(1, 11), end: pos(1, 12) }, text: "3",
    }]);
    diags = await waitDiag("sync.va", (d) => d.length === 0, "CRLF edit");
    check("incremental edit in a CRLF document", diags.length === 0);
    await changeDoc("sync.va", [{ text: "fn main(): i32 {\n    return 1\n}\n" }]);
    await changeDoc("sync.va", [
      { range: { start: pos(2, 1), end: pos(2, 1) }, text: "\nfn other(): i32 {\n    return 4\n}\n" },
      { range: { start: pos(0, 0), end: pos(1, 0) }, text: "" },
    ]);
    diags = await waitDiag("sync.va", (d) => d.length > 0,
      "boundary edits leave a broken file");
    check("boundary edits at EOF and across lines apply", diags.length > 0);
    const brokenText = "    return 1\n}\nfn other(): i32 {\n    return 4\n}\n";
    await openDoc("sync_full.va", brokenText);
    const fullDiags = await waitDiag("sync_full.va", (d) => d.length > 0,
      "full-sync copy diagnostics");
    check("incremental diagnostics match full-sync diagnostics",
      JSON.stringify(diags.map((d) => [d.code, d.message])) ===
        JSON.stringify(fullDiags.map((d) => [d.code, d.message])),
      `${JSON.stringify(diags)} vs ${JSON.stringify(fullDiags)}`);
    await changeDoc("sync.va", [{ text: "fn main(): i32 {\n    return 9\n}\n" }]);
    diags = await waitDiag("sync.va", (d) => d.length === 0, "reset sync doc");
    const staleVersion = version - 5;
    await changeDoc("sync.va",
      [{ text: "fn main(): i32 {\n    return missing_name\n}\n" }], staleVersion);
    await sleep(300);
    check("stale-version change is dropped",
      latestDiag("sync.va").params.diagnostics.length === 0,
      JSON.stringify(latestDiag("sync.va")));
    await changeDoc("sync.va", [{
      range: { start: pos(1, 11), end: pos(1, 12) }, text: "8",
    }], version);
    const afterEqual = await request("textDocument/formatting",
      { textDocument: { uri: uri("sync.va") }, options: fmtOptions });
    check("equal-version change still applies",
      applyEdits("fn main(): i32 {\n    return 8\n}\n", afterEqual) ===
        "fn main(): i32 {\n    return 8\n}\n",
      JSON.stringify(afterEqual));

    // Watched files: external dependency edits refresh dependents.
    writeFileSync(join(dir, "watch_helper.va"),
      "pub fn value(): i32 { return 1 }\n");
    const watchMain =
      'const helper = @import("./watch_helper")\n\nfn main(): i32 {\n    return helper.value()\n}\n';
    writeFileSync(join(dir, "watch_main.va"), watchMain);
    await openDoc("watch_main.va", watchMain);
    diags = await waitDiag("watch_main.va", (d) => d.length === 0,
      "watch main starts clean");
    check("watched dependency starts clean", diags.length === 0);
    const watched = async (name, type) => {
      notify("workspace/didChangeWatchedFiles",
        { changes: [{ uri: uri(name), type }] });
      await sleep(200);
    };
    writeFileSync(join(dir, "watch_helper.va"),
      "pub fn value(): i32 { return missing_name }\n");
    await watched("watch_helper.va", 2);
    diags = await waitDiag("watch_main.va", (d) => d.length > 0,
      "external break reaches dependent");
    check("external dependency edit republishes dependent diagnostics",
      diags.length > 0);
    writeFileSync(join(dir, "watch_helper.va"),
      "pub fn value(): i32 { return 1 }\n");
    await watched("watch_helper.va", 2);
    diags = await waitDiag("watch_main.va", (d) => d.length === 0,
      "external fix clears dependent");
    check("external dependency fix clears dependent diagnostics",
      diags.length === 0);
    rmSync(join(dir, "watch_helper.va"));
    await watched("watch_helper.va", 3);
    diags = await waitDiag("watch_main.va", (d) => d.length > 0,
      "deleted dependency reaches dependent");
    check("deleted dependency republishes dependent diagnostics",
      diags.length > 0);
    writeFileSync(join(dir, "watch_helper.va"),
      "pub fn value(): i32 { return 1 }\n");
    await watched("watch_helper.va", 1);
    diags = await waitDiag("watch_main.va", (d) => d.length === 0,
      "created dependency clears dependent");
    check("created dependency clears dependent diagnostics",
      diags.length === 0);
    const publishesBefore = notifications.filter(
      (n) => n.method === "textDocument/publishDiagnostics" &&
        n.params.uri === uri("watch_main.va")).length;
    writeFileSync(join(dir, "va.toml"), "");
    await watched("va.toml", 2);
    await sleep(300);
    const publishesAfter = notifications.filter(
      (n) => n.method === "textDocument/publishDiagnostics" &&
        n.params.uri === uri("watch_main.va")).length;
    check("manifest change republishes open documents",
      publishesAfter > publishesBefore, `${publishesBefore} -> ${publishesAfter}`);
    rmSync(join(dir, "va.toml"));
    await watched("va.toml", 3);
    check("no refresh requests without declared client support",
      !notifications.some((n) => typeof n.method === "string" &&
        n.method.endsWith("/refresh")),
      JSON.stringify(notifications.filter((n) => n.method?.endsWith("/refresh"))));
  }


  // Partial analysis: a type error in one declaration must not remove
  // inferred types from the rest of the file, and must not invent
  // types for anything that depended on the error. Diagnostics stay
  // exactly what the compiler reports for the original text.
  {
    const openPartial = async (name, text) => {
      writeFileSync(join(dir, name), text);
      const since = notifications.length;
      notify("textDocument/didOpen", {
        textDocument: { uri: uri(name), languageId: "va", version: 1, text },
      });
      for (let i = 0; i < 50; i++) {
        const published = notifications.slice(since).filter(
          (n) => n.method === "textDocument/publishDiagnostics"
            && n.params.uri === uri(name));
        if (published.length > 0) {
          return published[published.length - 1].params.diagnostics;
        }
        await sleep(100);
      }
      return [];
    };
    const partialHints = async (name, text) => {
      const hints = await request("textDocument/inlayHint", {
        textDocument: { uri: uri(name) },
        range: { start: pos(0, 0), end: pos(200, 0) },
      });
      const map = new Map();
      for (const hint of hints.filter((h) => h.kind === 1)) {
        const lineText = text.split("\n")[hint.position.line];
        const before = lineText.slice(0, hint.position.character);
        const bound = /([A-Za-z_][A-Za-z0-9_]*)$/.exec(before)?.[1];
        if (bound) map.set(bound, hint.label);
      }
      return { hints, map };
    };
    const partialHover = async (name, text, needle, offsetInNeedle) => {
      const idx = text.indexOf(needle) + offsetInNeedle;
      const before = text.slice(0, idx);
      const line = before.split("\n").length - 1;
      const character = idx - (before.lastIndexOf("\n") + 1);
      const result = await request("textDocument/hover",
        at({ uri: uri(name) }, line, character));
      return result?.contents?.value ?? "";
    };

    const partialText = [
      "enum(error) ParseError { Bad, Empty }",
      "",
      "fn parse(): i32 | ParseError { return 42 }",
      "",
      "fn add(a: i32, b: i32): i32 { return a + b }",
      "",
      "fn broken(): i32 {",
      "    const bad = missing_name + 1",
      "    const after = bad + 1",
      "    return 0",
      "}",
      "",
      "fn inferred_broken() {",
      "    const seed = 1",
      "    return seed + missing_name",
      "}",
      "",
      "fn good() {",
      '    const greeting = "hello"',
      "    const scores = [10, 20, 12]",
      "    const parsed = parse()",
      "    const made = broken()",
      "    const guessed = inferred_broken()",
      "    const total = add(1, 2)",
      "    _ = greeting",
      "    _ = scores",
      "    _ = parsed",
      "    _ = made",
      "    _ = guessed",
      "    _ = total",
      "}",
      "",
    ].join("\n");
    const partialDiags = await openPartial("partial.va", partialText);
    check("partial analysis diagnostics unchanged",
      JSON.stringify(partialDiags.map((d) => d.code)) === JSON.stringify(["E0200", "E0200"])
        && partialDiags.every((d) => d.message.includes("missing_name")),
      JSON.stringify(partialDiags));
    const partial = await partialHints("partial.va", partialText);
    for (const [name, label] of Object.entries({
      greeting: ": str",
      scores: ": [3]i32",
      parsed: ": i32 | ParseError",
      made: ": i32",
      total: ": i32",
      seed: ": i32",
    })) {
      check(`hint survives error elsewhere: ${name} ${label}`,
        partial.map.get(name) === label,
        `got ${partial.map.get(name)} from ${JSON.stringify([...partial.map])}`);
    }
    for (const name of ["bad", "after", "guessed"]) {
      check(`no invented hint for ${name}`, !partial.map.has(name),
        JSON.stringify([...partial.map]));
    }
    check("no invented return hint for inferred_broken",
      !partial.hints.some((h) => h.kind === 1
        && partialText.split("\n")[h.position.line].includes("fn inferred_broken")),
      JSON.stringify(partial.hints));
    check("parameter hints survive error elsewhere",
      partial.hints.some((h) => h.kind === 2 && h.label === "a:")
        && partial.hints.some((h) => h.kind === 2 && h.label === "b:"),
      JSON.stringify(partial.hints));
    check("hover type survives error elsewhere",
      (await partialHover("partial.va", partialText, "const greeting", 8))
        .includes("const greeting: str"));
    const badHover = await partialHover("partial.va", partialText, "const bad", 7);
    check("hover shows no invented type for broken binding",
      !badHover.includes("bad:"), JSON.stringify(badHover));
    const sigIdx = partialText.indexOf("add(1, 2)") + 6;
    const sigBefore = partialText.slice(0, sigIdx);
    const partialSig = await request("textDocument/signatureHelp",
      at({ uri: uri("partial.va") },
        sigBefore.split("\n").length - 1,
        sigIdx - (sigBefore.lastIndexOf("\n") + 1)));
    check("signature help survives error elsewhere",
      partialSig?.signatures?.[0]?.label === "fn add(a: i32, b: i32): i32",
      JSON.stringify(partialSig));
    const greetIdx = partialText.indexOf("const greeting") + 8;
    const greetBefore = partialText.slice(0, greetIdx);
    const greetPos = pos(greetBefore.split("\n").length - 1,
      greetIdx - (greetBefore.lastIndexOf("\n") + 1));
    const partialActions = await request("textDocument/codeAction", {
      textDocument: { uri: uri("partial.va") },
      range: { start: greetPos, end: greetPos },
      context: { diagnostics: [] },
    });
    check("annotate action survives error elsewhere",
      partialActions.some((a) => a.title === "Add type annotation `: str`"),
      JSON.stringify(partialActions.map((a) => a.title)));

    // Fixing the errors brings every hint back.
    const fixedText = partialText.replaceAll("missing_name", "1");
    const fixSince = notifications.length;
    notify("textDocument/didChange", {
      textDocument: { uri: uri("partial.va"), version: 2 },
      contentChanges: [{ text: fixedText }],
    });
    await sleep(400);
    const fixedDiags = notifications.slice(fixSince).filter(
      (n) => n.method === "textDocument/publishDiagnostics"
        && n.params.uri === uri("partial.va"));
    check("fixing the error clears diagnostics",
      (fixedDiags[fixedDiags.length - 1]?.params.diagnostics ?? [1])
        .every((d) => d.severity !== 1),
      JSON.stringify(fixedDiags));
    const fixed = await partialHints("partial.va", fixedText);
    for (const [name, label] of Object.entries({
      bad: ": i32", after: ": i32", guessed: ": i32", greeting: ": str",
    })) {
      check(`full hints return after fix: ${name} ${label}`,
        fixed.map.get(name) === label,
        `got ${fixed.map.get(name)} from ${JSON.stringify([...fixed.map])}`);
    }

    // A broken switch arm keeps the other arms' payload hints, and a
    // broken guard keeps its own arm's payload hint.
    const switchText = [
      "enum Shape { Circle(radius: f64), Rect(w: f64, h: f64) }",
      "",
      "fn area(s: Shape): f64 {",
      "    switch (s) {",
      "        case Shape.Circle => |radius| {",
      "            const doubled = radius * 2.0",
      "            return doubled",
      "        }",
      "        case Shape.Rect => |w, h| {",
      "            const wrong = w + missing_name",
      "            return w * h",
      "        }",
      "    }",
      "}",
      "",
      "fn guarded(s: Shape, limit: f64): f64 {",
      "    switch (s) {",
      "        case Shape.Circle if limit > missing_name => |radius| { return radius }",
      "        else => { return 0.0 }",
      "    }",
      "}",
      "",
    ].join("\n");
    await openPartial("partial_switch.va", switchText);
    const switchHints = await partialHints("partial_switch.va", switchText);
    for (const [name, label] of Object.entries({
      radius: ": f64", doubled: ": f64", w: ": f64", h: ": f64",
    })) {
      check(`switch hint survives broken arm: ${name} ${label}`,
        switchHints.map.get(name) === label,
        `got ${switchHints.map.get(name)} from ${JSON.stringify([...switchHints.map])}`);
    }
    check("no invented hint inside broken arm",
      !switchHints.map.has("wrong"), JSON.stringify([...switchHints.map]));

    // An error in a top-level initializer keeps other bindings exact
    // and hides the binding that depended on it.
    const topText = [
      "const top_bad = missing_name",
      'const top_good = "text"',
      "const depends = top_bad",
      "",
      "fn main(): i32 {",
      "    const local = 7",
      "    return local",
      "}",
      "",
    ].join("\n");
    await openPartial("partial_top.va", topText);
    const top = await partialHints("partial_top.va", topText);
    check("top-level initializer error keeps other bindings",
      top.map.get("top_good") === ": str" && top.map.get("local") === ": i32",
      JSON.stringify([...top.map]));
    check("no invented hint for dependent top-level binding",
      !top.map.has("top_bad") && !top.map.has("depends"),
      JSON.stringify([...top.map]));

    // Member completion through an inferred receiver survives an
    // error in another declaration.
    const completeText = [
      "struct Point {",
      "    pub x: i32,",
      "    pub y: i32",
      "}",
      "",
      "fn make_point(): Point { return Point { x: 1, y: 2 } }",
      "",
      "fn broken(): i32 { return missing_name }",
      "",
      "fn probe(): i32 {",
      "    const p = make_point()",
      "    const total = p.",
      "    return 0",
      "}",
      "",
    ].join("\n");
    await openPartial("partial_complete.va", completeText);
    const dotIdx = completeText.indexOf("p.") + 2;
    const dotBefore = completeText.slice(0, dotIdx);
    const partialCompletion = await request("textDocument/completion",
      at({ uri: uri("partial_complete.va") },
        dotBefore.split("\n").length - 1,
        dotIdx - (dotBefore.lastIndexOf("\n") + 1)));
    const partialItems = Array.isArray(partialCompletion)
      ? partialCompletion : partialCompletion.items;
    check("member completion survives error elsewhere",
      partialItems.some((i) => i.label === "x")
        && partialItems.some((i) => i.label === "y"),
      JSON.stringify(partialItems.map((i) => i.label)));
  }


  // ---- va.toml intellisense ----
  {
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
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("va.toml"), languageId: "toml", version: 1, text: manifest },
    });
    await sleep(300);
    const manifestDiag = [...notifications].reverse().find(
      (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("va.toml"),
    );
    const messages = (manifestDiag?.params.diagnostics ?? []).map((d) => d.message);
    check("manifest diagnostics use resolver wording",
      messages.some((m) => m.includes("Rename the section to [link]"))
        && messages.some((m) => m.includes("standard library package"))
        && messages.some((m) => m.includes('must be "all", "host", or "none"'))
        && messages.some((m) => m.includes("unknown key `bogus` in [targets]")),
      JSON.stringify(messages));
    check("manifest diagnostic codes are clean",
      (manifestDiag?.params.diagnostics ?? []).every((d) => d.code === "E0202"),
      JSON.stringify(manifestDiag?.params.diagnostics));
    const nativeDiag = manifestDiag.params.diagnostics.find(
      (d) => d.message.includes("[native]"));
    check("manifest diagnostic points at the section",
      nativeDiag?.range.start.line === 9, JSON.stringify(nativeDiag));
    const mHover = await request("textDocument/hover", at({ uri: uri("va.toml") }, 0, 1));
    check("manifest key hover shows example and doc",
      JSON.stringify(mHover).includes('name = \\"app\\"')
        && JSON.stringify(mHover).includes("Package name"),
      JSON.stringify(mHover));
    const sHover = await request("textDocument/hover", at({ uri: uri("va.toml") }, 3, 2));
    check("manifest section hover explains dependencies",
      JSON.stringify(sHover).includes("Standard library packages need no declaration"),
      JSON.stringify(sHover));
    const rootCompletion = await request("textDocument/completion",
      at({ uri: uri("va.toml") }, 0, 0));
    const rootItems = rootCompletion.items ?? rootCompletion;
    check("manifest root completion offers keys and sections",
      rootItems.some((i) => i.label === "version")
        && rootItems.some((i) => i.label === "[link]")
        && !rootItems.some((i) => i.label === "[native]"),
      JSON.stringify(rootItems.map((i) => i.label)));
    const checkCompletion = await request("textDocument/completion",
      at({ uri: uri("va.toml") }, 13, 10));
    const checkItems = checkCompletion.items ?? checkCompletion;
    check("manifest enum value completion",
      ["all", "host", "none"].every((v) => checkItems.some((i) => i.label === v)),
      JSON.stringify(checkItems.map((i) => i.label)));
    const depCompletion = await request("textDocument/completion",
      at({ uri: uri("va.toml") }, 4, 12));
    const depItems = depCompletion.items ?? depCompletion;
    check("manifest dependency inline-table key completion",
      depItems.some((i) => i.label === "path")
        && depItems.some((i) => i.label === "sha256"),
      JSON.stringify(depItems.map((i) => i.label)));
    const mSymbols = await request("textDocument/documentSymbol",
      { textDocument: { uri: uri("va.toml") } });
    check("manifest symbols nest keys under sections",
      mSymbols.some((s) => s.name === "dependencies"
        && s.children?.some((c) => c.name === "greeter"))
        && mSymbols.some((s) => s.name === "name"),
      JSON.stringify(mSymbols.map((s) => s.name)));
    const mDef = await request("textDocument/definition",
      at({ uri: uri("va.toml") }, 4, 22));
    check("manifest definition jumps into dependency package",
      (Array.isArray(mDef) ? mDef[0] : mDef)?.uri === uri("greeter/va.toml"),
      JSON.stringify(mDef));
    const mActions = await request("textDocument/codeAction", {
      textDocument: { uri: uri("va.toml") },
      range: { start: pos(9, 0), end: pos(9, 8) },
      context: { diagnostics: [] },
    });
    check("manifest quick fix renames native to link",
      mActions.some((a) => a.title === "Rename [native] to [link]"),
      JSON.stringify(mActions.map((a) => a.title)));
    const aliasActions = await request("textDocument/codeAction", {
      textDocument: { uri: uri("va.toml") },
      range: { start: pos(7, 0), end: pos(7, 3) },
      context: { diagnostics: [] },
    });
    check("manifest quick fix renames shadowing alias",
      aliasActions.some((a) => a.title.includes("mem_alias")),
      JSON.stringify(aliasActions.map((a) => a.title)));
    // Half-typed manifest still completes.
    const half = 'name = "app"\n[tar';
    notify("textDocument/didChange", {
      textDocument: { uri: uri("va.toml"), version: 2 },
      contentChanges: [{ text: half }],
    });
    await sleep(200);
    const halfCompletion = await request("textDocument/completion",
      at({ uri: uri("va.toml") }, 1, 4));
    const halfItems = halfCompletion.items ?? halfCompletion;
    check("half-typed section header still completes",
      halfItems.some((i) => i.label === "targets"),
      JSON.stringify(halfItems.map((i) => i.label)));
    // Other TOML files are not claimed by the server features:
    // a non-manifest buffer gets no manifest diagnostics wording.
    const otherToml = 'name = "x"\n[native]\nlibs = ["m"]\n';
    writeFileSync(join(dir, "other.toml"), otherToml);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri("other.toml"), languageId: "toml", version: 1, text: otherToml },
    });
    await sleep(200);
    const otherDiag = [...notifications].reverse().find(
      (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === uri("other.toml"),
    );
    check("non-manifest toml gets no diagnostics at all",
      (otherDiag?.params.diagnostics ?? []).length === 0,
      JSON.stringify(otherDiag?.params.diagnostics));
    const otherCompletion = await request("textDocument/completion",
      at({ uri: uri("other.toml") }, 0, 0));
    check("non-manifest toml completion is empty",
      (otherCompletion.items ?? otherCompletion).length === 0,
      JSON.stringify(otherCompletion));
    const otherSymbols = await request("textDocument/documentSymbol",
      { textDocument: { uri: uri("other.toml") } });
    check("non-manifest toml symbols are empty", otherSymbols.length === 0,
      JSON.stringify(otherSymbols));
    // Symbol names are never empty: VS Code rejects the whole
    // response over one falsy name. Nameless manifest sections and
    // keys are skipped; an unnamed test is named plainly.
    const allNames = (syms) =>
      (syms ?? []).flatMap((s) => [s.name, ...allNames(s.children)]);
    check("manifest symbol names are all non-empty",
      allNames(mSymbols).every((n) => typeof n === "string" && n !== ""),
      JSON.stringify(allNames(mSymbols)));
    notify("textDocument/didChange", {
      textDocument: { uri: uri("va.toml"), version: 3 },
      contentChanges: [{ text: '"" = 1\n[]\nname = "app"\n[alias]\nhelpers = "src/helpers"\n' }],
    });
    await sleep(200);
    const namelessSymbols = await request("textDocument/documentSymbol",
      { textDocument: { uri: uri("va.toml") } });
    check("nameless manifest section and key produce no empty symbol",
      allNames(namelessSymbols).every((n) => n !== "")
        && allNames(namelessSymbols).includes("alias"),
      JSON.stringify(allNames(namelessSymbols)));
    const aliasHover = await request("textDocument/hover",
      at({ uri: uri("va.toml") }, 3, 2));
    const aliasText = aliasHover?.contents?.value ?? "";
    check("alias hover shows example under prose",
      aliasText.includes("Import-path shorthand")
        && aliasText.indexOf("```toml") > aliasText.indexOf("Import-path shorthand")
        && aliasText.includes('helpers = "src/helpers"')
        && aliasText.includes('@import("helpers")'),
      aliasText);
    const manifestTokens = await request("textDocument/semanticTokens/full",
      { textDocument: { uri: uri("va.toml") } });
    check("va.toml semantic tokens are empty",
      (manifestTokens?.data ?? []).length === 0,
      JSON.stringify(manifestTokens));
    const manifestSig = await request("textDocument/signatureHelp",
      at({ uri: uri("va.toml") }, 2, 4));
    check("va.toml signature help is null", manifestSig === null,
      JSON.stringify(manifestSig));
  }

  await request("shutdown", null);
  notify("exit", null);
  await sleep(300);
  check("server exits cleanly", server.exitCode === 0, `exit=${server.exitCode} ${stderr}`);

  // Standalone binary, project outside the repository, workspace
  // folder at the repository root: standard library definitions must
  // still land in stdlib/<pkg>/lib.va and its src files, found through the workspace
  // root rather than the executable location. This is the layout a
  // user gets when the va binary is copied onto PATH on its own.
  const repoRoot = resolve(here, "..", "..", "..");
  if (existsSync(join(repoRoot, "stdlib", "collections", "src", "list.va"))) {
    const copyBin = join(dir, "va-copy");
    copyFileSync(vaBin, copyBin);
    chmodSync(copyBin, 0o755);
    const solo = spawn(copyBin, ["lsp"], { stdio: ["pipe", "pipe", "pipe"], cwd: dir });
    let soloBuffer = Buffer.alloc(0);
    let soloId = 1;
    const soloPending = new Map();
    const soloServerRequests = [];
    solo.stdout.on("data", (chunk) => {
      soloBuffer = Buffer.concat([soloBuffer, chunk]);
      for (;;) {
        const headerEnd = soloBuffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) return;
        const length = Number(/Content-Length: (\d+)/i.exec(
          soloBuffer.subarray(0, headerEnd).toString("ascii"))[1]);
        if (soloBuffer.length < headerEnd + 4 + length) return;
        const msg = JSON.parse(
          soloBuffer.subarray(headerEnd + 4, headerEnd + 4 + length).toString("utf8"));
        soloBuffer = soloBuffer.subarray(headerEnd + 4 + length);
        if (msg.id !== undefined && soloPending.has(msg.id)) {
          soloPending.get(msg.id)(msg);
          soloPending.delete(msg.id);
        } else if (msg.method) {
          soloServerRequests.push(msg);
          // Answer like VS Code does, so the server sees responses
          // to its refresh requests and must carry on.
          soloSend({ jsonrpc: "2.0", id: msg.id, result: null });
        }
      }
    });
    const soloSend = (msg) => {
      const body = JSON.stringify(msg);
      solo.stdin.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
    };
    const soloRequest = (method, params) => new Promise((resolvePromise, reject) => {
      const id = soloId++;
      const timer = setTimeout(() => reject(new Error(`timeout waiting for ${method}`)), 15000);
      soloPending.set(id, (msg) => {
        clearTimeout(timer);
        if (msg.error) reject(new Error(JSON.stringify(msg.error)));
        else resolvePromise(msg.result);
      });
      soloSend({ jsonrpc: "2.0", id, method, params });
    });
    const soloNotify = (method, params) => soloSend({ jsonrpc: "2.0", method, params });
    try {
      await soloRequest("initialize", {
        processId: process.pid,
        rootUri: null,
        workspaceFolders: [{ uri: pathToFileURL(dir).href, name: "scratch" }],
        capabilities: {
          workspace: {
            semanticTokens: { refreshSupport: true },
            inlayHint: { refreshSupport: true },
            codeLens: { refreshSupport: true },
          },
        },
      });
      soloNotify("initialized", {});
      soloNotify("textDocument/didOpen", {
        textDocument: { uri: uri("defs.va"), languageId: "va", version: 1, text: defsText },
      });
      await sleep(300);
      async function soloDefinition(needle, offsetInNeedle) {
        const idx = defsText.indexOf(needle) + offsetInNeedle;
        const before = defsText.slice(0, idx);
        const line = before.split("\n").length - 1;
        const character = idx - (before.lastIndexOf("\n") + 1);
        const result = await soloRequest("textDocument/definition",
          at({ uri: uri("defs.va") }, line, character));
        return Array.isArray(result) ? result[0] : result;
      }
      const beforeAdd = await soloDefinition("fmt.println", 4);
      check("multi-root: stdlib unresolved before the repo folder is added",
        !beforeAdd || beforeAdd.uri !==
          pathToFileURL(join(repoRoot, "stdlib", "fmt", "lib.va")).href,
        JSON.stringify(beforeAdd));
      soloNotify("workspace/didChangeWorkspaceFolders", {
        event: {
          added: [{ uri: pathToFileURL(repoRoot).href, name: "va" }],
          removed: [],
        },
      });
      await sleep(300);
      const soloPush = await soloDefinition("collections.List", 12);
      check("standalone binary finds stdlib through workspace folder",
        soloPush?.uri === pathToFileURL(join(repoRoot, "stdlib", "collections", "src", "list.va")).href,
        JSON.stringify(soloPush));
      const pushLine = readFileSync(join(repoRoot, "stdlib", "collections", "src", "list.va"), "utf8")
        .split("\n")[soloPush.range.start.line];
      check("collections.List lands on its declaration", pushLine.includes("pub fn List"), pushLine);
      const soloPrintln = await soloDefinition("fmt.println", 4);
      check("standalone binary fmt.println opens fmt package",
        soloPrintln?.uri === pathToFileURL(join(repoRoot, "stdlib", "fmt", "lib.va")).href,
        JSON.stringify(soloPrintln));
      const soloSibling = await soloDefinition("helper.make_point()", 7);
      check("standalone binary sibling import still resolves",
        soloSibling?.uri === uri("defs_helper.va"), JSON.stringify(soloSibling));
      soloNotify("workspace/didChangeWatchedFiles", {
        changes: [{ uri: uri("va.toml"), type: 2 }],
      });
      await sleep(400);
      const refreshMethods = soloServerRequests.map((m) => m.method);
      check("watched manifest change requests semantic token refresh",
        refreshMethods.includes("workspace/semanticTokens/refresh"),
        JSON.stringify(refreshMethods));
      check("watched manifest change requests inlay hint and code lens refresh",
        refreshMethods.includes("workspace/inlayHint/refresh") &&
          refreshMethods.includes("workspace/codeLens/refresh"),
        JSON.stringify(refreshMethods));
      const afterRefresh = await soloDefinition("helper.make_point()", 7);
      check("server carries on after refresh responses",
        afterRefresh?.uri === uri("defs_helper.va"),
        JSON.stringify(afterRefresh));
      soloNotify("workspace/didChangeWorkspaceFolders", {
        event: {
          added: [],
          removed: [{ uri: pathToFileURL(repoRoot).href, name: "va" }],
        },
      });
      await sleep(300);
      const afterRemove = await soloDefinition("helper.make_point()", 7);
      check("multi-root: server carries on after a folder is removed",
        afterRemove?.uri === uri("defs_helper.va"),
        JSON.stringify(afterRemove));
      await soloRequest("shutdown", null);
      soloNotify("exit", null);
      await sleep(200);
    } finally {
      solo.kill();
    }
  }
  console.log(`\n${passed} checks passed`);
} catch (error) {
  server.kill();
  console.error(error.message);
  if (stderr) console.error(`server stderr: ${stderr}`);
  process.exit(1);
}
