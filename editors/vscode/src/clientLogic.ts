import * as path from "path";

/**
 * Pure client decisions, kept free of the vscode module so they can be
 * unit tested under plain node (test/client-logic.mjs): which workspace
 * folder a file belongs to, how a configured path expands for a
 * folder, and which features a server's advertised capabilities fail
 * to cover.
 */

/** Expand ${workspaceFolder} for one folder and a leading ~. */
export function expandPathValue(
  raw: string,
  folderPath: string | undefined,
  homeDir: string,
): string {
  let value = raw.trim();
  if (folderPath) {
    value = value.replace(/\$\{workspaceFolder\}/g, folderPath);
  }
  if (value === "~" || value.startsWith("~/") || value.startsWith("~\\")) {
    value = path.join(homeDir, value.slice(1));
  }
  return value;
}

/**
 * The workspace folder containing a file, longest match wins so a
 * nested folder beats its parent. Undefined when the file is in no
 * folder (a loose file opened on its own).
 */
export function folderForPath(
  folderPaths: string[],
  filePath: string,
): string | undefined {
  const file = path.resolve(filePath);
  let best: string | undefined;
  for (const folder of folderPaths) {
    const root = path.resolve(folder);
    if (file === root || file.startsWith(root + path.sep)) {
      if (!best || root.length > best.length) {
        best = root;
      }
    }
  }
  return best;
}

/**
 * Capabilities a current va server always advertises, each with the
 * feature it gates. A binary built before the LSP feature work (or a
 * wrong binary found by discovery) starts fine and answers
 * initialize, but the gated features silently do nothing. The client
 * checks after start and says so out loud, naming only the features
 * the missing capabilities actually gate: a server missing only
 * inlayHintProvider still does ctrl-click, hover, completion, and
 * semantic highlighting fine.
 *
 * Core means missing it degrades the editor broadly (navigation,
 * highlighting, completion, hover). Everything else is named on its
 * own, so the warning stays proportional.
 */
export interface RequiredCapability {
  id: string;
  feature: string;
  core: boolean;
}

export const REQUIRED_CAPABILITIES: RequiredCapability[] = [
  { id: "definitionProvider", feature: "go to definition (ctrl-click)", core: true },
  { id: "semanticTokensProvider", feature: "semantic highlighting", core: true },
  { id: "completionProvider", feature: "completion", core: true },
  { id: "hoverProvider", feature: "hover", core: true },
  { id: "typeDefinitionProvider", feature: "go to type definition", core: false },
  { id: "declarationProvider", feature: "go to declaration", core: false },
  { id: "implementationProvider", feature: "go to implementation", core: false },
  { id: "referencesProvider", feature: "find references", core: false },
  { id: "renameProvider", feature: "rename", core: false },
  { id: "signatureHelpProvider", feature: "signature help", core: false },
  { id: "documentSymbolProvider", feature: "document symbols (outline)", core: false },
  { id: "workspaceSymbolProvider", feature: "workspace symbol search", core: false },
  { id: "documentHighlightProvider", feature: "document highlight", core: false },
  { id: "foldingRangeProvider", feature: "folding ranges", core: false },
  { id: "selectionRangeProvider", feature: "selection ranges (expand selection)", core: false },
  { id: "documentFormattingProvider", feature: "document formatting", core: false },
  {
    id: "documentRangeFormattingProvider",
    feature: "range formatting (Format Selection)",
    core: false,
  },
  {
    id: "documentOnTypeFormattingProvider",
    feature: "on-type formatting (indent on Enter and closing brace)",
    core: false,
  },
  {
    id: "inlayHintProvider",
    feature:
      "inlay hints (inferred types next to declarations, parameter names at calls)",
    core: false,
  },
  { id: "callHierarchyProvider", feature: "call hierarchy", core: false },
  { id: "documentLinkProvider", feature: "document links (clickable imports)", core: false },
  {
    id: "codeLensProvider",
    feature: "code lenses (Run above main and test blocks, reference counts)",
    core: false,
  },
];

/** Code action kinds a current server advertises, with their menus. */
const REQUIRED_CODE_ACTION_KINDS: { kind: string; feature: string }[] = [
  { kind: "quickfix", feature: "quick fixes" },
  { kind: "refactor.extract", feature: "extract refactors" },
  { kind: "refactor.inline", feature: "inline refactor" },
  { kind: "source.fixAll", feature: "fix all source action" },
  { kind: "source.format", feature: "format source action" },
  { kind: "source.organizeImports", feature: "organize imports source action" },
];

export interface MissingCapability {
  id: string;
  feature: string;
  core: boolean;
}

export interface CapabilityAudit {
  missing: MissingCapability[];
  /** Features that still work, for the proportional warning. */
  working: string[];
  /** One line for the output channel: every capability, yes or no. */
  summary: string;
}

/**
 * Audit the capabilities from an initialize result. Beyond the
 * top-level providers, the sub-capabilities the client relies on are
 * checked too: completion and code lens resolve, rename prepare, the
 * code action kinds behind the menus, semantic token range and
 * delta, and workspace folder change notifications (without which a
 * folder added to a multi-root window never reaches the server).
 */
export function auditCapabilities(
  capabilities: Record<string, any> | undefined,
): CapabilityAudit {
  const missing: MissingCapability[] = [];
  const working: string[] = [];
  for (const required of REQUIRED_CAPABILITIES) {
    if (capabilities?.[required.id]) {
      working.push(required.feature);
    } else {
      missing.push({ ...required });
    }
  }
  const sub = (id: string, feature: string, present: boolean) => {
    if (present) {
      working.push(feature);
    } else {
      missing.push({ id, feature, core: false });
    }
  };
  if (capabilities?.completionProvider) {
    sub(
      "completionProvider.resolveProvider",
      "completion documentation on highlight",
      capabilities.completionProvider.resolveProvider === true,
    );
  }
  if (capabilities?.renameProvider) {
    sub(
      "renameProvider.prepareProvider",
      "prepare rename (the rename box pre-filled with the name)",
      typeof capabilities.renameProvider === "object" &&
        capabilities.renameProvider.prepareProvider === true,
    );
  }
  if (capabilities?.semanticTokensProvider) {
    const semantic = capabilities.semanticTokensProvider;
    sub(
      "semanticTokensProvider (range and delta)",
      "semantic highlighting for the visible range and delta updates",
      semantic.range === true &&
        typeof semantic.full === "object" &&
        semantic.full.delta === true,
    );
  }
  if (capabilities?.codeLensProvider) {
    sub(
      "codeLensProvider.resolveProvider",
      "code lens reference counts",
      typeof capabilities.codeLensProvider === "object" &&
        capabilities.codeLensProvider.resolveProvider === true,
    );
  }
  const codeActionKinds: string[] =
    (typeof capabilities?.codeActionProvider === "object"
      ? capabilities.codeActionProvider.codeActionKinds
      : undefined) ?? [];
  for (const { kind, feature } of REQUIRED_CODE_ACTION_KINDS) {
    sub(`codeActionProvider (${kind})`, feature, codeActionKinds.includes(kind));
  }
  sub(
    "workspace.fileOperations.willRename",
    "import paths updating when a .va file is renamed in the explorer",
    Array.isArray(capabilities?.workspace?.fileOperations?.willRename?.filters),
  );
  sub(
    "workspace.workspaceFolders",
    "workspace folder changes reaching the server in a multi-root window",
    capabilities?.workspace?.workspaceFolders?.supported === true &&
      capabilities?.workspace?.workspaceFolders?.changeNotifications === true,
  );
  const summary = REQUIRED_CAPABILITIES.map(
    (required) => `${required.id}: ${capabilities?.[required.id] ? "yes" : "no"}`,
  ).join(", ");
  return { missing, working, summary };
}

export function joinFeatures(features: string[]): string {
  if (features.length <= 1) {
    return features.join("");
  }
  return `${features.slice(0, -1).join(", ")} and ${features[features.length - 1]}`;
}

/**
 * Per-document settings, read once and reused until invalidated.
 * Semantic token, inlay hint, and code lens requests arrive on
 * every edit and scroll, and each one used to re-read the va
 * configuration for its document (code lenses once per lens).
 * Settings are resource-scoped and language-overridable, so the
 * cache key is the document URI and an entry only hits for the
 * language it was read under. The caller clears the whole cache
 * when va configuration or the workspace folders change, and
 * deletes a document's entry when it closes, so the cache holds
 * at most one small entry per open document.
 */
export class SettingsCache<T> {
  private entries = new Map<string, { languageId: string; value: T }>();

  get(key: string, languageId: string, load: () => T): T {
    const hit = this.entries.get(key);
    if (hit && hit.languageId === languageId) {
      return hit.value;
    }
    const value = load();
    this.entries.set(key, { languageId, value });
    return value;
  }

  delete(key: string): void {
    this.entries.delete(key);
  }

  clear(): void {
    this.entries.clear();
  }

  get size(): number {
    return this.entries.size;
  }
}
