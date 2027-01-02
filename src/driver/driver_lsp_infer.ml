open Va_base
module A = Va_syntax.Ast
module H = Va_hir.Hir
open Driver_lsp_decls
open Driver_lsp_resolve

(* See the .mli for the contract. The syntactic resolver runs first
   because it works in broken files; the HIR probe only runs when the
   receiver's type is inferred in a shape syntax cannot name (a string
   literal binding, a for-loop variable, a destructured element, a
   method call result, an anonymous record). *)

type members =
  | Decls of decl list * (string * string) list
  | Builtin_len of string
  | Record_fields of (string * string) list
  | Tuple_indices of (string * string) list

let substitute subst text =
  match subst with
  | [] -> text
  | _ ->
      let n = String.length text in
      let buffer = Buffer.create (n + 16) in
      let rec go i =
        if i < n then
          if Driver_lsp_pos.is_word_char text.[i] then (
            let j = ref i in
            while !j < n && Driver_lsp_pos.is_word_char text.[!j] do
              incr j
            done;
            let word = String.sub text i (!j - i) in
            (* A type parameter's own declaration ([T: type]) keeps
               its name: substituting it would read [i32: type],
               which names no parameter the user can write. *)
            let declares_type_param =
              let k = ref !j in
              while !k < n && text.[!k] = ' ' do
                incr k
              done;
              !k + 6 <= n
              && String.sub text !k 6 = ": type"
              && (!k + 6 = n || not (Driver_lsp_pos.is_word_char text.[!k + 6]))
            in
            Buffer.add_string buffer
              (if declares_type_param then word
               else Option.value (List.assoc_opt word subst) ~default:word);
            go !j)
          else (
            Buffer.add_char buffer text.[i];
            go (i + 1))
      in
      go 0;
      Buffer.contents buffer

(* Members a value of this type offers after a dot. Fields and
   variants come from the declaration's children, methods from
   siblings whose [self] names the type. A member declared in another
   file must be [pub] to be offered; private fields of an imported
   struct are not the importer's to complete. *)
let value_members ~roots ~documents ~uri target text type_decl =
  members_of_type ~roots ~documents ~uri target text type_decl
  (* A value offers fields, variants, and instance methods only.
     Associated definitions ([Duration.from_seconds], [FixedList.on_buf])
     are reached through the type, never through a value, and plain
     functions are not members at all however their parameters are
     named. *)
  |> List.filter (fun member ->
      visible_from ~uri member
      && (member.dkind <> KFn || member.dself <> None
         || (member.duri = uri && member.dfirst = Some type_decl.dname)))
  |> List.sort_uniq (fun a b ->
      compare (a.dname, a.ddetail) (b.dname, b.ddetail))

let type_members ~roots ~documents ~uri target text type_decl =
  (* After a type name: an enum's variants and associated definitions
     ([Duration.from_seconds], [Color.favorite]). Fields and instance
     methods stay unoffered there; they need a value. A type function
     ([collections.List.]) offers nothing until instantiated, since
     its associated definitions need the type arguments first. *)
  let members = members_of_type ~roots ~documents ~uri target text type_decl in
  let offered =
    List.filter
      (fun member ->
        visible_from ~uri member
        && (member.dkind = KVariant
           || member.dkind = KFn && member.dself = None
              && member.dparent = Some type_decl.dname
              && type_decl.dkind <> KFn))
      members
  in
  match offered with [] -> None | _ -> Some (Decls (offered, []))

(* Type arguments written in an annotation or rendered type, as
   substitutions for the type function's parameters:
   [collections.List(i32)] against [fn List(T: type)] gives
   [[("T", "i32")]]. *)
let split_top_level text =
  let parts = ref [] in
  let depth = ref 0 in
  let start = ref 0 in
  for i = 0 to String.length text - 1 do
    match text.[i] with
    | '(' | '[' | '{' -> incr depth
    | ')' | ']' | '}' -> decr depth
    | ',' when !depth = 0 ->
        parts := String.sub text !start (i - !start) :: !parts;
        start := i + 1
    | _ -> ()
  done;
  List.rev (String.sub text !start (String.length text - !start) :: !parts)
  |> List.map String.trim
  |> List.filter (fun part -> part <> "")

let type_args_of_rendered rendered =
  match String.index_opt rendered '(' with
  | None -> []
  | Some open_paren -> (
      let rec find_close i depth =
        if i >= String.length rendered then None
        else
          match rendered.[i] with
          | '(' -> find_close (i + 1) (depth + 1)
          | ')' -> if depth = 1 then Some i else find_close (i + 1) (depth - 1)
          | _ -> find_close (i + 1) depth
      in
      match find_close open_paren 0 with
      | Some close ->
          split_top_level
            (String.sub rendered (open_paren + 1) (close - open_paren - 1))
      | None -> [])

let subst_of type_decl rendered =
  let type_params =
    type_decl.dparams
    |> List.filter_map (fun param ->
        match String.split_on_char ':' param with
        | [ name; ty ] when String.trim ty = "type" -> Some (String.trim name)
        | _ -> None)
  in
  let args = type_args_of_rendered rendered in
  if List.length type_params = List.length args then
    List.combine type_params args
  else []

(* The rendered type a declaration carries in its detail:
   [var xs: collections.List(i32)] gives [collections.List(i32)],
   [fn make(): Point] gives [Point]. *)
let detail_type (decl : decl) =
  match decl.dkind with
  | KFn -> (
      match String.rindex_opt decl.ddetail ')' with
      | Some close
        when close + 2 < String.length decl.ddetail
             && String.sub decl.ddetail (close + 1) 2 = ": " ->
          Some
            (String.sub decl.ddetail (close + 3)
               (String.length decl.ddetail - close - 3))
      | _ -> None)
  | KVar | KConst | KParam | KField -> (
      match String.index_opt decl.ddetail ':' with
      | Some colon ->
          Some
            (String.trim
               (String.sub decl.ddetail (colon + 1)
                  (String.length decl.ddetail - colon - 1)))
      | None -> None)
  | KStruct | KEnum | KType | KVariant | KModule | KTest -> None

let syntactic_members ~roots ~documents ~uri target text ~at chain =
  match chain with
  | [ alias ]
    when List.exists
           (fun (name, _, _) -> name = alias)
           (import_bindings target text) ->
      Some
        (Decls
           ( module_members ~roots ~documents ~uri target text alias
             |> List.sort_uniq (fun a b ->
                 compare (a.dname, a.ddetail) (b.dname, b.ddetail)),
             [] ))
  | _ -> (
      match resolve_chain ~roots ~at ~documents ~uri target text chain with
      | Some decl -> (
          match decl.dkind with
          | KModule -> (
              match decl.dimport with
              | Some literal ->
                  Some
                    (Decls
                       ( members_of_literal ~roots ~documents ~uri target literal,
                         [] ))
              | None -> None)
          | (KEnum | KStruct | KType | KFn)
            when decl.dkind <> KFn
                 || List.exists
                      (fun param -> String.ends_with ~suffix:": type" param)
                      decl.dparams ->
              (* A type name, or a type function name. Only enums
                 offer members here. *)
              type_members ~roots ~documents ~uri target text decl
          | KFn | KTest -> None
          | _ -> (
              (* A value. An optional, slice, or array annotation
                 names its element type in [dty], which would offer
                 the element's members for the container; those
                 receivers go to the HIR probe instead, which knows
                 [len] and knows optionals offer nothing. *)
              let container =
                match detail_type decl with
                | Some rendered ->
                    String.starts_with ~prefix:"?" rendered
                    || String.starts_with ~prefix:"[]" rendered
                    || String.starts_with ~prefix:"[" rendered
                       && not (String.starts_with ~prefix:"[*" rendered)
                | None -> false
              in
              if container then None
              else
                match type_decl_of ~roots ~documents ~uri target text decl with
                | Some type_decl ->
                    let subst =
                      match detail_type decl with
                      | Some rendered -> subst_of type_decl rendered
                      | None -> []
                    in
                    Some
                      (Decls
                         ( value_members ~roots ~documents ~uri target text
                             type_decl,
                           subst ))
                | None -> None))
      | None -> (
          match resolve_type_path ~roots ~documents ~uri target text chain with
          | Some type_decl ->
              type_members ~roots ~documents ~uri target text type_decl
          | None -> None))

(* The declaration a HIR named type refers to. The path's last segment
   may be a mangled instantiation ([List$i32]); the base name and the
   module hint in the segment before it pick the declaration out of
   the document's own types, its imports, and the standard library.
   Two same-named types with no hint to separate them yield [None]
   rather than a guess. *)
let decl_of_named ~roots ~documents ~uri target text path =
  match List.rev path with
  | [] -> None
  | segment :: rest -> (
      let rendered = Driver_lsp_render.demangle segment in
      let base =
        match String.index_opt rendered '(' with
        | Some i -> String.sub rendered 0 i
        | None -> rendered
      in
      let module_segment =
        match rest with
        | module_segment :: _ -> Some module_segment
        | [] -> None
      in
      let hint = Option.map Driver_lsp_render.display_segment module_segment in
      let is_type decl =
        match decl.dkind with
        | KStruct | KEnum | KType | KFn -> decl.dname = base
        | KConst | KVar | KField | KVariant | KModule | KParam | KTest -> false
      in
      let own = List.filter is_type (declarations ~uri target text) in
      let imported =
        import_bindings target text
        |> List.concat_map (fun (alias, literal, _) ->
            members_of_literal ~roots ~documents ~uri target literal
            |> List.filter is_type
            |> List.map (fun decl -> (Some alias, Some literal, decl)))
      in
      let stdlib =
        Driver_modules.stdlib_names
        |> List.concat_map (fun literal ->
            members_of_literal ~roots ~documents ~uri target literal
            |> List.filter is_type
            |> List.map (fun decl -> (None, Some literal, decl)))
      in
      let candidates =
        List.map (fun decl -> (None, None, decl)) own @ imported @ stdlib
        |> List.sort_uniq (fun (_, _, a) (_, _, b) ->
            compare
              (a.duri, a.dspan.Span.start_off)
              (b.duri, b.dspan.Span.start_off))
      in
      (* A candidate is the hinted module when the name in scope for
         it matches, when its file's standard library identity is
         the hint, or when its file is the canonical identity the
         HIR path itself carries. The entry file name is not
         consulted. *)
      let same_file a b =
        let canonical path =
          try Unix.realpath path
          with Unix.Unix_error _ -> Driver_modules.normalize_path path
        in
        canonical a = canonical b
      in
      let hinted =
        match hint with
        | None -> []
        | Some hint ->
            List.filter
              (fun (alias, literal, decl) ->
                let decl_path = path_of_uri decl.duri in
                alias = Some hint || literal = Some hint
                || Driver_modules.stdlib_identity_of_path decl_path = Some hint
                || (match module_segment with
                  | Some segment when String.contains segment '/' ->
                      same_file decl_path segment
                  | Some _ | None -> false)
                || Filename.basename decl_path = hint ^ ".va")
              candidates
      in
      let pick = function
        | [ (_, _, decl) ] -> Some (decl, rendered)
        | _ -> None
      in
      match pick hinted with
      | Some _ as found -> found
      | None -> (
          match own with
          | [ decl ] -> Some (decl, rendered)
          | _ -> pick candidates))

let rec members_of_hir_ty ~roots ~documents ~uri target text ty =
  match ty with
  | H.Ty_named path -> (
      match decl_of_named ~roots ~documents ~uri target text path with
      | Some (type_decl, rendered) ->
          Some
            (Decls
               ( value_members ~roots ~documents ~uri target text type_decl,
                 subst_of type_decl rendered ))
      | None -> None)
  | H.Ty_pointer inner ->
      members_of_hir_ty ~roots ~documents ~uri target text inner
  | H.Ty_str -> Some (Builtin_len "str")
  | H.Ty_slice _ | H.Ty_array _ | H.Ty_vec _ ->
      Option.map
        (fun rendered -> Builtin_len rendered)
        (Driver_lsp_render.render_hir_ty ty)
  | H.Ty_record fields ->
      Some
        (Record_fields
           (List.filter_map
              (fun (name, field_ty, _) ->
                Option.map
                  (fun rendered -> (name, rendered))
                  (Driver_lsp_render.render_hir_ty field_ty))
              fields))
  | H.Ty_tuple elems ->
      Some
        (Tuple_indices
           (List.mapi
              (fun i elem ->
                ( string_of_int i,
                  Option.value
                    (Driver_lsp_render.render_hir_ty elem)
                    ~default:"_" ))
              elems))
  | H.Ty_join_handle inner -> (
      (* [thread.JoinHandle(T)] is a type function in the thread
         package; its methods complete like any generic's. *)
      match
        members_of_literal ~roots ~documents ~uri target "thread"
        |> List.find_opt (fun decl -> decl.dname = "JoinHandle")
      with
      | Some type_decl ->
          let rendered =
            "JoinHandle("
            ^ Option.value (Driver_lsp_render.render_hir_ty inner) ~default:"_"
            ^ ")"
          in
          Some
            (Decls
               ( value_members ~roots ~documents ~uri target text type_decl,
                 subst_of type_decl rendered ))
      | None -> None)
  | H.Ty_void | H.Ty_never | H.Ty_bool | H.Ty_int _ | H.Ty_float _ | H.Ty_char
  | H.Ty_optional _ | H.Ty_many_pointer _ | H.Ty_sentinel_pointer _
  | H.Ty_range _ | H.Ty_fn _ | H.Ty_union _ | H.Ty_error_union _ | H.Ty_error
  | H.Ty_literal _ | H.Ty_null | H.Ty_module _ | H.Ty_type | H.Ty_invalid ->
      (* Optional and error-union receivers are here on purpose: VA
         rejects [maybe.x] and [result.x], so completion offers
         nothing rather than members the compiler will refuse. The
         user unwraps with [.?] or [?] first, and that receiver
         completes normally. *)
      None

let receiver_members ~cache ~roots ~documents ~uri target text ~receiver_start
    ~receiver_end ~partial_end ~chain =
  let syntactic =
    match chain with
    | Some chain ->
        syntactic_members ~roots ~documents ~uri target text ~at:receiver_end
          chain
    | None -> None
  in
  match syntactic with
  | Some (Decls ([], _)) | None -> (
      match
        Driver_lsp_probe.probe_receiver_ty ~cache ~roots ~documents ~uri target
          text ~receiver_start ~receiver_end ~partial_end
      with
      | Some ty -> members_of_hir_ty ~roots ~documents ~uri target text ty
      | None -> syntactic)
  | Some _ as found -> found

let expected_enums_at = Driver_lsp_expected.expected_enums_at
let expected_types_at = Driver_lsp_expected.expected_types_at
let scrutinee_enums = Driver_lsp_expected.scrutinee_enums
let visible_enums = Driver_lsp_expected.visible_enums
