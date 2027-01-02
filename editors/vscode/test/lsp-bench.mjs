// LSP performance bench: spawns the real `va lsp` server and measures
// latency (median of warm repetitions) and RSS at several points.
// Usage: node test/lsp-bench.mjs [path-to-va-binary] [--reps N] [--json]
// Default binary: ../../../_build/default/src/main.exe relative to here.
// This is a measurement tool, not a pass/fail test: it prints a table.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const jsonOut = args.includes("--json");
const repsIdx = args.indexOf("--reps");
const REPS = repsIdx >= 0 ? Number(args[repsIdx + 1]) : 21;
const binArg = args.find((a) => !a.startsWith("--") && a !== String(REPS));
const vaBin = binArg
  ? resolve(binArg)
  : resolve(here, "..", "..", "..", "_build", "default", "src", "main.exe");

// Fixture: a realistic file importing collections/mem/fmt/io with many
// functions, so hover/inlay/semantic/references do real work.
function fixture(seed) {
  const lines = [
    'const collections = @import("collections")',
    'const mem = @import("mem")',
    'const fmt = @import("fmt")',
    'const io = @import("io")',
    "",
    "// bench edit target x",
    "pub fn helper_total(xs: []const i64): i64 {",
    "    var total: i64 = 0",
    "    for i in 0..xs.len { total += xs[i] }",
    "    return total",
    "}",
    "",
  ];
  for (let n = 0; n < 40; n++) {
    lines.push(
      `pub fn compute_${seed}_${n}(base: i64): i64 {`,
      `    const doubled = base * 2 + ${n}`,
      "    const values = [doubled, doubled + 1, doubled + 2]",
      "    const summed = helper_total(values[0..])",
      `    const label = "compute ${n}"`,
      "    _ = label",
      "    return summed",
      "}",
      "",
    );
  }
  lines.push(
    "fn main(): void | error {",
    "    var state = mem.heap.gpa()",
    "    var alloc = state.allocator()",
    "    var xs: collections.List(i64) = collections.List(i64).init(alloc)",
    "    defer unsafe { xs.deinit() }",
    "    for i in 0..100 {",
    "        xs.push(i64(i))?",
    "    }",
    "    const view = xs.view()",
    "    const total = helper_total(view)",
    '    fmt.println("{} {}", [xs.len(), total])?',
    "    var sink = io.sink()",
    "    _ = sink",
    "    return",
    "}",
    "",
  );
  return lines.join("\n");
}

const dir = mkdtempSync(join(tmpdir(), "va-lsp-bench-"));
const mainText = fixture(0);
writeFileSync(join(dir, "main.va"), mainText);
writeFileSync(join(dir, "scratch.va"),
  'const fmt = @import("f\n\nfn probe(): i32 {\n    return 0\n}\n');
const uri = (name) => pathToFileURL(join(dir, name)).href;
const posOf = (text, needle, occurrence = 0) => {
  let idx = -1;
  for (let i = 0; i <= occurrence; i++) idx = text.indexOf(needle, idx + 1);
  const before = text.slice(0, idx);
  return {
    line: before.split("\n").length - 1,
    character: idx - (before.lastIndexOf("\n") + 1),
  };
};

const t0 = performance.now();
const server = spawn(vaBin, ["lsp"], { stdio: ["pipe", "pipe", "pipe"] });
let buffer = Buffer.alloc(0);
let nextId = 1;
const pending = new Map();
const diagWaiters = [];
server.stdout.on("data", (chunk) => {
  buffer = Buffer.concat([buffer, chunk]);
  for (;;) {
    const headerEnd = buffer.indexOf("\r\n\r\n");
    if (headerEnd < 0) return;
    const length = Number(/Content-Length: (\d+)/i.exec(
      buffer.subarray(0, headerEnd).toString("ascii"))[1]);
    if (buffer.length < headerEnd + 4 + length) return;
    const msg = JSON.parse(buffer
      .subarray(headerEnd + 4, headerEnd + 4 + length).toString("utf8"));
    buffer = buffer.subarray(headerEnd + 4 + length);
    if (msg.id !== undefined && pending.has(msg.id)) {
      pending.get(msg.id)(msg);
      pending.delete(msg.id);
    } else if (msg.method === "textDocument/publishDiagnostics") {
      for (let i = diagWaiters.length - 1; i >= 0; i--) {
        if (diagWaiters[i].uri === msg.params.uri) {
          diagWaiters[i].resolve(msg.params);
          diagWaiters.splice(i, 1);
        }
      }
    }
  }
});
let stderr = "";
server.stderr.on("data", (c) => (stderr += c));
const send = (msg) => {
  const body = JSON.stringify(msg);
  server.stdin.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
};
const request = (method, params) => new Promise((res, rej) => {
  const id = nextId++;
  const timer = setTimeout(() => rej(new Error(`timeout ${method}`)), 60000);
  pending.set(id, (msg) => {
    clearTimeout(timer);
    if (msg.error) rej(new Error(`${method}: ${JSON.stringify(msg.error)}`));
    else res(msg.result);
  });
  send({ jsonrpc: "2.0", id, method, params });
});
const notify = (method, params) => send({ jsonrpc: "2.0", method, params });
const waitDiag = (u) => new Promise((res) => diagWaiters.push({ uri: u, resolve: res }));
const rssKb = () => {
  try {
    const m = /VmRSS:\s+(\d+) kB/.exec(
      readFileSync(`/proc/${server.pid}/status`, "utf8"));
    return m ? Number(m[1]) : null;
  } catch { return null; }
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const median = (xs) => [...xs].sort((a, b) => a - b)[Math.floor(xs.length / 2)];
const results = [];
const record = (name, ms, extra = "") => results.push({ name, ms, extra });
async function timed(name, fn, reps = REPS) {
  const samples = [];
  let last;
  for (let i = 0; i < reps; i++) {
    const s = performance.now();
    last = await fn(i);
    samples.push(performance.now() - s);
  }
  record(name, median(samples), `reps=${reps} min=${Math.min(...samples).toFixed(2)}`);
  return last;
}
async function once(name, fn) {
  const s = performance.now();
  const r = await fn();
  record(name, performance.now() - s, "first");
  return r;
}

try {
  const init = await once("initialize", () => request("initialize", {
    processId: process.pid,
    rootUri: pathToFileURL(dir).href,
    capabilities: {},
  }));
  if (!init?.capabilities) throw new Error("no capabilities");
  notify("initialized", {});
  await sleep(50);
  record("RSS idle (MiB)", rssKb() / 1024, "after initialize");

  const mainUri = uri("main.va");
  const mainDoc = { uri: mainUri };
  const diagP = waitDiag(mainUri);
  await once("didOpen -> first diagnostics", async () => {
    notify("textDocument/didOpen", { textDocument: {
      uri: mainUri, languageId: "va", version: 1, text: mainText } });
    const d = await diagP;
    if (d.diagnostics.length) {
      console.error("fixture diagnostics:", JSON.stringify(d.diagnostics).slice(0, 500));
    }
  });
  record("RSS after 1 file (MiB)", rssKb() / 1024, "");

  const hoverPos = posOf(mainText, "helper_total(view)");
  const defPos = posOf(mainText, "helper_total(values", 3);
  const memberPos = posOf(mainText, "xs.len()");
  memberPos.character += 3; // after "xs."
  const at = (p, extra = {}) => ({ textDocument: mainDoc, position: p, ...extra });
  const fullRange = { start: { line: 0, character: 0 },
    end: { line: mainText.split("\n").length, character: 0 } };

  await once("first hover", () => request("textDocument/hover", at(hoverPos)));
  await once("first inlayHint", () => request("textDocument/inlayHint",
    { textDocument: mainDoc, range: fullRange }));
  await once("first member completion", () =>
    request("textDocument/completion", at(memberPos)));
  await once("first definition", () =>
    request("textDocument/definition", at(defPos)));
  const sem = await once("first semantic full", () =>
    request("textDocument/semanticTokens/full", { textDocument: mainDoc }));

  await timed("hover", () => request("textDocument/hover", at(hoverPos)));
  await timed("inlayHint full", () => request("textDocument/inlayHint",
    { textDocument: mainDoc, range: fullRange }));
  await timed("member completion", () =>
    request("textDocument/completion", at(memberPos)));
  // Import-path completion on a scratch doc.
  const scratchUri = uri("scratch.va");
  const scratchText = readFileSync(join(dir, "scratch.va"), "utf8");
  notify("textDocument/didOpen", { textDocument: {
    uri: scratchUri, languageId: "va", version: 1, text: scratchText } });
  await waitDiag(scratchUri);
  await timed("import-path completion", () => request("textDocument/completion",
    { textDocument: { uri: scratchUri }, position: { line: 0, character: 21 } }));
  await timed("definition", () => request("textDocument/definition", at(defPos)));
  await timed("references", () => request("textDocument/references",
    at(hoverPos, { context: { includeDeclaration: true } })));
  await timed("documentSymbol", () =>
    request("textDocument/documentSymbol", { textDocument: mainDoc }));
  await timed("workspace/symbol", () =>
    request("workspace/symbol", { query: "compute" }));
  await timed("semantic full", () =>
    request("textDocument/semanticTokens/full", { textDocument: mainDoc }));
  await timed("semantic range", () => request("textDocument/semanticTokens/range",
    { textDocument: mainDoc,
      range: { start: { line: 0, character: 0 }, end: { line: 60, character: 0 } } }));
  let prevResultId = sem?.resultId;
  await timed("semantic delta", async () => {
    const r = await request("textDocument/semanticTokens/full/delta",
      { textDocument: mainDoc, previousResultId: prevResultId });
    if (r?.resultId) prevResultId = r.resultId;
    return r;
  });
  await timed("codeLens", () =>
    request("textDocument/codeLens", { textDocument: mainDoc }));
  await timed("formatting", () => request("textDocument/formatting",
    { textDocument: mainDoc, options: { tabSize: 4, insertSpaces: true } }));

  // Edit loop: 50 incremental edits, each awaited to diagnostics.
  const editLine = posOf(mainText, "// bench edit target x").line;
  const editSamples = [];
  for (let v = 2; v <= 51; v++) {
    const insert = v % 2 === 0;
    const s = performance.now();
    const p = waitDiag(mainUri);
    notify("textDocument/didChange", {
      textDocument: { uri: mainUri, version: v },
      contentChanges: [{
        range: insert
          ? { start: { line: editLine, character: 22 },
              end: { line: editLine, character: 22 } }
          : { start: { line: editLine, character: 22 },
              end: { line: editLine, character: 23 } },
        text: insert ? "y" : "",
      }],
    });
    await p;
    editSamples.push(performance.now() - s);
  }
  record("edit -> diagnostics", median(editSamples),
    `reps=50 total=${editSamples.reduce((a, b) => a + b, 0).toFixed(1)}ms`);

  // Memory: open 10 then 50 files, workspace references, close, cycles.
  const openFiles = async (count, offset) => {
    const waits = [];
    for (let i = 0; i < count; i++) {
      const name = `gen_${offset + i}.va`;
      const text = fixture(offset + i);
      writeFileSync(join(dir, name), text);
      waits.push(waitDiag(uri(name)));
      notify("textDocument/didOpen", { textDocument: {
        uri: uri(name), languageId: "va", version: 1, text } });
    }
    await Promise.all(waits);
  };
  const closeFiles = (count, offset) => {
    for (let i = 0; i < count; i++) {
      notify("textDocument/didClose",
        { textDocument: { uri: uri(`gen_${offset + i}.va`) } });
    }
  };
  await openFiles(10, 100);
  record("RSS after 10 more files (MiB)", rssKb() / 1024, "");
  await openFiles(40, 200);
  record("RSS after 50 more files (MiB)", rssKb() / 1024, "");
  await once("workspace references (50 files open)", () =>
    request("textDocument/references",
      at(hoverPos, { context: { includeDeclaration: true } })));
  record("RSS after workspace references (MiB)", rssKb() / 1024, "");
  closeFiles(10, 100);
  closeFiles(40, 200);
  await sleep(200);
  record("RSS after closing 50 files (MiB)", rssKb() / 1024, "");
  for (let cycle = 1; cycle <= 3; cycle++) {
    await openFiles(10, 300 + cycle * 20);
    closeFiles(10, 300 + cycle * 20);
    await sleep(100);
    record(`RSS after open/close cycle ${cycle} (MiB)`, rssKb() / 1024, "");
  }

  await request("shutdown", null).catch(() => {});
  notify("exit", null);
  await sleep(100);
} finally {
  server.kill();
  rmSync(dir, { recursive: true, force: true });
  if (stderr.trim()) console.error("server stderr:", stderr.slice(0, 2000));
}

if (jsonOut) {
  console.log(JSON.stringify({ binary: vaBin, reps: REPS, results }, null, 2));
} else {
  console.log(`va lsp bench  binary=${vaBin}  reps=${REPS}  ` +
    `fixture=${mainText.split("\n").length} lines importing collections/mem/fmt/io`);
  for (const r of results) {
    const unit = r.name.includes("(MiB)") ? "MiB" : "ms";
    console.log(`${r.name.padEnd(44)} ${r.ms.toFixed(2).padStart(9)} ${unit}  ${r.extra}`);
  }
  console.log(`total wall ${(performance.now() - t0).toFixed(0)} ms`);
}
