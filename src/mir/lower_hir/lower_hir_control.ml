open Va_base
open Va_hir
module B = Lower_hir_builder

let zero st ty span =
  B.emit_value st "zero" ty Mir.Prov_unknown (Mir.Zero ty) span

(* Checked dead branches (decision 0079 D3) reach MIR under a literal
   condition or a known scrutinee; fold them away here so only the
   taken branch is lowered. *)
let literal_bool (e : Hir.expr) =
  match e.Hir.edesc with
  | Hir.Expr_literal (Hir.Lit_bool, "true") -> Some true
  | Hir.Expr_literal (Hir.Lit_bool, "false") -> Some false
  | _ -> None

(* Alternate spellings of one literal value must fold alike:
   [0b1010] scrutinee matches [case 10]. *)
let normalize_hir_literal kind text =
  let lkind =
    match kind with
    | Hir.Lit_int -> Va_syntax.Ast.Lit_int
    | Hir.Lit_float -> Va_syntax.Ast.Lit_float
    | Hir.Lit_string -> Va_syntax.Ast.Lit_string
    | Hir.Lit_raw_string -> Va_syntax.Ast.Lit_raw_string
    | Hir.Lit_fenced_string -> Va_syntax.Ast.Lit_fenced_string
    | Hir.Lit_char -> Va_syntax.Ast.Lit_char
    | Hir.Lit_bool -> Va_syntax.Ast.Lit_bool
  in
  Builtin_prune.normalize_literal
    { Va_syntax.Ast.lkind; ltext = text; lspan = Span.dummy }

let known_scrutinee st (e : Hir.expr) =
  match e.Hir.edesc with
  | Hir.Expr_literal (kind, text) -> Some (normalize_hir_literal kind text)
  | Hir.Expr_name [ "builtin"; member ] -> (
      let t = st.B.target in
      match member with
      | "os" -> Some (Target.os_to_string t.os)
      | "arch" -> Some (Target.arch_to_string t.arch)
      | "abi" -> Some (Target.abi_to_string t.abi)
      | "endian" ->
          Some
            (match t.endian with
            | Target.Little -> "little"
            | Target.Big -> "big")
      | "optimize" -> Some (Target.optimize_to_string t.optimize)
      | "ptr_bits" -> Some (string_of_int t.ptr_bits)
      | _ -> None)
  | Hir.Expr_name [ "builtin"; _type_name; variant ] -> Some variant
  | Hir.Expr_name path -> (
      (* Only a type-variant path is a known scrutinee; a module
         member is a runtime value. *)
      let capitalized name =
        String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z'
      in
      match path with
      | head :: second :: _ when capitalized head || capitalized second -> (
          match List.rev path with last :: _ -> Some last | [] -> None)
      | _ -> None)
  | _ -> None

let arm_label (arm : Hir.arm) =
  match arm.Hir.apat with
  | None -> Some None
  | Some pat -> (
      match pat.Hir.pdesc with
      | Hir.Pat_wildcard | Hir.Pat_name _ -> Some None
      | Hir.Pat_literal (kind, text) ->
          Some (Some (normalize_hir_literal kind text))
      | Hir.Pat_path path -> (
          match List.rev path with last :: _ -> Some (Some last) | [] -> None)
      | Hir.Pat_range _ | Hir.Pat_tuple _ | Hir.Pat_record _ | Hir.Pat_type _
      | Hir.Pat_invalid ->
          None)

let rec lower_if ops st e cond capture then_block else_branch pruned =
  match (capture, literal_bool cond, pruned) with
  | None, Some taken, false ->
      let span = e.Hir.espan in
      let value =
        if taken then ops.B.block_value st then_block
        else
          match else_branch with
          | Some (Hir.Else_block block) -> ops.B.block_value st block
          | Some (Hir.Else_if expr) -> ops.B.expr st expr
          | None -> zero st e.Hir.ety span
      in
      if B.is_terminated st then value
      else Lower_hir_expr.coerce st value e.Hir.ety span
  | _ -> lower_if_unfolded ops st e cond capture then_block else_branch pruned

and lower_if_unfolded ops st e cond capture then_block else_branch pruned =
  let span = e.Hir.espan in
  let has_value =
    match e.Hir.ety with Hir.Ty_void | Hir.Ty_never -> false | _ -> true
  in
  let join_param =
    if has_value then
      Some (B.fresh_value st "if" e.Hir.ety span Mir.Prov_unknown)
    else None
  in
  let join = B.new_block st "if.join" (Option.to_list join_param) in
  let then_b = B.new_block st "if.then" [] in
  let else_b = B.new_block st "if.else" [] in
  (match capture with
  | Some name ->
      let cv = ops.B.expr st cond in
      let is_absent, inner_ty, unwrap_desc =
        match cond.Hir.ety with
        | Hir.Ty_error_union (success, _) ->
            ( B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown
                (Mir.Is_error cv) span,
              success,
              Some (Mir.Unwrap_error cv) )
        | Hir.Ty_optional inner ->
            ( B.emit_value st "is_null" Hir.Ty_bool Mir.Prov_unknown
                (Mir.Is_null cv) span,
              inner,
              Some (Mir.Unwrap_optional cv) )
        | ty ->
            (* Already narrowed past null/error by an earlier check:
               the capture binds the value itself, always present. *)
            ( B.emit_value st "is_absent" Hir.Ty_bool Mir.Prov_unknown
                (Mir.Const (Hir.Lit_bool, "false"))
                span,
              ty,
              None )
      in
      B.terminate st
        (Mir.Branch
           (is_absent, else_b.B.bid, [], then_b.B.bid, [], unwrap_desc = None))
        span;
      B.switch_to st then_b;
      B.push_scope st;
      let slot = B.new_slot st name inner_ty span in
      B.bind st name slot;
      let unwrapped =
        match unwrap_desc with
        | Some desc -> B.emit_value st name inner_ty cv.Mir.vprov desc span
        | None -> cv
      in
      B.emit st (Mir.Store (slot, unwrapped)) span;
      let tv = ops.B.block_value st then_block in
      B.pop_scope st;
      if not (B.is_terminated st) then
        B.jump_to st join
          (if has_value then [ Lower_hir_expr.coerce st tv e.Hir.ety span ]
           else [])
          span
  | None ->
      let cv = ops.B.expr st cond in
      B.terminate st
        (Mir.Branch (cv, then_b.B.bid, [], else_b.B.bid, [], pruned))
        span;
      B.switch_to st then_b;
      let tv = ops.B.block_value st then_block in
      if not (B.is_terminated st) then
        B.jump_to st join
          (if has_value then [ Lower_hir_expr.coerce st tv e.Hir.ety span ]
           else [])
          span);
  B.switch_to st else_b;
  (match else_branch with
  | Some (Hir.Else_block block) ->
      let ev = ops.B.block_value st block in
      if not (B.is_terminated st) then
        B.jump_to st join
          (if has_value then [ Lower_hir_expr.coerce st ev e.Hir.ety span ]
           else [])
          span
  | Some (Hir.Else_if expr) ->
      let ev = ops.B.expr st expr in
      if not (B.is_terminated st) then
        B.jump_to st join
          (if has_value then [ Lower_hir_expr.coerce st ev e.Hir.ety span ]
           else [])
          span
  | None ->
      if not (B.is_terminated st) then
        B.jump_to st join
          (if has_value then [ zero st e.Hir.ety span ] else [])
          span);
  B.switch_to st join;
  match join_param with Some v -> v | None -> zero st Hir.Ty_void span

and lower_switch ops st e scrutinee arms =
  let span = e.Hir.espan in
  let folded =
    match known_scrutinee st scrutinee with
    | None -> None
    | Some value ->
        (* A guarded arm whose label matches may or may not run, so
           it stops the fold: picking a later arm would ignore the
           guard. Only label-mismatched arms may be skipped. *)
        let rec pick = function
          | [] -> None
          | arm :: rest -> (
              match (arm_label arm, arm.Hir.aguard, arm.Hir.apayload) with
              | Some None, None, [] -> Some arm
              | Some (Some label), None, [] when label = value -> Some arm
              | Some (Some label), _, _ when label <> value -> pick rest
              | _ -> None)
        in
        pick arms
  in
  match folded with
  | Some arm ->
      let sv = ops.B.expr st scrutinee in
      B.push_scope st;
      (match arm.Hir.apat with
      | Some { Hir.pdesc = Hir.Pat_name name; pty; _ } ->
          let slot = B.new_slot st name pty arm.Hir.aspan in
          B.bind st name slot;
          B.emit st (Mir.Store (slot, sv)) arm.Hir.aspan
      | _ -> ());
      let value = ops.B.block_value st arm.Hir.abody in
      B.pop_scope st;
      if B.is_terminated st then value
      else Lower_hir_expr.coerce st value e.Hir.ety span
  | None ->
      (* Known scrutinee but no fold (a guard decides): arms whose
         label cannot match are dead. They were type-checked already
         (or skipped under the target-fact rule); drop them here so
         no dead switch body reaches MIR or LLVM in any mode. *)
      let arms =
        match known_scrutinee st scrutinee with
        | None -> arms
        | Some value ->
            List.filter
              (fun arm ->
                match arm_label arm with
                | Some (Some label) -> label = value
                | Some None | None -> true)
              arms
      in
      lower_switch_unfolded ops st e scrutinee arms

and lower_switch_unfolded ops st e scrutinee arms =
  let span = e.Hir.espan in
  let sv = ops.B.expr st scrutinee in
  let has_value =
    match e.Hir.ety with Hir.Ty_void | Hir.Ty_never -> false | _ -> true
  in
  let join_param =
    if has_value then
      Some (B.fresh_value st "switch" e.Hir.ety span Mir.Prov_unknown)
    else None
  in
  let join = B.new_block st "switch.join" (Option.to_list join_param) in
  let rec go = function
    | [] ->
        B.cleanup_then ops st ~error:false ~entries:(B.defer_snapshot st)
          (Mir.Trap Mir.Trap_unreachable) span
    | arm :: rest ->
        let arm_block = B.new_block st "switch.arm" [] in
        let next_block = B.new_block st "switch.next" [] in
        let matches = pattern_matches ops st sv arm in
        (match matches with
        | None -> B.jump_to st arm_block [] span
        | Some cond ->
            B.terminate st
              (Mir.Branch
                 (cond, arm_block.B.bid, [], next_block.B.bid, [], false))
              span);
        B.switch_to st arm_block;
        B.push_scope st;
        (* Bind pattern names (guard bindings) and payload fields. *)
        (match arm.Hir.apat with
        | Some pat -> (
            match pat.Hir.pdesc with
            | Hir.Pat_name name ->
                let slot = B.new_slot st name pat.Hir.pty arm.Hir.aspan in
                B.bind st name slot;
                B.emit st (Mir.Store (slot, sv)) arm.Hir.aspan
            | Hir.Pat_tuple pats ->
                List.iteri
                  (fun i (sub : Hir.pattern) ->
                    match sub.Hir.pdesc with
                    | Hir.Pat_name name ->
                        let slot =
                          B.new_slot st name sub.Hir.pty arm.Hir.aspan
                        in
                        B.bind st name slot;
                        let elem =
                          B.emit_value st name sub.Hir.pty sv.Mir.vprov
                            (Mir.Extract (sv, string_of_int i))
                            arm.Hir.aspan
                        in
                        B.emit st (Mir.Store (slot, elem)) arm.Hir.aspan
                    | _ -> ())
                  pats
            | Hir.Pat_record (_, fields) ->
                List.iter
                  (fun (field, (sub : Hir.pattern)) ->
                    match sub.Hir.pdesc with
                    | Hir.Pat_name name ->
                        let slot =
                          B.new_slot st name sub.Hir.pty arm.Hir.aspan
                        in
                        B.bind st name slot;
                        let elem =
                          B.emit_value st name sub.Hir.pty sv.Mir.vprov
                            (Mir.Extract (sv, field))
                            arm.Hir.aspan
                        in
                        B.emit st (Mir.Store (slot, elem)) arm.Hir.aspan
                    | _ -> ())
                  fields
            | Hir.Pat_wildcard | Hir.Pat_literal _ | Hir.Pat_range _
            | Hir.Pat_path _ | Hir.Pat_type _ | Hir.Pat_invalid ->
                ())
        | None -> ());
        List.iter
          (fun (field, name, ty) ->
            let slot = B.new_slot st name ty arm.Hir.aspan in
            B.bind st name slot;
            let payload =
              if field = "" then
                B.emit_value st name ty sv.Mir.vprov
                  (Mir.Convert (sv, ty))
                  arm.Hir.aspan
              else
                B.emit_value st name ty sv.Mir.vprov
                  (Mir.Extract (sv, field))
                  arm.Hir.aspan
            in
            B.emit st (Mir.Store (slot, payload)) arm.Hir.aspan)
          arm.Hir.apayload;
        (* A type arm without a capture still converts, so flow
           analysis knows which member is present on this path: a
           plain member discharges a must-consume obligation, and a
           dropped must-consume member is reported. *)
        (match arm.Hir.apat with
        | Some { Hir.pdesc = Hir.Pat_type member; _ } when arm.Hir.apayload = []
          ->
            ignore
              (B.emit_value st "case.member" member sv.Mir.vprov
                 (Mir.Convert (sv, member))
                 arm.Hir.aspan)
        | _ -> ());
        let guard_ok =
          match arm.Hir.aguard with
          | None -> true
          | Some guard ->
              let gv = ops.B.expr st guard in
              let body_block = B.new_block st "switch.body" [] in
              B.terminate st
                (Mir.Branch
                   (gv, body_block.B.bid, [], next_block.B.bid, [], false))
                span;
              B.switch_to st body_block;
              true
        in
        ignore guard_ok;
        let av = ops.B.block_value st arm.Hir.abody in
        B.pop_scope st;
        if not (B.is_terminated st) then
          B.jump_to st join
            (if has_value then [ Lower_hir_expr.coerce st av e.Hir.ety span ]
             else [])
            span;
        B.switch_to st next_block;
        go rest
  in
  go arms;
  B.switch_to st join;
  match join_param with Some v -> v | None -> zero st Hir.Ty_void span

and pattern_matches ops st sv arm =
  let span = arm.Hir.aspan in
  match arm.Hir.apat with
  | None -> None
  | Some pat -> (
      match pat.Hir.pdesc with
      | Hir.Pat_wildcard | Hir.Pat_name _ -> None
      | Hir.Pat_literal (kind, text) ->
          let lit =
            B.emit_value st "case" sv.Mir.vty Mir.Prov_unknown
              (Mir.Const (kind, text))
              span
          in
          Some
            (B.emit_value st "case.eq" Hir.Ty_bool Mir.Prov_unknown
               (Mir.Binary (Va_syntax.Ast.Eq, sv, lit, false))
               span)
      | Hir.Pat_path path ->
          Some
            (B.emit_value st "is_variant" Hir.Ty_bool Mir.Prov_unknown
               (Mir.Discriminant (sv, path))
               span)
      | Hir.Pat_range (lo, hi, inclusive) ->
          let lo_v = ops.B.expr st lo in
          let hi_v = ops.B.expr st hi in
          let ge =
            B.emit_value st "case.ge" Hir.Ty_bool Mir.Prov_unknown
              (Mir.Binary (Va_syntax.Ast.Ge, sv, lo_v, false))
              span
          in
          let le_op =
            if inclusive then Va_syntax.Ast.Le else Va_syntax.Ast.Lt
          in
          let le =
            B.emit_value st "case.le" Hir.Ty_bool Mir.Prov_unknown
              (Mir.Binary (le_op, sv, hi_v, false))
              span
          in
          Some
            (B.emit_value st "case.and" Hir.Ty_bool Mir.Prov_unknown
               (Mir.Binary (Va_syntax.Ast.Bit_and, ge, le, false))
               span)
      | Hir.Pat_type member ->
          Some (Lower_hir_coerce.union_member_test st sv member span)
      | Hir.Pat_tuple _ | Hir.Pat_record _ | Hir.Pat_invalid -> None)

and lower_while ops st e label cond capture body =
  match (capture, literal_bool cond) with
  | None, Some false -> zero st e.Hir.ety e.Hir.espan
  | _ -> lower_while_unfolded ops st e label cond capture body

and lower_while_unfolded ops st e label cond capture body =
  let span = e.Hir.espan in
  let has_value =
    match e.Hir.ety with Hir.Ty_void | Hir.Ty_never -> false | _ -> true
  in
  let header = B.new_block st "while.header" [] in
  let body_b = B.new_block st "while.body" [] in
  let exit_param =
    if has_value then
      Some (B.fresh_value st "while" e.Hir.ety span Mir.Prov_unknown)
    else None
  in
  let exit_b = B.new_block st "while.exit" (Option.to_list exit_param) in
  B.jump_to st header [] span;
  B.switch_to st header;
  let capture_binding = ref None in
  (match capture with
  | Some name ->
      let cv = ops.B.expr st cond in
      let is_absent, inner_ty, unwrap_desc =
        match cond.Hir.ety with
        | Hir.Ty_error_union (success, _) ->
            ( B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown
                (Mir.Is_error cv) span,
              success,
              Some (Mir.Unwrap_error cv) )
        | Hir.Ty_optional inner ->
            ( B.emit_value st "is_null" Hir.Ty_bool Mir.Prov_unknown
                (Mir.Is_null cv) span,
              inner,
              Some (Mir.Unwrap_optional cv) )
        | ty ->
            (* Already narrowed past null/error by an earlier check:
               the capture binds the value itself, always present. *)
            ( B.emit_value st "is_absent" Hir.Ty_bool Mir.Prov_unknown
                (Mir.Const (Hir.Lit_bool, "false"))
                span,
              ty,
              None )
      in
      capture_binding := Some (name, inner_ty, cv, unwrap_desc);
      B.terminate st
        (Mir.Branch
           ( is_absent,
             exit_b.B.bid,
             (if has_value then [ zero st e.Hir.ety span ] else []),
             body_b.B.bid,
             [],
             unwrap_desc = None ))
        span
  | None ->
      let cv = ops.B.expr st cond in
      B.terminate st
        (Mir.Branch
           ( cv,
             body_b.B.bid,
             [],
             exit_b.B.bid,
             (if has_value then [ zero st e.Hir.ety span ] else []),
             false ))
        span);
  B.switch_to st body_b;
  B.push_scope st;
  (match !capture_binding with
  | Some (name, inner_ty, cv, unwrap_desc) ->
      let slot = B.new_slot st name inner_ty span in
      B.bind st name slot;
      let unwrapped =
        match unwrap_desc with
        | Some desc -> B.emit_value st name inner_ty cv.Mir.vprov desc span
        | None -> cv
      in
      B.emit st (Mir.Store (slot, unwrapped)) span
  | None -> ());
  let saved_loops = st.B.loops in
  st.B.loops <-
    {
      B.llabel = label;
      lbreak = exit_b.B.bid;
      lcontinue = header.B.bid;
      ldefer_count = List.length (B.defer_snapshot st);
      lbreak_ty = e.Hir.ety;
    }
    :: saved_loops;
  ignore (ops.B.block_value st body);
  B.pop_scope st;
  st.B.loops <- saved_loops;
  if not (B.is_terminated st) then B.jump_to st header [] span;
  B.switch_to st exit_b;
  (* [while true] with no [break] aimed at it never reaches its
     exit: terminate the exit block so following code lowers dead
     and block-exit defer cleanup is not emitted into it. *)
  (match (capture, literal_bool cond) with
  | None, Some true ->
      let has_break =
        List.exists
          (fun (b : B.block_builder) ->
            match b.B.bterm with
            | Some { Mir.tdesc = Mir.Jump (bid, _); _ } -> bid = exit_b.B.bid
            | _ -> false)
          st.B.blocks_rev
      in
      if not has_break then B.terminate st (Mir.Trap Mir.Trap_panic) span
  | _ -> ());
  match exit_param with
  | Some v -> v
  | None ->
      if B.is_terminated st then
        B.fresh_value st "while" Hir.Ty_void span Mir.Prov_unknown
      else zero st Hir.Ty_void span

let lower_control ops st (e : Hir.expr) : Mir.value =
  match e.Hir.edesc with
  | Hir.Expr_if (cond, capture, then_block, else_branch, pruned) ->
      lower_if ops st e cond capture then_block else_branch pruned
  | Hir.Expr_switch (scrutinee, arms) -> lower_switch ops st e scrutinee arms
  | Hir.Expr_while (label, cond, capture, body) ->
      lower_while ops st e label cond capture body
  | _ -> zero st e.Hir.ety e.Hir.espan
