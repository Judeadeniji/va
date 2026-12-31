(* Driver_toml is a port of tomli; these cases pin tomli's behavior:
   the same documents, values, error messages, and positions. *)

open Va_driver

let rec show_value = function
  | Driver_toml.String s -> Printf.sprintf "%S" s
  | Driver_toml.Integer i -> Int64.to_string i
  | Driver_toml.Float f -> Printf.sprintf "%g" f
  | Driver_toml.Bool b -> string_of_bool b
  | Driver_toml.Datetime d -> show_datetime d
  | Driver_toml.Array values ->
      "[" ^ String.concat ", " (List.map show_value values) ^ "]"
  | Driver_toml.Table table -> show_table table

and show_table table =
  "{"
  ^ String.concat ", "
      (List.map
         (fun (k, v) -> Printf.sprintf "%S: %s" k (show_value v))
         table.entries)
  ^ "}"

and show_datetime = function
  | Driver_toml.Offset_datetime (d, t, offset) ->
      Printf.sprintf "offset(%04d-%02d-%02d %02d:%02d:%02d.%06d %+d)" d.year
        d.month d.day t.hour t.minute t.second t.microsecond offset
  | Driver_toml.Local_datetime (d, t) ->
      Printf.sprintf "local(%04d-%02d-%02d %02d:%02d:%02d.%06d)" d.year d.month
        d.day t.hour t.minute t.second t.microsecond
  | Driver_toml.Local_date d ->
      Printf.sprintf "date(%04d-%02d-%02d)" d.year d.month d.day
  | Driver_toml.Local_time t ->
      Printf.sprintf "time(%02d:%02d:%02d.%06d)" t.hour t.minute t.second
        t.microsecond

let show text =
  match Driver_toml.loads text with
  | Ok table -> print_endline (show_table table)
  | Error e -> print_endline ("error: " ^ Driver_toml.format_error e)

let%expect_test "tomli valid basics" =
  show "name = \"x\"\nversion = '1.0'\ncount = 42\nratio = 3.14\nok = true\n";
  show "a.b.c = 1\na.b.d = 2\n";
  show
    "[package]\n\
     name = \"x\"\n\
     [dependencies]\n\
     foo = { path = \"../foo\", version = \"1\" }\n";
  show "[[bin]]\nname = \"a\"\n[[bin]]\nname = \"b\"\n";
  show "x = [1, 2, # comment\n 3,]\ny = { a = 1, b = [true, false] }\n";
  show "\"quoted key\" = 1\n'literal key' = 2\n\"\" = 3\n";
  show "[a]\nb = 1\n[a.c]\nd = 2\n";
  [%expect
    {|
    {"name": "x", "version": "1.0", "count": 42, "ratio": 3.14, "ok": true}
    {"a": {"b": {"c": 1, "d": 2}}}
    {"package": {"name": "x"}, "dependencies": {"foo": {"path": "../foo", "version": "1"}}}
    {"bin": [{"name": "a"}, {"name": "b"}]}
    {"x": [1, 2, 3], "y": {"a": 1, "b": [true, false]}}
    {"quoted key": 1, "literal key": 2, "": 3}
    {"a": {"b": 1, "c": {"d": 2}}} |}]

let%expect_test "tomli valid strings" =
  show "s = \"a\\nb\\e\\x41\\u00e9\"\nl = 'c:\\path'\n";
  show "m = \"\"\"\nline1\n  line2 \\\n   joined\"\"\"\nn = '''raw\\n'''\n";
  show "x = \"\"\"a\"\"\"\"\ny = '''b'''''\n";
  show "s = \"tab\\there\" # trailing \"quoted\" comment\n";
  [%expect
    {|
    {"s": "a\nb\027A\195\169", "l": "c:\\path"}
    {"m": "line1\n  line2 joined", "n": "raw\\n"}
    {"x": "a\"", "y": "b''"}
    {"s": "tab\there"} |}]

let%expect_test "tomli valid numbers and datetimes" =
  show
    "a = 0xdead_BEEF\nb = 0o755\nc = 0b1010\nd = 1_000_000\ne = -17\nf = +99\n";
  show "a = 1e6\nb = -2.5e-3\nc = inf\nd = -inf\ne = nan\n";
  show
    "a = 1979-05-27T07:32:00Z\n\
     b = 1979-05-27 07:32:00.999999-07:30\n\
     c = 1979-05-27\n\
     d = 07:32\n\
     e = 00:32:00.123456789\n";
  [%expect
    {|
    {"a": 3735928559, "b": 493, "c": 10, "d": 1000000, "e": -17, "f": 99}
    {"a": 1e+06, "b": -0.0025, "c": inf, "d": -inf, "e": nan}
    {"a": offset(1979-05-27 07:32:00.000000 +0), "b": offset(1979-05-27 07:32:00.999999 -450), "c": date(1979-05-27), "d": time(07:32:00.000000), "e": time(00:32:00.123456)} |}]

let%expect_test "tomli invalid documents" =
  List.iter show
    [
      "a = 1\na = 2\n";
      "[a]\n[a]\n";
      "a = [1 2]\n";
      "a = {b = 1 b = 2}\n";
      "a = \"unterminated\n";
      "a = 01\n";
      "a = 1__2\n";
      "a = tru\n";
      "bare\n";
      "a.b = 1\na = 2\n";
      "a = {b = 1}\na.c = 2\n";
      "x = 1979-02-30\n";
      "x = 25:00:00\n";
      "a = \"\\q\"\n";
      "[[a]]\nb = 1\n[a]\n";
      "a = [1,\n";
      "key = \"value\" garbage\n";
      "= 1\n";
      "a = 9223372036854775808\n";
    ];
  [%expect
    {|
    error: Cannot overwrite a value (at line 2, column 6)
    error: Cannot declare ('a',) twice (at line 2, column 3)
    error: Unclosed array (at line 1, column 8)
    error: Unclosed inline table (at line 1, column 12)
    error: Illegal character '\n' (at line 1, column 18)
    error: Expected newline or end of document after a statement (at line 1, column 6)
    error: Expected newline or end of document after a statement (at line 1, column 6)
    error: Invalid value (at line 1, column 5)
    error: Expected '=' after a key in a key/value pair (at line 1, column 5)
    error: Cannot overwrite a value (at line 2, column 6)
    error: Cannot mutate immutable namespace ('a',) (at line 2, column 8)
    error: Invalid date or datetime (at line 1, column 5)
    error: Expected newline or end of document after a statement (at line 1, column 7)
    error: Unescaped '\' in a string (at line 1, column 8)
    error: Cannot declare ('a',) twice (at line 3, column 3)
    error: Invalid value (at end of document)
    error: Expected newline or end of document after a statement (at line 1, column 15)
    error: Invalid statement (at line 1, column 1)
    error: Invalid value (at line 1, column 5) |}]

let%expect_test "manifest schema over toml" =
  let show_manifest text =
    let m, errs = Driver_package.parse_manifest_text text in
    Printf.printf "name=%s entry=%s deps=%s aliases=%s libs=%s errs=%d\n"
      (Option.value m.mname ~default:"-")
      (Option.value m.mentry ~default:"-")
      (String.concat ","
         (List.map
            (fun d ->
              d.Driver_package.dname ^ ":" ^ Option.value d.dpath ~default:"-")
            m.mdeps))
      (String.concat "," (List.map fst m.maliases))
      (String.concat "," m.mnative_libs)
      (List.length errs);
    List.iter print_endline errs;
    List.iter print_endline m.mwarnings
  in
  show_manifest
    "name = 'app'\n\
     entry = \"lib.va\"\n\
     [dependencies]\n\
     greeter = { path = \"../greeter\" }\n\
     \"my-lib\" = \"^1.2\"\n\
     [alias]\n\
     utils = \"src/shared/utils\"\n\
     [link]\n\
     libs = [\n\
    \  \"m\", # comment\n\
    \  \"dl\",\n\
     ]\n";
  show_manifest "name = \"x\"\nname = \"y\"\n";
  show_manifest "entry = \"../outside.va\"\n";
  show_manifest "name = \"\"\n";
  show_manifest "[dependencies]\nmem = { path = \"../mem\" }\n";
  show_manifest "libs = [\"m\"] # \"evil\"\n[link]\nlibs = [\"m\"]\n";
  show_manifest "[native]\nlibs = [\"m\"]\n";
  show_manifest "[dev-dependencies]\ny = { path = \"../dep\" }\n";
  show_manifest "name = 42\n";
  [%expect
    {|
    name=app entry=lib.va deps=greeter:../greeter,my-lib:- aliases=utils libs=m,dl errs=0
    name=- entry=- deps= aliases= libs= errs=1
    error[E0202]: invalid va.toml: Cannot overwrite a value (at line 2, column 11)
    name=- entry=- deps= aliases= libs= errs=1
    error[E0202]: `entry` in va.toml must be a quoted relative path inside the package, for example entry = "lib.va"
    name=- entry=- deps= aliases= libs= errs=1
    error[E0202]: `name` in va.toml must not be empty
    name=- entry=- deps=mem:../mem aliases= libs= errs=1
    error[E0202]: dependency `mem` in va.toml names a standard library package. Standard library packages need no declaration: remove this entry and import it directly with @import("mem"). Dependencies are for third-party and local packages; to depend on a different package, give it an alias that is not a standard library name
    name=- entry=- deps= aliases= libs=m errs=0
    warning[W0202]: unknown key `libs` in va.toml. It is ignored; extension keys start with `x-`
    name=- entry=- deps= aliases= libs=m errs=1
    error[E0202]: [native] in va.toml is the old name for the linking section. Rename the section to [link]
    name=- entry=- deps= aliases= libs= errs=1
    error[E0202]: unsupported section [dev-dependencies] in va.toml, so nothing in it would take effect. Supported sections are [package], [dependencies], [alias], [link], [lint], [targets], and target-specific dependencies like [target.'cfg(os = "linux")'.dependencies]
    name=- entry=- deps= aliases= libs= errs=1
    error[E0202]: `name` in va.toml must be a quoted string, not a value of type integer |}]

let%expect_test "manifest target dependencies dotted and cfg" =
  let m, errs =
    Driver_package.parse_manifest_text
      "name = \"app\"\n\
       [target.'cfg(os = \"linux\")'.dependencies]\n\
       lin = { path = \"../lin\" }\n\
       [target.'cfg(os = \"windows\")'.dependencies]\n\
       win = { path = \"../win\" }\n"
  in
  Printf.printf "deps=%s all=%s errs=%d\n"
    (String.concat "," (List.map (fun d -> d.Driver_package.dname) m.mdeps))
    (String.concat "," (List.map (fun d -> d.Driver_package.dname) m.mall_deps))
    (List.length errs);
  List.iter print_endline errs;
  [%expect {| deps=lin all=lin,win errs=0 |}]

(* Schema and resolver cannot drift: every schema entry is probed
   against the resolver, and unknown names are rejected. *)
let%expect_test "manifest schema matches resolver" =
  let open Driver_manifest_schema in
  let probe label text =
    let _m, errs = Driver_package.parse_manifest_text text in
    let unknown =
      List.filter
        (fun e ->
          let rec contains i =
            i + 7 <= String.length e
            && (String.sub e i 7 = "unknown" || contains (i + 1))
          in
          contains 0)
        errs
    in
    Printf.printf "%s unknown=%d errs=%d\n" label (List.length unknown)
      (List.length errs)
  in
  List.iter (fun k -> probe ("root." ^ k.kname) (k.kexample ^ "\n")) root_keys;
  List.iter
    (fun s ->
      if s.sdynamic = None then
        List.iter
          (fun k ->
            probe
              (s.sname ^ "." ^ k.kname)
              ("[" ^ s.sname ^ "]\n" ^ k.kexample ^ "\n"))
          s.skeys)
    sections;
  List.iter
    (fun k ->
      probe ("dependency." ^ k.kname)
        ("[dependencies]\nfoo = { " ^ k.kexample ^ " }\n"))
    dependency_keys;
  (* Every section and key carries a hover example, and each section
     example is a valid manifest fragment as written. *)
  let missing_examples =
    List.length
      (List.filter (fun k -> k.kexample = "") (root_keys @ dependency_keys))
    + List.fold_left
        (fun acc s ->
          acc
          + (if s.sexample = "" then 1 else 0)
          + List.length (List.filter (fun k -> k.kexample = "") s.skeys))
        0 sections
  in
  Printf.printf "missing_examples=%d\n" missing_examples;
  List.iter (fun s -> probe ("example." ^ s.sname) (s.sexample ^ "\n")) sections;
  probe "alias.dynamic" "[alias]\nutils = \"src/utils\"\n";
  probe "root.bogus" "bogus = \"x\"\n";
  probe "targets.bogus" "[targets]\nbogus = \"x\"\n";
  probe "link.bogus" "[link]\nbogus = [\"m\"]\n";
  [%expect
    {|
    root.name unknown=0 errs=0
    root.version unknown=0 errs=0
    root.edition unknown=0 errs=0
    root.entry unknown=0 errs=0
    root.bin unknown=0 errs=0
    package.name unknown=0 errs=0
    package.version unknown=0 errs=0
    package.edition unknown=0 errs=0
    package.entry unknown=0 errs=0
    link.libs unknown=0 errs=0
    native.libs unknown=0 errs=1
    files.include unknown=0 errs=0
    files.exclude unknown=0 errs=0
    lint.lint unknown=0 errs=0
    lint.unused unknown=0 errs=0
    lint.deprecated unknown=0 errs=0
    lint.legacy_method unknown=0 errs=0
    lint.dead_store unknown=0 errs=0
    lint.constant_condition unknown=0 errs=0
    lint.shadow unknown=0 errs=0
    lint.identical_branches unknown=0 errs=0
    lint.unreachable_arm unknown=0 errs=0
    lint.self_assignment unknown=0 errs=0
    lint.loop_progress unknown=0 errs=0
    lint.defer_in_loop unknown=0 errs=0
    lint.redundant_cast unknown=0 errs=0
    lint.self_comparison unknown=0 errs=0
    lint.duplicate_condition unknown=0 errs=0
    lint.identity_operation unknown=0 errs=0
    lint.discarded_result unknown=0 errs=0
    lint.float_equality unknown=0 errs=0
    lint.empty_block unknown=0 errs=0
    lint.needless_return unknown=0 errs=0
    lint.redundant_else unknown=0 errs=0
    lint.collapsible_if unknown=0 errs=0
    lint.needless_var unknown=0 errs=0
    lint.redundant_annotation unknown=0 errs=0
    lint.redundant_pub unknown=0 errs=0
    lint.unnecessary_unsafe unknown=0 errs=0
    lint.inline_import unknown=0 errs=0
    lint.naming unknown=0 errs=0
    lint.unused_allow unknown=0 errs=0
    lint.unreachable unknown=0 errs=0
    targets.default unknown=0 errs=0
    targets.supported unknown=0 errs=0
    targets.check unknown=0 errs=0
    dependency.path unknown=0 errs=0
    dependency.version unknown=0 errs=0
    dependency.git unknown=0 errs=0
    dependency.rev unknown=0 errs=1
    dependency.tag unknown=0 errs=1
    dependency.branch unknown=0 errs=1
    dependency.url unknown=0 errs=0
    dependency.sha256 unknown=0 errs=1
    missing_examples=0
    example.package unknown=0 errs=0
    example.dependencies unknown=0 errs=0
    example.alias unknown=0 errs=0
    example.link unknown=0 errs=0
    example.native unknown=0 errs=0
    example.files unknown=0 errs=0
    example.lint unknown=0 errs=0
    example.targets unknown=0 errs=0
    example.target unknown=0 errs=0
    alias.dynamic unknown=0 errs=0
    root.bogus unknown=0 errs=0
    targets.bogus unknown=1 errs=1
    link.bogus unknown=1 errs=1
    |}]

let%expect_test "manifest lint section" =
  let show text =
    let m, errs = Driver_package.parse_manifest_text text in
    Printf.printf "lint=%s errs=%d\n"
      (String.concat ","
         (List.map
            (fun (name, level) ->
              name ^ "=" ^ Va_base.Lint_family.level_to_string level)
            m.mlint))
      (List.length errs);
    List.iter print_endline errs
  in
  show
    "[lint]\n\
     naming = \"warn\"\n\
     unused = \"deny\"\n\
     lint = \"allow\"\n\
     shadow = \"forbid\"\n";
  show "[lint]\nnaming = \"loud\"\n";
  show "[lint]\nbogus_family = \"warn\"\n";
  show "lint = { naming = \"deny\" }\n";
  [%expect
    {|
    lint=naming=warn,unused=deny,lint=allow,shadow=forbid errs=0
    lint= errs=1
    error[E0202]: [lint] `naming` in va.toml must be "allow", "warn", "deny", or "forbid", for example naming = "warn"
    lint= errs=1
    error[E0202]: unknown lint family `bogus_family` in [lint] in va.toml. Known families: lint, unused, deprecated, legacy_method, dead_store, constant_condition, shadow, identical_branches, unreachable_arm, self_assignment, loop_progress, defer_in_loop, redundant_cast, self_comparison, duplicate_condition, identity_operation, discarded_result, float_equality, empty_block, needless_return, redundant_else, collapsible_if, needless_var, redundant_annotation, redundant_pub, unnecessary_unsafe, inline_import, naming, unused_allow, unreachable
    lint=naming=deny errs=0
    |}]
