// Command inventory audit: every command ID the language server can
// emit must be registered by the client and declared in package.json,
// and every declared or menu-referenced command must be registered.
// This is the regression test for "command 'va.runTest' not found":
// the server shipped code lenses naming commands an older installed
// extension did not register. The audit makes that mismatch a test
// failure instead of a click-time error. It also checks that every
// va.* setting the client reads is declared.
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const extRoot = resolve(here, "..");
const repoRoot = resolve(extRoot, "..", "..");

let passed = 0;
function check(name, condition, detail = "") {
  if (!condition) throw new Error(`FAIL ${name} ${detail}`);
  passed += 1;
  console.log(`ok - ${name}`);
}

// Server-emitted commands: va.* string literals in the LSP driver,
// minus file names that are not commands.
const notCommands = new Set(["va.toml", "va.lock"]);
const serverCommands = new Set();
const driverDir = join(repoRoot, "src", "driver");
for (const file of readdirSync(driverDir)) {
  if (!/^driver_lsp.*\.ml$/.test(file)) continue;
  const text = readFileSync(join(driverDir, file), "utf8");
  for (const match of text.matchAll(/"(va\.[a-zA-Z]+)"/g)) {
    if (!notCommands.has(match[1])) serverCommands.add(match[1]);
  }
}
check("server emits at least the lens commands", serverCommands.size >= 4,
  [...serverCommands].join(", "));

// Client registrations.
const clientText = readFileSync(join(extRoot, "src", "extension.ts"), "utf8");
const registered = new Set(
  [...clientText.matchAll(/registerCommand\(\s*"(va\.[a-zA-Z]+)"/g)].map(
    (m) => m[1],
  ),
);
check("client registers commands", registered.size >= 10,
  [...registered].join(", "));

// package.json declarations, menus, activation.
const pkg = JSON.parse(readFileSync(join(extRoot, "package.json"), "utf8"));
const declared = new Set(pkg.contributes.commands.map((c) => c.command));
const menuCommands = new Set();
for (const entries of Object.values(pkg.contributes.menus ?? {})) {
  for (const entry of entries) menuCommands.add(entry.command);
}
const activation = new Set(pkg.activationEvents ?? []);

// Path completion inside strings needs quick suggestions on in
// strings (the editor default is off, which starves @import and
// va.toml path values) and word-based suggestions off in VA, where
// they mask the server list.
const defaults = pkg.contributes.configurationDefaults ?? {};
check("va quick suggestions on in strings",
  defaults["[va]"]?.["editor.quickSuggestions"]?.strings === "on");
check("toml quick suggestions on in strings",
  defaults["[toml]"]?.["editor.quickSuggestions"]?.strings === "on");
check("va word-based suggestions off",
  defaults["[va]"]?.["editor.wordBasedSuggestions"] === "off");

for (const command of serverCommands) {
  check(`server command ${command} is registered`, registered.has(command));
  check(`server command ${command} is declared`, declared.has(command));
  check(
    `server command ${command} activates the extension`,
    activation.has(`onCommand:${command}`),
  );
}
for (const command of declared) {
  check(`declared command ${command} is registered`, registered.has(command));
}
for (const command of registered) {
  check(`registered command ${command} is declared`, declared.has(command));
}
for (const command of menuCommands) {
  check(`menu command ${command} is declared`, declared.has(command));
  check(`menu command ${command} is registered`, registered.has(command));
}

// Settings the client reads must be declared: getConfiguration("va")
// followed by .get("...") keys, affectsConfiguration("va...."), and
// getConfiguration section reads in clientLogic consumers.
const declaredSettings = new Set(
  Object.keys(pkg.contributes.configuration.properties),
);
const readSettings = new Set();
for (const match of clientText.matchAll(
  /\.get(?:<[^>]+>)?\(\s*"([a-zA-Z]+(?:\.[a-zA-Z]+)*)"/g,
)) {
  readSettings.add(`va.${match[1]}`);
}
for (const match of clientText.matchAll(
  /affectsConfiguration\("(va\.[a-zA-Z.]+)"\)/g,
)) {
  readSettings.add(match[1]);
}
for (const setting of readSettings) {
  // A prefix read such as va.codeLens covers its declared children.
  const covered =
    declaredSettings.has(setting) ||
    [...declaredSettings].some((s) => s.startsWith(`${setting}.`));
  check(`setting ${setting} is declared`, covered);
}

// Manifest scope audit: the client must match va.toml only, never
// TOML generally. Other TOML files belong to the user's TOML
// extension; VA snippets and grammar are for the va language only.
const selector = /documentSelector:\s*\[([\s\S]*?)\]/m.exec(clientText)?.[1] ?? "";
check("document selector matches va.toml exactly",
  selector.includes('pattern: "**/va.toml"'), selector);
check("document selector never matches TOML generally",
  !selector.includes('"**/*.toml"') && !/\{\s*scheme:\s*"file",\s*language:\s*"toml"\s*\}/.test(selector),
  selector);
check("no toml language, grammar, or snippets contribution",
  pkg.contributes.languages.every((l) => l.id !== "toml")
    && (pkg.contributes.grammars ?? []).every((g) => g.language !== "toml")
    && (pkg.contributes.snippets ?? []).every((s) => s.language === "va"),
  JSON.stringify(pkg.contributes.snippets));
check("activation does not claim TOML files",
  ![...activation].some((e) => e === "onLanguage:toml" || e.includes("*.toml")),
  [...activation].join(", "));

console.log(`\n${passed} checks passed`);
