(* MIR module renaming/merging for imports. [prefix] is the canonical
   path of the defining file: function/global symbols and nominal type
   identity both follow it, so same-name types from different files
   never share a declaration or layout. *)

module Hir = Va_hir.Hir
module Mir = Va_mir.Mir

let rec qualify_ty prefix type_names ty =
  let q = qualify_ty prefix type_names in
  match ty with
  | Hir.Ty_named [ name ]
    when List.mem name type_names && not (String.contains name '$') ->
      Hir.Ty_named [ prefix; name ]
  | Hir.Ty_optional t -> Hir.Ty_optional (q t)
  | Hir.Ty_pointer t -> Hir.Ty_pointer (q t)
  | Hir.Ty_many_pointer t -> Hir.Ty_many_pointer (q t)
  | Hir.Ty_sentinel_pointer (s, t) -> Hir.Ty_sentinel_pointer (s, q t)
  | Hir.Ty_slice (t, c) -> Hir.Ty_slice (q t, c)
  | Hir.Ty_array (n, t) -> Hir.Ty_array (n, q t)
  | Hir.Ty_vec (t, n) -> Hir.Ty_vec (q t, n)
  | Hir.Ty_tuple ts -> Hir.Ty_tuple (List.map q ts)
  | Hir.Ty_range t -> Hir.Ty_range (q t)
  | Hir.Ty_record fields ->
      Hir.Ty_record (List.map (fun (n, t, o) -> (n, q t, o)) fields)
  | Hir.Ty_fn f ->
      Hir.Ty_fn
        {
          f with
          Hir.params = List.map (fun (n, t, r) -> (n, q t, r)) f.Hir.params;
          ret = q f.Hir.ret;
        }
  | Hir.Ty_union members -> Hir.Ty_union (List.map q members)
  | Hir.Ty_error_union (success, set) ->
      Hir.Ty_error_union
        ( q success,
          List.map
            (function
              | [ name ] when List.mem name type_names -> [ prefix; name ]
              | path -> path)
            set )
  | Hir.Ty_join_handle t -> Hir.Ty_join_handle (q t)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      ty

let qualify_fields prefix type_names fields =
  List.map
    (fun (f : Hir.field) ->
      { f with Hir.fty = qualify_ty prefix type_names f.Hir.fty })
    fields

(* Qualify a dependency's HIR type declarations for merging into an
   importer: names become canonical-path keys and field types follow. *)
let qualify_decl_item prefix type_names (item : Hir.item) : Hir.item =
  (* Generated instantiations (names with [$]) already carry canonical
     identity from their defining module; never re-qualify them. *)
  let type_names =
    List.filter (fun n -> not (String.contains n '$')) type_names
  in
  let q = qualify_ty prefix type_names in
  (* Transitive declarations already carry their defining module's
     canonical key; re-qualifying would invent a second identity. *)
  let already_qualified name = String.contains name '\x00' in
  let idesc =
    match item.Hir.idesc with
    | Hir.Item_struct ({ sname; sfields; _ } as s) ->
        Hir.Item_struct
          {
            s with
            sname =
              (if already_qualified sname then sname
               else Mir.decl_key [ prefix; sname ]);
            sfields = qualify_fields prefix type_names sfields;
          }
    | Hir.Item_enum ({ ename; evariants; _ } as e) ->
        Hir.Item_enum
          {
            e with
            ename =
              (if already_qualified ename then ename
               else Mir.decl_key [ prefix; ename ]);
            evariants =
              List.map
                (fun (v : Hir.variant) ->
                  {
                    v with
                    Hir.vpayload =
                      qualify_fields prefix type_names v.Hir.vpayload;
                  })
                evariants;
          }
    | Hir.Item_type_alias ({ tname; tty; _ } as a) ->
        Hir.Item_type_alias
          {
            a with
            tname =
              (if already_qualified tname then tname
               else Mir.decl_key [ prefix; tname ]);
            tty = q tty;
          }
    | Hir.Item_fn _ | Hir.Item_binding _ | Hir.Item_test _ | Hir.Item_pruned
    | Hir.Item_invalid ->
        item.Hir.idesc
  in
  { item with Hir.idesc }

let rename_mir_module prefix (m : Mir.module_) : Mir.module_ =
  (* Already-qualified modules (every transitive dependency past its
     direct importer) need no rewrite: renaming them again copied
     every instruction and type at each ancestor import level, which
     dominated check time for packages with many modules. Only the
     module name follows the direct dependency. *)
  let needs_rename =
    List.exists
      (function
        | Mir.Decl_struct (n, _, _, _)
        | Mir.Decl_enum (n, _, _, _)
        | Mir.Decl_alias (n, _) ->
            not (String.contains n '\x00' || String.contains n '$'))
      m.Mir.mdecls
    || List.exists
         (fun (fn : Mir.fn) ->
           fn.Mir.fextern = None && fn.Mir.fname <> "decl"
           && (not
                 (String.contains fn.Mir.fname '.'
                 || String.contains fn.Mir.fname '/')
              || String.starts_with ~prefix:"init." fn.Mir.fname
                 && not
                      (String.contains
                         (String.sub fn.Mir.fname 5
                            (String.length fn.Mir.fname - 5))
                         '/')))
         m.Mir.mfns
    || List.exists
         (fun (g : Mir.global) -> not (String.contains g.Mir.gname '.'))
         m.Mir.mglobals
  in
  if not needs_rename then { m with Mir.mname = prefix }
  else
  let type_names =
    List.filter_map
      (function
        | Mir.Decl_struct (n, _, _, _)
        | Mir.Decl_enum (n, _, _, _)
        | Mir.Decl_alias (n, _) ->
            if String.contains n '\x00' || String.contains n '$' then None
            else Some n)
      m.Mir.mdecls
  in
  let q = qualify_ty prefix type_names in
  let qvalue (v : Mir.value) = { v with Mir.vty = q v.Mir.vty } in
  let qslot (s : Mir.slot) = { s with Mir.sty = q s.Mir.sty } in
  let qualify name =
    if String.starts_with ~prefix:"init." name then
      let rest = String.sub name 5 (String.length name - 5) in
      if String.contains rest '.' || String.contains rest '/' then name
      else "init." ^ prefix ^ "." ^ rest
    else if String.contains name '.' || String.contains name '/' then name
    else prefix ^ "." ^ name
  in
  let rewrite_instr (instr : Mir.instr) : Mir.instr =
    let qv = qvalue and qvs = List.map qvalue in
    let idesc =
      match instr.Mir.idesc with
      | (Mir.Const _ | Mir.Null) as d -> d
      | Mir.Zero ty -> Mir.Zero (q ty)
      | Mir.Alloca slot -> Mir.Alloca (qslot slot)
      | Mir.Load slot -> Mir.Load (qslot slot)
      | Mir.Store (slot, v) -> Mir.Store (qslot slot, qv v)
      | Mir.Load_ptr v -> Mir.Load_ptr (qv v)
      | Mir.Store_ptr (a, v) -> Mir.Store_ptr (qv a, qv v)
      | Mir.Addr_of slot -> Mir.Addr_of (qslot slot)
      | Mir.Field_addr (v, field) -> Mir.Field_addr (qv v, field)
      | Mir.Index_addr (a, i) -> Mir.Index_addr (qv a, qv i)
      | Mir.Binary (op, a, b, checked) -> Mir.Binary (op, qv a, qv b, checked)
      | Mir.Unary (op, v) -> Mir.Unary (op, qv v)
      | Mir.Call (callee, args, kind) -> Mir.Call (qv callee, qvs args, kind)
      | Mir.Intrinsic (name, ty_arg, field, args) ->
          Mir.Intrinsic (name, Option.map q ty_arg, field, qvs args)
      | Mir.Convert (v, ty) -> Mir.Convert (qv v, q ty)
      | Mir.Aggregate (Mir.Agg_record (Some [ name ], fields), values)
        when List.mem name type_names ->
          Mir.Aggregate
            (Mir.Agg_record (Some [ prefix; name ], fields), qvs values)
      | Mir.Aggregate (Mir.Agg_variant [ name; variant ], values)
        when List.mem name type_names ->
          Mir.Aggregate (Mir.Agg_variant [ prefix; name; variant ], qvs values)
      | Mir.Aggregate (kind, values) -> Mir.Aggregate (kind, qvs values)
      | Mir.Extract (v, field) -> Mir.Extract (qv v, field)
      | Mir.Make_optional v -> Mir.Make_optional (Option.map qv v)
      | Mir.Make_error_union (v, is_error) ->
          Mir.Make_error_union (qv v, is_error)
      | Mir.Is_error v -> Mir.Is_error (qv v)
      | Mir.Unwrap_error v -> Mir.Unwrap_error (qv v)
      | Mir.Unwrap_optional v -> Mir.Unwrap_optional (qv v)
      | Mir.Is_null v -> Mir.Is_null (qv v)
      | Mir.Make_slice (a, b, c) -> Mir.Make_slice (qv a, qv b, qv c)
      | Mir.Slice_len v -> Mir.Slice_len (qv v)
      | Mir.Bounds_check (a, b) -> Mir.Bounds_check (qv a, qv b)
      | Mir.Utf8_boundary_check (a, b, c) ->
          Mir.Utf8_boundary_check (qv a, qv b, qv c)
      | Mir.Make_range (a, b, inclusive) ->
          Mir.Make_range (qv a, qv b, inclusive)
      | Mir.Closure (name, captures) -> Mir.Closure (name, qvs captures)
      | Mir.Asm (template, operands, clobbers) ->
          Mir.Asm
            (template, List.map (fun (v, c) -> (qv v, c)) operands, clobbers)
      | Mir.Fn_ref [ name ] when not (String.contains name '/') ->
          Mir.Fn_ref [ prefix; name ]
      | Mir.Fn_ref [ name; variant ] when List.mem name type_names ->
          (* A payload variant constructor defined in this module:
             qualify it like the enum declaration, or codegen
             cannot tell it from an external function. *)
          Mir.Fn_ref [ prefix; name; variant ]
      | Mir.Fn_value [ name ] when not (String.contains name '/') ->
          Mir.Fn_value [ prefix; name ]
      | Mir.Fn_value [ name; variant ] when List.mem name type_names ->
          Mir.Fn_value [ prefix; name; variant ]
      | Mir.Global_ref [ name ] when not (String.contains name '/') ->
          Mir.Global_ref [ prefix; name ]
      | (Mir.Fn_ref _ | Mir.Fn_value _ | Mir.Global_ref _) as d -> d
      | Mir.Discriminant (v, [ name; variant ]) when List.mem name type_names ->
          Mir.Discriminant (qv v, [ prefix; name; variant ])
      | Mir.Discriminant (v, path) -> Mir.Discriminant (qv v, path)
      | Mir.Defer_mark (slot, mark) -> Mir.Defer_mark (qslot slot, mark)
    in
    { instr with Mir.idesc; iresult = Option.map qvalue instr.Mir.iresult }
  in
  let rewrite_term (t : Mir.terminator) : Mir.terminator =
    let tdesc =
      match t.Mir.tdesc with
      | Mir.Jump (b, values) -> Mir.Jump (b, List.map qvalue values)
      | Mir.Branch (c, b1, v1, b2, v2, pruned) ->
          Mir.Branch (qvalue c, b1, List.map qvalue v1, b2, List.map qvalue v2, pruned)
      | Mir.Switch (v, cases, default) -> Mir.Switch (qvalue v, cases, default)
      | Mir.Return value -> Mir.Return (Option.map qvalue value)
      | Mir.Resume_panic | Mir.Trap _ -> t.Mir.tdesc
    in
    { t with Mir.tdesc }
  in
  {
    Mir.mname = prefix;
    mfns =
      List.map
        (fun (fn : Mir.fn) ->
          {
            fn with
            Mir.fname =
              (if fn.Mir.fextern <> None || fn.Mir.fname = "decl" then
                 fn.Mir.fname
               else qualify fn.Mir.fname);
            fparams = List.map qvalue fn.Mir.fparams;
            fret = q fn.Mir.fret;
            fslots = List.map qslot fn.Mir.fslots;
            fblocks =
              List.map
                (fun (b : Mir.block) ->
                  {
                    b with
                    Mir.bparams = List.map qvalue b.Mir.bparams;
                    binstrs = List.map rewrite_instr b.Mir.binstrs;
                    bterm = rewrite_term b.Mir.bterm;
                  })
                fn.Mir.fblocks;
          })
        m.Mir.mfns;
    mglobals =
      List.map
        (fun (g : Mir.global) ->
          {
            g with
            Mir.gname =
              (if String.contains g.Mir.gname '.' then g.Mir.gname
               else prefix ^ "." ^ g.Mir.gname);
            gty = q g.Mir.gty;
          })
        m.Mir.mglobals;
    mdecls =
      List.map
        (function
          | Mir.Decl_struct (n, fields, layout, synchronized) ->
              Mir.Decl_struct
                ( (if List.mem n type_names then Mir.decl_key [ prefix; n ]
                   else n),
                  qualify_fields prefix type_names fields,
                  layout,
                  synchronized )
          | Mir.Decl_enum (n, backing, is_error, variants) ->
              Mir.Decl_enum
                ( (if List.mem n type_names then Mir.decl_key [ prefix; n ]
                   else n),
                  Option.map q backing,
                  is_error,
                  List.map
                    (fun (v : Hir.variant) ->
                      {
                        v with
                        Hir.vpayload =
                          qualify_fields prefix type_names v.Hir.vpayload;
                      })
                    variants )
          | Mir.Decl_alias (n, ty) ->
              Mir.Decl_alias
                ( (if List.mem n type_names then Mir.decl_key [ prefix; n ]
                   else n),
                  q ty ))
        m.Mir.mdecls;
    mlink_libs = m.Mir.mlink_libs;
    mmust_consume = m.Mir.mmust_consume;
    msynchronized = m.Mir.msynchronized;
  }

let dedup_by key xs =
  let seen = Hashtbl.create 256 in
  List.filter
    (fun x ->
      let k = key x in
      if k <> "" && Hashtbl.mem seen k then false
      else (
        if k <> "" then Hashtbl.replace seen k ();
        true))
    xs

(* Same function can arrive twice when a module was loaded under two
   reachability demands: once with an unreached body removed from a
   later copy is impossible, but a stubbed or partial copy must never
   win over the real body. *)
let dedup_fns fns =
  let best = Hashtbl.create 256 in
  let size (fn : Mir.fn) =
    List.fold_left
      (fun acc (b : Mir.block) -> acc + List.length b.Mir.binstrs)
      0 fn.Mir.fblocks
  in
  List.iter
    (fun fn ->
      match Hashtbl.find_opt best fn.Mir.fname with
      | Some existing when size existing >= size fn -> ()
      | _ -> Hashtbl.replace best fn.Mir.fname fn)
    fns;
  dedup_by
    (fun fn -> fn.Mir.fname)
    (List.map (fun fn -> Hashtbl.find best fn.Mir.fname) fns)

let merge_mir modules : Mir.module_ =
  Va_mir.Mir_specialize.specialize
    {
      Mir.mname = "";
      mfns = dedup_fns (List.concat_map (fun m -> m.Mir.mfns) modules);
      mglobals =
        dedup_by
          (fun g -> g.Mir.gname)
          (List.concat_map (fun m -> m.Mir.mglobals) modules);
      mdecls =
        dedup_by
          (function
            | Mir.Decl_struct (n, _, _, _) -> n
            | Mir.Decl_enum (n, _, _, _) -> n
            | Mir.Decl_alias (n, _) -> n)
          (List.concat_map (fun m -> m.Mir.mdecls) modules);
      mlink_libs =
        List.concat_map (fun m -> m.Mir.mlink_libs) modules
        |> List.sort_uniq compare;
      mmust_consume =
        List.sort_uniq compare
          (List.concat_map (fun m -> m.Mir.mmust_consume) modules);
      msynchronized =
        List.sort_uniq compare
          (List.concat_map (fun m -> m.Mir.msynchronized) modules);
    }
