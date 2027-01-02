open Va_hir

type ty = Hir.ty

type provenance =
  | Prov_unknown
  | Prov_frame of string * int
  | Prov_backdrop_stack of int
  | Prov_static

type value = {
  vid : int;
  vname : string;
  vty : ty;
  vspan : Va_base.Span.t;
  vprov : provenance;
}

type slot = {
  sid : int;
  sname : string;
  sty : ty;
  sspan : Va_base.Span.t;
  sdepth : int;
}

type trap_kind =
  | Trap_overflow
  | Trap_div_by_zero
  | Trap_shift
  | Trap_bounds
  | Trap_null_unwrap
  | Trap_unreachable
  | Trap_panic

type call_kind = Call_direct | Call_indirect | Call_method | Call_extern

type aggregate_kind =
  | Agg_tuple
  | Agg_array
  | Agg_record of string list option * string list
  | Agg_variant of string list

(* A defer or errdefer registration or cleanup boundary for a
   binding captured by reference (a pointer-receiver finisher or
   an allocator owner), where no snapshot store marks the
   obligation as scheduled. Flow checking only; no code. *)
type defer_mark = Defer_register | Errdefer_register | Defer_cleanup

type instr_desc =
  | Const of Hir.literal_kind * string
  | Null
  | Zero of ty
  | Alloca of slot
  | Load of slot
  | Store of slot * value
  | Load_ptr of value
  | Store_ptr of value * value
  | Addr_of of slot
  | Field_addr of value * string
  | Index_addr of value * value
  | Binary of Va_syntax.Ast.binop * value * value * bool
  | Unary of Va_syntax.Ast.unop * value
  | Call of value * value list * call_kind
  | Intrinsic of string * ty option * string option * value list
  | Convert of value * ty
  | Aggregate of aggregate_kind * value list
  | Extract of value * string
  | Make_optional of value option
  | Make_error_union of value * bool
  | Is_error of value
  | Unwrap_error of value
  | Unwrap_optional of value
  | Is_null of value
  | Make_slice of value * value * value
  | Slice_len of value
  | Bounds_check of value * value
  | Utf8_boundary_check of value * value * value
  | Make_range of value * value * bool
  | Closure of string * value list
  | Asm of string * (value * string) list * string list
  | Global_ref of string list
  | Fn_ref of string list
  | Fn_value of string list
  | Discriminant of value * string list
  | Defer_mark of slot * defer_mark

type instr = {
  iresult : value option;
  idesc : instr_desc;
  ispan : Va_base.Span.t;
  iunwind : int option;
}

type terminator = { tdesc : terminator_desc; tspan : Va_base.Span.t }

and terminator_desc =
  | Jump of int * value list
  | Branch of value * int * value list * int * value list * bool
    (* The bool marks a compile-time-pruned conditional branch:
         reachability analysis treats both sides as possible, because
         other instantiations and targets take the other side. *)
  | Switch of value * (string * int) list * int
  | Return of value option
  | Trap of trap_kind
  | Resume_panic

type block = {
  bid : int;
  bname : string;
  bparams : value list;
  binstrs : instr list;
  bterm : terminator;
}

type fn = {
  fname : string;
  fparams : value list;
  fret : ty;
  fslots : slot list;
  fblocks : block list;
  fspan : Va_base.Span.t;
  ftest : bool;
  fextern : string option;
  fhas_body : bool;
  fvariadic : bool;
  finline : string option;
  fcold : bool;
  fscope : bool;
  fcomptime : int list;
}

type type_decl =
  | Decl_struct of string * Hir.field list * Hir.layout * bool
  | Decl_enum of string * ty option * bool * Hir.variant list
  | Decl_alias of string * ty

type global = { gname : string; gty : ty; gspan : Va_base.Span.t }

type module_ = {
  mname : string;
  mfns : fn list;
  mglobals : global list;
  mdecls : type_decl list;
  mlink_libs : string list;
  mmust_consume : Hir.must_consume_decl list;
  msynchronized : string list list;
}

(* Sync handle types (decision 0088): must-consume, copy is a move,
   [share()] is the only second handle. Generic handles arrive as
   mangled instantiation names ([Mutex$<hash>$i64]); concrete ones as
   [sync.Once] and friends. *)
let stdlib_packages =
  [
    "mem";
    "collections";
    "string";
    "fmt";
    "io";
    "fs";
    "math";
    "os";
    "process";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
  ]

(* Canonical nominal identity: [package; name] for a stdlib type,
   whichever implementation module defines it. *)
let normalize_stdlib_path = function
  | [ module_id; name ] -> (
      match String.split_on_char '/' module_id with
      | pkg :: _ :: _ when List.mem pkg stdlib_packages -> [ pkg; name ]
      | _ -> [ module_id; name ])
  | path -> path

let sync_handle_bases =
  [
    "Mutex";
    "RwLock";
    "Frozen";
    "Sender";
    "Receiver";
    "BytesSender";
    "BytesReceiver";
    "Once";
    "OnceValue";
    "Semaphore";
    "WaitGroup";
    "Condvar";
  ]

let is_sync_handle_ty = function
  | Hir.Ty_named path -> (
      match List.rev path with
      | last :: _ ->
          let base =
            match String.index_opt last '$' with
            | Some i -> String.sub last 0 i
            | None -> last
          in
          List.mem base sync_handle_bases
          && (List.mem "sync" (normalize_stdlib_path path)
             || String.contains last '$')
      | [] -> false)
  | _ -> false

(* Canonical defining-module identity for a standard library package:
   the entry module carries the package name itself ([fs]), an
   implementation module carries its package-relative path
   ([fs/src/handle.va]), a template body reference prefixes that
   identity with a NUL byte, and a generic instantiation segment
   spells it [.fs.<hash>]. User modules carry a realpath identity, so
   none of these forms can be produced by a user type that merely
   shares a name or a directory spelling with the package. *)
let identity_in_package package identity =
  let identity =
    if String.length identity > 0 && identity.[0] = '\x00' then
      String.sub identity 1 (String.length identity - 1)
    else identity
  in
  identity = package
  || String.starts_with ~prefix:(package ^ "/") identity
  || String.starts_with ~prefix:("." ^ package ^ ".") identity

(* A named type defined by [package] under [name], however it was
   reached: direct import, re-export, or alias all resolve to the
   defining module identity in the head segment. *)
let is_package_ty package name = function
  | Hir.Ty_named [ identity; type_name ] ->
      type_name = name && identity_in_package package identity
  | _ -> false

(* Allocator owners: the mem.heap and testing types that own allocator
   state. They are move-only and must-consume: transfer moves the
   obligation to finish with [deinit], and the erased
   [mem.Allocator] view, not a copy of the owner, is how other code
   allocates through one. *)
let is_allocator_owner_ty ty =
  is_package_ty "mem" "Gpa" ty
  || is_package_ty "mem" "Fixed" ty
  || is_package_ty "mem" "Arena" ty
  || is_package_ty "mem" "DebugAllocator" ty
  || is_package_ty "testing" "FailingAllocator" ty

let rec is_must_consume_ty ty =
  if is_sync_handle_ty ty then true
  else
    match ty with
    | Hir.Ty_join_handle _ -> true
    | Hir.Ty_named _ as t
      when is_package_ty "backdrop" "CancelSource" t
           || is_package_ty "backdrop" "OwnedBackdrop" t
           || is_allocator_owner_ty t
           || is_package_ty "fs" "File" t
           || is_package_ty "fs" "FileReader" t
           || is_package_ty "fs" "FileWriter" t
           || is_package_ty "process" "Child" t ->
        true
    | Hir.Ty_optional t | Hir.Ty_array (_, t) | Hir.Ty_vec (t, _) ->
        is_must_consume_ty t
    | Hir.Ty_tuple ts | Hir.Ty_union ts -> List.exists is_must_consume_ty ts
    | Hir.Ty_range t -> is_must_consume_ty t
    | Hir.Ty_record fields ->
        List.exists (fun (_, t, _) -> is_must_consume_ty t) fields
    | Hir.Ty_error_union (t, _) -> is_must_consume_ty t
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_pointer _
    | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
    | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
    | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
        false

(* Named types expand through module decls, cycle-guarded, so a struct
   or enum containing a handle/slice is seen by must-consume and spawn
   checks (D-CTL-9, D-CON-6). *)
(* Declaration identity: qualified by canonical defining path, joined
   with a separator that cannot appear in an identifier, so same-name
   types from different files never share a declaration. *)
let decl_key path = String.concat "\x00" path

let decl_fields_gen ~reexport decls path =
  let fields_of = function
    | Decl_struct (_, fields, _, _) ->
        List.map (fun (f : Hir.field) -> f.Hir.fty) fields
    | Decl_enum (_, _, _, variants) ->
        List.concat_map
          (fun (v : Hir.variant) ->
            List.map (fun (f : Hir.field) -> f.Hir.fty) v.Hir.vpayload)
          variants
    | Decl_alias (_, ty) -> [ ty ]
  in
  let decl_name = function
    | Decl_struct (n, _, _, _) | Decl_enum (n, _, _, _) | Decl_alias (n, _) -> n
  in
  let name = decl_key path in
  match List.find_opt (fun d -> decl_name d = name) decls with
  | Some decl -> Some (fields_of decl)
  | None when not reexport -> None
  | None -> (
      (* A type reached through a package entry re-export carries the
         package-qualified path ([fs; File]) while its declaration is
         keyed by the defining module ([fs/src/handle.va; File]).
         Both name the same declaration. *)
      match path with
      | [ pkg; type_name ] -> (
          let matches =
            List.filter
              (fun d ->
                match String.split_on_char '\x00' (decl_name d) with
                | [ prefix; decl_type ] ->
                    decl_type = type_name
                    && (prefix = pkg
                       || String.starts_with ~prefix:(pkg ^ "/") prefix)
                | _ -> false)
              decls
          in
          match matches with [ only ] -> Some (fields_of only) | _ -> None)
      | _ -> None)

let decl_fields decls path = decl_fields_gen ~reexport:false decls path

(* Fields through a package entry re-export path ([process;
   WaitOutcome] for a declaration keyed by its defining module).
   Obligation containment needs this or a conditional hand-back
   payload obtained through the package entry is invisible. *)
let decl_fields_reexport decls path = decl_fields_gen ~reexport:true decls path

let rec ty_contains decls seen pred ty =
  if pred ty then true
  else
    match ty with
    | Hir.Ty_named path -> (
        if List.mem path seen then false
        else
          match decl_fields decls path with
          | Some tys -> List.exists (ty_contains decls (path :: seen) pred) tys
          | None -> false)
    | Hir.Ty_optional t
    | Hir.Ty_array (_, t)
    | Hir.Ty_vec (t, _)
    | Hir.Ty_range t
    | Hir.Ty_error_union (t, _) ->
        ty_contains decls seen pred t
    | Hir.Ty_tuple ts | Hir.Ty_union ts ->
        List.exists (ty_contains decls seen pred) ts
    | Hir.Ty_record fields ->
        List.exists (fun (_, t, _) -> ty_contains decls seen pred t) fields
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
    | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_error
    | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
    | Hir.Ty_type | Hir.Ty_invalid ->
        false

let is_must_consume_ty_in decls ty = ty_contains decls [] is_must_consume_ty ty

(* Resource handles whose obligation is finishing the operating
   system object exactly once: an open file and a spawned child.
   These are the handles that may not cross threads or be retained
   in storage the checker cannot track, until failure cleanup and
   container ownership are designed. *)
let is_resource_handle_ty ty =
  is_package_ty "fs" "File" ty
  || is_package_ty "fs" "FileReader" ty
  || is_package_ty "fs" "FileWriter" ty
  || is_package_ty "process" "Child" ty

let contains_resource_handle_ty_in decls ty =
  ty_contains decls [] is_resource_handle_ty ty

let contains_allocator_owner_ty_in decls ty =
  ty_contains decls [] is_allocator_owner_ty ty

(* A must-consume handle that is not an allocator owner. A zero
   value of a type that only contains allocator owners carries no
   obligation, because a zero owner is not an owner; a zero value
   that also contains another handle keeps that handle's
   obligation. *)
let contains_non_owner_must_consume_ty_in decls ty =
  ty_contains decls []
    (function
      | Hir.Ty_join_handle _ -> true
      | Hir.Ty_named _ as ty ->
          is_must_consume_ty ty && not (is_allocator_owner_ty ty)
      | _ -> false)
    ty

(* An optional or error-union node wrapping a resource handle.
   Transient fallible returns are fine; retaining one in a binding,
   field, payload, or parameter is not, because extraction is the
   only step that creates a tracked obligation. *)
let is_retained_handle_form decls = function
  | Hir.Ty_optional inner | Hir.Ty_error_union (inner, _) ->
      contains_resource_handle_ty_in decls inner
  | _ -> false

let contains_retained_handle_form_in decls ty =
  ty_contains decls [] (is_retained_handle_form decls) ty

(* Types whose values can carry frame provenance: views, pointers,
   strings, function values, and aggregates containing them. A
   scalar loaded from a slice carries no provenance. *)
let has_fn_ty_in decls ty =
  ty_contains decls [] (function Hir.Ty_fn _ -> true | _ -> false) ty

let has_ref_ty_in decls ty =
  ty_contains decls []
    (function
      | Hir.Ty_slice _ | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
      | Hir.Ty_sentinel_pointer _ | Hir.Ty_fn _ | Hir.Ty_join_handle _ ->
          true
      | _ -> false)
    ty

(* #[synchronized] membership carried in declaration metadata,
   validated in the defining stdlib module. *)
let is_synchronized_ty_in decls synchronized = function
  | Hir.Ty_named path ->
      List.mem path synchronized
      ||
      let name = decl_key path in
      List.exists
        (function
          | Decl_struct (n, _, _, synchronized) -> n = name && synchronized
          | Decl_enum _ | Decl_alias _ -> false)
        decls
  | _ -> false

(* A value that may move to another thread by copy: scalars,
   synchronized handles, and aggregates made only of those. Slices,
   pointers, string views, function values, join handles, and the
   frame-bound backdrop view are not move-crossable. *)
let rec is_move_crossable_ty_in decls synchronized seen ty =
  match ty with
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null ->
      true
  | Hir.Ty_named path -> (
      if is_synchronized_ty_in decls synchronized ty then true
      else if List.mem path seen then false
      else
        match decl_fields_gen ~reexport:true decls path with
        | Some tys ->
            List.for_all
              (is_move_crossable_ty_in decls synchronized (path :: seen))
              tys
        | None -> false)
  | Hir.Ty_optional t
  | Hir.Ty_array (_, t)
  | Hir.Ty_vec (t, _)
  | Hir.Ty_range t
  | Hir.Ty_error_union (t, _) ->
      is_move_crossable_ty_in decls synchronized seen t
  | Hir.Ty_tuple ts | Hir.Ty_union ts ->
      List.for_all (is_move_crossable_ty_in decls synchronized seen) ts
  | Hir.Ty_record fields ->
      List.for_all
        (fun (_, t, _) -> is_move_crossable_ty_in decls synchronized seen t)
        fields
  | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
  | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_fn _
  | Hir.Ty_join_handle _ | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let is_move_crossable_ty_in decls synchronized ty =
  is_move_crossable_ty_in decls synchronized [] ty

let has_mut_ref_ty_in decls synchronized ty =
  let rec go seen ty =
    if is_synchronized_ty_in decls synchronized ty then false
    else
      match ty with
      | Hir.Ty_slice _ | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
      | Hir.Ty_sentinel_pointer _ ->
          true
      | Hir.Ty_named path -> (
          if List.mem path seen then false
          else
            match decl_fields decls path with
            | Some tys -> List.exists (go (path :: seen)) tys
            | None -> false)
      | Hir.Ty_optional t
      | Hir.Ty_array (_, t)
      | Hir.Ty_vec (t, _)
      | Hir.Ty_range t
      | Hir.Ty_error_union (t, _) ->
          go seen t
      | Hir.Ty_tuple ts | Hir.Ty_union ts -> List.exists (go seen) ts
      | Hir.Ty_record fields -> List.exists (fun (_, t, _) -> go seen t) fields
      | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
      | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error
      | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
      | Hir.Ty_type | Hir.Ty_invalid ->
          false
  in
  go [] ty

let is_backdrop_ty = function
  | Hir.Ty_named _ as t when is_package_ty "backdrop" "Backdrop" t -> true
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _
  | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _
  | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      false

(* Capture types of a spawned function value, when every value that
   can reach [callee] in [fn] is a closure literal or named function
   with the same capture layout. Traces through conversions, slot
   loads (every store to the slot), and block parameters (every
   predecessor argument). [None] means the captures are not visible
   here: a parameter, a field, a call result, or closures with
   different capture layouts merged into one value. Spawn failure
   cleanup is generated from this layout, so an invisible layout
   cannot be spawned. *)
let closure_capture_tys (fn : fn) (callee : value) : ty list option =
  let instr_of vid =
    List.find_map
      (fun block ->
        List.find_map
          (fun instr ->
            match instr.iresult with
            | Some result when result.vid = vid -> Some instr.idesc
            | Some _ | None -> None)
          block.binstrs)
      fn.fblocks
  in
  let param_of vid =
    List.find_map
      (fun block ->
        let rec go idx = function
          | [] -> None
          | (p : value) :: rest ->
              if p.vid = vid then Some (block.bid, idx) else go (idx + 1) rest
        in
        go 0 block.bparams)
      fn.fblocks
  in
  let stores sid =
    List.concat_map
      (fun block ->
        List.filter_map
          (fun instr ->
            match instr.idesc with
            | Store (slot, v) when slot.sid = sid -> Some v
            | _ -> None)
          block.binstrs)
      fn.fblocks
  in
  let pred_args bid idx =
    List.concat_map
      (fun block ->
        match block.bterm.tdesc with
        | Jump (target, args) ->
            if target = bid then
              match List.nth_opt args idx with Some v -> [ v ] | None -> []
            else []
        | Branch (_, then_target, then_args, else_target, else_args, _) ->
            (if then_target = bid then
               match List.nth_opt then_args idx with
               | Some v -> [ v ]
               | None -> []
             else [])
            @
            if else_target = bid then
              match List.nth_opt else_args idx with
              | Some v -> [ v ]
              | None -> []
            else []
        | Switch _ | Return _ | Trap _ | Resume_panic -> [])
      fn.fblocks
  in
  let rec trace seen (v : value) : ty list list option =
    if List.mem v.vid seen then Some []
    else
      let seen = v.vid :: seen in
      match instr_of v.vid with
      | Some (Closure (_, captures)) ->
          Some [ List.map (fun (c : value) -> c.vty) captures ]
      | Some (Fn_ref _ | Fn_value _) -> Some [ [] ]
      | Some (Convert (inner, _)) -> trace seen inner
      | Some (Load slot) -> trace_all seen (stores slot.sid)
      | Some _ -> None
      | None -> (
          match param_of v.vid with
          | Some (bid, idx) -> trace_all seen (pred_args bid idx)
          | None -> None)
  and trace_all seen = function
    | [] -> None
    | vs ->
        List.fold_left
          (fun acc v ->
            match (acc, trace seen v) with
            | Some layouts, Some more -> Some (layouts @ more)
            | Some _, None | None, Some _ | None, None -> None)
          (Some []) vs
  in
  match trace [] callee with
  | Some (first :: rest) when List.for_all (fun tys -> tys = first) rest ->
      Some first
  | Some _ | None -> None

let trap_kind_to_string = function
  | Trap_overflow -> "overflow"
  | Trap_div_by_zero -> "div_by_zero"
  | Trap_shift -> "shift"
  | Trap_bounds -> "bounds"
  | Trap_null_unwrap -> "null_unwrap"
  | Trap_unreachable -> "unreachable"
  | Trap_panic -> "panic"

let provenance_to_string = function
  | Prov_unknown -> "unknown"
  | Prov_frame (name, depth) ->
      "frame(" ^ name ^ "@" ^ string_of_int depth ^ ")"
  | Prov_backdrop_stack depth -> "backdrop_stack@" ^ string_of_int depth
  | Prov_static -> "static"

let successors = function
  | Jump (b, _) -> [ b ]
  | Branch (_, t, _, e, _, _) -> [ t; e ]
  | Switch (_, cases, default) -> List.map snd cases @ [ default ]
  | Return _ | Trap _ | Resume_panic -> []
