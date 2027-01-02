open Typeck_generic_state
open Typeck_container_identity
module Ast = Va_syntax.Ast

type handle = { display : string; file_child : bool; noun : string }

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

let primitives =
  [
    "bool";
    "char";
    "error";
    "f32";
    "f64";
    "i8";
    "i16";
    "i32";
    "i64";
    "i128";
    "isize";
    "never";
    "str";
    "type";
    "u8";
    "u16";
    "u32";
    "u64";
    "u128";
    "usize";
    "void";
  ]

let known_name st name =
  List.mem name primitives
  || List.mem_assoc name st.structs
  || List.mem_assoc name st.aliases
  || decl_members st [ name ] <> None
  || List.exists (fun (t : template) -> t.tname = name) st.templates

(* A type argument that is, or contains, an unresolved type parameter
   is not concrete: generic definitions are accepted and the check
   fires at the concrete instantiation. An unknown bare name is
   treated the same way; it is diagnosed elsewhere. *)
let rec contains_unresolved st (ty : Ast.ty) =
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> not (known_name st id.name)
  | Ast.Ty_name _ -> false
  | Ast.Ty_applied (_, args) -> List.exists (contains_unresolved st) args
  | Ast.Ty_optional inner
  | Ast.Ty_pointer inner
  | Ast.Ty_many_pointer inner
  | Ast.Ty_sentinel_pointer (_, inner)
  | Ast.Ty_slice (_, inner)
  | Ast.Ty_array (_, inner) ->
      contains_unresolved st inner
  | Ast.Ty_tuple members | Ast.Ty_union members ->
      List.exists (contains_unresolved st) members
  | Ast.Ty_record fields ->
      List.exists (fun (f : Ast.field) -> contains_unresolved st f.fty) fields
  | Ast.Ty_error | Ast.Ty_fn _ | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid
    ->
      false

(* Find a must-consume handle contained in [ty] at any depth. In
   [file_child_only] mode only [fs.File] and [process.Child] count,
   wherever they are nested. Containment is structural and mirrors
   the MIR must-consume predicate: optionals, arrays, slices, tuples,
   records, unions, and named struct, enum, alias, and generic
   instantiation declarations are walked; pointers and function
   types are not. *)
(* The written form of a handle type, unless it arrived through a
   canonical identity segment, in which case the package-qualified
   name is the readable form. *)
let handle_display st pkg last (ty : Ast.ty) =
  let pretty = pretty_ty st ty in
  if
    String.contains pretty '/'
    || String.contains pretty '\x00'
    || String.contains pretty '$'
  then pkg ^ "." ^ last
  else pretty

let rec find_handle st file_child_only seen (ty : Ast.ty) : handle option =
  let find = find_handle st file_child_only seen in
  let find_all tys = List.find_map find tys in
  match ty.tdesc with
  | Ast.Ty_optional inner | Ast.Ty_slice (_, inner) | Ast.Ty_array (_, inner) ->
      find inner
  | Ast.Ty_tuple members | Ast.Ty_union members -> find_all members
  | Ast.Ty_record fields ->
      find_all (List.map (fun (f : Ast.field) -> f.fty) fields)
  | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ | Ast.Ty_sentinel_pointer _
  | Ast.Ty_fn _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid
    ->
      None
  | Ast.Ty_applied (path, args) ->
      let names = List.map (fun i -> i.Ast.name) path in
      let last = last_name names in
      let pkg = path_pkg st names in
      if pkg = Some "thread" && last = "JoinHandle" then
        if file_child_only then find_all args
        else
          Some
            {
              display = handle_display st "thread" "JoinHandle" ty;
              file_child = false;
              noun = "thread handle";
            }
      else if is_annotated st names then
        if file_child_only && not (is_user_annotated st names) then
          find_all args
        else
          Some
            {
              display = pretty_ty st ty;
              file_child = is_user_annotated st names;
              noun = "handle";
            }
      else if pkg = Some "sync" && List.mem last sync_handle_bases then
        if file_child_only then find_all args
        else
          Some
            { display = pretty_ty st ty; file_child = false; noun = "handle" }
      else if
        pkg = Some "sync"
        && List.mem last [ "Channel"; "UnboundedChannel" ]
        && not file_child_only
      then
        (* A channel pair is not itself a must-consume handle, and a
           lawful payload is finished when a queued value is dropped;
           an unlawful payload formation is rejected on its own. *)
        None
      else find_all args
  | Ast.Ty_name path -> (
      let names = List.map (fun i -> i.Ast.name) path in
      let last = last_name names in
      let base = base_name last in
      let pkg = path_pkg st names in
      let bare_handle display noun =
        if file_child_only then None
        else Some { display; file_child = false; noun }
      in
      if
        is_annotated st names
        && not
             (pkg = Some "fs"
              && List.mem last [ "File"; "FileReader"; "FileWriter" ]
             || (pkg = Some "process" && last = "Child"))
      then
        if file_child_only && not (is_user_annotated st names) then
          (* Stdlib annotated payloads keep their existing rules;
             walk inside for a file or child. *)
          match decl_members st names with
          | Some members -> find_all members
          | None -> None
        else
          Some
            {
              display = pretty_ty st ty;
              file_child = is_user_annotated st names;
              noun = "handle";
            }
      else if annotated_instantiation st last <> None then
        let template, args = Option.get (annotated_instantiation st last) in
        let user = template_pkg template = None in
        if file_child_only && not user then find_all args
        else
          Some
            {
              display =
                (match
                   List.find_opt
                     (fun (name, _, _) -> name = last)
                     st.instantiations
                 with
                | Some (_, display, _) -> display
                | None -> pretty_ty st ty);
              file_child = user;
              noun = "handle";
            }
      else if pkg = Some "collections" && last = "Bytes" then
        (* [Bytes] is an alias for the annotated [List(u8)], so it
           inherits the obligation; [FixedBytes] does not. *)
        if file_child_only then None
        else
          Some
            {
              display = handle_display st "collections" "Bytes" ty;
              file_child = false;
              noun = "handle";
            }
      else if pkg = Some "fs" && last = "File" then
        Some
          {
            display = handle_display st "fs" "File" ty;
            file_child = true;
            noun = "file";
          }
      else if pkg = Some "fs" && last = "FileReader" then
        Some
          {
            display = handle_display st "fs" "FileReader" ty;
            file_child = true;
            noun = "file reader";
          }
      else if pkg = Some "fs" && last = "FileWriter" then
        Some
          {
            display = handle_display st "fs" "FileWriter" ty;
            file_child = true;
            noun = "file writer";
          }
      else if pkg = Some "process" && last = "Child" then
        Some
          {
            display = handle_display st "process" "Child" ty;
            file_child = true;
            noun = "child process";
          }
      else if
        pkg = Some "mem"
        && List.mem last [ "Gpa"; "Fixed"; "Arena"; "DebugAllocator" ]
        || (pkg = Some "testing" && last = "FailingAllocator")
      then
        bare_handle
          (handle_display st
             (match pkg with
             | Some "mem" -> "mem.heap"
             | Some p -> p
             | None -> "mem.heap")
             last ty)
          "allocator owner"
      else if pkg = Some "backdrop" && last = "CancelSource" then
        bare_handle
          (handle_display st "backdrop" "CancelSource" ty)
          "cancel source"
      else if pkg = Some "backdrop" && last = "OwnedBackdrop" then
        bare_handle
          (handle_display st "backdrop" "OwnedBackdrop" ty)
          "owned backdrop"
      else if
        List.mem base sync_handle_bases
        && (pkg = Some "sync" || String.contains last '$')
      then
        if file_child_only then
          (* The payload of a sync handle may itself hold a file or
             child, for example [Mutex(fs.File)] sent over a channel. *)
          match List.assoc_opt last st.struct_insts with
          | Some (_, args) -> find_all args
          | None -> None
        else
          let display =
            match List.assoc_opt last st.struct_insts with
            | Some (_, args) ->
                "sync." ^ base ^ "("
                ^ String.concat ", " (List.map (pretty_ty st) args)
                ^ ")"
            | None -> pretty_ty st ty
          in
          Some { display; file_child = false; noun = "handle" }
      else if List.mem last seen then None
      else
        let seen = last :: seen in
        let find = find_handle st file_child_only seen in
        let find_all tys = List.find_map find tys in
        match List.assoc_opt last st.aliases with
        | Some target -> find target
        | None -> (
            match List.assoc_opt last st.structs with
            | Some fields ->
                find_all (List.map (fun (f : Ast.field) -> f.fty) fields)
            | None -> (
                match decl_members st names with
                | Some members -> find_all members
                | None -> (
                    match List.assoc_opt last st.struct_insts with
                    | Some (_, args) -> find_all args
                    | None -> None))))

let find_handle st file_child_only ty = find_handle st file_child_only [] ty

(* Container ownership: an element type is admitted when container
   teardown can finish it exactly once. That is a must-consume
   handle with a receiver-only finisher (a nested owning container,
   a string, a sync handle, a user handle annotated with
   [#[must_consume]]), a file or stream (closed), a child process
   (killed and reaped), a join handle whose result holds no handle
   (detached), and plain data. Teardown, replacement, removal,
   clear, queued discard, and payload deinit then finish each
   element exactly once, and removal transfers it to the caller
   instead. What teardown cannot finish stays rejected: a handle
   retained in an optional, error union, or unannotated aggregate
   (an annotated aggregate is itself a must-consume element and is
   admitted; an unannotated one containing a handle is not), a
   handle under a slice or in an array, an allocator owner, a join
   handle whose result holds a handle, a handle whose finishers all
   need arguments beyond the receiver, and any handle in fixed
   storage, a map key, or a payload that is copied out on read. *)
type rejection = { rhandle : handle; rreason : string }

let annotated_decl st names =
  let last = last_name names in
  let canonical = resolve_prefix st names in
  List.find_opt
    (fun (d : Hir.must_consume_decl) ->
      match d.mc_path with
      | [ decl_module; decl_name ] ->
          decl_name = base_name last
          && (decl_module = canonical
             || (match pkg_of_identity decl_module with
               | Some pkg ->
                   pkg = canonical || Some pkg = pkg_of_identity canonical
               | None -> false)
             || (List.length names = 1 && Some decl_module = st.current_module)
             )
      | _ -> false)
    st.must_consume_decls

(* A finisher teardown can call with only the receiver: its display
   signature has one parameter. *)
let receiver_only_finisher (d : Hir.must_consume_decl) =
  let param_count sig_ =
    match String.index_opt sig_ '(' with
    | None -> 99
    | Some open_ ->
        let depth = ref 0 in
        let commas = ref 0 in
        let empty = ref true in
        let i = ref open_ in
        while !i < String.length sig_ && (!depth > 0 || !i = open_) do
          (match sig_.[!i] with
          | '(' ->
              depth := !depth + 1;
              if !i > open_ then empty := false
          | ')' -> depth := !depth - 1
          | ',' when !depth = 1 -> commas := !commas + 1
          | ' ' | '\t' -> ()
          | _ -> empty := false);
          i := !i + 1
        done;
        if !empty then 0 else !commas + 1
  in
  List.exists2
    (fun _finisher sig_ -> param_count sig_ = 1)
    d.mc_finishers d.mc_finisher_sigs

(* For a generic annotated element, the receiver-only finisher must
   also be instantiable at these type arguments, or generated drop
   would have no finisher to call. *)
let finisher_instantiable st owner args (d : Hir.must_consume_decl) =
  args = []
  || List.exists
       (fun finisher ->
         List.exists
           (fun (t : template) ->
             t.tname = owner ^ "$" ^ finisher
             && List.length t.ttype_params = List.length args
             &&
             let value_params =
               List.filter
                 (fun (p : Ast.param) ->
                   match p.pty with
                   | Some ty -> not (is_type_ty ty)
                   | None -> true)
                 t.tsig.params
             in
             List.length value_params = 1)
           st.templates)
       d.mc_finishers

let rec find_undroppable st seen (ty : Ast.ty) : rejection option =
  let find = find_undroppable st seen in
  let find_all tys = List.find_map find tys in
  let reject handle reason = Some { rhandle = handle; rreason = reason } in
  let retained inner =
    match find_handle st false inner with
    | Some handle -> reject handle "retained"
    | None -> None
  in
  match ty.tdesc with
  | Ast.Ty_optional inner -> retained inner
  | Ast.Ty_union members ->
      (* An error union retaining a handle, or a plain union holding
         one: teardown cannot know which member is present. *)
      if List.exists (fun m -> find_handle st false m <> None) members then
        retained ty
      else None
  | Ast.Ty_tuple _ | Ast.Ty_record _ -> (
      let members =
        match ty.tdesc with
        | Ast.Ty_tuple members -> members
        | Ast.Ty_record fields -> List.map (fun (f : Ast.field) -> f.fty) fields
        | _ -> []
      in
      match List.find_map (find_handle st false) members with
      | Some handle -> reject handle "aggregate"
      | None -> None)
  | Ast.Ty_array (_, inner) -> (
      match find_handle st false inner with
      | Some handle -> reject handle "aggregate"
      | None -> None)
  | Ast.Ty_slice (_, inner) -> (
      match find_handle st false inner with
      | Some handle -> reject handle "slice"
      | None -> None)
  | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ | Ast.Ty_sentinel_pointer _
  | Ast.Ty_fn _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid
    ->
      None
  | Ast.Ty_applied (path, args) -> (
      let names = List.map (fun i -> i.Ast.name) path in
      let last = last_name names in
      let pkg = path_pkg st names in
      if pkg = Some "thread" && last = "JoinHandle" then
        match List.find_map (find_handle st false) args with
        | Some handle -> reject handle "join_result"
        | None -> None
      else if pkg = Some "collections" && last = "Map" then
        match args with
        | key :: value :: _ -> (
            match find_handle st false key with
            | Some handle -> reject handle "key"
            | None -> find value)
        | _ -> find_all args
      else if pkg = Some "collections" && last = "Entry" then
        match args with
        | key :: value :: _ -> (
            match find_handle st false key with
            | Some handle -> reject handle "key"
            | None -> find value)
        | _ -> find_all args
      else if
        pkg = Some "collections" && List.mem last [ "FixedList"; "FixedMap" ]
      then
        match List.find_map (find_handle st false) args with
        | Some handle -> reject handle "fixed"
        | None -> None
      else if
        pkg = Some "sync" && List.mem last [ "OnceValue"; "Frozen"; "View" ]
      then
        match List.find_map (find_handle st false) args with
        | Some handle -> reject handle "copyout_payload"
        | None -> None
      else
        match annotated_decl st names with
        | Some decl ->
            if not (receiver_only_finisher decl) then
              match find_handle st false ty with
              | Some handle -> reject handle "finisher"
              | None -> find_all args
            else if not (finisher_instantiable st last args decl) then
              match find_handle st false ty with
              | Some handle -> reject handle "finisher"
              | None -> find_all args
            else find_all args
        | None -> (
            (* An unannotated generic aggregate containing a handle
               is retained storage, however droppable the handle. *)
            match List.find_map (find_handle st false) args with
            | Some handle -> reject handle "aggregate"
            | None -> None))
  | Ast.Ty_name path -> (
      let names = List.map (fun i -> i.Ast.name) path in
      let last = last_name names in
      let base = base_name last in
      let pkg = path_pkg st names in
      if
        (pkg = Some "fs" && List.mem last [ "File"; "FileReader"; "FileWriter" ])
        || (pkg = Some "process" && last = "Child")
      then None
      else if
        pkg = Some "mem"
        && List.mem last [ "Gpa"; "Fixed"; "Arena"; "DebugAllocator" ]
        || (pkg = Some "testing" && last = "FailingAllocator")
      then
        match find_handle st false ty with
        | Some handle -> reject handle "owner"
        | None -> None
      else if pkg = Some "collections" && last = "Bytes" then None
      else
        match annotated_instantiation st last with
        | Some (template, args) -> (
            let owner = base_name template.tname in
            let tpkg = template_pkg template in
            if tpkg = Some "collections" && owner = "Map" then
              match args with
              | key :: value :: _ -> (
                  match find_handle st false key with
                  | Some handle -> reject handle "key"
                  | None -> find value)
              | _ -> find_all args
            else if
              tpkg = Some "sync"
              && List.mem owner [ "OnceValue"; "Frozen"; "View" ]
            then
              match List.find_map (find_handle st false) args with
              | Some handle -> reject handle "copyout_payload"
              | None -> None
            else
              match
                List.find_opt
                  (fun (d : Hir.must_consume_decl) ->
                    match d.mc_path with
                    | [ _; decl_name ] -> decl_name = owner
                    | _ -> false)
                  st.must_consume_decls
              with
              | Some decl
                when receiver_only_finisher decl
                     && finisher_instantiable st owner args decl ->
                  find_all args
              | Some _ -> (
                  match find_handle st false ty with
                  | Some handle -> reject handle "finisher"
                  | None -> find_all args)
              | None -> find_all args)
        | None -> (
            match annotated_decl st names with
            | Some decl -> (
                if receiver_only_finisher decl then None
                else
                  match find_handle st false ty with
                  | Some handle -> reject handle "finisher"
                  | None -> None)
            | None -> (
                if
                  List.mem base sync_handle_bases
                  && (pkg = Some "sync" || String.contains last '$')
                then
                  match List.assoc_opt last st.struct_insts with
                  | Some (_, args) ->
                      if List.mem base [ "OnceValue"; "Frozen"; "View" ] then
                        match List.find_map (find_handle st false) args with
                        | Some handle -> reject handle "copyout_payload"
                        | None -> None
                      else find_all args
                  | None -> None
                else if List.mem last seen then None
                else
                  let seen = last :: seen in
                  let find = find_undroppable st seen in
                  match List.assoc_opt last st.aliases with
                  | Some target -> find target
                  | None -> (
                      match List.assoc_opt last st.structs with
                      | Some fields -> (
                          match
                            List.find_map (find_handle st false)
                              (List.map (fun (f : Ast.field) -> f.fty) fields)
                          with
                          | Some handle -> reject handle "aggregate"
                          | None -> None)
                      | None -> (
                          match decl_members st names with
                          | Some members -> (
                              match
                                List.find_map (find_handle st false) members
                              with
                              | Some handle -> reject handle "aggregate"
                              | None -> None)
                          | None -> (
                              match List.assoc_opt last st.struct_insts with
                              | Some (_, args) -> (
                                  match
                                    List.find_map (find_handle st false) args
                                  with
                                  | Some handle -> reject handle "aggregate"
                                  | None -> None)
                              | None -> None))))))

let find_undroppable st ty = find_undroppable st [] ty
