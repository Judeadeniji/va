// Unit tests for the pure client decisions in src/clientLogic.ts:
// folder routing in a multi-root window, path expansion per folder,
// and the stale-server capability audit. Bundles the TypeScript with
// esbuild (already a dev dependency) and imports it under plain node,
// so no VS Code runtime is needed.
import { execFileSync } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const out = join(mkdtempSync(join(tmpdir(), "va-client-logic-")), "logic.mjs");
execFileSync(
  resolve(here, "..", "node_modules", ".bin", "esbuild"),
  [
    resolve(here, "..", "src", "clientLogic.ts"),
    "--bundle",
    "--platform=node",
    "--format=esm",
    `--outfile=${out}`,
  ],
  { stdio: "inherit" },
);
const { auditCapabilities, expandPathValue, folderForPath, joinFeatures, SettingsCache } =
  await import(pathToFileURL(out).href);

let passed = 0;
function check(name, condition, detail = "") {
  if (!condition) throw new Error(`FAIL ${name} ${detail}`);
  passed += 1;
  console.log(`ok - ${name}`);
}

// Folder routing: longest containing folder wins, loose files match none.
check(
  "file routes to its folder",
  folderForPath(["/work/a", "/work/b"], "/work/b/src/main.va") === "/work/b",
);
check(
  "nested folder beats its parent",
  folderForPath(["/work", "/work/app"], "/work/app/main.va") === "/work/app",
);
check(
  "sibling prefix is not containment",
  folderForPath(["/work/app"], "/work/app2/main.va") === undefined,
);
check(
  "loose file routes nowhere",
  folderForPath(["/work/a"], "/elsewhere/main.va") === undefined,
);
check("no folders routes nowhere", folderForPath([], "/work/a/main.va") === undefined);

// Path expansion is per folder, so ${workspaceFolder} in a folder
// setting means that folder in a multi-root window.
check(
  "workspaceFolder expands for the given folder",
  expandPathValue("${workspaceFolder}/_build/main.exe", "/work/b", "/home/u") ===
    "/work/b/_build/main.exe",
);
check(
  "tilde expands to home",
  expandPathValue("~/.local/bin/va", "/work/b", "/home/u") === "/home/u/.local/bin/va",
);
check(
  "plain path passes through trimmed",
  expandPathValue("  /opt/va  ", undefined, "/home/u") === "/opt/va",
);

// A current server advertises everything: nothing missing.
const current = {
  definitionProvider: true,
  semanticTokensProvider: { legend: {}, full: { delta: true }, range: true },
  completionProvider: { triggerCharacters: ["."], resolveProvider: true },
  hoverProvider: true,
  typeDefinitionProvider: true,
  declarationProvider: true,
  implementationProvider: true,
  referencesProvider: true,
  renameProvider: { prepareProvider: true },
  signatureHelpProvider: {},
  documentSymbolProvider: true,
  workspaceSymbolProvider: true,
  documentHighlightProvider: true,
  foldingRangeProvider: true,
  selectionRangeProvider: true,
  documentFormattingProvider: true,
  documentRangeFormattingProvider: true,
  documentOnTypeFormattingProvider: {},
  inlayHintProvider: true,
  callHierarchyProvider: true,
  documentLinkProvider: { resolveProvider: false },
  codeLensProvider: { resolveProvider: true },
  codeActionProvider: {
    codeActionKinds: [
      "quickfix",
      "refactor",
      "refactor.extract",
      "refactor.inline",
      "source.fixAll",
      "source.format",
      "source.organizeImports",
    ],
  },
  workspace: {
    workspaceFolders: { supported: true, changeNotifications: true },
    fileOperations: {
      willRename: { filters: [{ scheme: "file", pattern: { glob: "**/*.va" } }] },
    },
  },
};
check("current server audits clean", auditCapabilities(current).missing.length === 0,
  JSON.stringify(auditCapabilities(current).missing));

// Missing only inlay hints: named alone, not core, rest still works.
const noHints = { ...current };
delete noHints.inlayHintProvider;
const hintsAudit = auditCapabilities(noHints);
check(
  "missing inlay hints named alone",
  hintsAudit.missing.length === 1 &&
    hintsAudit.missing[0].id === "inlayHintProvider" &&
    hintsAudit.missing[0].core === false,
  JSON.stringify(hintsAudit.missing),
);
check(
  "working features still listed",
  hintsAudit.working.some((f) => f.includes("ctrl-click")) &&
    hintsAudit.working.some((f) => f.includes("semantic")),
);

// Sub-capabilities: completion resolve, code action kinds, semantic
// delta, code lens resolve, folder notifications.
const subStale = {
  ...current,
  completionProvider: { triggerCharacters: ["."] },
  codeActionProvider: { codeActionKinds: ["quickfix"] },
  semanticTokensProvider: { legend: {}, full: true, range: false },
  codeLensProvider: {},
  workspace: {},
};
const subIds = auditCapabilities(subStale).missing.map((m) => m.id);
for (const id of [
  "completionProvider.resolveProvider",
  "codeActionProvider (refactor.extract)",
  "codeActionProvider (refactor.inline)",
  "codeActionProvider (source.fixAll)",
  "codeActionProvider (source.organizeImports)",
  "semanticTokensProvider (range and delta)",
  "codeLensProvider.resolveProvider",
  "workspace.workspaceFolders",
  "workspace.fileOperations.willRename",
]) {
  check(`sub-capability ${id} caught`, subIds.includes(id), subIds.join(", "));
}
check(
  "quickfix present is not flagged",
  !subIds.includes("codeActionProvider (quickfix)"),
);

// An ancient server missing core features is flagged core.
const ancient = auditCapabilities({ hoverProvider: true });
check(
  "ancient server missing core is core",
  ancient.missing.some((m) => m.id === "definitionProvider" && m.core) &&
    ancient.missing.some((m) => m.id === "completionProvider" && m.core),
);
check("no capabilities at all audits missing", auditCapabilities(undefined).missing.length > 10);
check("joinFeatures reads as a list", joinFeatures(["a", "b", "c"]) === "a, b and c");

// Settings cache: one load per document until invalidated, a
// language change reloads, delete and clear bound its size.
{
  const cache = new SettingsCache();
  let loads = 0;
  const load = () => ({ n: ++loads });
  check("settings load once per document",
    cache.get("file:///a.va", "va", load).n === 1
      && cache.get("file:///a.va", "va", load).n === 1
      && loads === 1);
  check("settings are per document",
    cache.get("file:///b.va", "va", load).n === 2 && cache.size === 2);
  check("language change reloads settings",
    cache.get("file:///a.va", "toml", load).n === 3);
  cache.delete("file:///a.va");
  check("closed document drops its settings",
    cache.size === 1 && cache.get("file:///a.va", "va", load).n === 4);
  cache.clear();
  check("configuration change clears settings",
    cache.size === 0 && cache.get("file:///b.va", "va", load).n === 5);
}

console.log(`\n${passed} checks passed`);
