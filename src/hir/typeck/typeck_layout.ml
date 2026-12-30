open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

(** Type layout for compile-time [@size_of]/[@align_of]/[@offset_of]. Mirrors
    the codegen layout rules so a comptime size always matches the runtime size
    of the same type. *)

let align_up n a = if a <= 1 then n else (n + a - 1) / a * a

let rec size_align ctx seen ty =
  let ptr = ctx.target.Va_base.Target.ptr_bits / 8 in
  let struct_size tys =
    let size, align =
      List.fold_left
        (fun (off, al) t ->
          match size_align ctx seen t with
          | Some (s, a) -> (align_up off a + s, max al a)
          | None -> (off, al))
        (0, 1) tys
    in
    (align_up size align, align)
  in
  let all_known tys =
    List.for_all (fun t -> size_align ctx seen t <> None) tys
  in
  match ty with
  | Hir.Ty_void | Hir.Ty_never -> Some (0, 1)
  | Hir.Ty_bool -> Some (1, 1)
  | Hir.Ty_int w ->
      let bytes =
        match w with
        | Hir.I8 | Hir.U8 -> 1
        | Hir.I16 | Hir.U16 -> 2
        | Hir.I32 | Hir.U32 -> 4
        | Hir.I64 | Hir.U64 -> 8
        | Hir.Isize | Hir.Usize -> ptr
      in
      Some (bytes, bytes)
  | Hir.Ty_float bits -> Some (bits / 8, bits / 8)
  | Hir.Ty_char | Hir.Ty_error -> Some (4, 4)
  | Hir.Ty_str | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_join_handle _ ->
      Some (2 * ptr, ptr)
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_null ->
      Some (ptr, ptr)
  | Hir.Ty_optional
      (Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _) ->
      Some (ptr, ptr)
  | Hir.Ty_optional inner -> (
      match size_align ctx seen inner with
      | Some (s, a) ->
          let a = max a 1 in
          Some (align_up (align_up 1 a + s) a, a)
      | None -> None)
  | Hir.Ty_error_union (payload, _) -> (
      match size_align ctx seen payload with
      | Some (s, a) ->
          let a = max a 4 in
          Some (align_up (align_up 4 a + s) a, a)
      | None -> None)
  | Hir.Ty_array (Some n, elem) -> (
      match size_align ctx seen elem with
      | Some (s, a) -> Some (n * align_up s a, a)
      | None -> None)
  | Hir.Ty_array (None, _) -> Some (2 * ptr, ptr)
  | Hir.Ty_vec (Hir.Ty_bool, n) -> Some ((n + 7) / 8, 1)
  | Hir.Ty_vec (lane, n) -> (
      match size_align ctx seen lane with
      | Some (s, _) ->
          let size = n * s in
          Some (size, min size 64)
      | None -> None)
  | Hir.Ty_tuple elems ->
      if all_known elems then Some (struct_size elems) else None
  | Hir.Ty_range t ->
      if all_known [ t ] then Some (struct_size [ t; t ]) else None
  | Hir.Ty_record fields ->
      let tys = List.map (fun (_, t, _) -> t) fields in
      if all_known tys then Some (struct_size tys) else None
  | Hir.Ty_union members
    when List.for_all (function Hir.Ty_literal _ -> true | _ -> false) members
    -> (
      match members with
      | Hir.Ty_literal text :: _ when String.length text > 0 && text.[0] = '"'
        ->
          Some (2 * ptr, ptr)
      | Hir.Ty_literal ("true" | "false") :: _ -> Some (1, 1)
      | _ -> Some (4, 4))
  | Hir.Ty_union members ->
      if all_known members then
        let s =
          List.fold_left
            (fun acc t -> max acc (fst (Option.get (size_align ctx seen t))))
            0 members
        in
        let a =
          List.fold_left
            (fun acc t -> max acc (snd (Option.get (size_align ctx seen t))))
            4 members
        in
        Some (align_up (align_up 4 a + s) a, a)
      else None
  | Hir.Ty_named path -> named_size_align ctx seen path
  | Hir.Ty_literal text -> (
      match T.literal_base_ty text with
      | Some base -> size_align ctx seen base
      | None -> Some (4, 4))
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid -> None

and named_size_align ctx seen path =
  if List.mem path seen then None
  else
    let seen = path :: seen in
    match T.struct_fields ctx path with
    | Some fields ->
        let tys = List.map (fun (f : Hir.field) -> f.Hir.fty) fields in
        if List.exists (fun t -> size_align ctx seen t = None) tys then None
        else
          let layout =
            let key =
              match path with
              | [ name ] -> name
              | [ module_id; name ] -> imported_key module_id name
              | _ -> String.concat "." path
            in
            match List.assoc_opt key ctx.struct_layouts with
            | Some _ as found -> found
            | None -> (
                match path with
                | [ _; name ] -> List.assoc_opt name ctx.struct_layouts
                | _ -> None)
          in
          let packed, explicit_align =
            match layout with
            | Some l -> (l.Hir.lpacked, l.Hir.lalign)
            | None -> (false, None)
          in
          if packed then
            let size =
              List.fold_left
                (fun acc t -> acc + fst (Option.get (size_align ctx seen t)))
                0 tys
            in
            Some (size, Option.value explicit_align ~default:1)
          else
            let size, align =
              List.fold_left
                (fun (off, al) t ->
                  let s, a = Option.get (size_align ctx seen t) in
                  (align_up off a + s, max al a))
                (0, 1) tys
            in
            let align =
              match explicit_align with Some a -> max align a | None -> align
            in
            Some (align_up size align, align)
    | None -> (
        match T.enum_variants ctx path with
        | Some (_, variants) ->
            let payload_tys v =
              List.map (fun (f : Hir.field) -> f.Hir.fty) v.Hir.vpayload
            in
            if
              List.exists
                (fun v ->
                  List.exists
                    (fun t -> size_align ctx seen t = None)
                    (payload_tys v))
                variants
            then None
            else
              let struct_size tys =
                let size, align =
                  List.fold_left
                    (fun (off, al) t ->
                      let s, a = Option.get (size_align ctx seen t) in
                      (align_up off a + s, max al a))
                    (0, 1) tys
                in
                (align_up size align, align)
              in
              let payload =
                List.fold_left
                  (fun acc v -> max acc (fst (struct_size (payload_tys v))))
                  0 variants
              in
              let align =
                List.fold_left
                  (fun acc v -> max acc (snd (struct_size (payload_tys v))))
                  4 variants
              in
              Some (align_up (align_up 4 align + payload) align, align)
        | None -> (
            (* Alias to a concrete type, or a stdlib opaque type. *)
            let name =
              match List.rev path with last :: _ -> last | [] -> ""
            in
            match
              imported_lookup_exact
                (List.map (fun (n, t, _) -> (n, t)) ctx.imported_aliases)
                (match path with [ module_id; _ ] -> module_id | _ -> "")
                name
            with
            | Some target -> size_align ctx seen target
            | None -> (
                match path with
                | [ "builtin"; _ ] -> Some (4, 4)
                | [ "mem"; "Allocator" ] ->
                    let ptr = ctx.target.Va_base.Target.ptr_bits / 8 in
                    Some (9 * ptr, ptr)
                | [ "io"; "Reader" ] ->
                    let ptr = ctx.target.Va_base.Target.ptr_bits / 8 in
                    Some (3 * ptr, ptr)
                | [ "io"; "Writer" ] ->
                    let ptr = ctx.target.Va_base.Target.ptr_bits / 8 in
                    Some (5 * ptr, ptr)
                | [
                 "backdrop"; ("Backdrop" | "CancelSource" | "OwnedBackdrop");
                ] ->
                    let ptr = ctx.target.Va_base.Target.ptr_bits / 8 in
                    Some (2 * ptr, ptr)
                | _ -> None)))

let size_align_of_ty ctx ty = size_align ctx [] ty

let field_offset ctx ty field =
  let fields =
    match ty with
    | Hir.Ty_named path -> T.struct_fields ctx path
    | Hir.Ty_record fields ->
        Some
          (List.map
             (fun (fname, fty, foptional) ->
               {
                 Hir.fname;
                 fvis = Hir.Pub;
                 fty;
                 foptional;
                 fspan = Va_base.Span.dummy;
               })
             fields)
    | _ -> None
  in
  match fields with
  | None -> None
  | Some fields ->
      let packed =
        match ty with
        | Hir.Ty_named path -> (
            let key =
              match path with
              | [ name ] -> name
              | [ module_id; name ] -> imported_key module_id name
              | _ -> String.concat "." path
            in
            match List.assoc_opt key ctx.struct_layouts with
            | Some l -> l.Hir.lpacked
            | None -> false)
        | _ -> false
      in
      let rec go off = function
        | [] -> None
        | (f : Hir.field) :: rest -> (
            match size_align ctx [] f.Hir.fty with
            | None -> None
            | Some (size, align) ->
                let field_off = if packed then off else align_up off align in
                if f.Hir.fname = field then Some field_off
                else go (field_off + size) rest)
      in
      go 0 fields

(* Layout callbacks for the comptime evaluator. Resolution runs with a
   scratch diagnostic sink: the intrinsic itself was already checked, so
   unknown-type errors must not be reported twice. *)
let layout_of_ast_ty ctx (ty : Ast.ty) =
  let scratch = { ctx with diags = ref [] } in
  size_align_of_ty scratch (T.resolve_ty scratch ty)

let offset_of_ast_ty ctx (ty : Ast.ty) field =
  let scratch = { ctx with diags = ref [] } in
  field_offset scratch (T.resolve_ty scratch ty) field

(* Vector shape for the comptime evaluator: lane type name and lane
   count of a written type, through aliases. *)
let vec_shape_of_ast_ty ctx (ty : Ast.ty) =
  let scratch = { ctx with diags = ref [] } in
  match T.resolve_ty scratch ty with
  | Hir.Ty_vec (lane, n) ->
      let lane_name =
        match lane with
        | Hir.Ty_bool -> Some "bool"
        | Hir.Ty_float 32 -> Some "f32"
        | Hir.Ty_float _ -> Some "f64"
        | Hir.Ty_int w ->
            Some
              (match w with
              | Hir.I8 -> "i8"
              | Hir.I16 -> "i16"
              | Hir.I32 -> "i32"
              | Hir.I64 -> "i64"
              | Hir.Isize -> "isize"
              | Hir.U8 -> "u8"
              | Hir.U16 -> "u16"
              | Hir.U32 -> "u32"
              | Hir.U64 -> "u64"
              | Hir.Usize -> "usize")
        | _ -> None
      in
      Some (lane_name, n)
  | _ -> None
