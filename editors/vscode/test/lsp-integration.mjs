// Integration test: spawns the real `va lsp` server and speaks JSON-RPC.
// Usage: node test/lsp-integration.mjs [path-to-va-binary]
// Default binary: ../../_build/default/src/main.exe relative to this file.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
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
const imports = 'const fmt = @import("fmt")\nconst helper = @import("./helper")\n\nfn main(): i32 {\n    return helper.add(1, 2)\n}\n';
writeFileSync(join(dir, "imports.va"), imports);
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
    "codeActionProvider",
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
  notify("initialized", {});

  for (const [name, text] of [["helper.va", helper], ["main.va", main], ["broken.va", broken], ["scratch.va", scratch], ["imports.va", imports]]) {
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

  await request("shutdown", null);
  notify("exit", null);
  await sleep(300);
  check("server exits cleanly", server.exitCode === 0, `exit=${server.exitCode} ${stderr}`);
  console.log(`\n${passed} checks passed`);
} catch (error) {
  server.kill();
  console.error(error.message);
  if (stderr) console.error(`server stderr: ${stderr}`);
  process.exit(1);
}
