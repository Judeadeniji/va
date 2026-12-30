// Tokenizes VA sources with the shipped TextMate grammar and checks that
// key constructs carry distinct, theme-visible scopes, plus how much of
// each file would fall back to the default (white) foreground.
//
// Needs vscode-textmate and vscode-oniguruma in node_modules:
//   npm run test:grammar
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const extRoot = join(here, "..");
const require = createRequire(import.meta.url);

let vsctm;
let oniguruma;
try {
  vsctm = require("vscode-textmate");
  oniguruma = require("vscode-oniguruma");
} catch {
  console.error(
    "grammar-check: vscode-textmate / vscode-oniguruma not found in " +
      "node_modules; install them as dev dependencies to run this check.",
  );
  process.exit(2);
}

const wasmBin = readFileSync(
  join(extRoot, "node_modules/vscode-oniguruma/release/onig.wasm"),
).buffer;
await oniguruma.loadWASM(wasmBin);

const grammarPath = join(extRoot, "syntaxes/va.tmLanguage.json");
const registry = new vsctm.Registry({
  onigLib: Promise.resolve({
    createOnigScanner: (patterns) => new oniguruma.OnigScanner(patterns),
    createOnigString: (s) => new oniguruma.OnigString(s),
  }),
  loadGrammar: async (scopeName) => {
    if (scopeName !== "source.va") return null;
    return vsctm.parseRawGrammar(readFileSync(grammarPath, "utf8"), grammarPath);
  },
});
const grammar = await registry.loadGrammar("source.va");

// Returns flat tokens: { text, scopes, line } with 1-based line numbers.
function tokenize(source) {
  const tokens = [];
  let ruleStack = vsctm.INITIAL;
  const lines = source.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const result = grammar.tokenizeLine(lines[i], ruleStack);
    ruleStack = result.ruleStack;
    for (const token of result.tokens) {
      tokens.push({
        text: lines[i].substring(token.startIndex, token.endIndex),
        scopes: token.scopes,
        line: i + 1,
        lineText: lines[i],
      });
    }
  }
  return tokens;
}

// Coverage: share of non-whitespace characters whose only scope is the
// root source.va, which themes render in the default foreground.
function coverage(label, tokens) {
  let total = 0;
  let bare = 0;
  const bareTexts = new Map();
  for (const token of tokens) {
    const nonWs = token.text.replace(/\s/g, "").length;
    if (nonWs === 0) continue;
    total += nonWs;
    if (token.scopes.length === 1 && token.scopes[0] === "source.va") {
      bare += nonWs;
      const key = token.text.trim();
      bareTexts.set(key, (bareTexts.get(key) ?? 0) + 1);
    }
  }
  const pct = total === 0 ? 0 : (100 * bare) / total;
  const top = [...bareTexts.entries()]
    .sort((a, b) => b[1] - a[1])
    .slice(0, 12)
    .map(([text, n]) => `${text} x${n}`)
    .join(", ");
  console.log(
    `${label}: ${bare}/${total} non-whitespace chars unscoped ` +
      `(${pct.toFixed(1)}% default foreground)` +
      (top ? `; most common: ${top}` : ""),
  );
  return pct;
}

const examplePath = join(extRoot, "examples/example.va");
const collectionsPath = join(extRoot, "../../stdlib/collections/src/list.va");
const exampleTokens = tokenize(readFileSync(examplePath, "utf8"));
const collectionsTokens = tokenize(readFileSync(collectionsPath, "utf8"));
const exampleBare = coverage("examples/example.va", exampleTokens);
const collectionsBare = coverage("stdlib/collections/src/list.va", collectionsTokens);

// Synthetic constructs the two files above do not exercise.
const synthetic = [
  "pub const MAX_SIZE: usize = 4096",
  "const limit = MAX_SIZE + OTHER_LIMIT",
  "fn List(T: type, buf: []T): type { return buf }",
  "fn run(self: *List, other: i128): never {",
  "    :outer for i in 0..3 { if i == 1 { continue :outer } }",
  "    const ok = true && !false || null == null",
  "    unsafe { comptime { } }",
  "    return MAX_SIZE",
  "}",
].join("\n");
const syntheticTokens = tokenize(synthetic);
coverage("synthetic snippet", syntheticTokens);

let failures = 0;
function check(label, ok, detail = "") {
  if (ok) {
    console.log(`ok   ${label}`);
  } else {
    failures++;
    console.log(`FAIL ${label}${detail ? ` (${detail})` : ""}`);
  }
}

// Find a token with exact text, optionally on a line containing lineHas,
// optionally the nth such token. Returns its innermost scope.
function scopeOf(tokens, text, { lineHas = null, nth = 0 } = {}) {
  const hits = tokens.filter(
    (t) => t.text === text && (lineHas === null || t.lineText.includes(lineHas)),
  );
  const hit = hits[nth];
  return hit ? hit.scopes[hit.scopes.length - 1] : null;
}

function expectScope(label, tokens, text, prefix, options) {
  const scope = scopeOf(tokens, text, options);
  check(
    `${label}: ${JSON.stringify(text)} is ${prefix}*`,
    scope !== null && scope.startsWith(prefix),
    `got ${scope}`,
  );
  return scope;
}

const ex = exampleTokens;
const scopes = {};
scopes.comment = expectScope("doc comment", ex, "/// A small VA program that exercises the editor features:", "comment.line.documentation");
scopes.namespaceDecl = expectScope("import alias declaration", ex, "fmt", "entity.name.namespace", { lineHas: "@import" });
scopes.intrinsic = expectScope("intrinsic", ex, "@import", "entity.name.other.preprocessor.macro.intrinsic");
scopes.modifier = expectScope("modifier", ex, "pub", "keyword.control.modifier", { lineHas: "struct Point" });
scopes.structDecl = expectScope("struct declaration", ex, "Point", "entity.name.type.struct", { lineHas: "struct Point" });
scopes.fieldDecl = expectScope("field declaration", ex, "x", "variable.other.property", { lineHas: "pub x" });
scopes.builtinType = expectScope("builtin type", ex, "i32", "support.type.builtin", { lineHas: "pub x" });
scopes.enumDecl = expectScope("enum declaration", ex, "Color", "entity.name.type.enum", { lineHas: "enum Color" });
scopes.variantDecl = expectScope("enum variant declaration", ex, "Red", "variable.other.enummember", { lineHas: "Red," });
scopes.attribute = expectScope("attribute name", ex, "inline", "entity.name.function.decorator");
scopes.fnDecl = expectScope("function declaration", ex, "add", "entity.name.function", { lineHas: "fn add" });
scopes.paramDecl = expectScope("parameter declaration", ex, "a", "variable.parameter", { lineHas: "fn add" });
scopes.control = expectScope("control keyword", ex, "return", "keyword.control", { lineHas: "return a + b" });
scopes.paramUse = expectScope("parameter use", ex, "a", "variable.other", { lineHas: "return a + b" });
scopes.declKeyword = expectScope("declaration keyword", ex, "fn", "keyword.declaration", { lineHas: "fn add" });
scopes.char = expectScope("char literal", ex, "'0'", "string.quoted.single");
scopes.typeUse = expectScope("type use", ex, "ParseError", "entity.name.type", { lineHas: "ParseError.BadDigit" });
scopes.enumMemberUse = expectScope("enum member use", ex, "BadDigit", "variable.other.enummember", { lineHas: "ParseError.BadDigit" });
scopes.string = expectScope("string literal", ex, "red", "string.quoted.double");
scopes.localDecl = expectScope("var declaration", ex, "total", "variable.other", { lineHas: "var total" });
scopes.localUse = expectScope("local use", ex, "total", "variable.other", { lineHas: "total +=" });
scopes.forVar = expectScope("for loop variable", ex, "value", "variable.other", { lineHas: "for value in" });
scopes.constDecl = expectScope("const declaration", ex, "origin", "variable.other.constant", { lineHas: "const origin" });
scopes.propertyUse = expectScope("property use", ex, "x", "variable.other.property", { lineHas: "origin.x" });
scopes.namespaceUse = expectScope("module alias use", ex, "fmt", "variable.other", { lineHas: "fmt.println" });
scopes.methodCall = expectScope("method call", ex, "println", "entity.name.function", { lineHas: "fmt.println" });
scopes.number = expectScope("number", ex, "40", "constant.numeric");
scopes.builtinFn = expectScope("builtin function", ex, "panic", "support.function.builtin");
scopes.operator = expectScope("operator", ex, "+=", "keyword.operator");
scopes.testKeyword = expectScope("test keyword", ex, "test", "keyword.control", { lineHas: 'test "addition' });

// Every intrinsic in the compiler's closed list, plus an unknown one:
/// all @names get the macro/intrinsic scope, apart from function calls.
const intrinsicNames = [
  "import", "size_of", "align_of", "offset_of", "type_info", "int_cast",
  "truncate", "bit_cast", "ptr_cast", "align_cast", "byte_swap", "clz",
  "ctz", "pop_count", "rotate_left", "rotate_right", "volatile_load",
  "volatile_store", "unaligned_load", "unaligned_store", "unchecked_index",
  "is_error", "name_of", "variant_of", "splat", "vec_load", "vec_store",
  "shuffle", "select", "reduce_add", "reduce_mul", "reduce_min",
  "reduce_max", "reduce_and", "reduce_or", "reduce_xor",
  "frobnicate",
];
const intrinsicTokens = tokenize(
  intrinsicNames.map((n) => `const v_${n} = @${n}(x)`).join("\n"),
);
for (const name of intrinsicNames) {
  expectScope(
    "intrinsic",
    intrinsicTokens,
    `@${name}`,
    "entity.name.other.preprocessor.macro.intrinsic",
  );
}

const sy = syntheticTokens;
scopes.allCapsDecl = expectScope("ALL_CAPS const declaration", sy, "MAX_SIZE", "variable.other.constant", { lineHas: "pub const" });
scopes.allCapsUse = expectScope("ALL_CAPS const use", sy, "MAX_SIZE", "variable.other.constant", { lineHas: "const limit" });
scopes.allCapsUnknown = expectScope("ALL_CAPS unknown use", sy, "OTHER_LIMIT", "variable.other.constant");
scopes.typeParamDecl = expectScope("type parameter declaration", sy, "T", "entity.name.type.parameter", { lineHas: "fn List" });
scopes.typeParamUse = expectScope("type parameter use", sy, "T", "entity.name.type", { lineHas: "[]T" });
scopes.self = expectScope("self parameter", sy, "self", "variable.language");
scopes.labelDecl = expectScope("label declaration", sy, "outer", "entity.name.label", { lineHas: ":outer for" });
scopes.labelUse = expectScope("label use", sy, "outer", "entity.name.label", { lineHas: "continue :outer" });
scopes.constantLanguage = expectScope("true literal", sy, "true", "constant.language");
scopes.unsafe = expectScope("unsafe modifier", sy, "unsafe", "keyword.control.modifier");

// Categories a theme must be able to tell apart must not share one scope.
const distinctPairs = [
  ["control", "declKeyword"],
  ["control", "modifier"],
  ["structDecl", "builtinType"],
  ["fnDecl", "localUse"],
  ["paramDecl", "propertyUse"],
  ["variantDecl", "typeUse"],
  ["constDecl", "localUse"],
  ["namespaceDecl", "typeUse"],
  ["number", "string"],
  ["comment", "string"],
  ["attribute", "intrinsic"],
  ["intrinsic", "fnDecl"],
  ["intrinsic", "control"],
  ["labelDecl", "localUse"],
];
for (const [a, b] of distinctPairs) {
  check(
    `distinct scopes: ${a} (${scopes[a]}) vs ${b} (${scopes[b]})`,
    scopes[a] !== null && scopes[b] !== null && scopes[a] !== scopes[b],
  );
}


// Enums and error enums: declaration, payload, discriminant, backing
// type, qualified and shorthand uses, patterns, and error unions.
const enumSource = [
  "enum Color { Red, Green = 5, Blue }",
  "enum Shape {",
  "    Circle(radius: f64),",
  "    Rect(w: f64, h: f64),",
  "    Unit",
  "}",
  "enum Backed : u8 { Low = 1, High = 9 }",
  "enum(error) ParseError { Empty, TooBig }",
  "fn pick(): Color { return .Green }",
  "fn make(): Shape { return .Circle(radius: 1.0) }",
  "fn parse(n: i32): i32 | ParseError { return ParseError.Empty }",
  "fn describe(s: Shape): i32 {",
  "    return switch s {",
  "        case Shape.Circle => |radius| { i32(radius) }",
  "        case Shape.Unit { 0 }",
  "        else { 1 }",
  "    }",
  "}",
].join("\n");
const enumTokens = tokenize(enumSource);
coverage("enum snippet", enumTokens);
scopes.enumName = expectScope("enum declaration name", enumTokens, "Color", "entity.name.type.enum", { lineHas: "enum Color" });
scopes.errorEnumName = expectScope("error enum declaration name", enumTokens, "ParseError", "entity.name.type.enum.error", { lineHas: "enum(error)" });
scopes.errorEnumKeyword = expectScope("error enum keyword", enumTokens, "enum", "keyword.declaration.enum", { lineHas: "enum(error)" });
scopes.errorQualifier = expectScope("error qualifier is a control modifier", enumTokens, "error", "keyword.control.modifier.error", { lineHas: "enum(error)" });
check("distinct scopes: enum keyword vs error qualifier vs error enum name",
  new Set([scopes.errorEnumKeyword, scopes.errorQualifier, scopes.errorEnumName]).size === 3,
  `${scopes.errorEnumKeyword} / ${scopes.errorQualifier} / ${scopes.errorEnumName}`);
expectScope("variant with discriminant", enumTokens, "Green", "variable.other.enummember", { lineHas: "Green = 5" });
expectScope("discriminant value", enumTokens, "5", "constant.numeric", { lineHas: "Green = 5" });
expectScope("payload variant declaration", enumTokens, "Circle", "variable.other.enummember", { lineHas: "Circle(radius" });
expectScope("payload field declaration", enumTokens, "radius", "variable.other.property", { lineHas: "Circle(radius" });
expectScope("backed enum variant", enumTokens, "Low", "variable.other.enummember", { lineHas: "enum Backed" });
expectScope("backing type", enumTokens, "u8", "entity.name.type", { lineHas: "enum Backed" });
expectScope("error variant declaration", enumTokens, "Empty", "variable.other.enummember", { lineHas: "enum(error)" });
expectScope("shorthand variant use", enumTokens, "Green", "variable.other.enummember", { lineHas: "return .Green" });
expectScope("shorthand payload constructor", enumTokens, "Circle", "variable.other.enummember", { lineHas: "return .Circle" });
expectScope("shorthand payload field", enumTokens, "radius", "variable.other.property", { lineHas: "return .Circle" });
expectScope("error union member type", enumTokens, "ParseError", "entity.name.type", { lineHas: "i32 | ParseError" });
expectScope("error member use", enumTokens, "Empty", "variable.other.enummember", { lineHas: "return ParseError.Empty" });
expectScope("pattern variant", enumTokens, "Circle", "variable.other.enummember", { lineHas: "case Shape.Circle" });
expectScope("pattern payload binding", enumTokens, "radius", "variable.other", { lineHas: "|radius|" });
check("distinct scopes: enumName vs errorEnumName",
  scopes.enumName !== null && scopes.errorEnumName !== null &&
    scopes.enumName !== scopes.errorEnumName,
  `${scopes.enumName} vs ${scopes.errorEnumName}`);


// Qualified declarations: qualifier, keyword, and name stay distinct.
const qualifiedSource = [
  "pub fn open(): void { return }",
  "comptime const LIMIT: usize = 16",
  'extern "c" fn puts(s: [*]u8): i32',
  "#[inline]",
  "pub struct Box { pub value: i32 }",
  "pub enum(error) IoError { Closed }",
].join("\n");
const qualifiedTokens = tokenize(qualifiedSource);
expectScope("pub qualifier", qualifiedTokens, "pub", "keyword.control.modifier", { lineHas: "pub fn" });
expectScope("fn keyword after pub", qualifiedTokens, "fn", "keyword.declaration.function", { lineHas: "pub fn" });
expectScope("function name after pub fn", qualifiedTokens, "open", "entity.name.function", { lineHas: "pub fn" });
expectScope("comptime qualifier", qualifiedTokens, "comptime", "keyword.control.modifier", { lineHas: "comptime const" });
expectScope("const keyword after comptime", qualifiedTokens, "const", "keyword.declaration", { lineHas: "comptime const" });
expectScope("extern qualifier", qualifiedTokens, "extern", "keyword.control.modifier", { lineHas: "extern" });
expectScope("attribute before struct", qualifiedTokens, "inline", "entity.name.function.decorator");
expectScope("pub error enum name", qualifiedTokens, "IoError", "entity.name.type.enum.error", { lineHas: "IoError" });
expectScope("pub error qualifier", qualifiedTokens, "error", "keyword.control.modifier.error", { lineHas: "IoError" });


// Theme color resolution. Distinct scopes are not distinct colors:
// Dark+ and Light+ resolve both `keyword` and `storage` to the same
// blue, which is how enum(error) shipped rendering one color while
// every scope assertion passed. Resolve the actual foreground each
// scope gets under the built-in themes and assert on colors.
//
// Fixtures are the relevant tokenColors rules from VS Code's
// theme-defaults extension (dark_vs.json + dark_plus.json for Dark+,
// light_vs.json + light_plus.json for Light+), in include order.
const themes = {
  "Dark+": [
    ["keyword", "#569cd6"],
    ["storage", "#569cd6"],
    ["storage.type", "#569cd6"],
    ["storage.modifier", "#569cd6"],
    ["keyword.control", "#c586c0"],
    ["entity.name.type", "#4ec9b0"],
    ["entity.name.function", "#dcdcaa"],
    ["support.type", "#4ec9b0"],
    ["variable", "#9cdcfe"],
    ["variable.other.property", "#9cdcfe"],
    ["variable.other.constant", "#4fc1ff"],
  ],
  "Light+": [
    ["keyword", "#0000ff"],
    ["storage", "#0000ff"],
    ["storage.type", "#0000ff"],
    ["storage.modifier", "#0000ff"],
    ["keyword.control", "#af00db"],
    ["entity.name.type", "#267f99"],
    ["entity.name.function", "#795e26"],
    ["support.type", "#267f99"],
    ["variable", "#001080"],
    ["variable.other.property", "#001080"],
    ["variable.other.constant", "#0070c1"],
  ],
};

// VS Code picks the most specific matching selector (longest scope
// prefix on a dot boundary); ties go to the later rule.
function resolveColor(theme, scope) {
  let best = null;
  for (const [selector, foreground] of themes[theme]) {
    if (scope === selector || scope.startsWith(selector + ".")) {
      if (best === null || selector.length >= best.selector.length) {
        best = { selector, foreground };
      }
    }
  }
  return best ? best.foreground : null;
}

function colorOf(theme, tokens, text, options) {
  const scope = scopeOf(tokens, text, options);
  return scope === null ? null : resolveColor(theme, scope);
}

function expectDistinctColors(label, entries) {
  for (const theme of Object.keys(themes)) {
    const colors = entries.map(([name, color]) => [name, color(theme)]);
    const distinct = new Set(colors.map(([, c]) => c));
    check(
      `${label}: distinct ${theme} colors (` +
        colors.map(([n, c]) => `${n}=${c}`).join(", ") + ")",
      colors.every(([, c]) => c !== null) && distinct.size === colors.length,
    );
  }
}

// The semantic layer overrides TextMate for the enum name: the server
// emits an `enum` token for IoError and package.json maps that type to
// a TextMate scope for themes without semantic colors. Resolve that
// mapped scope too, so the assertion covers both layers.
const pkg = JSON.parse(readFileSync(join(extRoot, "package.json"), "utf8"));
const semanticEnumScope =
  pkg.contributes.semanticTokenScopes[0].scopes.enum[0];

expectDistinctColors("enum(error) IoError", [
  ["enum", (t) => colorOf(t, qualifiedTokens, "enum", { lineHas: "IoError" })],
  ["error", (t) => colorOf(t, qualifiedTokens, "error", { lineHas: "IoError" })],
  ["IoError (grammar)", (t) => colorOf(t, qualifiedTokens, "IoError", { lineHas: "IoError" })],
]);
for (const theme of Object.keys(themes)) {
  const keyword = colorOf(theme, qualifiedTokens, "enum", { lineHas: "IoError" });
  const qualifier = colorOf(theme, qualifiedTokens, "error", { lineHas: "IoError" });
  const semanticName = resolveColor(theme, semanticEnumScope);
  check(
    `enum(error) IoError semantic name distinct in ${theme} ` +
      `(enum=${keyword}, error=${qualifier}, IoError=${semanticName})`,
    semanticName !== null && semanticName !== keyword && semanticName !== qualifier,
  );
}

// Same class: qualifier, declaration keyword, and name in every
// qualified declaration must resolve to three different colors.
expectDistinctColors("pub fn open", [
  ["pub", (t) => colorOf(t, qualifiedTokens, "pub", { lineHas: "pub fn" })],
  ["fn", (t) => colorOf(t, qualifiedTokens, "fn", { lineHas: "pub fn" })],
  ["open", (t) => colorOf(t, qualifiedTokens, "open", { lineHas: "pub fn" })],
]);
expectDistinctColors("comptime const LIMIT", [
  ["comptime", (t) => colorOf(t, qualifiedTokens, "comptime", { lineHas: "comptime const" })],
  ["const", (t) => colorOf(t, qualifiedTokens, "const", { lineHas: "comptime const" })],
  ["LIMIT", (t) => colorOf(t, qualifiedTokens, "LIMIT", { lineHas: "comptime const" })],
]);
expectDistinctColors("extern fn puts", [
  ["extern", (t) => colorOf(t, qualifiedTokens, "extern", { lineHas: "extern" })],
  ["fn", (t) => colorOf(t, qualifiedTokens, "fn", { lineHas: "extern" })],
  ["puts", (t) => colorOf(t, qualifiedTokens, "puts", { lineHas: "extern" })],
]);
expectDistinctColors("pub struct Box", [
  ["pub", (t) => colorOf(t, qualifiedTokens, "pub", { lineHas: "pub struct" })],
  ["struct", (t) => colorOf(t, qualifiedTokens, "struct", { lineHas: "pub struct" })],
  ["Box", (t) => colorOf(t, qualifiedTokens, "Box", { lineHas: "pub struct" })],
]);
expectDistinctColors("enum Color", [
  ["enum", (t) => colorOf(t, enumTokens, "enum", { lineHas: "enum Color" })],
  ["Color", (t) => colorOf(t, enumTokens, "Color", { lineHas: "enum Color" })],
]);
for (const theme of Object.keys(themes)) {
  const unsafe = colorOf(theme, sy, "unsafe");
  const decl = colorOf(theme, ex, "fn", { lineHas: "fn add" });
  check(
    `unsafe qualifier distinct from declaration keyword in ${theme} ` +
      `(unsafe=${unsafe}, fn=${decl})`,
    unsafe !== null && decl !== null && unsafe !== decl,
  );
}

check("example.va unscoped share under 2%", exampleBare < 2, `${exampleBare.toFixed(1)}%`);
check("collections/src/lib.va unscoped share under 2%", collectionsBare < 2, `${collectionsBare.toFixed(1)}%`);

if (failures > 0) {
  console.log(`grammar-check: ${failures} failure(s)`);
  process.exit(1);
}
console.log("grammar-check: all checks passed");
