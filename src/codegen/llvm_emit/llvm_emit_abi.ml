open Va_hir
open Va_mir
module T = Llvm_emit_type

let align_up n a = if a <= 1 then n else (n + a - 1) / a * a

type arg_class = Direct of string list | Indirect | Sret

let ext_attr = function
  | Hir.Ty_bool -> " zeroext"
  | Hir.Ty_int (Hir.I8 | Hir.I16) -> " signext"
  | Hir.Ty_int (Hir.U8 | Hir.U16) -> " zeroext"
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char
  | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      ""

let scalar_ll ctx = function Hir.Ty_bool -> "i8" | ty -> T.llvm_ty ctx ty

(* Flatten aggregate member types with byte offsets. *)
let rec members ctx ty offset =
  match ty with
  | Hir.Ty_named path -> (
      match T.struct_fields ctx ty with
      | Some fields -> fields_members ctx fields offset
      | None -> (
          match T.decl_of ctx path with
          | Some (Mir.Decl_alias (_, inner)) -> members ctx inner offset
          | Some (Mir.Decl_struct _) | Some (Mir.Decl_enum _) | None ->
              [ (offset, ty) ]))
  | Hir.Ty_record fields ->
      fields_members ctx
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
        offset
  | Hir.Ty_tuple elems -> elems_members ctx elems offset
  | Hir.Ty_array (Some n, elem) ->
      let size, align = T.size_align ctx elem in
      let stride = align_up size align in
      List.concat_map
        (fun i -> members ctx elem (offset + (i * stride)))
        (List.init n Fun.id)
  | Hir.Ty_range elem -> elems_members ctx [ elem; elem ] offset
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array (None, _)
  | Hir.Ty_vec _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      [ (offset, ty) ]

and fields_members ctx fields offset =
  let _, acc =
    List.fold_left
      (fun (off, acc) (f : Hir.field) ->
        let size, align = T.size_align ctx f.Hir.fty in
        let off = align_up off align in
        (off + size, acc @ members ctx f.Hir.fty (offset + off)))
      (0, []) fields
  in
  acc

and elems_members ctx elems offset =
  let _, acc =
    List.fold_left
      (fun (off, acc) ty ->
        let size, align = T.size_align ctx ty in
        let off = align_up off align in
        (off + size, acc @ members ctx ty (offset + off)))
      (0, []) elems
  in
  acc

let is_aggregate ctx ty =
  match ty with
  | Hir.Ty_named _ -> T.struct_fields ctx ty <> None
  | Hir.Ty_record _ | Hir.Ty_tuple _ | Hir.Ty_array (Some _, _) | Hir.Ty_range _
    ->
      true
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array (None, _)
  | Hir.Ty_vec _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let is_sse = function Hir.Ty_float _ -> true | _ -> false

(* SysV eightbyte: SSE only if every member in the eightbyte is float;
   a lone double/float pair keeps its natural coercion type. *)
let sysv_eightbyte _ctx ms lo =
  let in_range = List.filter (fun (off, _) -> off >= lo && off < lo + 8) ms in
  if in_range <> [] && List.for_all (fun (_, t) -> is_sse t) in_range then
    match in_range with
    | [ (_, Hir.Ty_float 64) ] -> "double"
    | [ (_, Hir.Ty_float 32) ] -> "float"
    | [ _; _ ] -> "<2 x float>"
    | _ -> "double"
  else "i64"

let classify_sysv ctx ty =
  let size, _ = T.size_align ctx ty in
  if size > 16 then Indirect
  else
    let ms = members ctx ty 0 in
    if size <= 8 then Direct [ sysv_eightbyte ctx ms 0 ]
    else Direct [ sysv_eightbyte ctx ms 0; sysv_eightbyte ctx ms 8 ]

let hfa ctx ty =
  let ms = members ctx ty 0 in
  match ms with
  | [] -> None
  | (_, first) :: _ ->
      if
        is_sse first
        && List.length ms <= 4
        && List.for_all (fun (_, t) -> t = first) ms
      then
        Some
          (Printf.sprintf "[%d x %s]" (List.length ms)
             (if first = Hir.Ty_float 32 then "float" else "double"))
      else None

let classify_aapcs ctx ty =
  match hfa ctx ty with
  | Some ll -> Direct [ ll ]
  | None ->
      let size, _ = T.size_align ctx ty in
      if size > 16 then Indirect
      else if size <= 8 then Direct [ "i64" ]
      else Direct [ "[2 x i64]" ]

let classify_win64 ctx ty =
  let size, _ = T.size_align ctx ty in
  match size with
  | 1 -> Direct [ "i8" ]
  | 2 -> Direct [ "i16" ]
  | 3 | 4 -> Direct [ "i32" ]
  | 5 | 6 | 7 | 8 -> Direct [ "i64" ]
  | _ -> Indirect

let classify ctx ty =
  if not (is_aggregate ctx ty) then Direct [ scalar_ll ctx ty ]
  else
    match ctx.T.target.Va_base.Target.arch with
    | Va_base.Target.X86_64 -> (
        match ctx.T.target.Va_base.Target.os with
        | Va_base.Target.Windows -> classify_win64 ctx ty
        | Va_base.Target.Linux | Va_base.Target.Macos | Va_base.Target.Freebsd
        | Va_base.Target.Wasi | Va_base.Target.Freestanding ->
            classify_sysv ctx ty)
    | Va_base.Target.Aarch64 -> classify_aapcs ctx ty
    | Va_base.Target.Riscv64 | Va_base.Target.X86 | Va_base.Target.Arm
    | Va_base.Target.Wasm32 ->
        Direct [ T.llvm_ty ctx ty ]

let classify_arg ctx ty = classify ctx ty

let classify_ret ctx ty =
  match ty with
  | Hir.Ty_void | Hir.Ty_never -> Direct [ "void" ]
  | _ -> (
      match classify ctx ty with
      | Indirect -> Sret
      | Direct _ as d -> d
      | Sret -> Sret)

let byval_attr ctx ty =
  match ctx.T.target.Va_base.Target.arch with
  | Va_base.Target.X86_64 -> (
      match ctx.T.target.Va_base.Target.os with
      | Va_base.Target.Windows -> ""
      | Va_base.Target.Linux | Va_base.Target.Macos | Va_base.Target.Freebsd
      | Va_base.Target.Wasi | Va_base.Target.Freestanding ->
          Printf.sprintf " byval(%s)" (T.llvm_ty ctx ty))
  | Va_base.Target.Aarch64 | Va_base.Target.Riscv64 | Va_base.Target.X86
  | Va_base.Target.Arm | Va_base.Target.Wasm32 ->
      ""

let param_decl_texts ctx params =
  List.concat_map
    (fun ty ->
      match classify_arg ctx ty with
      | Direct lls ->
          List.map
            (fun ll -> ll ^ if is_aggregate ctx ty then "" else ext_attr ty)
            lls
      | Indirect -> [ "ptr" ^ byval_attr ctx ty ]
      | Sret -> [ "ptr" ])
    params

let ret_decl_text ctx ty =
  match classify_ret ctx ty with
  | Direct [ ll ] ->
      (if is_aggregate ctx ty || ext_attr ty = "" then ""
       else String.trim (ext_attr ty) ^ " ")
      ^ ll
  | Direct lls -> "{ " ^ String.concat ", " lls ^ " }"
  | Indirect | Sret -> "void"

let param_type_texts ctx params =
  List.concat_map
    (fun ty ->
      match classify_arg ctx ty with
      | Direct lls -> lls
      | Indirect | Sret -> [ "ptr" ])
    params

(* Internal VA calling convention: copy means copy at every size.
   Aggregates over 16 bytes travel as a pointer to a caller-owned
   copy marked noalias readonly, never as a pointer into the
   caller's variable, so the callee observes the call-time value
   even if the source is written during the call. Large results
   travel through a caller slot marked noalias sret. Vectors are
   the one exemption: up to 64 bytes they pass and return as
   first-class LLVM vector values (register values, legalized by
   the target), and only wider vectors take the caller-copy path.
   A packed struct also lowers to a [<{ ... }>] spelling, so the
   vector test excludes that prefix. The C boundary above is
   unchanged. *)
let is_large_internal ctx ty =
  let size, _ = T.size_align ctx ty in
  let ll = T.llvm_ty ctx ty in
  if String.length ll > 1 && ll.[0] = '<' && ll.[1] <> '{' then size > 64
  else size > 16 && String.length ll > 0 && (ll.[0] = '{' || ll.[0] = '[')

(* Two-word descriptors: a slice or [str] parameter travels internally
   as separate pointer and length pieces, not one first-class
   aggregate, so forwarding chains keep both words in registers
   without insert/extract shuffling at every hop. Memory layout is
   unchanged (pointer then length), results already return as the
   two-register [{ ptr, iN }] struct, and the C boundary above keeps
   its platform classification: pieces never leak into an extern
   signature. The descriptor is copied by value; backing storage is
   shared exactly as before. *)
let is_two_word = function
  | Hir.Ty_slice _ | Hir.Ty_str -> true
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_array _
  | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      false

let internal_param_tys ctx ty =
  if is_large_internal ctx ty then [ "ptr" ]
  else if is_two_word ty then [ "ptr"; Printf.sprintf "i%d" (T.ptr_bits ctx) ]
  else [ T.llvm_ty ctx ty ]

let internal_param_ty ctx ty =
  if is_large_internal ctx ty then "ptr" else T.llvm_ty ctx ty

let internal_ret_ty ctx ty =
  if is_large_internal ctx ty then "void" else T.llvm_ty ctx ty

let internal_params_text ctx params ret =
  let sret = if is_large_internal ctx ret then [ "ptr" ] else [] in
  String.concat ", " (sret @ List.concat_map (internal_param_tys ctx) params)
