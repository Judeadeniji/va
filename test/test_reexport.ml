(* Single-item re-export: the exported member is an alias to the
   original declaration, never a second declaration. *)

let target = Va_base.Target.default

let lower_ok ?(name = "main") ?(imports = []) source =
  match Va_hir.lower_module_with_imports ~target ~name ~imports source with
  | Ok hir -> hir
  | Error diags ->
      failwith (String.concat "; " (List.map Va_base.Diagnostic.show diags))

let inner =
  lower_ok ~name:"inner.va"
    {|pub struct Point { pub x: i32 }
pub fn answer(): i32 { return 42 }
pub comptime const REC = { x: 42 }
pub enum(error) Bad { Nope }
pub type Meters = f64
pub fn max(T: type, a: T, b: T): T { return a }
pub fn List(T: type): type { return struct { pub len: usize } }
pub(package) fn secret(): i32 { return 1 }
|}

let entry =
  lower_ok ~name:"entry.va"
    ~imports:[ ("./inner", "inner.va", true, inner) ]
    {|const inner = @import("./inner")
pub const Point = inner.Point
pub const Pt = inner.Point
pub const answer = inner.answer
pub const REC = inner.REC
pub const Bad = inner.Bad
pub const Meters = inner.Meters
pub const max = inner.max
pub const List = inner.List
|}

let kind_of name =
  match
    List.find_opt
      (fun (m : Va_hir.Hir.member) -> m.mem_name = name)
      entry.Va_hir.Hir.mexports
  with
  | Some { Va_hir.Hir.mem_kind = Va_hir.Hir.Member_reexport r; _ } ->
      "reexport " ^ r.target_module ^ "." ^ r.target_name
  | Some _ -> "other"
  | None -> "missing"

let%expect_test "re-export members alias the original declaration" =
  List.iter
    (fun name -> Printf.printf "%s: %s\n" name (kind_of name))
    [ "Point"; "Pt"; "answer"; "REC"; "Bad"; "Meters"; "max"; "List" ];
  let bindings =
    List.filter_map
      (fun (item : Va_hir.Hir.item) ->
        match item.idesc with
        | Va_hir.Hir.Item_binding { bpattern; _ } -> (
            match bpattern.pdesc with
            | Va_hir.Hir.Pat_name name -> Some name
            | _ -> None)
        | _ -> None)
      entry.mitems
  in
  Printf.printf "bindings: %s\n" (String.concat "," bindings);
  [%expect
    {|
    Point: reexport inner.va.Point
    Pt: reexport inner.va.Point
    answer: reexport inner.va.answer
    REC: reexport inner.va.REC
    Bad: reexport inner.va.Bad
    Meters: reexport inner.va.Meters
    max: reexport inner.va.max
    List: reexport inner.va.List
    bindings: inner
    |}]

let%expect_test "consumer sees one nominal type through re-export" =
  let consumer =
    lower_ok ~name:"main.va"
      ~imports:
        [
          ("./entry", "entry.va", false, entry);
          ("./inner", "inner.va", false, inner);
        ]
      {|const e = @import("./entry")
const inner = @import("./inner")
fn fail(): i32 | e.Bad { return e.Bad.Nope }
fn main(): i32 {
    const p: e.Pt = inner.Point { x: 42 }
    const m: e.Meters = 1.5
    const xs: e.List(i32) = { len: 1 }
    if m > 1.0 { return p.x + e.answer() + e.max(i32, 1, 2) + i32(xs.len) + e.REC.x }
    return 0
}
|}
  in
  Printf.printf "items: %d\n" (List.length consumer.mitems);
  [%expect {| items: 6 |}]

let%expect_test "re-export cannot widen pub(package) to pub" =
  (match
     Va_hir.lower_module_with_imports ~target ~name:"entry.va"
       ~imports:[ ("./inner", "inner.va", true, inner) ]
       {|const inner = @import("./inner")
pub const secret = inner.secret
|}
   with
  | Ok _ -> print_endline "ok"
  | Error diags ->
      List.iter
        (fun d ->
          Printf.printf "%s: %s\n" d.Va_base.Diagnostic.code
            d.Va_base.Diagnostic.message)
        diags);
  [%expect
    {| E0202: `secret` re-exports `secret`, which is not `pub` in its defining module, so                           re-exporting it as `pub` would widen its                           visibility. Mark `secret` as `pub` where it is defined, or keep this                           re-export private |}]
