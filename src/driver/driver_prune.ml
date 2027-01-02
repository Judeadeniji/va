module Mir = Va_mir.Mir

let is_root (fn : Mir.fn) =
  fn.Mir.fname = "main"
  || String.starts_with ~prefix:"init." fn.Mir.fname
  || (fn.Mir.fextern <> None && fn.Mir.fhas_body)

(* Reference paths resolve to merged function names the same way
   codegen resolves them (see [resolve_local_name] in the emitter):
   the joined path, the path with a trusted-module marker stripped,
   or the NUL-joined path. *)
let candidates path =
  let joined = String.concat "." path in
  let stripped =
    match path with
    | head :: (_ :: _ as rest)
      when String.length head > 1 && (head.[0] = '_' || head.[0] = '\x00') ->
        String.concat "." (String.sub head 1 (String.length head - 1) :: rest)
    | _ -> joined
  in
  [ joined; stripped; String.concat "\x00" path ]

let prune_mir (m : Mir.module_) : Mir.module_ =
  let by_name = Hashtbl.create 256 in
  List.iter
    (fun (fn : Mir.fn) -> Hashtbl.replace by_name fn.Mir.fname fn)
    m.Mir.mfns;
  let reachable = Hashtbl.create 256 in
  let globals_used = Hashtbl.create 64 in
  let worklist = ref [] in
  let mark name =
    match Hashtbl.find_opt by_name name with
    | Some fn when not (Hashtbl.mem reachable name) ->
        Hashtbl.replace reachable name ();
        worklist := fn :: !worklist
    | Some _ | None -> ()
  in
  (* An unresolved reference (a method or template instantiation
     whose merged name differs from the reference spelling) keeps
     every function whose name could be the target. Keeping extra
     functions is safe; dropping a called one is not. *)
  let mark_reference path =
    match
      List.find_opt (fun name -> Hashtbl.mem by_name name) (candidates path)
    with
    | Some name -> mark name
    | None ->
        let joined = String.concat "." path in
        let last = match List.rev path with x :: _ -> x | [] -> joined in
        List.iter
          (fun (fn : Mir.fn) ->
            let name = fn.Mir.fname in
            if
              name = last
              || String.ends_with ~suffix:("." ^ last) name
              || String.starts_with ~prefix:(joined ^ "$") name
            then mark name)
          m.Mir.mfns
  in
  List.iter (fun fn -> if is_root fn then mark fn.Mir.fname) m.Mir.mfns;
  let rec drain () =
    match !worklist with
    | [] -> ()
    | fn :: rest ->
        worklist := rest;
        List.iter
          (fun (block : Mir.block) ->
            List.iter
              (fun (instr : Mir.instr) ->
                match instr.Mir.idesc with
                | Mir.Fn_ref path | Mir.Fn_value path -> mark_reference path
                | Mir.Closure (name, _) -> mark_reference [ name ]
                | Mir.Global_ref path ->
                    Hashtbl.replace globals_used (String.concat "." path) ()
                | Mir.Intrinsic ("drop_value", _, _, _) ->
                    (* Generated drop finishes an annotated element
                       through its receiver-only finisher, which no
                       call site names: keep every finisher function
                       in the program reachable from a drop. Keeping
                       an extra finisher is safe; dropping a called
                       one would leak the element. *)
                    List.iter
                      (fun (candidate : Mir.fn) ->
                        let last =
                          match
                            List.rev
                              (String.split_on_char '.' candidate.Mir.fname)
                          with
                          | segment :: _ -> segment
                          | [] -> candidate.Mir.fname
                        in
                        match String.split_on_char '$' last with
                        | owner :: method_name :: _
                          when List.length candidate.Mir.fparams = 1
                               && List.exists
                                    (fun (d : Va_hir.Hir.must_consume_decl) ->
                                      match d.mc_path with
                                      | [ _; decl_name ] ->
                                          decl_name = owner
                                          && List.mem method_name d.mc_finishers
                                      | _ -> false)
                                    m.Mir.mmust_consume ->
                            mark candidate.Mir.fname
                        | _ -> ())
                      m.Mir.mfns
                | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _
                | Mir.Load _ | Mir.Store _ | Mir.Load_ptr _ | Mir.Store_ptr _
                | Mir.Addr_of _ | Mir.Field_addr _ | Mir.Index_addr _
                | Mir.Binary _ | Mir.Unary _ | Mir.Call _ | Mir.Intrinsic _
                | Mir.Convert _ | Mir.Aggregate _ | Mir.Extract _
                | Mir.Make_optional _ | Mir.Make_error_union _ | Mir.Is_error _
                | Mir.Unwrap_error _ | Mir.Is_null _ | Mir.Unwrap_optional _
                | Mir.Make_slice _ | Mir.Slice_len _ | Mir.Bounds_check _
                | Mir.Utf8_boundary_check _ | Mir.Make_range _ | Mir.Asm _
                | Mir.Discriminant _ | Mir.Defer_mark _ ->
                    ())
              block.Mir.binstrs)
          fn.Mir.fblocks;
        drain ()
  in
  drain ();
  {
    m with
    Mir.mfns =
      List.filter (fun fn -> Hashtbl.mem reachable fn.Mir.fname) m.Mir.mfns;
    mglobals =
      List.filter
        (fun (g : Mir.global) ->
          Hashtbl.mem globals_used g.Mir.gname
          || Hashtbl.mem reachable ("init." ^ g.Mir.gname))
        m.Mir.mglobals;
  }

(* --- IR-level pruning of unreferenced runtime definitions --- *)

type chunk = { name : string option; prunable : bool; text : string }

let name_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_' || c = '.' || c = '$' || c = '-'

let references text =
  let refs = ref [] in
  let n = String.length text in
  let i = ref 0 in
  while !i < n do
    if text.[!i] = '@' && !i + 1 < n && name_char text.[!i + 1] then (
      let j = ref (!i + 1) in
      while !j < n && name_char text.[!j] do
        incr j
      done;
      refs := String.sub text (!i + 1) (!j - !i - 1) :: !refs;
      i := !j)
    else incr i
  done;
  !refs

let defined_name line =
  (* [define ... @name(...)] or [@name = ...] *)
  let n = String.length line in
  let rec find i =
    if i >= n then None
    else if line.[i] = '@' && i + 1 < n && name_char line.[i + 1] then (
      let j = ref (i + 1) in
      while !j < n && name_char line.[!j] do
        incr j
      done;
      Some (String.sub line (i + 1) (!j - i - 1)))
    else find (i + 1)
  in
  find 0

let prunable_name name =
  (String.starts_with ~prefix:"__va_" name
  || String.starts_with ~prefix:"va." name)
  && name <> "__va_start" && name <> "__va_main_entry"

let chunks_of_ir ir =
  let lines = String.split_on_char '\n' ir in
  let rec go acc = function
    | [] -> List.rev acc
    | line :: rest when String.starts_with ~prefix:"define " line ->
        let rec collect body = function
          | [] -> (List.rev body, [])
          | "}" :: rest -> (List.rev ("}" :: body), rest)
          | l :: rest -> collect (l :: body) rest
        in
        let body, rest = collect [ line ] rest in
        let name = defined_name line in
        let prunable =
          match name with
          | Some name ->
              prunable_name name
              && not (String.starts_with ~prefix:"define weak" line)
          | None -> false
        in
        go
          ({ name; prunable; text = String.concat "\n" body ^ "\n" } :: acc)
          rest
    | line :: rest ->
        let name, prunable =
          if String.starts_with ~prefix:"@" line then
            match defined_name line with
            | Some name -> (Some name, prunable_name name)
            | None -> (None, false)
          else (None, false)
        in
        go ({ name; prunable; text = line ^ "\n" } :: acc) rest
  in
  go [] lines

let prune_ir ir =
  let chunks = chunks_of_ir ir in
  let referenced = Hashtbl.create 512 in
  List.iter
    (fun chunk ->
      if not chunk.prunable then
        List.iter
          (fun name -> Hashtbl.replace referenced name ())
          (references chunk.text))
    chunks;
  let rec propagate () =
    let grew = ref false in
    List.iter
      (fun chunk ->
        match chunk.name with
        | Some name when chunk.prunable && Hashtbl.mem referenced name ->
            List.iter
              (fun ref_name ->
                if not (Hashtbl.mem referenced ref_name) then (
                  Hashtbl.replace referenced ref_name ();
                  grew := true))
              (references chunk.text)
        | Some _ | None -> ())
      chunks;
    if !grew then propagate ()
  in
  propagate ();
  let buf = Buffer.create (String.length ir) in
  List.iter
    (fun chunk ->
      let keep =
        (not chunk.prunable)
        ||
        match chunk.name with
        | Some name -> Hashtbl.mem referenced name
        | None -> true
      in
      if keep then Buffer.add_string buf chunk.text)
    chunks;
  Buffer.contents buf
