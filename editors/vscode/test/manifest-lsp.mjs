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
  const aliasDiag = diag.params.diagnostics.find((d) => d.message.includes("standard library package"));
  check("alias shadow diagnostic points at the alias key",
    JSON.stringify(aliasDiag?.range) === JSON.stringify({ start: { line: 7, character: 0 }, end: { line: 7, character: 3 } }),
    JSON.stringify(aliasDiag));
  const checkDiag = diag.params.diagnostics.find((d) => d.message.includes('must be "all"'));
  check("targets check diagnostic points at the value string",
    JSON.stringify(checkDiag?.range) === JSON.stringify({ start: { line: 13, character: 8 }, end: { line: 13, character: 12 } }),
    JSON.stringify(checkDiag));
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
  // ---- symbol names are never empty ----
  // VS Code rejects the whole documentSymbol response over one
  // falsy name ("name must not be falsy"), so every symbol in every
  // fixture, recursively, must carry a non-empty name.
  const symbolNames = (syms) =>
    (syms ?? []).flatMap((s) => [s.name, ...symbolNames(s.children)]);
  const openDoc = async (name, languageId, text) => {
    writeFileSync(join(dir, name), text);
    notify("textDocument/didOpen", {
      textDocument: { uri: uri(name), languageId, version: 1, text },
    });
    await sleep(150);
    return uri(name);
  };
  const manifestFixtures = {
    root: 'name = "app"\nversion = "0.1.0"\n',
    sections: 'name = "app"\n[dependencies]\nfoo = { path = "x" }\n[link]\nlibs = ["m"]\n',
    nested: "[target.'cfg(os = \"linux\")'.dependencies]\nfoo = { path = \"x\" }\n",
    empty: "",
    half: "[tar",
    emptyKey: '"" = 1\nname = "app"\n',
    emptySection: '[]\nname = "app"\n[ ]\n',
    dottedEmpty: 'a."" = 1\n[dependencies.""]\n',
  };
  for (const [label, text] of Object.entries(manifestFixtures)) {
    mkdirSync(join(dir, label), { recursive: true });
    const docUri = await openDoc(`${label}/va.toml`, "toml", text);
    const syms = await request("textDocument/documentSymbol",
      { textDocument: { uri: docUri } });
    check(`manifest symbols named: ${label}`,
      symbolNames(syms).every((n) => typeof n === "string" && n !== ""),
      JSON.stringify(symbolNames(syms)));
  }
  const vaUri = await openDoc("unnamed.va", "va",
    'test "" {\n}\nbench "" {\n}\npub fn main(): void {\n}\n');
  const vaSymbols = await request("textDocument/documentSymbol",
    { textDocument: { uri: vaUri } });
  check("unnamed test and bench symbols are named",
    symbolNames(vaSymbols).includes("(unnamed test)")
      && symbolNames(vaSymbols).includes("(unnamed bench)")
      && symbolNames(vaSymbols).every((n) => n !== ""),
    JSON.stringify(symbolNames(vaSymbols)));

  // ---- va.toml gets manifest suggestions only, never VA syntax ----
  const vaLabels = ["fn", "const", "var", "struct", "enum", "@import"];
  for (const [label, line, character] of [
    ["root", 0, 0], ["section header", 3, 1], ["dependency value", 4, 12],
  ]) {
    // Reopen the full manifest buffer state from the start of the test.
    notify("textDocument/didChange", {
      textDocument: { uri: uri("va.toml"), version: 3 },
      contentChanges: [{ text: manifest }],
    });
    await sleep(150);
    const items = (await request("textDocument/completion", at(line, character))).items;
    check(`va.toml completion has no VA items: ${label}`,
      items.every((i) => !vaLabels.includes(i.label) && !i.label.startsWith("@")),
      JSON.stringify(items.map((i) => i.label)));
  }
  const manifestSig = await request("textDocument/signatureHelp", at(0, 4));
  check("va.toml signature help is null", manifestSig === null,
    JSON.stringify(manifestSig));
  const manifestHints = await request("textDocument/inlayHint", {
    textDocument: { uri: uri("va.toml") },
    range: { start: { line: 0, character: 0 }, end: { line: 15, character: 0 } },
  });
  check("va.toml inlay hints are empty", manifestHints.length === 0,
    JSON.stringify(manifestHints));
  const manifestTokens = await request("textDocument/semanticTokens/full",
    { textDocument: { uri: uri("va.toml") } });
  check("va.toml semantic tokens are empty",
    (manifestTokens?.data ?? []).length === 0, JSON.stringify(manifestTokens));
  const manifestHighlight = await request("textDocument/documentHighlight", at(0, 1));
  check("va.toml document highlight is empty", manifestHighlight.length === 0,
    JSON.stringify(manifestHighlight));
  const manifestLens = await request("textDocument/codeLens",
    { textDocument: { uri: uri("va.toml") } });
  check("va.toml code lenses are empty", manifestLens.length === 0,
    JSON.stringify(manifestLens));

  // ---- hover and completion docs carry an example under the prose ----
  const aliasHover = await request("textDocument/hover", at(6, 2));
  const aliasText = aliasHover?.contents?.value ?? "";
  check("alias hover shows example under prose",
    aliasText.includes("Import-path shorthand")
      && aliasText.indexOf("```toml") > aliasText.indexOf("Import-path shorthand")
      && aliasText.includes("[alias]")
      && aliasText.includes('helpers = "src/helpers"')
      && aliasText.includes('@import("helpers")'),
    aliasText);
  const linkHover = await request("textDocument/hover", at(9, 2));
  check("native hover example teaches link",
    (linkHover?.contents?.value ?? "").includes("[link]"),
    JSON.stringify(linkHover));
  const nameHover = await request("textDocument/hover", at(0, 1));
  const nameText = nameHover?.contents?.value ?? "";
  check("key hover shows example under prose",
    nameText.indexOf("Package name") >= 0
      && nameText.indexOf("```toml") > nameText.indexOf("Package name")
      && nameText.includes('name = "app"'),
    nameText);
  const rootItems = (await request("textDocument/completion", at(0, 0))).items;
  const aliasItem = rootItems.find((i) => i.label === "[alias]");
  check("alias completion documentation shows example",
    (aliasItem?.documentation?.value ?? "").includes('helpers = "src/helpers"'),
    JSON.stringify(aliasItem));

  // ---- other TOML files get nothing from this server ----
  for (const foreign of ["Cargo.toml", "pyproject.toml", "random.toml"]) {
    const text = '[package]\nname = "x"\nfn = "y"\n';
    const docUri = await openDoc(foreign, "toml", text);
    await sleep(200);
    const diags = [...notifications].reverse().find(
      (n) => n.method === "textDocument/publishDiagnostics" && n.params.uri === docUri,
    );
    check(`${foreign} gets no VA diagnostics`,
      (diags?.params.diagnostics ?? []).length === 0,
      JSON.stringify(diags?.params.diagnostics));
    const pos = { textDocument: { uri: docUri }, position: { line: 1, character: 0 } };
    const completion = await request("textDocument/completion", pos);
    check(`${foreign} completion is empty`, completion.items.length === 0,
      JSON.stringify(completion.items.map((i) => i.label)));
    const hover = await request("textDocument/hover", pos);
    check(`${foreign} hover is null`, hover === null, JSON.stringify(hover));
    const syms = await request("textDocument/documentSymbol",
      { textDocument: { uri: docUri } });
    check(`${foreign} symbols are empty`, syms.length === 0, JSON.stringify(syms));
    const sig = await request("textDocument/signatureHelp", pos);
    check(`${foreign} signature help is null`, sig === null, JSON.stringify(sig));
    const hints = await request("textDocument/inlayHint", {
      textDocument: { uri: docUri },
      range: { start: { line: 0, character: 0 }, end: { line: 3, character: 0 } },
    });
    check(`${foreign} inlay hints are empty`, hints.length === 0,
      JSON.stringify(hints));
    const tokens = await request("textDocument/semanticTokens/full",
      { textDocument: { uri: docUri } });
    check(`${foreign} semantic tokens are empty`,
      (tokens?.data ?? []).length === 0, JSON.stringify(tokens));
    const actions = await request("textDocument/codeAction", {
      textDocument: { uri: docUri },
      range: { start: { line: 0, character: 0 }, end: { line: 0, character: 4 } },
      context: { diagnostics: [] },
    });
    check(`${foreign} code actions are empty`, actions.length === 0,
      JSON.stringify(actions));
    const formatting = await request("textDocument/formatting", {
      textDocument: { uri: docUri },
      options: { tabSize: 2, insertSpaces: true },
    });
    check(`${foreign} formatting is empty`, formatting.length === 0,
      JSON.stringify(formatting));
  }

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
