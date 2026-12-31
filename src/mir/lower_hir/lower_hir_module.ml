open Va_base
open Va_hir
module B = Lower_hir_builder
module E = Lower_hir_expr

let zero st ty span =
  B.emit_value st "zero" ty Mir.Prov_unknown (Mir.Zero ty) span

let rec lower_function ~bind_pattern ~lower_block ~target ?(decls = [])
    ~fn_names ~global_names ~name ~params ~ret ~body ~span ~test ~extern_
    ?(variadic = false) ?(inline = None) ?(cold = false) ?(scope = false) () =
  let st =
    B.create ~target ~ret_ty:ret ~fn_names ~global_names ~decls ~fn_name:name ()
  in
  let ops = make_ops ~bind_pattern ~lower_block () in
  B.set_unwind_ops st ops;
  let param_values =
    List.map
      (fun (p : Hir.param) ->
        B.fresh_value st
          (Option.value p.Hir.pname ~default:"_")
          p.Hir.pty p.Hir.pspan
          (if p.Hir.pcallback then
             (* Callback-bound place: provenance deeper than any local
                slot, so every escape sink (return, outer assignment,
                store through an outer address, container push via
                summaries) rejects it. *)
             Mir.Prov_frame
               ( "callback place:" ^ Option.value p.Hir.pname ~default:"_",
                 1000000 )
           else Mir.Prov_unknown))
      params
  in
  let entry = B.new_block st "entry" param_values in
  B.switch_to st entry;
  List.iter2
    (fun (p : Hir.param) v ->
      match (p.Hir.pname, p.Hir.ppattern) with
      | Some pname, _ ->
          let slot = B.new_slot st pname p.Hir.pty p.Hir.pspan in
          B.bind st pname slot;
          B.emit st (Mir.Store (slot, v)) p.Hir.pspan
      | None, Some pat -> bind_pattern ops st pat v
      | None, None -> ())
    params param_values;
  (match body with
  | Some block ->
      let result = lower_block ops st block in
      if not (B.is_terminated st) then
        (* Falling off the end: void and `void | E` functions return the
           void success value. Internal init functions yield their
           initializer. A value function reaching here already drew a
           missing-return diagnostic when checked. *)
        let value =
          match ret with
          | Hir.Ty_void | Hir.Ty_never -> None
          | Hir.Ty_error_union (Hir.Ty_void, _) ->
              Some (E.coerce st (zero st Hir.Ty_void span) ret span)
          | _ -> Some (E.coerce st result ret span)
        in
        B.terminate st (Mir.Return value) span
  | None ->
      let value =
        match ret with
        | Hir.Ty_void | Hir.Ty_never -> None
        | _ -> Some (zero st ret span)
      in
      B.terminate st (Mir.Return value) span);
  let fn =
    {
      Mir.fname = name;
      fparams = param_values;
      fret = ret;
      fslots = B.finish_slots st;
      fblocks = B.finish_blocks st;
      fspan = span;
      ftest = test;
      fextern = extern_;
      fhas_body = body <> None;
      fvariadic = variadic;
      finline = inline;
      fcold = cold;
      fscope = scope;
      fcomptime =
        List.filter_map
          (fun (i, (p : Hir.param)) -> if p.Hir.pcomptime then Some i else None)
          (List.mapi (fun i p -> (i, p)) params);
    }
  in
  fn :: List.rev st.B.lifted_rev

and make_ops ~bind_pattern ~lower_block () : B.ops =
  let rec ops : B.ops =
    {
      B.expr = (fun st e -> E.lower_expr ops st e);
      block_value = (fun st b -> lower_block ops st b);
      lift_closure =
        (fun st fn_ty params captures body span ->
          let scope = st.B.next_closure_scope in
          st.B.next_closure_scope <- false;
          st.B.closure_count <- st.B.closure_count + 1;
          let name =
            "closure." ^ st.B.fn_name ^ "." ^ string_of_int st.B.closure_count
          in
          let env_ty =
            Hir.Ty_pointer
              (Hir.Ty_record (List.map (fun (n, t) -> (n, t, false)) captures))
          in
          let hir_params =
            {
              Hir.pname = Some ".env";
              ppattern = None;
              pty = env_ty;
              prest = false;
              pcomptime = false;
              pcallback = false;
              pspan = span;
            }
            :: List.map
                 (fun (pname, pty, pcallback) ->
                   {
                     Hir.pname = Some pname;
                     ppattern = None;
                     pty;
                     prest = false;
                     pcomptime = false;
                     pcallback;
                     pspan = span;
                   })
                 params
          in
          let prologue =
            List.map
              (fun (cname, cty) ->
                {
                  Hir.sdesc =
                    Hir.Stmt_decl
                      {
                        Hir.idesc =
                          Hir.Item_binding
                            {
                              bkind = Hir.Bind_const;
                              bpattern =
                                {
                                  Hir.pty = cty;
                                  pdesc = Hir.Pat_name cname;
                                  pspan = span;
                                };
                              bty = cty;
                              binit =
                                Some
                                  {
                                    Hir.edesc =
                                      Hir.Expr_field
                                        ( {
                                            Hir.edesc = Hir.Expr_name [ ".env" ];
                                            ety = env_ty;
                                            espan = span;
                                          },
                                          cname );
                                    ety = cty;
                                    espan = span;
                                  };
                              bvis = Hir.Private;
                            };
                        ispan = span;
                      };
                  sspan = span;
                })
              captures
          in
          let body = { body with Hir.bstmts = prologue @ body.Hir.bstmts } in
          let lifted =
            lower_function ~bind_pattern ~lower_block ~target:st.B.target
              ~decls:st.B.decls ~fn_names:st.B.fn_names
              ~global_names:st.B.global_names ~name ~params:hir_params
              ~ret:fn_ty.Hir.ret ~body:(Some body) ~span ~test:false
              ~extern_:None ~scope ()
          in
          st.B.lifted_rev <- List.rev_append lifted st.B.lifted_rev;
          name);
      control = (fun st e -> Lower_hir_control.lower_control ops st e);
    }
  in
  ops

let lower_fn_item ~bind_pattern ~lower_block ~target ~fn_names ~global_names
    ?(decls = []) (item : Hir.item) =
  match item.Hir.idesc with
  | Hir.Item_fn
      { fname; fparams; fret; fbody; fextern; fvariadic; finline; fcold; _ }
    -> (
      match
        lower_function ~bind_pattern ~lower_block ~target ~decls ~fn_names
          ~global_names ~name:fname ~params:fparams ~ret:fret ~body:fbody
          ~span:item.Hir.ispan ~test:false ~extern_:fextern ~variadic:fvariadic
          ~inline:finline ~cold:fcold ()
      with
      | fn :: lifted -> (fn, lifted)
      | [] -> assert false)
  | Hir.Item_test { test_name; test_bench; test_body } -> (
      let name = (if test_bench then "bench." else "test.") ^ test_name in
      match
        lower_function ~bind_pattern ~lower_block ~target ~decls ~fn_names
          ~global_names ~name ~params:[] ~ret:Hir.Ty_void ~body:(Some test_body)
          ~span:item.Hir.ispan ~test:true ~extern_:None ()
      with
      | fn :: lifted -> (fn, lifted)
      | [] -> assert false)
  | Hir.Item_binding { bpattern; bty; binit; _ } -> (
      let name =
        match bpattern.Hir.pdesc with Hir.Pat_name n -> n | _ -> "global"
      in
      let body =
        Option.map
          (fun init ->
            {
              Hir.bstmts =
                [ { Hir.sdesc = Hir.Stmt_expr init; sspan = item.Hir.ispan } ];
              bty;
              bspan = item.Hir.ispan;
            })
          binit
      in
      match
        lower_function ~bind_pattern ~lower_block ~target ~decls ~fn_names
          ~global_names ~name:("init." ^ name) ~params:[] ~ret:bty ~body
          ~span:item.Hir.ispan ~test:false ~extern_:None ()
      with
      | fn :: lifted -> (fn, lifted)
      | [] -> assert false)
  | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
  | Hir.Item_pruned | Hir.Item_invalid ->
      let st =
        B.create ~target ~ret_ty:Hir.Ty_void ~fn_names ~global_names ()
      in
      let entry = B.new_block st "entry" [] in
      B.switch_to st entry;
      B.terminate st (Mir.Return None) item.Hir.ispan;
      ( {
          Mir.fname = "decl";
          fparams = [];
          fret = Hir.Ty_void;
          fslots = [];
          fblocks = B.finish_blocks st;
          fspan = item.Hir.ispan;
          ftest = false;
          fextern = None;
          fhas_body = false;
          fvariadic = false;
          finline = None;
          fcold = false;
          fscope = false;
          fcomptime = [];
        },
        [] )

let lower_module ~bind_pattern ~lower_block target (m : Hir.module_) :
    Mir.module_ =
  let fn_names =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_fn { fname; _ } -> Some fname
        | _ -> None)
      m.Hir.mitems
  in
  let globals =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_binding { bpattern; bty; _ } -> (
            match bpattern.Hir.pdesc with
            | Hir.Pat_name name ->
                Some { Mir.gname = name; gty = bty; gspan = item.Hir.ispan }
            | _ -> None)
        | _ -> None)
      m.Hir.mitems
  in
  let global_names = List.map (fun g -> g.Mir.gname) globals in
  let decls =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_struct { sname; sfields; slayout; ssynchronized } ->
            Some (Mir.Decl_struct (sname, sfields, slayout, ssynchronized))
        | Hir.Item_enum { ename; ebacking; eerror; evariants; _ } ->
            Some (Mir.Decl_enum (ename, ebacking, eerror, evariants))
        | Hir.Item_type_alias { tname; tty; _ } ->
            Some (Mir.Decl_alias (tname, tty))
        | Hir.Item_fn _ | Hir.Item_binding _ | Hir.Item_test _ | Hir.Item_pruned
        | Hir.Item_invalid ->
            None)
      m.Hir.mitems
  in
  let fns =
    List.concat_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
        | Hir.Item_pruned | Hir.Item_invalid ->
            []
        | Hir.Item_binding { binit = None; _ } -> []
        | _ ->
            let fn, lifted =
              lower_fn_item ~bind_pattern ~lower_block ~target ~fn_names
                ~global_names ~decls item
            in
            fn :: lifted)
      m.Hir.mitems
  in
  let mlink_libs =
    List.concat_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_fn { flink_libs; _ } -> flink_libs
        | _ -> [])
      m.Hir.mitems
  in
  {
    Mir.mname = m.Hir.mname;
    mfns = fns;
    mglobals = globals;
    mdecls = decls;
    mlink_libs;
    mmust_consume = m.Hir.mmust_consume;
    msynchronized = m.Hir.msynchronized;
  }
