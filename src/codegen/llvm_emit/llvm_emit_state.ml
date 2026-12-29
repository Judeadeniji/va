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
