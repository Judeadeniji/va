open Va_base
open Va_hir
module B = Lower_hir_builder

let const_int st n span =
  B.emit_value st "const" (Hir.Ty_int Hir.I32) Mir.Prov_unknown
    (Mir.Const (Hir.Lit_int, string_of_int n))
    span

let intrinsic st name args span =
  B.emit_value st name (Hir.Ty_int Hir.I32) Mir.Prov_unknown
    (Mir.Intrinsic (name, None, None, args))
    span

let intrinsic_ty st name ty prov args span =
  B.emit_value st name ty prov (Mir.Intrinsic (name, None, None, args)) span

type target = Fd of int | Buf of Mir.value

let decode_literal text =
  let n = String.length text in
  if n < 2 || text.[0] <> '"' then text
  else
    let buf = Buffer.create n in
    let rec go i =
      if i >= n - 1 then Buffer.contents buf
      else if text.[i] = '\\' && i + 1 < n - 1 then (
        (match text.[i + 1] with
        | 'n' -> Buffer.add_char buf '\n'
        | 't' -> Buffer.add_char buf '\t'
        | 'r' -> Buffer.add_char buf '\r'
        | '0' -> Buffer.add_char buf '\000'
        | c -> Buffer.add_char buf c);
        go (i + 2))
      else (
        Buffer.add_char buf text.[i];
        go (i + 1))
    in
    go 1

type segment =
  | Text of string
  | Positional of int option * string
  | Named of string * string

let segments_of template =
  let n = String.length template in
  let buf = Buffer.create 32 in
  let segs = ref [] in
  let flush () =
    if Buffer.length buf > 0 then (
      segs := Text (Buffer.contents buf) :: !segs;
      Buffer.clear buf)
  in
  let rec go i =
    if i >= n then (
      flush ();
      List.rev !segs)
    else if template.[i] = '{' && i + 1 < n && template.[i + 1] = '{' then (
      Buffer.add_char buf '{';
      go (i + 2))
    else if template.[i] = '}' && i + 1 < n && template.[i + 1] = '}' then (
      Buffer.add_char buf '}';
      go (i + 2))
    else if template.[i] = '{' then (
      match String.index_from_opt template i '}' with
      | None ->
          Buffer.add_char buf template.[i];
          go (i + 1)
      | Some j ->
          flush ();
          let inner = String.sub template (i + 1) (j - i - 1) in
          let head, spec =
            match String.index_opt inner ':' with
            | Some k ->
                ( String.sub inner 0 k,
                  String.sub inner (k + 1) (String.length inner - k - 1) )
            | None -> (inner, "")
          in
          let seg =
            if head = "" then Positional (None, spec)
            else
              match int_of_string_opt head with
              | Some idx -> Positional (Some idx, spec)
              | None -> Named (head, spec)
          in
          segs := seg :: !segs;
          go (j + 1))
    else (
      Buffer.add_char buf template.[i];
      go (i + 1))
  in
  go 0

(* Format spec reduced to what the runtime helpers take:
   base, uppercase, width, zero-pad, precision (-1 default). *)
let spec_params spec =
  let base = ref 10 and upper = ref 0 and width = ref 0 in
  let zero = ref 0 and precision = ref (-1) in
  let i = ref 0 in
  let n = String.length spec in
  while !i < n do
    (match spec.[!i] with
    | 'x' -> base := 16
    | 'X' ->
        base := 16;
        upper := 1
    | 'o' -> base := 8
    | 'b' -> base := 2
    | '.' ->
        let j = ref (!i + 1) in
        let v = ref 0 in
        while !j < n && spec.[!j] >= '0' && spec.[!j] <= '9' do
          v := (!v * 10) + (Char.code spec.[!j] - Char.code '0');
          incr j
        done;
        precision := !v;
        i := !j - 1
    | '0' when !width = 0 -> zero := 1
    | c when c >= '0' && c <= '9' ->
        width := (!width * 10) + (Char.code c - Char.code '0')
    | _ -> ());
    incr i
  done;
  (!base, !upper, !width, !zero, !precision)

let is_signed = function
  | Hir.Ty_int (Hir.I8 | Hir.I16 | Hir.I32 | Hir.I64 | Hir.Isize) -> true
  | _ -> false

let write_text st target text span =
  if text = "" then const_int st 0 span
  else
    let lit =
      B.emit_value st "fmt.text" Hir.Ty_str Mir.Prov_static
        (Mir.Const (Hir.Lit_string, "\"" ^ String.escaped text ^ "\""))
        span
    in
    match target with
    | Fd fd -> intrinsic st "fmt_str" [ const_int st fd span; lit ] span
    | Buf state -> intrinsic st "fmt_buf_str" [ state; lit ] span

let write_value_pre st target ety v spec span =
  let base, upper, width, zero, precision = spec_params spec in
  let fd_v =
    match target with Fd fd -> const_int st fd span | Buf state -> state
  in
  let prefix = match target with Fd _ -> "fmt_" | Buf _ -> "fmt_buf_" in
  let spec_args =
    List.map (fun n -> const_int st n span) [ base; upper; width; zero ]
  in
  match ety with
  | Hir.Ty_str | Hir.Ty_slice (Hir.Ty_int Hir.U8, _) ->
      intrinsic st (prefix ^ "str") [ fd_v; v ] span
  | Hir.Ty_bool -> intrinsic st (prefix ^ "bool") [ fd_v; v ] span
  | Hir.Ty_char -> intrinsic st (prefix ^ "char") [ fd_v; v ] span
  | Hir.Ty_float _ ->
      let f = Lower_hir_coerce.coerce st v (Hir.Ty_float 64) span in
      intrinsic st (prefix ^ "f64")
        [ fd_v; f; const_int st precision span ]
        span
  | Hir.Ty_int _ when is_signed ety ->
      let i = Lower_hir_coerce.coerce st v (Hir.Ty_int Hir.I64) span in
      intrinsic st (prefix ^ "i64") (fd_v :: i :: spec_args) span
  | Hir.Ty_int _ ->
      let i = Lower_hir_coerce.coerce st v (Hir.Ty_int Hir.U64) span in
      intrinsic st (prefix ^ "u64") (fd_v :: i :: spec_args) span
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
      let i = Lower_hir_coerce.coerce st v (Hir.Ty_int Hir.U64) span in
      intrinsic st (prefix ^ "u64")
        (fd_v :: i :: List.map (fun n -> const_int st n span) [ 16; 0; 0; 0 ])
        span
  | Hir.Ty_named _ ->
      (* Enum/error values print as their discriminant for now. *)
      let i = Lower_hir_coerce.coerce st v (Hir.Ty_int Hir.I64) span in
      intrinsic st (prefix ^ "i64") (fd_v :: i :: spec_args) span
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_optional _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      write_text st target "<value>" span

let write_value ops st target (expr : Hir.expr) spec span =
  let v = ops.B.expr st expr in
  write_value_pre st target expr.Hir.ety v spec span

let combine_status st span a b =
  B.emit_value st "fmt.status" (Hir.Ty_int Hir.I32) Mir.Prov_unknown
    (Mir.Binary (Va_syntax.Ast.Bit_or, a, b, false))
    span

let lower_fmt ops st (e : Hir.expr) callee args =
  let span = e.Hir.espan in
  let member =
    match callee.Hir.edesc with
    | Hir.Expr_name [ _; member ] -> member
    | _ -> "println"
  in
  let captures, plain = List.partition (fun a -> a.Hir.aname <> None) args in
  let state_ty =
    Hir.Ty_record
      [
        ("ptr", Hir.Ty_pointer (Hir.Ty_int Hir.U8), false);
        ("len", Hir.Ty_int Hir.Usize, false);
        ("pos", Hir.Ty_int Hir.Usize, false);
        ("alloc", Hir.Ty_pointer Hir.Ty_void, false);
        ("fd", Hir.Ty_int Hir.I32, false);
      ]
  in
  let make_state () =
    let slot = B.new_slot st "fmt.state" state_ty span in
    B.emit_value st "fmt.state.addr" (Hir.Ty_pointer state_ty) Mir.Prov_unknown
      (Mir.Addr_of slot) span
  in
  (* Print-family calls format into an 8192-byte frame buffer and
     write once at the end (flushing early only past 8192 bytes), so
     a println is one write syscall instead of one per segment. The
     fd_begin/fd_result pair is the lock seam: for println/eprintln
     the synchronized-line lock is taken after argument evaluation
     and held through fd_result, wrapping the whole line. *)
  let fd_value = ref None in
  let make_frame fd =
    fd_value := Some fd;
    let state = make_state () in
    let frame_slot =
      B.new_slot st "fmt.frame"
        (Hir.Ty_array (Some 8192, Hir.Ty_int Hir.U8))
        span
    in
    let frame_addr =
      B.emit_value st "fmt.frame.addr" (Hir.Ty_pointer (Hir.Ty_int Hir.U8))
        (Mir.Prov_frame ("fmt.frame", st.B.depth))
        (Mir.Addr_of frame_slot) span
    in
    let len =
      B.emit_value st "fmt.frame.len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
        (Mir.Const (Hir.Lit_int, "8192"))
        span
    in
    let status =
      intrinsic st "fmt_fd_begin"
        [ state; frame_addr; len; const_int st fd span ]
        span
    in
    (Buf state, status)
  in
  let alloc_value = ref None in
  let writer_value = ref None in
  let bd_value = ref None in
  let target, template_arg, rest, initial_status =
    match member with
    | "write" | "writeln" -> (
        match plain with
        | bd :: writer :: template :: rest -> (
            bd_value := Some (ops.B.expr st bd.Hir.aexpr);
            let named_fd =
              match writer.Hir.aexpr.Hir.edesc with
              | Hir.Expr_name [ "io"; "stderr" ] -> Some 2
              | Hir.Expr_name [ "io"; "stdout" ] -> Some 1
              | Hir.Expr_call
                  (_, { Hir.edesc = Hir.Expr_name [ "io"; "sink" ]; _ }, _) ->
                  Some (-1)
              | Hir.Expr_call
                  (_, { Hir.edesc = Hir.Expr_name [ "io"; "stdout" ]; _ }, _) ->
                  Some 1
              | Hir.Expr_call
                  (_, { Hir.edesc = Hir.Expr_name [ "io"; "stderr" ]; _ }, _) ->
                  Some 2
              | _ -> None
            in
            match named_fd with
            | Some fd ->
                let target, status = make_frame fd in
                (target, Some template, rest, status)
            | None ->
                (* General writer: format into a frame buffer, then
                   hand the bytes to the writer vtable once. *)
                let writer_v = ops.B.expr st writer.Hir.aexpr in
                let writer_addr =
                  match writer_v.Mir.vty with
                  | Hir.Ty_pointer _ -> writer_v
                  | _ ->
                      let slot =
                        B.new_slot st "fmt.writer" writer_v.Mir.vty span
                      in
                      B.emit st (Mir.Store (slot, writer_v)) span;
                      B.emit_value st "fmt.writer.addr"
                        (Hir.Ty_pointer writer_v.Mir.vty) Mir.Prov_unknown
                        (Mir.Addr_of slot) span
                in
                writer_value := Some writer_addr;
                let state = make_state () in
                let frame_slot =
                  B.new_slot st "fmt.frame"
                    (Hir.Ty_array (Some 8192, Hir.Ty_int Hir.U8))
                    span
                in
                let frame_addr =
                  B.emit_value st "fmt.frame.addr"
                    (Hir.Ty_pointer (Hir.Ty_int Hir.U8))
                    (Mir.Prov_frame ("fmt.frame", st.B.depth))
                    (Mir.Addr_of frame_slot) span
                in
                let len =
                  B.emit_value st "fmt.frame.len" (Hir.Ty_int Hir.Usize)
                    Mir.Prov_unknown
                    (Mir.Const (Hir.Lit_int, "8192"))
                    span
                in
                let status =
                  intrinsic st "fmt_buf_begin_ptr" [ state; frame_addr; len ]
                    span
                in
                (Buf state, Some template, rest, status))
        | _ ->
            let target, status = make_frame 1 in
            (target, None, plain, status))
    | "eprint" | "eprintln" -> (
        match plain with
        | template :: rest ->
            let target, status = make_frame 2 in
            (target, Some template, rest, status)
        | [] ->
            let target, status = make_frame 2 in
            (target, None, [], status))
    | "buf_print" -> (
        match plain with
        | buf :: template :: rest ->
            let state = make_state () in
            let buf_v = ops.B.expr st buf.Hir.aexpr in
            let status = intrinsic st "fmt_buf_begin" [ state; buf_v ] span in
            (Buf state, Some template, rest, status)
        | _ -> (Fd (-1), None, plain, const_int st 1 span))
    | "frame_print" -> (
        match plain with
        | template :: rest ->
            let state = make_state () in
            let frame_slot =
              B.new_slot st "fmt.frame"
                (Hir.Ty_array (Some 8192, Hir.Ty_int Hir.U8))
                span
            in
            let frame_addr =
              B.emit_value st "fmt.frame.addr"
                (Hir.Ty_pointer (Hir.Ty_int Hir.U8))
                (Mir.Prov_frame ("fmt.frame", st.B.depth))
                (Mir.Addr_of frame_slot) span
            in
            let len =
              B.emit_value st "fmt.frame.len" (Hir.Ty_int Hir.Usize)
                Mir.Prov_unknown
                (Mir.Const (Hir.Lit_int, "8192"))
                span
            in
            let status =
              intrinsic st "fmt_buf_begin_ptr" [ state; frame_addr; len ] span
            in
            (Buf state, Some template, rest, status)
        | [] -> (Fd (-1), None, [], const_int st 1 span))
    | "alloc_print" -> (
        match plain with
        | alloc :: template :: rest ->
            let state = make_state () in
            let alloc_v = ops.B.expr st alloc.Hir.aexpr in
            alloc_value := Some alloc_v;
            let alloc_slot = B.new_slot st "fmt.alloc" alloc_v.Mir.vty span in
            B.emit st (Mir.Store (alloc_slot, alloc_v)) span;
            let alloc_addr =
              B.emit_value st "fmt.alloc.addr" (Hir.Ty_pointer alloc_v.Mir.vty)
                Mir.Prov_unknown (Mir.Addr_of alloc_slot) span
            in
            let status =
              intrinsic st "fmt_buf_begin_alloc" [ state; alloc_addr ] span
            in
            (Buf state, Some template, rest, status)
        | _ -> (Fd (-1), None, plain, const_int st 1 span))
    | _ -> (
        match plain with
        | template :: rest ->
            let target, status = make_frame 1 in
            (target, Some template, rest, status)
        | [] ->
            let target, status = make_frame 1 in
            (target, None, [], status))
  in
  let positional =
    match rest with
    | [ { Hir.aexpr = { Hir.edesc = Hir.Expr_list elems; _ }; _ } ] -> elems
    | _ -> List.map (fun a -> a.Hir.aexpr) rest
  in
  let template =
    match template_arg with
    | Some { Hir.aexpr = { Hir.edesc = Hir.Expr_literal (_, text); _ }; _ } ->
        decode_literal text
    | _ -> ""
  in
  (* Each println/eprintln call is one synchronized unit: lines from
     concurrent threads do not interleave. Arguments are evaluated
     before the lock is taken, so a nested println in an argument
     cannot deadlock and user code never runs under the lock; the
     lock covers formatting into the frame buffer, any early flush
     past 8192 bytes, and the final fd_result write, so the whole
     line is one synchronized unit. Unlocking before fd_result
     would let another line land between format and write. *)
  let sync_line = List.mem member [ "println"; "eprintln" ] in
  let pre_positional =
    if sync_line then
      List.map (fun expr -> (expr.Hir.ety, ops.B.expr st expr)) positional
    else []
  in
  let pre_captures =
    if sync_line then
      List.filter_map
        (fun a ->
          Option.map
            (fun name -> (name, a.Hir.aexpr.Hir.ety, ops.B.expr st a.Hir.aexpr))
            a.Hir.aname)
        captures
    else []
  in
  if sync_line then ignore (intrinsic st "fmt_lock" [] span);
  let status = ref initial_status in
  let add s = status := combine_status st span !status s in
  let next_pos = ref 0 in
  List.iter
    (fun seg ->
      match seg with
      | Text text -> add (write_text st target text span)
      | Positional (index, spec) -> (
          let idx =
            match index with
            | Some i -> i
            | None ->
                let i = !next_pos in
                incr next_pos;
                i
          in
          if sync_line then
            match List.nth_opt pre_positional idx with
            | Some (ety, v) -> add (write_value_pre st target ety v spec span)
            | None -> add (write_text st target "{}" span)
          else
            match List.nth_opt positional idx with
            | Some expr -> add (write_value ops st target expr spec span)
            | None -> add (write_text st target "{}" span))
      | Named (name, spec) -> (
          if sync_line then
            match List.find_opt (fun (n, _, _) -> n = name) pre_captures with
            | Some (_, ety, v) ->
                add (write_value_pre st target ety v spec span)
            | None -> add (write_text st target ("{" ^ name ^ "}") span)
          else
            match List.find_opt (fun a -> a.Hir.aname = Some name) captures with
            | Some a -> add (write_value ops st target a.Hir.aexpr spec span)
            | None -> add (write_text st target ("{" ^ name ^ "}") span)))
    (segments_of template);
  if List.mem member [ "println"; "eprintln"; "writeln" ] then
    add (write_text st target "\n" span);
  let result =
    match (member, target) with
    | "buf_print", Buf state ->
        intrinsic_ty st "fmt_buf_result" e.Hir.ety Mir.Prov_unknown
          [ state; !status ] span
    | "frame_print", Buf state ->
        intrinsic_ty st "fmt_frame_result" e.Hir.ety
          (Mir.Prov_frame ("fmt.frame", st.B.depth))
          [ state; !status ] span
    | ("write" | "writeln"), Buf state -> (
        match (!writer_value, !bd_value) with
        | Some writer, Some bd ->
            intrinsic_ty st "fmt_writer_result" e.Hir.ety Mir.Prov_unknown
              [ state; writer; !status; bd ]
              span
        | None, Some bd ->
            intrinsic_ty st "fmt_fd_result_bd" e.Hir.ety Mir.Prov_unknown
              [ state; !status; bd ] span
        | _ ->
            B.emit_value st "fmt.result" e.Hir.ety Mir.Prov_unknown
              (Mir.Intrinsic ("fmt_result", None, None, [ !status ]))
              span)
    | _, Buf state when !fd_value <> None ->
        intrinsic_ty st "fmt_fd_result" e.Hir.ety Mir.Prov_unknown
          [ state; !status ] span
    | "alloc_print", Buf state ->
        let alloc_v =
          match !alloc_value with Some v -> v | None -> const_int st 0 span
        in
        intrinsic_ty st "fmt_alloc_result" e.Hir.ety Mir.Prov_unknown
          [ state; !status; alloc_v ]
          span
    | _ ->
        B.emit_value st "fmt.result" e.Hir.ety Mir.Prov_unknown
          (Mir.Intrinsic ("fmt_result", None, None, [ !status ]))
          span
  in
  if sync_line then ignore (intrinsic st "fmt_unlock" [] span);
  result

(* io.stdout.write(bd, data) / io.stderr.flush(bd): the compiler
   form of the stdio writers, cancellable like the vtable form. *)
let lower_writer_method ops st (e : Hir.expr) ~fd ~method_name args =
  let span = e.Hir.espan in
  match method_name with
  | "flush" -> (
      match args with
      | [ bd ] ->
          let bd_v = ops.B.expr st bd.Hir.aexpr in
          Some
            (intrinsic_ty st "host_flush_bd" e.Hir.ety Mir.Prov_unknown
               [ bd_v; const_int st fd span ]
               span)
      | _ -> None)
  | "write" -> (
      match args with
      | [ bd; data ] ->
          let bd_v = ops.B.expr st bd.Hir.aexpr in
          let v = ops.B.expr st data.Hir.aexpr in
          Some
            (intrinsic_ty st "host_write_bd" e.Hir.ety Mir.Prov_unknown
               [ bd_v; const_int st fd span; v ]
               span)
      | _ -> None)
  | _ -> None
