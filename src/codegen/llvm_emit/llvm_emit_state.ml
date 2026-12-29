open Va_hir
open Va_mir
module T = Llvm_emit_type

type env = {
  ctx : T.ctx;
  strings : (string * string) list;
  local_fns : (string * Mir.fn) list;
  source : (string * string) option;
  pending_defs : Buffer.t;
  mutable tramp_counter : int;
  debug : bool;
  sanitize_access : bool;
  sanitize_thread : bool;
  mutable dbg_next : int;
  mutable dbg_metas : (int * string) list;
}

type state = {
  env : env;
  fn : Mir.fn;
  buf : Buffer.t;
  mutable temp : int;
  mutable label : int;
  mutable aliases : (int * string) list;
  mutable origins : (int * string) list;
  mutable cur_label : string;
  mutable panic_edges : (int * string) list;
  mutable cur_span : Va_base.Span.t;
  mutable dbg_scope : int option;
}

let create env fn =
  {
    env;
    fn;
    buf = Buffer.create 4096;
    temp = 0;
    label = 0;
    aliases = [];
    origins = [];
    cur_label = "entry";
    panic_edges = [];
    cur_span = Va_base.Span.dummy;
    dbg_scope = None;
  }

let dbg_meta env text =
  let id = env.dbg_next in
  env.dbg_next <- id + 1;
  env.dbg_metas <- (id, text) :: env.dbg_metas;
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
           && (not (String.ends_with ~suffix:"]" s))
           && not (String.contains s '{') ->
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
  if st.fn.Mir.fname = "main" then (
    line st "  call void @__va_panic_print_exit()";
    line st "  call void @llvm.trap()";
    match st.fn.Mir.fret with
    | Hir.Ty_void | Hir.Ty_never -> line st "  ret void"
    | ret -> line st (Printf.sprintf "  ret %s %s" (ty st ret) (zero st ret)))
  else
    match st.fn.Mir.fret with
    | Hir.Ty_void | Hir.Ty_never -> line st "  ret void"
    | ret -> line st (Printf.sprintf "  ret %s %s" (ty st ret) (zero st ret))

let branch_on st cond unwind msg =
  let panic_label = fresh_label st "panic" in
  let cont_label = fresh_label st "cont" in
  line st
    (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" cond panic_label
       cont_label);
  line st (panic_label ^ ":");
  panic_set st msg;
  (match unwind with
  | Some bid ->
      st.panic_edges <- (bid, panic_label) :: st.panic_edges;
      line st (Printf.sprintf "  br label %%bb%d" bid)
  | None -> propagate st);
  line st (cont_label ^ ":");
  st.cur_label <- cont_label

let panic_branch st unwind msg =
  let cond = fresh st in
  line st (Printf.sprintf "  %s = icmp ne i32 1, 0" cond);
  branch_on st cond unwind msg

let call_panic_check st was_clear unwind =
  let flag = fresh st in
  line st (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag);
  let set_now = fresh st in
  line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" set_now flag);
  let both = fresh st in
  line st (Printf.sprintf "  %s = and i1 %s, %s" both was_clear set_now);
  let panic_label = fresh_label st "unwind" in
  let cont_label = fresh_label st "cont" in
  line st
    (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" both panic_label
       cont_label);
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
      [
        "thread.spawn";
        "thread.scope";
        "backdrop.root";
        "backdrop.with_cancel";
        "os.errno";
      ]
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
        match name with
        | "join" | "detach" -> (
            match first with
            | None -> true
            | Some (Va_hir.Hir.Ty_join_handle _) -> true
            | Some _ -> false)
        | "child" | "is_done" | "check" | "with_deadline" | "with_timeout" ->
            first = None || first = Some backdrop
        | "cancel" | "close" -> first = None || first = Some cancel_source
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
