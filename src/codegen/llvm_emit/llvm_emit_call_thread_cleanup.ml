open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state

(* Generated finish for one must-consume value at a known address.
   The finish operation per handle kind:
   - fs.File / FileReader / FileWriter: close the descriptor; a close
     error has nowhere to go (spawn has no error channel) and the
     handle is consumed either way, as with [close()].
   - process.Child: kill with SIGKILL, then wait to reap. Waiting
     alone could block the failure path forever on a child that
     never exits; the thread that would have managed it never
     started, so cleanup terminates and reaps it.
   - thread.JoinHandle: detach, the same finish as dropping a queued
     join handle; its panic then follows the detached rules instead
     of being swallowed.
   - backdrop.CancelSource: close (cancels). OwnedBackdrop: release
     one ownership reference (only the final release cancels).
   - sync handles: the handle's own [deinit], so channel sender and
     receiver counts, waiter grants, and queued transferable values
     are finished exactly as the child would have finished them.
   Aggregates recurse by layout: struct, tuple, and record fields,
   enum and union payloads selected by tag, optional and error-union
   payloads when present, array elements in order. Arguments first,
   then captures, each in order. *)

type emitter = {
  ctx : T.ctx;
  local_fns : (string * Mir.fn) list;
  buf : Buffer.t;
  mutable temp : int;
  mutable label : int;
  mutable cur_label : string;
}

let line e text =
  Buffer.add_string e.buf text;
  Buffer.add_char e.buf '\n'

let fresh e =
  e.temp <- e.temp + 1;
  Printf.sprintf "%%cleanup%d" e.temp

let fresh_label e base =
  e.label <- e.label + 1;
  Printf.sprintf "cleanup_%s_%d" base e.label

let align_up n a = if a <= 1 then n else (n + a - 1) / a * a

let gep e ptr off =
  if off = 0 then ptr
  else
    let r = fresh e in
    line e (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" r ptr off);
    r

let load e ll_ty ptr =
  let r = fresh e in
  line e (Printf.sprintf "  %s = load %s, ptr %s, align 1" r ll_ty ptr);
  r

let call_void e text = line e ("  call void " ^ text)

let call_discard_i64 e text =
  let r = fresh e in
  line e (Printf.sprintf "  %s = call i64 %s" r text)

let when_ e cond f =
  let then_label = fresh_label e "then" in
  let done_label = fresh_label e "done" in
  line e
    (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" cond then_label
       done_label);
  line e (then_label ^ ":");
  e.cur_label <- then_label;
  f ();
  line e (Printf.sprintf "  br label %%%s" done_label);
  line e (done_label ^ ":");
  e.cur_label <- done_label

let must_consume e ty = T.must_consume_ty e.ctx ty

let field_offsets e tys =
  let _, offsets =
    List.fold_left
      (fun (off, acc) ty ->
        let size, align = T.size_align e.ctx ty in
        let off = align_up off align in
        (off + size, off :: acc))
      (0, []) tys
  in
  List.rev offsets

let packed_offsets e tys =
  let _, offsets =
    List.fold_left
      (fun (off, acc) ty ->
        let size, _ = T.size_align e.ctx ty in
        (off + size, off :: acc))
      (0, []) tys
  in
  List.rev offsets

let sync_base path =
  match List.rev path with
  | last :: _ -> (
      match String.split_on_char '$' last with base :: _ -> base | [] -> last)
  | [] -> ""

let is_deinit_name name =
  let rec contains i =
    let needle = "$deinit" in
    let n = String.length needle and m = String.length name in
    if i + n > m then false
    else if String.sub name i n = needle then i + n = m || name.[i + n] = '$'
    else contains (i + 1)
  in
  contains 0

let deinit_symbol e ty =
  List.find_map
    (fun (name, fn) ->
      match fn.Mir.fparams with
      | [ param ] when param.Mir.vty = ty && is_deinit_name name ->
          Some (T.fn_symbol name)
      | _ -> None)
    e.local_fns

(* Allocator owner deinit takes a pointer receiver and returns
   [void] or a leak count. The deinit instantiation is in the
   program whenever the child finishes the owner, which flow
   checking requires. *)
let owner_deinit_symbol e ty =
  List.find_map
    (fun (name, fn) ->
      match fn.Mir.fparams with
      | [ param ] when param.Mir.vty = Hir.Ty_pointer ty && is_deinit_name name
        ->
          Some (T.fn_symbol name, fn.Mir.fret)
      | _ -> None)
    e.local_fns

(* Receiver-only finisher for an annotated type, as a function in
   this program: container, string, and user handles finish through
   their declared finisher on spawn failure, exactly as queued
   teardown finishes them. [deinit] is preferred when several
   finishers qualify, then declaration order. *)
let finisher_symbol e ty =
  match T.annotated_decl_of e.ctx ty with
  | None -> None
  | Some decl -> (
      let base =
        T.base_name_of_path (match ty with Hir.Ty_named p -> p | _ -> [])
      in
      let candidates =
        List.filter_map
          (fun (name, fn) ->
            let last =
              match List.rev (String.split_on_char '.' name) with
              | segment :: _ -> segment
              | [] -> name
            in
            match String.split_on_char '$' last with
            | owner :: method_name :: _
              when owner = base && List.mem method_name decl.mc_finishers -> (
                match fn.Mir.fparams with
                | [ param ] when param.Mir.vty = ty ->
                    Some (method_name, T.fn_symbol name, fn.Mir.fret, false)
                | [ param ] when param.Mir.vty = Hir.Ty_pointer ty ->
                    Some (method_name, T.fn_symbol name, fn.Mir.fret, true)
                | _ -> None)
            | _ -> None)
          e.local_fns
      in
      let rank (method_name, _, _, _) =
        if method_name = "deinit" then 0
        else
          1
          + Option.value ~default:99
              (List.find_index (fun f -> f = method_name) decl.mc_finishers)
      in
      match List.sort (fun a b -> compare (rank a) (rank b)) candidates with
      | best :: _ -> Some best
      | [] -> None)

let rec cleanup_value e ptr ty =
  if not (must_consume e ty) then ()
  else
    match ty with
    | Hir.Ty_named _
      when Mir.is_package_ty "fs" "File" ty
           || Mir.is_package_ty "fs" "FileReader" ty
           || Mir.is_package_ty "fs" "FileWriter" ty ->
        let fd = load e "i64" ptr in
        call_discard_i64 e (Printf.sprintf "@__va_host_close(i64 %s)" fd)
    | Hir.Ty_named _ when Mir.is_package_ty "process" "Child" ty ->
        let pid = load e "i64" ptr in
        call_discard_i64 e (Printf.sprintf "@__va_host_kill(i64 %s, i64 9)" pid);
        call_discard_i64 e (Printf.sprintf "@__va_host_wait(i64 %s)" pid)
    | Hir.Ty_join_handle _ ->
        let state = load e "ptr" ptr in
        call_void e (Printf.sprintf "@__va_detach_state(ptr %s)" state)
    | Hir.Ty_named _ when Mir.is_package_ty "backdrop" "CancelSource" ty ->
        let node = load e "ptr" ptr in
        call_void e (Printf.sprintf "@__va_backdrop_close(ptr %s)" node)
    | Hir.Ty_named _ when Mir.is_package_ty "backdrop" "OwnedBackdrop" ty ->
        let node = load e "ptr" ptr in
        call_void e (Printf.sprintf "@__va_backdrop_release(ptr %s)" node)
    | Hir.Ty_named path when T.is_sync_annotated e.ctx ty -> (
        match deinit_symbol e ty with
        | Some symbol ->
            let value = load e (T.llvm_ty e.ctx ty) ptr in
            call_void e
              (Printf.sprintf "@%s(%s %s)" symbol (T.llvm_ty e.ctx ty) value)
        | None ->
            (* No deinit instantiation in this program: finish through
               the runtime drop helpers, as a queued handle drop does. *)
            let state = load e "ptr" ptr in
            let helper =
              match sync_base path with
              | "Sender" | "BytesSender" -> "__va_sync_sender_drop"
              | "Receiver" | "BytesReceiver" -> "__va_sync_receiver_drop"
              | _ -> "__va_sync_decref_free"
            in
            call_void e (Printf.sprintf "@%s(ptr %s)" helper state))
    | Hir.Ty_named _ when Mir.is_allocator_owner_ty ty -> (
        match owner_deinit_symbol e ty with
        | Some (symbol, Hir.Ty_void) ->
            call_void e (Printf.sprintf "@%s(ptr %s)" symbol ptr)
        | Some (symbol, _) ->
            call_discard_i64 e (Printf.sprintf "@%s(ptr %s)" symbol ptr)
        | None -> ())
    | Hir.Ty_named _ when finisher_symbol e ty <> None -> (
        match finisher_symbol e ty with
        | Some (_, symbol, fret, pointer_receiver) ->
            if pointer_receiver then
              if fret = Hir.Ty_void then
                call_void e (Printf.sprintf "@%s(ptr %s)" symbol ptr)
              else call_discard_i64 e (Printf.sprintf "@%s(ptr %s)" symbol ptr)
            else
              let value = load e (T.llvm_ty e.ctx ty) ptr in
              if fret = Hir.Ty_void then
                call_void e
                  (Printf.sprintf "@%s(%s %s)" symbol (T.llvm_ty e.ctx ty) value)
              else
                let r = fresh e in
                line e
                  (Printf.sprintf "  %s = call %s @%s(%s %s)" r
                     (T.llvm_ty e.ctx fret) symbol (T.llvm_ty e.ctx ty) value)
        | None -> ())
    | Hir.Ty_named path -> (
        match T.decl_of e.ctx path with
        | Some (Mir.Decl_struct (_, fields, layout, _)) ->
            let tys = List.map (fun (f : Hir.field) -> f.Hir.fty) fields in
            let offsets =
              if layout.Hir.lpacked then packed_offsets e tys
              else field_offsets e tys
            in
            List.iter2
              (fun field_ty off -> cleanup_value e (gep e ptr off) field_ty)
              tys offsets
        | Some (Mir.Decl_enum (_, _, _, variants)) ->
            let payload_align =
              List.fold_left
                (fun acc (v : Hir.variant) ->
                  max acc
                    (snd
                       (T.struct_size e.ctx
                          (List.map
                             (fun (f : Hir.field) -> f.Hir.fty)
                             v.Hir.vpayload))))
                4 variants
            in
            let base = gep e ptr (align_up 4 payload_align) in
            let tag = load e "i32" ptr in
            List.iteri
              (fun idx (v : Hir.variant) ->
                let tys =
                  List.map (fun (f : Hir.field) -> f.Hir.fty) v.Hir.vpayload
                in
                if List.exists (must_consume e) tys then (
                  let cond = fresh e in
                  line e
                    (Printf.sprintf "  %s = icmp eq i32 %s, %d" cond tag idx);
                  when_ e cond (fun () ->
                      List.iter2
                        (fun field_ty off ->
                          cleanup_value e (gep e base off) field_ty)
                        tys (field_offsets e tys))))
              variants
        | Some (Mir.Decl_alias (_, inner)) -> cleanup_value e ptr inner
        | None -> ())
    | Hir.Ty_tuple elems -> cleanup_fields e ptr elems
    | Hir.Ty_record fields ->
        cleanup_fields e ptr (List.map (fun (_, ty, _) -> ty) fields)
    | Hir.Ty_range inner -> cleanup_fields e ptr [ inner; inner ]
    | Hir.Ty_array (Some count, elem) ->
        let size, align = T.size_align e.ctx elem in
        let stride = align_up size align in
        let counter = fresh e in
        line e (Printf.sprintf "  %s = alloca i64" counter);
        line e (Printf.sprintf "  store i64 0, ptr %s" counter);
        let loop_label = fresh_label e "array" in
        let body_label = fresh_label e "array_body" in
        let done_label = fresh_label e "array_done" in
        line e (Printf.sprintf "  br label %%%s" loop_label);
        line e (loop_label ^ ":");
        e.cur_label <- loop_label;
        let idx = load e "i64" counter in
        let cond = fresh e in
        line e (Printf.sprintf "  %s = icmp ult i64 %s, %d" cond idx count);
        line e
          (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" cond body_label
             done_label);
        line e (body_label ^ ":");
        e.cur_label <- body_label;
        let byte_off = fresh e in
        line e (Printf.sprintf "  %s = mul i64 %s, %d" byte_off idx stride);
        let elem_ptr = fresh e in
        line e
          (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %s" elem_ptr ptr
             byte_off);
        cleanup_value e elem_ptr elem;
        let idx = load e "i64" counter in
        let next = fresh e in
        line e (Printf.sprintf "  %s = add i64 %s, 1" next idx);
        line e (Printf.sprintf "  store i64 %s, ptr %s" next counter);
        line e (Printf.sprintf "  br label %%%s" loop_label);
        line e (done_label ^ ":");
        e.cur_label <- done_label
    | Hir.Ty_optional inner ->
        let tag = load e "i8" ptr in
        let cond = fresh e in
        line e (Printf.sprintf "  %s = icmp ne i8 %s, 0" cond tag);
        let _, align = T.size_align e.ctx inner in
        when_ e cond (fun () ->
            cleanup_value e (gep e ptr (align_up 1 align)) inner)
    | Hir.Ty_error_union (payload, _) ->
        let tag = load e "i32" ptr in
        let cond = fresh e in
        line e (Printf.sprintf "  %s = icmp eq i32 %s, 0" cond tag);
        let _, align = T.size_align e.ctx payload in
        when_ e cond (fun () ->
            cleanup_value e (gep e ptr (align_up 4 align)) payload)
    | Hir.Ty_union members ->
        let payload_align =
          List.fold_left
            (fun acc ty -> max acc (snd (T.size_align e.ctx ty)))
            4 members
        in
        let base = gep e ptr (align_up 4 payload_align) in
        let tag = load e "i32" ptr in
        List.iteri
          (fun idx member ->
            if must_consume e member then (
              let cond = fresh e in
              line e (Printf.sprintf "  %s = icmp eq i32 %s, %d" cond tag idx);
              when_ e cond (fun () -> cleanup_value e base member)))
          members
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
    | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
    | Hir.Ty_array (None, _)
    | Hir.Ty_vec _ | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
    | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
        (* No value-carrying must-consume handle can hide in these
           shapes: the race checker rejects a handle under a slice or
           pointer at the spawn site, and a function type carries no
           obligation of its own. *)
        ()

and cleanup_fields e ptr tys =
  List.iter2
    (fun ty off -> cleanup_value e (gep e ptr off) ty)
    tys (field_offsets e tys)

let emit st ~arg_offsets ~capture_tys =
  let ctx = st.S.env.S.ctx in
  let any_arg =
    List.exists (fun (ty, _) -> T.must_consume_ty ctx ty) arg_offsets
  in
  let any_capture = List.exists (T.must_consume_ty ctx) capture_tys in
  if not (any_arg || any_capture) then None
  else
    let name =
      Printf.sprintf "__va_spawn_cleanup_%s_%d"
        (T.sanitize st.S.fn.Mir.fname)
        st.S.env.S.tramp_counter
    in
    let e =
      {
        ctx;
        local_fns = st.S.env.S.local_fns;
        buf = st.S.env.S.pending_defs;
        temp = 0;
        label = 0;
        cur_label = "entry";
      }
    in
    line e (Printf.sprintf "define internal void @%s(ptr %%state) {" name);
    line e "entry:";
    List.iter
      (fun (ty, off) -> cleanup_value e (gep e "%state" off) ty)
      arg_offsets;
    (if any_capture then
       let env_slot = gep e "%state" 61448 in
       let env = load e "ptr" env_slot in
       List.iter2
         (fun ty off -> cleanup_value e (gep e env off) ty)
         capture_tys
         (field_offsets e capture_tys));
    line e "  ret void";
    line e "}";
    Some name
