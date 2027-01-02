open Typeck_generic_state
module Ast = Va_syntax.Ast

(* Canonical standard library identity: an entry module carries the
   package name itself, an implementation module under [src/] carries
   its file path. Both spellings, and the [.pkg.<hash>] segment form
   generic instantiations produce, name the same package. *)
let stdlib_pkgs =
  [
    "backdrop";
    "collections";
    "debug";
    "fmt";
    "fs";
    "io";
    "math";
    "mem";
    "os";
    "process";
    "string";
    "sync";
    "sys";
    "testing";
    "thread";
    "time";
  ]

let pkg_of_identity identity =
  let identity =
    if String.length identity > 0 && identity.[0] = '\x00' then
      String.sub identity 1 (String.length identity - 1)
    else identity
  in
  if List.mem identity stdlib_pkgs then Some identity
  else
    let segments = String.split_on_char '/' identity in
    let rec after_stdlib = function
      | "stdlib" :: pkg :: _ when List.mem pkg stdlib_pkgs -> Some pkg
      | _ :: rest -> after_stdlib rest
      | [] -> None
    in
    match segments with
    | pkg :: "src" :: _ :: _ when List.mem pkg stdlib_pkgs ->
        (* Canonical identity of an implementation module, nested
           ones included: [mem/src/heap/gpa.va] is [mem]. *)
        Some pkg
    | _ -> (
        match after_stdlib segments with
        | Some _ as pkg -> pkg
        | None -> (
            (* An implementation module reached through a standard library
               directory that is not spelled [stdlib] (for example a
               [VA_STDLIB_DIR] override): [collections/src/list.va] and
               [sync/lib.va] still name their package. *)
            match List.rev segments with
            | _file :: "src" :: pkg :: _ when List.mem pkg stdlib_pkgs ->
                Some pkg
            | ("lib.va" | "index.va") :: pkg :: _ when List.mem pkg stdlib_pkgs
              ->
                Some pkg
            | _ -> None))

let template_pkg (t : template) =
  match t.tmodule with
  | Some identity -> pkg_of_identity identity
  | None -> None

let template_is pkg name (t : template) =
  t.tname = name && template_pkg t = Some pkg

let template_in_package pkg (t : template) = template_pkg t = Some pkg

(* The module identity a written path prefix resolves to: an import
   alias, the defining template's import alias, an internal canonical
   segment, or the name as written when nothing resolves it. *)
let resolve_prefix st names =
  let take n xs =
    let rec go n = function
      | [] -> []
      | x :: rest -> if n <= 0 then [] else x :: go (n - 1) rest
    in
    go n xs
  in
  let alias_match =
    List.fold_left
      (fun best (prefix, canonical) ->
        let n = List.length prefix in
        if n > 0 && n < List.length names && take n names = prefix then
          match best with
          | Some (m, _) when m >= n -> best
          | _ -> Some (n, canonical)
        else best)
      None st.alias_paths
  in
  match alias_match with
  | Some (_, canonical) -> canonical
  | None -> (
      match names with
      | [] -> ""
      | first :: _ -> (
          let env_match =
            match st.env with
            | Some t -> List.assoc_opt first t.tenv_imports
            | None -> None
          in
          match env_match with
          | Some canonical -> canonical
          | None ->
              if String.length first > 0 && first.[0] = '\x00' then
                String.sub first 1 (String.length first - 1)
              else if String.starts_with ~prefix:"." first then
                (* [.fs.<hash>] mangled segment form. *)
                match String.split_on_char '.' first with
                | "" :: pkg :: _ -> pkg
                | _ -> first
              else if List.length names = 1 then
                match st.current_module with
                | Some canonical -> canonical
                | None -> first
              else first))

let path_pkg st names =
  let identity = resolve_prefix st names in
  match pkg_of_identity identity with
  | Some _ as pkg -> pkg
  | None ->
      (* Unresolved spelling: the written prefix itself is the only
         identity available, as in the MIR must-consume predicate. *)
      if List.mem identity stdlib_pkgs then Some identity else None

let last_name names = match List.rev names with x :: _ -> x | [] -> ""

let base_name name =
  match String.index_opt name '$' with
  | Some i -> String.sub name 0 i
  | None -> name

(* Member types of a named struct, enum, or alias declaration, by
   canonical identity first and bare name as the fallback the rest of
   the typechecker uses for declaration lookup. *)
let decl_members st names =
  let last = last_name names in
  let canonical = resolve_prefix st names in
  match List.assoc_opt (canonical ^ "\x00" ^ last) st.decl_tys with
  | Some _ as found -> found
  | None -> (
      match List.assoc_opt last st.decl_tys with
      | Some _ as found -> found
      | None ->
          List.find_map
            (fun (key, members) ->
              if String.ends_with ~suffix:("\x00" ^ last) key then Some members
              else None)
            st.decl_tys)

(* Annotated must-consume type named by a written path, resolved
   through import aliases to its defining module. *)
let is_annotated st names =
  let last = last_name names in
  let canonical = resolve_prefix st names in
  List.exists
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

let is_user_annotated st names =
  is_annotated st names
  && match path_pkg st names with Some _ -> false | None -> true

(* A generic instantiation reaches the gate under its mangled name
   ([List$<hash>]), which carries no module path: resolve it through
   the instantiation registry to its template and check the
   template against the annotated declarations. This is what makes
   [List(List(i32))] and [Map(i64, List(i32))] must-consume
   elements now that the owning containers are annotated. *)
let annotated_instantiation st last =
  match List.assoc_opt last st.struct_insts with
  | Some (key, args) -> (
      match template_of_key st key with
      | Some template
        when List.exists
               (fun (d : Hir.must_consume_decl) ->
                 match d.mc_path with
                 | [ decl_module; decl_name ] ->
                     decl_name = base_name template.tname
                     && (Some decl_module = template.tmodule
                        ||
                        match
                          ( pkg_of_identity decl_module,
                            Option.bind template.tmodule pkg_of_identity )
                        with
                        | Some a, Some b -> a = b
                        | _ -> false)
                 | _ -> false)
               st.must_consume_decls ->
          Some (template, args)
      | Some _ | None -> None)
  | None -> None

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

type formation = {
  pkg : string;
  name : string;
  file_child_only : bool;
  arity : int;
}

let formation_of_template (t : template) : formation option =
  match (template_pkg t, t.tname) with
  | Some "collections", (("List" | "FixedList") as name) ->
      Some { pkg = "collections"; name; file_child_only = false; arity = 1 }
  | Some "collections", (("Map" | "FixedMap" | "Entry") as name) ->
      Some { pkg = "collections"; name; file_child_only = false; arity = 2 }
  | ( Some "sync",
      (("Mutex" | "RwLock" | "OnceValue" | "Frozen" | "View") as name) ) ->
      Some { pkg = "sync"; name; file_child_only = false; arity = 1 }
  | ( Some "sync",
      (("Channel" | "UnboundedChannel" | "Sender" | "Receiver" | "SendError") as
       name) ) ->
      Some { pkg = "sync"; name; file_child_only = true; arity = 1 }
  | _ -> None

(* Display a type as the user wrote it. A nested container formation
   reaches the gate as its mangled instantiation name; the
   instantiation registry carries the written form. *)
let rec display_ty st (ty : Ast.ty) =
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> (
      match
        List.find_opt (fun (name, _, _) -> name = id.name) st.instantiations
      with
      | Some (_, display, _) -> display
      | None -> pretty_ty st ty)
  | Ast.Ty_optional inner -> "?" ^ display_ty st inner
  | Ast.Ty_slice (is_const, inner) ->
      (if is_const then "[]const " else "[]") ^ display_ty st inner
  | Ast.Ty_tuple members ->
      "[" ^ String.concat ", " (List.map (display_ty st) members) ^ "]"
  | Ast.Ty_union members ->
      String.concat " | " (List.map (display_ty st) members)
  | Ast.Ty_applied (path, args) ->
      String.concat "." (List.map (fun i -> i.Ast.name) path)
      ^ "("
      ^ String.concat ", " (List.map (display_ty st) args)
      ^ ")"
  | _ -> pretty_ty st ty

let container_display st (t : template) formation args =
  let prefix =
    if String.contains t.tdisplay '.' then t.tdisplay
    else formation.pkg ^ "." ^ formation.name
  in
  prefix ^ "(" ^ String.concat ", " (List.map (display_ty st) args) ^ ")"

let message st (t : template) formation args role arg handle =
  let container = container_display st t formation args in
  let arg_display = display_ty st arg in
  let contains =
    if arg_display = handle.display then ""
    else "`" ^ arg_display ^ "` contains `" ^ handle.display ^ "`, and "
  in
  let named =
    "Keep each handle in its own named binding, or in a struct or tuple with a \
     named field for each handle, and finish each one explicitly"
  in
  let body =
    match (formation.pkg, formation.name) with
    | "collections", ("List" | "FixedList") ->
        contains ^ "a list cannot preserve the obligation to finish each `"
        ^ handle.display
        ^ "` exactly once, so a handle could be forgotten inside the list or \
           copied out of it and finished twice. " ^ named
    | "collections", ("Map" | "FixedMap" | "Entry") ->
        let noun =
          if formation.name = "Entry" then "a map entry" else "a map"
        in
        contains ^ noun ^ " cannot preserve the obligation to finish each `"
        ^ handle.display ^ "` " ^ role
        ^ " exactly once, so a handle could be forgotten in the map, replaced \
           without being finished, or copied out and finished twice. " ^ named
    | "sync", ("Mutex" | "RwLock" | "OnceValue" | "Frozen" | "View") ->
        let noun =
          match formation.name with
          | "Mutex" -> "the mutex"
          | "RwLock" -> "the read-write lock"
          | "OnceValue" -> "the once value"
          | "Frozen" -> "the frozen value"
          | _ -> "the view"
        in
        contains
        ^ "the payload is copied out when it is read and discarded when " ^ noun
        ^ " is deinitialized, so it cannot preserve the obligation to finish \
           each `" ^ handle.display
        ^ "` exactly once. Keep the handle in its own named binding and finish \
           it explicitly, and share plain data through " ^ noun ^ " instead"
    | _ ->
        contains ^ "a " ^ handle.noun
        ^ " left queued when the receiver closes would be discarded without \
           being finished, and a " ^ handle.noun
        ^ " returned in a send error could be forgotten, so the channel cannot \
           preserve the obligation to finish each `" ^ handle.display
        ^ "` exactly once. Keep each handle in its own named binding and \
           finish it explicitly"
  in
  "`" ^ container ^ "` is not supported yet: " ^ body

(* The span a diagnostic lands on: the formation or call as written,
   or, inside a generic instantiation, the outermost user call that
   caused the concrete instantiation. *)
let effective_span st span =
  match st.env with
  | None -> span
  | Some _ -> (
      match List.rev st.span_stack with
      | outermost :: _ -> outermost
      | [] -> span)

let env_is_stdlib st =
  match st.env with Some t -> template_pkg t <> None | None -> false

let report st (t : template) formation args span ~backstop =
  let roles =
    match formation.name with
    | "Map" | "FixedMap" | "Entry" -> [ "key"; "value" ]
    | "Mutex" | "RwLock" | "OnceValue" | "Frozen" | "View" -> [ "payload" ]
    | _ -> [ "element" ]
  in
  let span = effective_span st span in
  List.iteri
    (fun i arg ->
      if i < formation.arity && not (contains_unresolved st arg) then
        match find_handle st formation.file_child_only arg with
        | None -> ()
        | Some handle ->
            let role =
              match List.nth_opt roles i with Some r -> r | None -> "element"
            in
            let key =
              formation.pkg ^ "." ^ formation.name ^ "("
              ^ String.concat "$" (List.map encode_ty args)
              ^ "):" ^ role
            in
            let args_key = String.concat "$" (List.map encode_ty args) in
            let already =
              List.exists (fun (k, _, _) -> k = key) st.reported_formations
            in
            let same_span =
              List.exists
                (fun (k, s, _) -> k = key && s = span)
                st.reported_formations
            in
            let constituent =
              (* A formation reached through a generic instantiation
                 that was already reported, whether written by the
                 user or reported at an earlier call, is the same
                 rejection. A formation inside a standard library
                 signature, such as [Entry(K, V)] inside
                 [FixedMap(K, V).on_buf] or [Sender(T)] inside
                 [Channel(T).init_page], is likewise the rejection
                 the operation or the written formation already
                 reported for these type arguments. *)
              (st.env <> None && already)
              || env_is_stdlib st
                 && List.exists
                      (fun (_, _, a) -> a = args_key)
                      st.reported_formations
            in
            if same_span || constituent || (backstop && already) then ()
            else (
              st.reported_formations <-
                (key, span, args_key) :: st.reported_formations;
              let diag =
                Va_base.Diagnostic.error ~code:"E0517" ~span
                  (message st t formation args role arg handle)
              in
              if
                not
                  (List.exists
                     (fun (d : Va_base.Diagnostic.t) ->
                       d.code = diag.code && d.message = diag.message
                       && d.span = diag.span)
                     st.diags)
              then st.diags <- diag :: st.diags))
    args

(* Allocating heap storage for a resource handle is the formation
   half of heap slice and pointer storage: the allocation itself
   creates a place a handle can be retained where no tracked
   obligation exists. The store half is rejected in MIR flow
   checking. Only [fs.File] and [process.Child] count here; other
   must-consume handles keep their existing storage rules. *)
let alloc_formation_names =
  [
    "alloc_slice";
    "alloc_slice_init";
    "alloc_slice_uninit";
    "create";
    "create_init";
    "create_uninit";
  ]

let check_alloc_formation st (t : template) args span =
  if template_pkg t = Some "mem" && List.mem t.tname alloc_formation_names then
    match args with
    | arg :: _ when not (contains_unresolved st arg) -> (
        match
          match find_handle st false arg with
          | Some handle
            when handle.file_child || handle.noun = "allocator owner" ->
              Some handle
          | _ -> None
        with
        | Some handle ->
            let span = effective_span st span in
            let key = "mem." ^ t.tname ^ "(" ^ encode_ty arg ^ ")" in
            if
              not
                (List.exists (fun (k, _, _) -> k = key) st.reported_formations)
            then (
              st.reported_formations <-
                (key, span, encode_ty arg) :: st.reported_formations;
              let diag =
                Va_base.Diagnostic.error ~code:"E0518" ~span
                  ("allocating heap storage for `" ^ handle.display
                 ^ "` is not supported yet: heap slice or pointer storage \
                    cannot preserve the obligation to finish the handle \
                    exactly once, so it could be forgotten there or copied out \
                    and finished twice. Keep the handle in its own named \
                    binding and finish it explicitly")
              in
              if
                not
                  (List.exists
                     (fun (d : Va_base.Diagnostic.t) ->
                       d.code = diag.code && d.message = diag.message
                       && d.span = diag.span)
                     st.diags)
              then st.diags <- diag :: st.diags)
        | None -> ())
    | _ -> ()

let check_formation st (t : template) args span =
  check_alloc_formation st t args span;
  match formation_of_template t with
  | Some formation -> report st t formation args span ~backstop:false
  | None -> ()

(* Container and payload operations, by canonical defining module and
   owner. The type arguments of the operation template start with the
   container's own arguments; extra arguments, such as the result
   type of [Mutex.with], are not payload. *)
let check_operation st (t : template) args span =
  check_alloc_formation st t args span;
  match String.split_on_char '$' t.tname with
  | [ owner; _method ] -> (
      let owner_template = { t with tname = owner } in
      match formation_of_template owner_template with
      | None -> ()
      | Some formation ->
          let args =
            match (formation.name, _method, args) with
            | "FixedMap", "str_on_buf", [ v ] -> [ ty_name "str" span; v ]
            | "FixedMap", "int_on_buf", [ v ] -> [ ty_name "i64" span; v ]
            | _ ->
                let rec take n = function
                  | [] -> []
                  | x :: rest -> if n <= 0 then [] else x :: take (n - 1) rest
                in
                take formation.arity args
          in
          if List.length args = formation.arity then
            report st owner_template formation args span ~backstop:true)
  | _ -> ()

let rec ast_of_hir_ty (ty : Hir.ty) : Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = Va_base.Span.dummy } in
  match ty with
  | Hir.Ty_named path ->
      mk (Ast.Ty_name (List.map (fun n -> ident n Va_base.Span.dummy) path))
  | Hir.Ty_join_handle inner ->
      mk
        (Ast.Ty_applied
           ( [
               ident "thread" Va_base.Span.dummy;
               ident "JoinHandle" Va_base.Span.dummy;
             ],
             [ ast_of_hir_ty inner ] ))
  | Hir.Ty_optional inner -> mk (Ast.Ty_optional (ast_of_hir_ty inner))
  | Hir.Ty_pointer inner -> mk (Ast.Ty_pointer (ast_of_hir_ty inner))
  | Hir.Ty_many_pointer inner -> mk (Ast.Ty_many_pointer (ast_of_hir_ty inner))
  | Hir.Ty_sentinel_pointer (_, inner) ->
      mk (Ast.Ty_sentinel_pointer (None, ast_of_hir_ty inner))
  | Hir.Ty_slice (inner, is_const) ->
      mk (Ast.Ty_slice (is_const, ast_of_hir_ty inner))
  | Hir.Ty_array (_, inner) | Hir.Ty_vec (inner, _) | Hir.Ty_range inner ->
      mk (Ast.Ty_tuple [ ast_of_hir_ty inner ])
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      mk (Ast.Ty_tuple (List.map ast_of_hir_ty members))
  | Hir.Ty_record fields ->
      mk (Ast.Ty_tuple (List.map (fun (_, t, _) -> ast_of_hir_ty t) fields))
  | Hir.Ty_error_union (inner, _) -> ast_of_hir_ty inner
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      mk Ast.Ty_invalid
