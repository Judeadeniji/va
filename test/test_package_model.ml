open Va_driver

let%expect_test "identity dedupe aliases not identity" =
  let open Driver_package_model in
  let insts =
    dedupe_instances
      [ Path_source "/a/p"; Path_source "/a/p"; Path_source "/b/p" ]
  in
  List.iter
    (fun i -> Printf.printf "%d %s\n" i.iid (source_identity i.isource))
    insts;
  [%expect {|
    0 path:/a/p
    0 path:/a/p
    1 path:/b/p |}]

let%expect_test "lock edges distinct relative" =
  let open Driver_package_model in
  let e = { lalias = "first"; lsource = "../sa/./p" } in
  print_endline (lock_edge_text e);
  (match parse_lock_edge (lock_edge_text e) with
  | Some e -> Printf.printf "%s %s\n" e.lalias e.lsource
  | None -> print_endline "none");
  [%expect {|
    alias=first source=path:../sa/p
    first ../sa/p |}]

let%expect_test "manifest entry bin unknown x legacy" =
  let m, errs =
    Driver_package.parse_manifest_text
      "name = \"x\"\n\
       entry = \"lib.va\"\n\
       bin = \"main.va\"\n\
       entri = \"no.va\"\n\
       x-editor = \"y\"\n\
       [package]\n\
       entry = \"old.va\"\n\
       [dependencies]\n\
       x-foo = { path = \"../foo\" }\n"
  in
  Printf.printf "entry=%s bin=%s legacy=%s deps=%s errs=%d\n"
    (Option.value m.mentry ~default:"-")
    (Option.value m.mbin ~default:"-")
    (Option.value m.mlegacy_package_entry ~default:"-")
    (String.concat "," (List.map (fun d -> d.Driver_package.dname) m.mdeps))
    (List.length errs);
  List.iter print_endline m.mwarnings;
  [%expect
    {|
    entry=lib.va bin=main.va legacy=old.va deps=x-foo errs=0
    warning[W0202]: unknown key `entri` in va.toml; did you mean `entry`?. It is ignored; extension keys start with `x-`
    warning[W0202]: `entry` under [package] in va.toml is deprecated; entry belongs in the root table. Run `va check --fix va.toml` to move it. This becomes an error in VA 0.2.0 |}]

let%expect_test "fix manifest idempotent" =
  let fixed =
    Driver_package_model.fix_manifest_text
      "name = \"x\"\n[package]\nentry = \"lib.va\"\n[dependencies]\n"
  in
  print_string fixed;
  print_endline
    (string_of_bool (Driver_package_model.fix_manifest_text fixed = fixed));
  [%expect
    {|
    name = "x"
    entry = "lib.va"
    [package]
    [dependencies]
    true |}]

let%expect_test "canonical containment symlink lexical" =
  Printf.printf "%b %b %s\n"
    (Driver_package_model.within ~root:"/tmp/pkg" "/tmp/pkg/src/a.va")
    (Driver_package_model.within ~root:"/tmp/pkg" "/tmp/other/a.va")
    (Driver_package_model.normalize_relative "a/../b/./c");
  [%expect {| true false b/c |}]
