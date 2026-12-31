open Typeck_generic_state
module Ast = Va_syntax.Ast

(* Imported declaration types for generic expansion receiver
   inference. A binding inferred from an imported plain function
   ([var content = fs.read_file(...)?]) or an imported associated
   constructor ([collections.Bytes.init(alloc)]) carries no written
   type, so expansion needs the callee's declared return type to
   instantiate generic methods on the binding. The caller supplies
   return types of imported functions and field types of imported
   structs, converted from HIR types back to written form. *)

let dummy = Va_base.Span.dummy
let mk desc : Ast.ty = { Ast.tdesc = desc; tspan = dummy }
let name_ty names = mk (Ast.Ty_name (List.map (fun n -> ident n dummy) names))

let is_hash s =
  String.length s = 8
  && String.for_all
       (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
       s

(* Inverse of [encode_ty] for one mangled type argument segment.
   Structural prefixes decode; anything else stays a name path whose
   encoding round-trips, so the instantiation selected is the one
   the defining module already produced. *)
let rec decode_arg segment : Ast.ty =
  let strip prefix =
    if String.starts_with ~prefix segment then
      Some
        (String.sub segment (String.length prefix)
           (String.length segment - String.length prefix))
    else None
  in
  match strip "cslice_" with
  | Some rest -> mk (Ast.Ty_slice (true, decode_arg rest))
  | None -> (
      match strip "slice_" with
      | Some rest -> mk (Ast.Ty_slice (false, decode_arg rest))
      | None -> (
          match strip "manyptr_" with
          | Some rest -> mk (Ast.Ty_many_pointer (decode_arg rest))
          | None -> (
              match strip "opt_" with
              | Some rest -> mk (Ast.Ty_optional (decode_arg rest))
              | None -> (
                  match strip "ptr_" with
                  | Some rest -> mk (Ast.Ty_pointer (decode_arg rest))
                  | None -> name_ty (String.split_on_char '_' segment)))))

let ast_of_hir_ty ~canonicals (ty : Hir.ty) : Ast.ty =
  let canonical_of_hash hash =
    List.find_opt
      (fun canonical ->
        String.sub (Digest.to_hex (Digest.string canonical)) 0 8 = hash)
      canonicals
  in
  let rec go = function
    | Hir.Ty_void -> name_ty [ "void" ]
    | Hir.Ty_never -> name_ty [ "never" ]
    | Hir.Ty_bool -> name_ty [ "bool" ]
    | Hir.Ty_int w ->
        name_ty
          [
            (match w with
            | Hir.I8 -> "i8"
            | Hir.I16 -> "i16"
            | Hir.I32 -> "i32"
            | Hir.I64 -> "i64"
            | Hir.Isize -> "isize"
            | Hir.U8 -> "u8"
            | Hir.U16 -> "u16"
            | Hir.U32 -> "u32"
            | Hir.U64 -> "u64"
            | Hir.Usize -> "usize");
          ]
    | Hir.Ty_float n -> name_ty [ "f" ^ string_of_int n ]
    | Hir.Ty_char -> name_ty [ "char" ]
    | Hir.Ty_str -> name_ty [ "str" ]
    | Hir.Ty_error -> mk Ast.Ty_error
    | Hir.Ty_type -> name_ty [ "type" ]
    | Hir.Ty_named path -> (
        match List.rev path with
        | last :: rest_rev -> (
            match String.split_on_char '$' last with
            | owner :: hash :: args when is_hash hash && args <> [] ->
                let qualifier =
                  match List.rev rest_rev with
                  | [] -> (
                      match canonical_of_hash hash with
                      | Some canonical -> [ "\x00" ^ canonical ]
                      | None -> [])
                  | qualifier -> qualifier
                in
                mk
                  (Ast.Ty_applied
                     ( List.map (fun n -> ident n dummy) (qualifier @ [ owner ]),
                       List.map decode_arg args ))
            | _ -> name_ty path)
        | [] -> mk Ast.Ty_invalid)
    | Hir.Ty_optional t -> mk (Ast.Ty_optional (go t))
    | Hir.Ty_pointer t -> mk (Ast.Ty_pointer (go t))
    | Hir.Ty_many_pointer t -> mk (Ast.Ty_many_pointer (go t))
    | Hir.Ty_sentinel_pointer (_, t) ->
        mk (Ast.Ty_sentinel_pointer (None, go t))
    | Hir.Ty_slice (t, is_const) -> mk (Ast.Ty_slice (is_const, go t))
    | Hir.Ty_array (n, t) ->
        mk
          (Ast.Ty_array
             ( {
                 Ast.edesc =
                   Ast.Expr_literal
                     {
                       Ast.lkind = Ast.Lit_int;
                       ltext =
                         (match n with
                         | Some n -> string_of_int n
                         | None -> "0");
                       lspan = dummy;
                     };
                 espan = dummy;
               },
               go t ))
    | Hir.Ty_vec (t, n) ->
        mk
          (Ast.Ty_applied
             ([ ident "vec" dummy ], [ go t; name_ty [ string_of_int n ] ]))
    | Hir.Ty_tuple ts -> mk (Ast.Ty_tuple (List.map go ts))
    | Hir.Ty_range t -> mk (Ast.Ty_applied ([ ident "range" dummy ], [ go t ]))
    | Hir.Ty_record fields ->
        mk
          (Ast.Ty_record
             (List.map
                (fun (fname, fty, optional) ->
                  {
                    Ast.fname = ident fname dummy;
                    fty = go fty;
                    fvis = Ast.Pub;
                    foptional = optional;
                    fattrs = [];
                    fdocs = [];
                    fspan = dummy;
                  })
                fields))
    | Hir.Ty_fn f ->
        mk
          (Ast.Ty_fn
             {
               Ast.extern_linkage = None;
               params =
                 List.map
                   (fun (pname, pty, _rest) ->
                     {
                       Ast.pdesc =
                         Ast.Param_name
                           (ident (Option.value pname ~default:"_") dummy);
                       pty = Some (go pty);
                       prest = false;
                       pcomptime = false;
                       pspan = dummy;
                     })
                   f.Hir.params;
               ret = Some (go f.Hir.ret);
               capture = None;
             })
    | Hir.Ty_union ts -> mk (Ast.Ty_union (List.map go ts))
    | Hir.Ty_error_union (t, _) -> mk (Ast.Ty_union [ go t; mk Ast.Ty_error ])
    | Hir.Ty_join_handle t ->
        mk
          (Ast.Ty_applied
             ([ ident "thread" dummy; ident "JoinHandle" dummy ], [ go t ]))
    | Hir.Ty_literal s -> name_ty [ s ]
    | Hir.Ty_null -> mk Ast.Ty_null
    | Hir.Ty_module _ | Hir.Ty_invalid -> mk Ast.Ty_invalid
  in
  go ty

(* How well a candidate defining module matches the canonical module
   an alias prefix resolves to. Exact wins, then a module inside the
   same package directory (entry re-exporting an implementation
   module), then a shared first path segment. *)
let module_score canonical module_id =
  if canonical = module_id then 3
  else
    let dir_of s =
      match String.rindex_opt s '/' with
      | Some i -> String.sub s 0 i
      | None -> s
    in
    let entry_like =
      (not (String.contains canonical '/'))
      || String.ends_with ~suffix:"/lib.va" canonical
      || String.ends_with ~suffix:"/index.va" canonical
    in
    if
      entry_like
      && (String.starts_with ~prefix:(canonical ^ "/") module_id
         || String.starts_with ~prefix:(dir_of canonical ^ "/") module_id)
    then 2
    else
      match
        (String.split_on_char '/' canonical, String.split_on_char '/' module_id)
      with
      | a :: _ :: _, b :: _ :: _ when a = b -> 1
      | _ -> 0

let pick_best candidates =
  match candidates with
  | [] -> None
  | _ -> (
      let best =
        List.fold_left (fun acc (score, _) -> max acc score) 0 candidates
      in
      if best = 0 then None
      else
        let winners =
          List.filter_map
            (fun (score, ty) -> if score = best then Some ty else None)
            candidates
        in
        match winners with
        | [ ty ] -> Some ty
        | ty :: rest ->
            if List.for_all (fun other -> encode_ty other = encode_ty ty) rest
            then Some ty
            else None
        | [] -> None)

(* Return type of an imported plain function or associated
   constructor named by a written path: [fs.read_file],
   [collections.Bytes.init], [helpers.make]. *)
let lookup_fn_ret st path =
  let rec splits prefix = function
    | [] | [ _ ] -> []
    | segment :: rest ->
        let prefix = prefix @ [ segment ] in
        (prefix, rest) :: splits prefix rest
  in
  let candidates =
    List.concat_map
      (fun (prefix, rest) ->
        let canonicals =
          match List.assoc_opt prefix st.alias_paths with
          | Some canonical -> [ canonical ]
          | None -> (
              match prefix with
              | [ head ] when String.length head > 0 && head.[0] = '\x00' ->
                  [ String.sub head 1 (String.length head - 1) ]
              | [ head ] -> [ head ]
              | _ -> [])
        in
        let mem_names =
          (* [Bytes.init] is the member [Bytes$init]; the bare last
             segment would also match every other owner's [init]. *)
          [ String.concat "$" rest ]
        in
        List.concat_map
          (fun canonical ->
            List.filter_map
              (fun (module_id, mem_name, ty) ->
                if List.mem mem_name mem_names then
                  let score = module_score canonical module_id in
                  if score > 0 then Some (score, ty) else None
                else None)
              st.imported_fn_rets)
          canonicals)
      (splits [] path)
  in
  pick_best candidates

(* Field type of an imported struct, for a receiver reached through
   a field: [holder.xs.push(x)] where [xs] is a generic
   instantiation declared in another module. *)
let lookup_field_ty st (base_ty : Ast.ty) field =
  let owner_and_args =
    match base_ty.tdesc with
    | Ast.Ty_applied (path, args) -> (
        match List.rev path with
        | last :: rest_rev -> Some (List.rev rest_rev, last.Ast.name, Some args)
        | [] -> None)
    | Ast.Ty_name path -> (
        match List.rev path with
        | last :: rest_rev -> Some (List.rev rest_rev, last.Ast.name, None)
        | [] -> None)
    | _ -> None
  in
  match owner_and_args with
  | None -> None
  | Some (qualifier, owner, args) ->
      let canonicals =
        match qualifier with
        | [ head ]
          when String.length head.Ast.name > 0 && head.Ast.name.[0] = '\x00' ->
            [ String.sub head.Ast.name 1 (String.length head.Ast.name - 1) ]
        | [] -> []
        | _ -> (
            match
              List.assoc_opt
                (List.map (fun i -> i.Ast.name) qualifier)
                st.alias_paths
            with
            | Some canonical -> [ canonical ]
            | None ->
                [ String.concat "/" (List.map (fun i -> i.Ast.name) qualifier) ]
            )
      in
      let struct_matches struct_name =
        match String.split_on_char '$' struct_name with
        | entry_owner :: hash :: encoded when is_hash hash -> (
            entry_owner = owner
            &&
            match args with
            | Some args -> encoded = List.map encode_ty args
            | None -> true)
        | _ -> struct_name = owner
      in
      let candidates =
        List.filter_map
          (fun (module_id, struct_name, field_name, ty) ->
            if field_name = field && struct_matches struct_name then
              let score =
                match canonicals with
                | [] -> 1
                | _ ->
                    List.fold_left
                      (fun acc canonical ->
                        max acc (module_score canonical module_id))
                      0 canonicals
              in
              if score > 0 then Some (score, ty) else None
            else None)
          st.imported_field_tys
      in
      pick_best candidates
