// Diagnostics parity test: the language server must not report errors
// that `va check` does not, and must still report real ones. This is
// the regression test for the false-positive class where stdlib and
// transitive imports were not loaded for diagnostics, so member
// expressions at any depth reported missing members in the editor
// while the compiler was clean.
//
// Usage: node test/diagnostics-parity.mjs [path-to-va-binary]
// Default binary: ../../_build/default/src/main.exe relative to this file.
import { spawn, execFileSync } from "node:child_process";
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const repo = resolve(here, "..", "..", "..");
const vaBin = process.argv[2]
  ? resolve(process.argv[2])
  : join(repo, "_build", "default", "src", "main.exe");
if (!existsSync(vaBin)) {
  console.error(`va binary not found at ${vaBin}; run dune build first`);
  process.exit(1);
}

let checks = 0;
let failures = 0;
function check(name, condition, detail = "") {
  checks += 1;
  if (condition) {
    console.log(`ok - ${name}`);
  } else {
    failures += 1;
    console.log(`FAIL - ${name}${detail ? `: ${detail}` : ""}`);
  }
}

function vaCheck(entry, cwd) {
  try {
    execFileSync(vaBin, ["check", "--color", "off", entry], {
      cwd,
      encoding: "utf8",
      env: { ...process.env, VA_STDLIB_DIR: process.env.VA_STDLIB_DIR ?? "" },
    });
    return { exit: 0, output: "" };
  } catch (error) {
    return {
      exit: error.status ?? 1,
      output: `${error.stdout ?? ""}${error.stderr ?? ""}`,
    };
  }
}

class LspClient {
  constructor(binary, cwd) {
    const env = { ...process.env };
    delete env.VA_STDLIB_DIR;
    this.proc = spawn(binary, ["lsp"], { cwd, env });
    this.buffer = Buffer.alloc(0);
    this.nextId = 1;
    this.pending = new Map();
    this.published = []; // {uri, diagnostics} in arrival order
    this.proc.stdout.on("data", (chunk) => this.onData(chunk));
    this.proc.stderr.on("data", () => {});
  }

  onData(chunk) {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    for (;;) {
      const headerEnd = this.buffer.indexOf("\r\n\r\n");
      if (headerEnd < 0) return;
      const header = this.buffer.subarray(0, headerEnd).toString("utf8");
      const match = /Content-Length: (\d+)/.exec(header);
      if (!match) throw new Error(`bad LSP header: ${header}`);
      const length = Number(match[1]);
      const start = headerEnd + 4;
      if (this.buffer.length < start + length) return;
      const body = this.buffer.subarray(start, start + length).toString("utf8");
      this.buffer = this.buffer.subarray(start + length);
      const message = JSON.parse(body);
      if (message.method === "textDocument/publishDiagnostics") {
        this.published.push(message.params);
      } else if (message.id !== undefined && this.pending.has(message.id)) {
        this.pending.get(message.id)(message);
        this.pending.delete(message.id);
      }
    }
  }

  send(message) {
    const body = JSON.stringify(message);
    this.proc.stdin.write(
      `Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`,
    );
  }

  async request(method, params) {
    const id = this.nextId++;
    const response = new Promise((resolvePromise) =>
      this.pending.set(id, resolvePromise),
    );
    this.send({ jsonrpc: "2.0", id, method, params });
    return response;
  }

  notify(method, params) {
    this.send({ jsonrpc: "2.0", method, params });
  }

  async initialize(root) {
    const rootUri = pathToFileURL(root).href;
    await this.request("initialize", {
      processId: process.pid,
      rootUri,
      workspaceFolders: [{ uri: rootUri, name: "ws" }],
      capabilities: {},
    });
    this.notify("initialized", {});
  }

  open(path) {
    const uri = pathToFileURL(path).href;
    this.notify("textDocument/didOpen", {
      textDocument: {
        uri,
        languageId: "va",
        version: 1,
        text: readFileSync(path, "utf8"),
      },
    });
    return uri;
  }

  change(path, text, version) {
    const uri = pathToFileURL(path).href;
    this.notify("textDocument/didChange", {
      textDocument: { uri, version },
      contentChanges: [{ text }],
    });
    return uri;
  }

  // Wait until at least `count` publishes for `uri` have arrived and
  // return the latest diagnostics for it.
  async diagnosticsFor(uri, count = 1, timeoutMs = 30000) {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const mine = this.published.filter((p) => p.uri === uri);
      if (mine.length >= count) return mine[mine.length - 1].diagnostics;
      if (Date.now() > deadline) {
        throw new Error(
          `timed out waiting for diagnostics for ${uri} (got ${mine.length})`,
        );
      }
      await new Promise((r) => setTimeout(r, 25));
    }
  }

  // Wait until the latest diagnostics for `uri` satisfy `predicate`.
  async waitForDiagnostics(uri, predicate, timeoutMs = 30000) {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const mine = this.published.filter((p) => p.uri === uri);
      const latest = mine[mine.length - 1]?.diagnostics;
      if (latest !== undefined && predicate(latest)) return latest;
      if (Date.now() > deadline) {
        throw new Error(
          `timed out waiting for expected diagnostics for ${uri}; latest ${JSON.stringify(latest)}`,
        );
      }
      await new Promise((r) => setTimeout(r, 25));
    }
  }

  async close() {
    try {
      await this.request("shutdown", null);
      this.notify("exit", null);
    } catch {
      // Server already gone; the checks above are what matter.
    }
    this.proc.kill();
  }
}

async function lspDiagnostics(binary, root, entry, cwd) {
  const client = new LspClient(binary, cwd);
  try {
    await client.initialize(root);
    const uri = client.open(entry);
    return await client.diagnosticsFor(uri);
  } finally {
    await client.close();
  }
}

const scratch = mkdtempSync(join(tmpdir(), "va-diag-parity-"));

// Synthetic cases: files are written under scratch/<name>/, entry is
// the file both `va check` and the server analyze.
const cases = [
  {
    name: "collections nested members",
    files: {
      "main.va": `const collections = @import("collections")
const mem = @import("mem")
fn main(): i32 {
    var storage: [8192]u8
    var fixed = mem.heap.fixed(storage[0..8192])
    const alloc = fixed.allocator()
    var xs: collections.List(i32) = collections.List(i32).init(alloc)
    _ = xs.push(40)
    _ = xs.push(2)
    const n = xs.len()
    const first = xs.get(0).?
    unsafe { xs.deinit() }
    return i32(n) + first
}
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "fmt print family and real fmt members",
    files: {
      "main.va": `const backdrop = @import("backdrop")
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | error {
    fmt.print("a {}", [1])?
    fmt.println("b {}", [2])?
    var w = io.stdout()
    fmt.write(backdrop.root(), &w, "e {}", [5])?
    var buf: [32]u8
    const text = fmt.format_i64(buf[0..32], 42)?
    fmt.println("{}", [text.len])?
}
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "builtin facts and nested variants",
    files: {
      "main.va": `const builtin = @import("builtin")
fn main(): i32 {
    var total = 0
    if builtin.os == builtin.Os.linux { total += 1 }
    if builtin.arch == builtin.Arch.x86_64 { total += 1 }
    if builtin.endian == builtin.Endian.little { total += 1 }
    total += i32(builtin.ptr_bits)
    total += i32(builtin.compiler_version.len)
    if builtin.os.is_unix() { total += 1 }
    return total
}
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "diamond imports share a transitive type",
    files: {
      "shared.va": "pub struct Box { pub v: i32 }\n",
      "a.va": `const shared = @import("./shared")
pub fn make(): shared.Box { return shared.Box { v: 1 } }
pub fn take(x: shared.Box): i32 { return x.v }
`,
      "b.va": `const shared = @import("./shared")
pub fn make(): shared.Box { return shared.Box { v: 2 } }
`,
      "main.va": `const a = @import("./a")
const b = @import("./b")
fn main(): i32 {
    const from_a = a.make()
    const from_b = b.make()
    return from_a.v + from_b.v + a.take(from_b)
}
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "re-exported module members at depth",
    files: {
      "inner.va": `pub struct Point { pub x: i32 }
pub fn answer(): i32 { return 42 }
`,
      "middle.va": 'pub const inner = @import("./inner")\n',
      "main.va": `const middle = @import("./middle")
fn main(): i32 { return middle.inner.answer() + middle.inner.Point { x: 1 }.x }
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "transitive stdlib type through a sibling",
    files: {
      "helper.va": `const collections = @import("collections")
pub fn make(buf: []i32): collections.FixedList(i32) { return collections.FixedList(i32).on_buf(buf) }
`,
      "main.va": `const collections = @import("collections")
const helper = @import("./helper")
fn main(): i32 {
    var buf: [4]i32
    var xs: collections.FixedList(i32) = helper.make(buf[0..4])
    return i32(xs.len()) + xs.get(0).?
}
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "manifest path dependency",
    files: {
      "app/va.toml": `name = "app"
version = "0.1.0"
edition = "2026"

[dependencies]
greeter = { path = "../greeter" }
`,
      "app/src/main.va": `const greeter = @import("greeter")
fn main(): i32 { return greeter.answer() + greeter.Point { x: 1 }.x }
`,
      "greeter/va.toml": `name = "greeter"
version = "0.1.0"
edition = "2026"

[dependencies]
`,
      "greeter/lib.va": `pub struct Point { pub x: i32 }
pub fn answer(): i32 { return 42 }
`,
    },
    entry: "app/src/main.va",
    expect: "clean",
  },
  {
    name: "deep local member chain",
    files: {
      "main.va": `struct D { pub v: i32 }
struct C { pub d: D }
struct B { pub c: C }
struct A { pub b: B }
fn main(): i32 {
    const a = A { b: B { c: C { d: D { v: 42 } } } }
    return a.b.c.d.v
}
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "typo member at depth still errors once",
    files: {
      "main.va": `struct D { pub v: i32 }
struct C { pub d: D }
struct B { pub c: C }
struct A { pub b: B }
fn main(): i32 {
    const a = A { b: B { c: C { d: D { v: 42 } } } }
    return a.b.c.d.typo
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "has no field",
    lspCount: 1,
  },
  {
    name: "typo stdlib member still errors once",
    files: {
      "main.va": `const collections = @import("collections")
fn main(): i32 {
    var buf: [4]i32
    var xs = collections.FixedList(i32).on_buf(buf[0..4])
    return i32(xs.typo)
}
`,
    },
    entry: "main.va",
    expect: "error",
    includes: "typo",
    lspCount: 1,
  },
  {
    name: "unknown import errors once, no cascade",
    files: {
      "main.va": `const nope = @import("nope")
fn main(): i32 { return nope.answer() }
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0202",
    includes: 'unknown import "nope"',
    lspCount: 1,
    // The squiggle covers the quoted path string "nope" (chars
    // 21..27), never the binding name nope (chars 6..10).
    range: { start: { line: 0, character: 21 }, end: { line: 0, character: 27 } },
    cliCaret: '                     ^^^^^^',
  },
  {
    name: "missing alias target blames the import string",
    files: {
      "va.toml": 'name = "app"\nversion = "0.1.0"\nentry = "main.va"\n[alias]\nhelper = "nope/missing"\n',
      "main.va": `const h = @import("helper")
fn main(): i32 {
    _ = h
    return 0
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0202",
    includes: "points at",
    lspCount: 1,
    range: { start: { line: 0, character: 18 }, end: { line: 0, character: 26 } },
  },
  {
    name: "broken dependency is one edge diagnostic",
    files: {
      "helper.va": "pub fn answer(): i32 { return nosuch.thing }\n",
      "main.va": `const helper = @import("./helper")
fn main(): i32 { return helper.answer() }
`,
    },
    entry: "main.va",
    expect: "error",
    includes: 'import "./helper" could not be loaded',
    lspCount: 1,
  },
  {
    name: "import cycle is reported once",
    files: {
      "a.va": `const main_mod = @import("./main")
pub fn value(): i32 { return 1 }
`,
      "main.va": `const a = @import("./a")
fn main(): i32 { return a.value() }
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "import each other in a circle",
    lspCount: 1,
  },
  {
    name: "local file shadowing stdlib is ambiguous",
    files: {
      "fmt.va": "pub fn answer(): i32 { return 42 }\n",
      "main.va": `const fmt = @import("fmt")
fn main(): i32 { return fmt.answer() }
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0202",
    includes: "shadows the standard library",
    lspCount: 1,
  },
  {
    name: "unused error matches va check",
    files: {
      "main.va": `const unused_value = 1
fn main(): i32 { return 0 }
`,
    },
    entry: "main.va",
    expect: "error",
    code: "W0001",
    includes: "unused constant",
    lspCount: 1,
  },
  {
    name: "unreachable after panic error matches va check",
    files: {
      "main.va": `pub fn f(c: bool): void {
    if c {
        panic("hrlo")
        const x = 1
        assert(x == 1, "y")
    }
}
fn main(): i32 { return 0 }
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0503",
    includes: "unreachable code",
    lspCount: 1,
  },
  {
    name: "control-flow lint errors match va check",
    files: {
      "main.va": `fn main(): i32 {
    var unused_local = 5
    var x = 1
    x = 2
    if true { x = 3 }
    return x
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "W0001",
    includes: "unused variable",
    lspCount: 3,
  },
  {
    name: "redundant cast error matches va check",
    files: {
      "main.va": `fn main(): i32 {
    const x: i64 = 5
    const a = i64(x)
    const pinned = i32(5)
    return i32(a) + pinned
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "W0012",
    includes: "redundant cast",
    lspCount: 1,
  },
  {
    name: "naming off by default",
    files: {
      "main.va": `fn BadName(): i32 { return 0 }
fn main(): i32 { return BadName() }
`,
    },
    entry: "main.va",
    expect: "clean",
  },
  {
    name: "naming opt-in from va.toml lint section",
    files: {
      "va.toml": `name = "app"
version = "0.1.0"
[lint]
naming = "warn"
`,
      "main.va": `fn BadName(): i32 { return 0 }
fn main(): i32 { return BadName() }
`,
    },
    entry: "main.va",
    expect: "warning",
    code: "W0027",
    lspCount: 1,
  },
  {
    name: "deny level from va.toml is an error in both",
    files: {
      "va.toml": `name = "app"
version = "0.1.0"
[lint]
unused = "deny"
`,
      "main.va": `fn main(): i32 {
    var unused_local = 5
    return 0
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "W0001",
    includes: "unused variable",
    lspCount: 1,
  },
  {
    name: "needless return in void-or-error function warns greyed",
    files: {
      "main.va": `enum(error) MyError { Bad }
fn fallible(x: bool): void | MyError {
    if x { return MyError.Bad }
    return
}
fn main(): void | error {
    fallible(false)?
}
`,
    },
    entry: "main.va",
    expect: "warning",
    code: "W0019",
    tags: [1],
    lspCount: 1,
  },
  {
    // The exact user repro: annotated generic instantiation from an
    // imported function, unknown method. CLI and LSP must agree on
    // code, message, and range.
    name: "unknown method on annotated List from read_file",
    files: {
      "main.va": `const fs = @import("fs")
const mem = @import("mem")
const backdrop = @import("backdrop")
const collections = @import("collections")
const fmt = @import("fmt")
fn main(): void | error {
    const bd = backdrop.root()
    var gpa = mem.heap.gpa()
    const alloc = gpa.allocator()
    var content: collections.List(u8) = fs.read_file(bd, alloc, "./main.va")?
    defer unsafe {
        content.deinit()
        gpa.deinit()
    }
    fmt.println("{}", [content.as_str()])?
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "type collections.List(u8) has no field `as_str`",
    lspCount: 1,
    range: { start: { line: 14, character: 23 }, end: { line: 14, character: 37 } },
  },
  {
    name: "unknown method on inferred List from read_file",
    files: {
      "main.va": `const fs = @import("fs")
const mem = @import("mem")
const backdrop = @import("backdrop")
const fmt = @import("fmt")
fn main(): void | error {
    const bd = backdrop.root()
    var gpa = mem.heap.gpa()
    const alloc = gpa.allocator()
    var content = fs.read_file(bd, alloc, "./main.va")?
    defer unsafe {
        content.deinit()
        gpa.deinit()
    }
    fmt.println("{}", [content.as_str()])?
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "type collections.List(u8) has no field `as_str`",
    lspCount: 1,
  },
  {
    name: "unknown method on alias-constructed Bytes",
    files: {
      "main.va": `const collections = @import("collections")
const mem = @import("mem")
fn main(): void | error {
    var gpa = mem.heap.gpa()
    var bytes = collections.Bytes.init(gpa.allocator())
    defer unsafe {
        bytes.deinit()
        gpa.deinit()
    }
    _ = bytes.as_str()
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "type collections.List(u8) has no field `as_str`",
    lspCount: 1,
  },
  {
    name: "unknown field on plain struct",
    files: {
      "main.va": `struct Point { x: i32, y: i32 }
fn main(): i32 {
    const p = Point { x: 1, y: 2 }
    return p.nope
}
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "type Point has no field `nope`",
    lspCount: 1,
    range: { start: { line: 3, character: 11 }, end: { line: 3, character: 17 } },
  },
  {
    name: "unknown field in generic template instantiation",
    files: {
      "main.va": `fn get(T: type, v: T): i32 {
    return v.nope
}
fn main(): i32 { return get(i32, 3) }
`,
    },
    entry: "main.va",
    expect: "error",
    code: "E0203",
    includes: "type i32 has no field `nope`",
    lspCount: 1,
  },
  {
    // va check prunes test bodies; va test and the editor both
    // report the unknown field, so this is LSP-error parity with
    // va test, not with va check.
    name: "unknown field in test body",
    files: {
      "main.va": `struct Point { x: i32, y: i32 }
fn main(): i32 { return 0 }
test "t" {
    const p = Point { x: 1, y: 2 }
    assert(p.nope == 1, "x")
}
`,
    },
    entry: "main.va",
    expect: "lsp-error",
    code: "E0203",
    includes: "type Point has no field `nope`",
    lspCount: 1,
  },
  {
    name: "unused allow warning matches va check",
    files: {
      "main.va": `#[allow(shadow)]
fn main(): i32 { return 0 }
`,
    },
    entry: "main.va",
    expect: "warning",
    code: "W0028",
    lspCount: 1,
  },
];

for (const testCase of cases) {
  const dir = join(scratch, testCase.name.replaceAll(/[^a-z0-9]+/gi, "-"));
  for (const [rel, content] of Object.entries(testCase.files)) {
    const path = join(dir, rel);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, content);
  }
  const entry = join(dir, testCase.entry);
  const checked = vaCheck(entry, dir);
  const diagnostics = await lspDiagnostics(vaBin, dir, entry, dir);
  const errors = diagnostics.filter((d) => d.severity === 1);
  if (testCase.expect === "clean") {
    check(
      `${testCase.name}: va check clean`,
      checked.exit === 0,
      checked.output.trim().split("\n")[0],
    );
    check(
      `${testCase.name}: LSP clean`,
      diagnostics.length === 0,
      diagnostics.map((d) => `${d.code} ${d.message}`).join("; "),
    );
  } else if (testCase.expect === "warning") {
    check(
      `${testCase.name}: LSP warning parity`,
      diagnostics.length === testCase.lspCount &&
        diagnostics[0].code === testCase.code &&
        diagnostics[0].severity === 2 &&
        (testCase.tags === undefined ||
          JSON.stringify(diagnostics[0].tags ?? []) ===
            JSON.stringify(testCase.tags)),
      JSON.stringify(diagnostics),
    );
  } else if (testCase.expect === "lsp-error") {
    check(
      `${testCase.name}: LSP error parity with va test`,
      errors.length === testCase.lspCount &&
        errors[0].code === testCase.code &&
        errors[0].message.includes(testCase.includes),
      errors.map((d) => `${d.code} ${d.message}`).join("; "),
    );
  } else {
    check(
      `${testCase.name}: va check errors`,
      checked.exit !== 0,
      `exit ${checked.exit}`,
    );
    check(
      `${testCase.name}: LSP one clear error`,
      errors.length === testCase.lspCount &&
        (testCase.code === undefined || errors[0].code === testCase.code) &&
        errors[0].message.includes(testCase.includes),
      errors.map((d) => `${d.code} ${d.message}`).join("; "),
    );
    if (testCase.range) {
      check(
        `${testCase.name}: range covers the path string`,
        JSON.stringify(errors[0].range) === JSON.stringify(testCase.range),
        JSON.stringify(errors[0].range),
      );
    }
    if (testCase.cliCaret) {
      check(
        `${testCase.name}: CLI caret under the path string`,
        checked.output.includes(testCase.cliCaret),
        checked.output,
      );
    }
  }
}

// Corpus: every standard library package and the extension example
// must be clean in both, with the repo as workspace root.
const corpus = readdirSync(join(repo, "stdlib"), { withFileTypes: true })
  .filter((entry) => entry.isDirectory())
  .map((entry) => join(repo, "stdlib", entry.name, "lib.va"))
  .filter((path) => existsSync(path));
corpus.push(join(here, "..", "examples", "example.va"));
for (const entry of corpus) {
  const checked = vaCheck(entry, repo);
  const diagnostics = await lspDiagnostics(vaBin, repo, entry, repo);
  check(
    `corpus ${entry.slice(repo.length + 1)}: parity clean`,
    checked.exit === 0 && diagnostics.length === 0,
    `check exit ${checked.exit}; LSP ${diagnostics
      .map((d) => `${d.code} ${d.message}`)
      .join("; ")}`,
  );
}

// Standalone copied binary, project outside the repo, workspace root
// at the repo: stdlib must be found through the roots, the same way
// ctrl-click finds it.
{
  const dir = join(scratch, "standalone");
  mkdirSync(join(dir, "bin"), { recursive: true });
  mkdirSync(join(dir, "proj"), { recursive: true });
  const copied = join(dir, "bin", "va");
  copyFileSync(vaBin, copied);
  chmodSync(copied, 0o755);
  const entry = join(dir, "proj", "main.va");
  writeFileSync(entry, cases[0].files["main.va"]);
  const diagnostics = await lspDiagnostics(copied, repo, entry, join(dir, "proj"));
  check(
    "standalone binary with repo workspace root: LSP clean",
    diagnostics.length === 0,
    diagnostics.map((d) => `${d.code} ${d.message}`).join("; "),
  );
}

// Editing a dependency republishes its importers: break the helper,
// the importer gains one edge diagnostic; fix it, the importer clears
// without being touched.
{
  const dir = join(scratch, "republish");
  mkdirSync(dir, { recursive: true });
  const helper = join(dir, "helper.va");
  const main = join(dir, "main.va");
  const goodHelper = "pub fn answer(): i32 { return 42 }\n";
  writeFileSync(helper, goodHelper);
  writeFileSync(
    main,
    'const helper = @import("./helper")\nfn main(): i32 { return helper.answer() }\n',
  );
  const client = new LspClient(vaBin, dir);
  try {
    await client.initialize(dir);
    const mainUri = client.open(main);
    const helperUri = client.open(helper);
    const initial = await client.diagnosticsFor(mainUri, 1);
    check("republish: importer starts clean", initial.length === 0);
    await client.diagnosticsFor(helperUri, 1);
    client.change(helper, "pub fn answer(): i32 { return nosuch.thing }\n", 2);
    const broken = await client.waitForDiagnostics(
      mainUri,
      (d) => d.length === 1,
    );
    check(
      "republish: importer sees broken dependency",
      broken.length === 1 &&
        broken[0].message.includes('import "./helper" could not be loaded'),
      JSON.stringify(broken),
    );
    client.change(helper, goodHelper, 3);
    const fixed = await client.waitForDiagnostics(
      mainUri,
      (d) => d.length === 0,
    );
    check("republish: importer clears when dependency is fixed", fixed.length === 0);
  } finally {
    await client.close();
  }
}

// Published diagnostics carry the document version they were
// computed from, so a client can drop a stale publish instead of
// clearing fresh squiggles. Edit a clean file into the unknown
// method error and check both publishes are stamped.
{
  const dir = join(scratch, "version-stamp");
  mkdirSync(dir, { recursive: true });
  const main = join(dir, "main.va");
  const good = "struct Point { x: i32 }\nfn main(): i32 {\n    const p = Point { x: 1 }\n    return p.x\n}\n";
  writeFileSync(main, good);
  const client = new LspClient(vaBin, dir);
  try {
    await client.initialize(dir);
    const uri = client.open(main);
    await client.diagnosticsFor(uri, 1);
    const first = client.published.filter((p) => p.uri === uri).at(-1);
    check("version stamp: open publish carries version 1", first.version === 1, JSON.stringify(first));
    client.change(main, good.replace("p.x", "p.nope"), 2);
    const broken = await client.waitForDiagnostics(uri, (d) => d.length === 1);
    const second = client.published.filter((p) => p.uri === uri).at(-1);
    check(
      "version stamp: edit publish carries version 2 with E0203",
      second.version === 2 && broken[0].code === "E0203",
      JSON.stringify(second),
    );
  } finally {
    await client.close();
  }
}

console.log(`\n${checks - failures}/${checks} diagnostics parity checks passed`);
process.exit(failures === 0 ? 0 : 1);
