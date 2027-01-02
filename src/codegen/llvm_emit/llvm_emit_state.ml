open Va_hir
open Va_mir
module T = Llvm_emit_type
module Abi = Llvm_emit_abi

type env = {
  ctx : T.ctx;
  strings : (string * string) list;
  local_fns : (string * Mir.fn) list;
  can_panic : string list;
  frame_push : string list;
  flag_set_blocks : (string * int) list;
  flag_set_fns : string list;
  source : (string * string) option;
  pending_defs : Buffer.t;
  mutable tramp_counter : int;
  debug : bool;
  sanitize_access : bool;
  sanitize_thread : bool;
  mutable dbg_next : int;
  mutable dbg_metas : (int * string) list;
  mutable prof_metas : (int * string) list;
  mutable panic_weights : int option;
}

type state = {
  env : env;
  fn : Mir.fn;
  buf : Buffer.t;
  mutable temp : int;
  mutable label : int;
  mutable aliases : (int * string) list;
  mutable origins : (int * string) list;
  mutable direct : (int * string) list;
  mutable cur_label : string;
  mutable cur_bid : int;
  mutable panic_edges : (int * string) list;
  mutable cur_span : Va_base.Span.t;
  mutable dbg_scope : int option;
  mutable entry_allocas : string list;
  mutable elide_origins : (int * string) list;
  escaped_slots : int list;
}

(* Slots whose address is taken somewhere in the function. A load from
   any other slot may be passed to a callee by pointing at the slot
   itself instead of a fresh copy (copy elision): the slot address has
   never leaked, so no other argument, global, closure, or thread can
   alias or write it during the call, and argument evaluation (which
   has already happened) cannot write it either, since VA has no
   assignment expressions and a later argument's calls cannot reach a
   slot whose address was never taken. The snapshot the parameter
   reads is therefore the call-time value, exactly as with a copy.
   Writing through a forged or retained pointer to the slot is an
   unsafe contract violation, as it is for the [readonly] copy. *)
let escaped_slots_of (fn : Mir.fn) =
  List.concat_map
    (fun (block : Mir.block) ->
      List.filter_map
        (fun (instr : Mir.instr) ->
          match instr.Mir.idesc with
          | Mir.Addr_of slot -> Some slot.Mir.sid
          | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
          | Mir.Store _ | Mir.Load_ptr _ | Mir.Store_ptr _ | Mir.Field_addr _
          | Mir.Index_addr _ | Mir.Binary _ | Mir.Unary _ | Mir.Call _
          | Mir.Intrinsic _ | Mir.Convert _ | Mir.Aggregate _ | Mir.Extract _
          | Mir.Make_optional _ | Mir.Make_error_union _ | Mir.Is_error _
          | Mir.Unwrap_error _ | Mir.Unwrap_optional _ | Mir.Is_null _
          | Mir.Make_slice _ | Mir.Slice_len _ | Mir.Bounds_check _
          | Mir.Utf8_boundary_check _ | Mir.Make_range _ | Mir.Closure _
          | Mir.Asm _ | Mir.Global_ref _ | Mir.Fn_ref _ | Mir.Fn_value _
          | Mir.Discriminant _ | Mir.Defer_mark _ ->
              None)
        block.Mir.binstrs)
    fn.Mir.fblocks

let create env fn =
  {
    env;
    fn;
    buf = Buffer.create 4096;
    temp = 0;
    label = 0;
    aliases = [];
    origins = [];
    direct = [];
    cur_label = "entry";
    cur_bid = 0;
    panic_edges = [];
    cur_span = Va_base.Span.dummy;
    dbg_scope = None;
    entry_allocas = [];
    elide_origins = [];
    escaped_slots = escaped_slots_of fn;
  }

let dbg_meta env text =
  let id = env.dbg_next in
  env.dbg_next <- id + 1;
  env.dbg_metas <- (id, text) :: env.dbg_metas;
  id

let panic_weights env =
  match env.panic_weights with
  | Some id -> id
  | None ->
      let id = env.dbg_next in
      env.dbg_next <- id + 1;
      env.prof_metas <-
        (id, "!{!\"branch_weights\", i32 1, i32 1000}") :: env.prof_metas;
      env.panic_weights <- Some id;
      id

let line_col_of env span =
  match env.source with
  | None -> (1, 1)
  | Some (_, text) ->
      let off = min span.Va_base.Span.start_off (String.length text) in
      let line = ref 1 and col = ref 1 in
      for i = 0 to off - 1 do
        if text.[i] = '\n' then (
          incr line;
          col := 1)
        else incr col
      done;
      (!line, !col)

let line st s =
  let s =
    match (st.env.debug, st.dbg_scope) with
    | true, Some scope
      when String.starts_with ~prefix:"  " s
           && (not (String.ends_with ~suffix:"[" s))
           && not (String.ends_with ~suffix:"]" s) ->
        let line_no, col = line_col_of st.env st.cur_span in
        let id =
          dbg_meta st.env
            (Printf.sprintf "!DILocation(line: %d, column: %d, scope: !%d)"
               line_no col scope)
        in
        Printf.sprintf "%s, !dbg !%d" s id
    | _ -> s
  in
  Buffer.add_string st.buf s;
  Buffer.add_char st.buf '\n'

let fresh st =
  st.temp <- st.temp + 1;
  "%t" ^ string_of_int st.temp

let fresh_label st base =
  st.label <- st.label + 1;
  base ^ "." ^ string_of_int st.label

let operand st (v : Mir.value) =
  match List.assoc_opt v.Mir.vid st.aliases with
  | Some name -> name
  | None -> "%v" ^ string_of_int v.Mir.vid

let ty st t = T.llvm_ty st.env.ctx t
let zero st t = T.zero st.env.ctx t

(* Storing a large zero aggregate as one [store ... zeroinitializer]
   makes llc expand it element by element and crash (SIGBUS) at
   64 KiB and above. Zeroing through the memset intrinsic is the same
   semantics with a bounded instruction stream. *)
let emit_store st t operand ptr =
  let size, _ = T.size_align st.env.ctx t in
  if operand = "zeroinitializer" && size > 4096 then
    line st
      (Printf.sprintf
         "  call void @llvm.memset.p0.i%d(ptr %s, i8 0, i%d %d, i1 false)"
         (T.ptr_bits st.env.ctx) ptr (T.ptr_bits st.env.ctx) size)
  else line st (Printf.sprintf "  store %s %s, ptr %s" (ty st t) operand ptr)

let string_global st s =
  match List.assoc_opt s st.env.strings with
  | Some name -> ("@" ^ name, String.length s)
  | None -> ("null", 0)

let fn_name_args st =
  let name, len = string_global st st.fn.Mir.fname in
  Printf.sprintf "ptr %s, i%d %d" name (T.ptr_bits st.env.ctx) len

let location_string st =
  match st.env.source with
  | None -> None
  | Some (file, text) ->
      let off = min st.cur_span.Va_base.Span.start_off (String.length text) in
      let line = ref 1 and col = ref 1 in
      for i = 0 to off - 1 do
        if text.[i] = '\n' then (
          incr line;
          col := 1)
        else incr col
      done;
      Some (Printf.sprintf "%s:%d:%d" file !line !col)

let emit_panic_loc st =
  match location_string st with
  | Some loc ->
      let name, len = string_global st loc in
      if len > 0 then
        line st
          (Printf.sprintf "  call void @__va_set_panic_loc(ptr %s, i%d %d)" name
             (T.ptr_bits st.env.ctx) len)
  | None -> ()

let panic_set st msg =
  emit_panic_loc st;
  let name, len = string_global st msg in
  line st
    (Printf.sprintf "  call void @__va_panic_set(ptr %s, i%d %d, %s)" name
       (T.ptr_bits st.env.ctx) len (fn_name_args st))

let propagate st =
  let ret_zero () =
    match st.fn.Mir.fret with
    | Hir.Ty_void | Hir.Ty_never -> line st "  ret void"
    | ret when Abi.is_large_internal st.env.ctx ret ->
        line st
          (Printf.sprintf "  store %s %s, ptr %%sret" (ty st ret) (zero st ret));
        line st "  ret void"
    | ret -> line st (Printf.sprintf "  ret %s %s" (ty st ret) (zero st ret))
  in
  if st.fn.Mir.fname = "main" then (
    line st "  call void @__va_panic_print_exit()";
    line st "  call void @llvm.trap()";
    ret_zero ())
  else ret_zero ()

let branch_on_with st cond unwind emit_panic =
  let panic_label = fresh_label st "panic" in
  let cont_label = fresh_label st "cont" in
  line st
    (Printf.sprintf "  br i1 %s, label %%%s, label %%%s, !prof !%d" cond
       panic_label cont_label (panic_weights st.env));
  line st (panic_label ^ ":");
  emit_panic ();
  (match unwind with
  | Some bid ->
      st.panic_edges <- (bid, panic_label) :: st.panic_edges;
      line st (Printf.sprintf "  br label %%bb%d" bid)
  | None -> propagate st);
  line st (cont_label ^ ":");
  st.cur_label <- cont_label

let branch_on st cond unwind msg =
  branch_on_with st cond unwind (fun () -> panic_set st msg)

let panic_branch st unwind msg =
  let cond = fresh st in
  line st (Printf.sprintf "  %s = icmp ne i32 1, 0" cond);
  branch_on st cond unwind msg

(* [was_clear] is the before-call flag state where it may already be
   set (defer/unwind code and its callees); elsewhere the flag is
   clear on entry by invariant and [None] skips the before-call load,
   so one load after the call decides. *)
let flag_may_be_set st =
  List.mem st.fn.Mir.fname st.env.flag_set_fns
  || List.mem (st.fn.Mir.fname, st.cur_bid) st.env.flag_set_blocks

let call_panic_check st was_clear unwind =
  let flag = fresh st in
  line st (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag);
  let set_now = fresh st in
  line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" set_now flag);
  let both =
    match was_clear with
    | None -> set_now
    | Some was_clear ->
        let both = fresh st in
        line st (Printf.sprintf "  %s = and i1 %s, %s" both was_clear set_now);
        both
  in
  let panic_label = fresh_label st "unwind" in
  let cont_label = fresh_label st "cont" in
  line st
    (Printf.sprintf "  br i1 %s, label %%%s, label %%%s, !prof !%d" both
       panic_label cont_label (panic_weights st.env));
  line st (panic_label ^ ":");
  (match unwind with
  | Some bid ->
      st.panic_edges <- (bid, panic_label) :: st.panic_edges;
      line st (Printf.sprintf "  br label %%bb%d" bid)
  | None -> propagate st);
  line st (cont_label ^ ":");
  st.cur_label <- cont_label

(* Named-function values use the closure { fn, env } convention: the
   pointer is a generated thunk taking a hidden env first argument and
   forwarding to the plain named function. Direct calls keep Fn_ref. *)
let fn_params (v : Mir.value) =
  match v.Mir.vty with
  | Va_hir.Hir.Ty_fn fn -> List.map (fun (_, t, _) -> t) fn.Va_hir.Hir.params
  | _ -> []

let is_magic_fn path (v : Mir.value) =
  let joined = String.concat "." path in
  if
    List.mem joined
      [ "thread.spawn"; "thread.scope"; "backdrop.root"; "os.errno" ]
  then true
  else
    match path with
    | [ name ] -> (
        (* Bare builtin method names are magic only for their builtin
           receiver; a user method named check/close/join on another
           type is an ordinary function. Builtin method types list
           only explicit parameters, so an empty list also matches. *)
        let first = match fn_params v with t :: _ -> Some t | [] -> None in
        let backdrop = Va_hir.Hir.Ty_named [ "backdrop"; "Backdrop" ] in
        let cancel_source =
          Va_hir.Hir.Ty_named [ "backdrop"; "CancelSource" ]
        in
        let owned_backdrop =
          Va_hir.Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ]
        in
        match name with
        | "join" | "detach" -> (
            match first with
            | None -> true
            | Some (Va_hir.Hir.Ty_join_handle _) -> true
            | Some _ -> false)
        | "child" | "is_done" | "check" | "with_deadline" | "with_timeout" ->
            first = None || first = Some backdrop
        | "cancel" -> first = None || first = Some cancel_source
        | "close" ->
            first = None || first = Some cancel_source
            || first = Some owned_backdrop
        | "clone" | "backdrop" -> first = None || first = Some owned_backdrop
        | _ -> false)
    | _ -> false

let fn_target_symbol env path =
  (* Template bodies carry a trusted defining-module marker segment
     such as [_collections]; the merged function is [collections.*]. *)
  let path =
    match path with
    | head :: (_ :: _ as rest)
      when String.length head > 1 && (head.[0] = '_' || head.[0] = '\x00') ->
        String.sub head 1 (String.length head - 1) :: rest
    | _ -> path
  in
  let joined = String.concat "." path in
  match List.rev path with
  | last :: _
    when String.starts_with ~prefix:"__va_host_" last
         || String.starts_with ~prefix:"__va_backdrop_" last
         || String.starts_with ~prefix:"__va_atomic_" last
         || String.starts_with ~prefix:"__va_futex_" last
         || last = "__va_now_ns"
         || last = "__va_captured_errno_value" ->
      last
  | _ -> (
      match path with
      | [ name ]
        when match List.assoc_opt name env.local_fns with
             | Some fn -> fn.Mir.fextern <> None
             | None -> false ->
          name
      | [ name ] when List.mem_assoc name env.local_fns ->
          T.fn_symbol_ctx env.ctx name
      | [ name ] -> "va.method." ^ T.sanitize name
      | _ -> (
          match List.assoc_opt joined env.local_fns with
          | Some _ -> T.fn_symbol_ctx env.ctx joined
          | None ->
              if
                List.exists
                  (fun seg ->
                    String.contains seg '.' || String.contains seg '/')
                  path
              then T.fn_symbol_ctx env.ctx joined
              else "va.ext." ^ T.sanitize joined))

let fn_thunk_symbol env path (v : Mir.value) =
  let target = fn_target_symbol env path in
  let sig_text =
    match v.Mir.vty with
    | Va_hir.Hir.Ty_fn fn ->
        String.concat ","
          (List.map (fun (_, t, _) -> T.llvm_ty env.ctx t) fn.Va_hir.Hir.params)
        ^ "->"
        ^ T.llvm_ty env.ctx fn.Va_hir.Hir.ret
    | _ -> "invalid"
  in
  let digest = Digest.to_hex (Digest.string (target ^ "(" ^ sig_text ^ ")")) in
  "va.thunk." ^ T.sanitize target ^ "." ^ String.sub digest 0 8

(* Which local functions can set the panic flag, directly or through a
   call. A function outside this set never appears in a backtrace
   snapshot (no panic can start in its subtree) and a call to it never
   needs the panic-flag check afterwards, so both the frame push/pop
   and the check are elided for it. Anything unresolved (indirect,
   extern, runtime, magic builtin, inline asm) counts as able to
   panic; only [os.errno] is known pure. *)
let resolve_local_name local_fns path =
  let joined = String.concat "." path in
  let stripped =
    match path with
    | head :: (_ :: _ as rest)
      when String.length head > 1 && (head.[0] = '_' || head.[0] = '\x00') ->
        String.concat "." (String.sub head 1 (String.length head - 1) :: rest)
    | _ -> joined
  in
  List.find_opt
    (fun name -> List.mem_assoc name local_fns)
    [ joined; stripped; String.concat "\x00" path ]

let instr_can_panic ctx local_fns can consts origins (instr : Mir.instr) =
  match instr.Mir.idesc with
  | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
  | Mir.Store _ | Mir.Load_ptr _ | Mir.Store_ptr _ | Mir.Addr_of _
  | Mir.Field_addr _ | Mir.Index_addr _ | Mir.Aggregate _ | Mir.Extract _
  | Mir.Make_optional _ | Mir.Make_error_union _ | Mir.Is_error _
  | Mir.Unwrap_error _ | Mir.Is_null _ | Mir.Make_slice _ | Mir.Slice_len _
  | Mir.Make_range _ | Mir.Closure _ | Mir.Global_ref _ | Mir.Fn_ref _
  | Mir.Fn_value _ | Mir.Discriminant _ | Mir.Defer_mark _ ->
      false
  | Mir.Bounds_check _ | Mir.Utf8_boundary_check _ | Mir.Unwrap_optional _
  | Mir.Asm _ ->
      true
  | Mir.Unary (op, a) -> (
      match op with
      | Va_syntax.Ast.Neg ->
          T.int_bits ctx a.Mir.vty <> None && T.is_signed_int a.Mir.vty
      | Va_syntax.Ast.Not | Va_syntax.Ast.Bit_not | Va_syntax.Ast.Addr
      | Va_syntax.Ast.Deref ->
          false)
  | Mir.Convert (v, target) ->
      T.is_float v.Mir.vty && T.int_bits ctx target <> None
  | Mir.Binary (op, a, b, checked) -> (
      if T.is_float a.Mir.vty then false
      else
        match op with
        | Va_syntax.Ast.Add | Va_syntax.Ast.Sub | Va_syntax.Ast.Mul -> checked
        | Va_syntax.Ast.Div | Va_syntax.Ast.Rem -> (
            match List.assoc_opt b.Mir.vid consts with
            | Some n -> n = 0L || n = -1L
            | None -> true)
        | Va_syntax.Ast.Shl | Va_syntax.Ast.Shr -> (
            let bits = Option.value (T.int_bits ctx a.Mir.vty) ~default:64 in
            match List.assoc_opt b.Mir.vid consts with
            | Some n -> n < 0L || n >= Int64.of_int bits
            | None -> true)
        | Va_syntax.Ast.Add_wrap | Va_syntax.Ast.Sub_wrap
        | Va_syntax.Ast.Mul_wrap | Va_syntax.Ast.Add_sat | Va_syntax.Ast.Sub_sat
        | Va_syntax.Ast.Mul_sat | Va_syntax.Ast.Bit_and | Va_syntax.Ast.Bit_xor
        | Va_syntax.Ast.Bit_or | Va_syntax.Ast.And | Va_syntax.Ast.Or
        | Va_syntax.Ast.Eq | Va_syntax.Ast.Not_eq | Va_syntax.Ast.Lt
        | Va_syntax.Ast.Le | Va_syntax.Ast.Gt | Va_syntax.Ast.Ge
        | Va_syntax.Ast.Is_type ->
            false)
  | Mir.Intrinsic (name, _, _, _) -> (
      match name with
      | "splat" | "shuffle" | "select" | "vec_extract" | "vec_insert"
      | "reduce_min" | "reduce_max" | "reduce_and" | "reduce_or" | "reduce_xor"
      | "variant_of" | "truncate" | "bit_cast" | "ptr_cast" | "byte_swap"
      | "clz" | "ctz" | "pop_count" | "rotate_left" | "rotate_right" | "sqrt"
      | "fabs" | "ceil" | "floor" | "trunc" | "rint" | "fma" | "align_cast"
      | "const_cast" | "unaligned_load" | "unaligned_store" | "unchecked_index"
      | "volatile_load" | "volatile_store" | "is_error" | "size_of" | "align_of"
      | "offset_of" | "type_info" ->
          false
      | _ -> true)
  | Mir.Call (callee, _, kind) -> (
      match (kind, List.assoc_opt callee.Mir.vid origins) with
      | (Mir.Call_direct | Mir.Call_method), Some path -> (
          if path = [ "os"; "errno" ] then false
          else
            match resolve_local_name local_fns path with
            | Some name -> List.mem name can
            | None -> true)
      | ( ( Mir.Call_direct | Mir.Call_method | Mir.Call_indirect
          | Mir.Call_extern ),
          _ ) ->
          true)

let fn_can_panic ctx local_fns ?(direct = false) can (fn : Mir.fn) =
  let consts = ref [] and origins = ref [] in
  List.iter
    (fun (block : Mir.block) ->
      List.iter
        (fun (instr : Mir.instr) ->
          match (instr.Mir.idesc, instr.Mir.iresult) with
          | Mir.Const (Hir.Lit_int, text), Some r -> (
              match Int64.of_string_opt text with
              | Some n -> consts := (r.Mir.vid, n) :: !consts
              | None -> ())
          | (Mir.Fn_ref path | Mir.Fn_value path), Some r ->
              origins := (r.Mir.vid, path) :: !origins
          | _ -> ())
        block.Mir.binstrs)
    fn.Mir.fblocks;
  List.exists
    (fun (block : Mir.block) ->
      List.exists
        (instr_can_panic ctx local_fns can !consts !origins)
        block.Mir.binstrs
      ||
      match block.Mir.bterm.Mir.tdesc with
      | Mir.Trap _ -> true
      | Mir.Resume_panic -> not direct
      | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Return _ -> false)
    fn.Mir.fblocks

let can_panic_fns ctx (mfns : Mir.fn list) =
  let local_fns = List.map (fun (f : Mir.fn) -> (f.Mir.fname, f)) mfns in
  let rec fixpoint can =
    let grown =
      List.fold_left
        (fun acc (fn : Mir.fn) ->
          if
            List.mem fn.Mir.fname acc || not (fn_can_panic ctx local_fns acc fn)
          then acc
          else fn.Mir.fname :: acc)
        can mfns
    in
    if List.length grown = List.length can then can else fixpoint grown
  in
  fixpoint []

(* Which functions record a backtrace frame. Debug builds record every
   can-panic frame, so backtraces are literal. Release builds record
   only functions that can panic in their own body (a checked operation,
   a trap, or a call whose target is not a known local function: an
   indirect, extern, runtime, or builtin call), plus entry roots
   ([main], tests, and exported definitions). A pure forwarding frame
   between two recorded frames is omitted from a release backtrace.
   The transitive set still drives the panic-flag checks; this set only
   decides the frame push/pop, whose serial TLS depth read-modify-write
   is the dominant per-call cost on forwarding chains. Exact release
   backtraces without per-call work need return-address walking (which
   loses inlined frames) or a shadow-stack pointer kept in a reserved
   register or hidden parameter; both need a design ruling, so this is
   the contained form. *)
let frame_push_fns ctx (mfns : Mir.fn list) =
  let can = can_panic_fns ctx mfns in
  match ctx.T.target.Va_base.Target.optimize with
  | Va_base.Target.Debug -> can
  | Va_base.Target.Release_safe | Va_base.Target.Release_fast
  | Va_base.Target.Release_small ->
      let local_fns = List.map (fun (f : Mir.fn) -> (f.Mir.fname, f)) mfns in
      let is_root (fn : Mir.fn) =
        fn.Mir.fname = "main" || fn.Mir.ftest
        || (fn.Mir.fextern <> None && fn.Mir.fhas_body)
      in
      List.filter_map
        (fun (fn : Mir.fn) ->
          if
            List.mem fn.Mir.fname can
            && (is_root fn || fn_can_panic ctx local_fns ~direct:true [] fn)
          then Some fn.Mir.fname
          else None)
        mfns

(* Where may the panic flag already be set? Unwind cleanup blocks
   (defer bodies running during panic propagation) and everything
   reachable from them: a helper called from a defer is entered with
   the flag set, and so are its callees. Indirect calls in such code
   can reach any function whose address is taken. Everywhere else
   the flag is clear on entry: main, extern thunks, and thread
   trampolines clear it, and normal code only runs while it is
   clear. Call sites outside this set need no before-call load. *)
let flag_set_context (mfns : Mir.fn list) =
  let local_fns = List.map (fun (f : Mir.fn) -> (f.Mir.fname, f)) mfns in
  let origins_of (fn : Mir.fn) =
    List.concat_map
      (fun (block : Mir.block) ->
        List.filter_map
          (fun (instr : Mir.instr) ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | (Mir.Fn_ref path | Mir.Fn_value path), Some r ->
                Some (r.Mir.vid, path)
            | _ -> None)
          block.Mir.binstrs)
      fn.Mir.fblocks
  in
  let address_taken =
    List.concat_map
      (fun (fn : Mir.fn) ->
        List.concat_map
          (fun (block : Mir.block) ->
            List.filter_map
              (fun (instr : Mir.instr) ->
                match instr.Mir.idesc with
                | Mir.Fn_value path -> resolve_local_name local_fns path
                | Mir.Closure (name, _) ->
                    if List.mem_assoc name local_fns then Some name else None
                | _ -> None)
              block.Mir.binstrs)
          fn.Mir.fblocks)
      mfns
  in
  let unwind_blocks (fn : Mir.fn) =
    let by_bid =
      List.map (fun (b : Mir.block) -> (b.Mir.bid, b)) fn.Mir.fblocks
    in
    let rec reach seen = function
      | [] -> seen
      | bid :: rest ->
          if List.mem bid seen then reach seen rest
          else
            let next =
              match List.assoc_opt bid by_bid with
              | None -> []
              | Some block ->
                  Mir.successors block.Mir.bterm.Mir.tdesc
                  @ List.filter_map
                      (fun (i : Mir.instr) -> i.Mir.iunwind)
                      block.Mir.binstrs
            in
            reach (bid :: seen) (next @ rest)
    in
    reach []
      (List.filter_map
         (fun (b : Mir.block) ->
           if b.Mir.bname = "unwind" then Some b.Mir.bid else None)
         fn.Mir.fblocks)
  in
  let blocks =
    List.concat_map
      (fun (fn : Mir.fn) ->
        List.map (fun bid -> (fn.Mir.fname, bid)) (unwind_blocks fn))
      mfns
  in
  let callees_of_blocks (fn : Mir.fn) bids =
    let origins = origins_of fn in
    List.concat_map
      (fun (block : Mir.block) ->
        if not (List.mem block.Mir.bid bids) then []
        else
          List.concat_map
            (fun (instr : Mir.instr) ->
              match instr.Mir.idesc with
              | Mir.Call (callee, _, Mir.Call_indirect) -> (
                  match List.assoc_opt callee.Mir.vid origins with
                  | Some path -> (
                      (* A statically known indirect target (panic,
                         assert) is not a VA function value call. *)
                      match resolve_local_name local_fns path with
                      | Some name -> [ name ]
                      | None -> address_taken)
                  | None -> address_taken)
              | Mir.Call (callee, _, (Mir.Call_direct | Mir.Call_method)) -> (
                  match List.assoc_opt callee.Mir.vid origins with
                  | Some path -> (
                      match resolve_local_name local_fns path with
                      | Some name -> [ name ]
                      | None -> List.map fst local_fns)
                  | None -> List.map fst local_fns)
              | Mir.Call (_, _, Mir.Call_extern) -> []
              | _ -> [])
            block.Mir.binstrs)
      fn.Mir.fblocks
  in
  let rec fixpoint marked =
    let grown =
      List.fold_left
        (fun acc (fn : Mir.fn) ->
          let bids =
            if List.mem fn.Mir.fname acc then
              List.map (fun (b : Mir.block) -> b.Mir.bid) fn.Mir.fblocks
            else
              List.filter_map
                (fun (name, bid) ->
                  if name = fn.Mir.fname then Some bid else None)
                blocks
          in
          List.fold_left
            (fun acc name -> if List.mem name acc then acc else name :: acc)
            acc
            (callees_of_blocks fn bids))
        marked mfns
    in
    if List.length grown = List.length marked then marked else fixpoint grown
  in
  (blocks, fixpoint [])

(* Copy and sret slots for the internal calling convention are
   allocated once in the entry block, not at the call site: an
   alloca inside a loop grows the stack every iteration in
   unoptimized code. *)
let entry_alloca st ll =
  let slot = fresh st in
  st.entry_allocas <-
    Printf.sprintf "  %s = alloca %s" slot ll :: st.entry_allocas;
  slot
