module Ast = Va_syntax.Ast

(** Owner-head pattern algebra: matching, specificity, and the exact signature
    comparison a specialization must pass. A pattern is an owner type whose
    binder arguments are bare names listed in [binders]; every other argument is
    concrete. *)

let last_name path =
  match List.rev path with id :: _ -> id.Ast.name | [] -> ""

let rec ty_equal (a : Ast.ty) (b : Ast.ty) : bool =
  match (a.tdesc, b.tdesc) with
  | Ast.Ty_name pa, Ast.Ty_name pb -> last_name pa = last_name pb
  | Ast.Ty_applied (pa, aa), Ast.Ty_applied (pb, ab) ->
      last_name pa = last_name pb
      && List.length aa = List.length ab
      && List.for_all2 ty_equal aa ab
  | Ast.Ty_pointer x, Ast.Ty_pointer y
  | Ast.Ty_optional x, Ast.Ty_optional y
  | Ast.Ty_many_pointer x, Ast.Ty_many_pointer y ->
      ty_equal x y
  | Ast.Ty_sentinel_pointer (_, x), Ast.Ty_sentinel_pointer (_, y) ->
      ty_equal x y
  | Ast.Ty_slice (ca, x), Ast.Ty_slice (cb, y) -> ca = cb && ty_equal x y
  | Ast.Ty_array (_, x), Ast.Ty_array (_, y) -> ty_equal x y
  | Ast.Ty_tuple xs, Ast.Ty_tuple ys | Ast.Ty_union xs, Ast.Ty_union ys ->
      List.length xs = List.length ys && List.for_all2 ty_equal xs ys
  | Ast.Ty_record fa, Ast.Ty_record fb ->
      List.length fa = List.length fb
      && List.for_all2
           (fun (x : Ast.field) (y : Ast.field) ->
             x.fname.name = y.fname.name && ty_equal x.fty y.fty)
           fa fb
  | Ast.Ty_fn sa, Ast.Ty_fn sb -> sig_equal sa sb
  | Ast.Ty_literal la, Ast.Ty_literal lb -> la.ltext = lb.ltext
  | Ast.Ty_error, Ast.Ty_error | Ast.Ty_null, Ast.Ty_null -> true
  | _ -> false

and sig_equal (a : Ast.fn_sig) (b : Ast.fn_sig) : bool =
  List.length a.params = List.length b.params
  && List.for_all2 param_equal a.params b.params
  &&
  match (a.ret, b.ret) with
  | Some x, Some y -> ty_equal x y
  | None, None -> true
  | _ -> false

and param_equal (a : Ast.param) (b : Ast.param) : bool =
  let name_of (p : Ast.param) =
    match p.pdesc with Ast.Param_name id -> Some id.name | _ -> None
  in
  name_of a = name_of b
  && a.prest = b.prest
  &&
  match (a.pty, b.pty) with
  | Some x, Some y -> ty_equal x y
  | None, None -> true
  | _ -> false

let rec subst_ty subst (ty : Ast.ty) : Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = ty.tspan } in
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> (
      match List.assoc_opt id.name subst with Some t -> t | None -> ty)
  | Ast.Ty_applied (path, args) ->
      mk (Ast.Ty_applied (path, List.map (subst_ty subst) args))
  | Ast.Ty_pointer t -> mk (Ast.Ty_pointer (subst_ty subst t))
  | Ast.Ty_optional t -> mk (Ast.Ty_optional (subst_ty subst t))
  | Ast.Ty_many_pointer t -> mk (Ast.Ty_many_pointer (subst_ty subst t))
  | Ast.Ty_sentinel_pointer (s, t) ->
      mk (Ast.Ty_sentinel_pointer (s, subst_ty subst t))
  | Ast.Ty_slice (c, t) -> mk (Ast.Ty_slice (c, subst_ty subst t))
  | Ast.Ty_array (n, t) -> mk (Ast.Ty_array (n, subst_ty subst t))
  | Ast.Ty_tuple ts -> mk (Ast.Ty_tuple (List.map (subst_ty subst) ts))
  | Ast.Ty_union ts -> mk (Ast.Ty_union (List.map (subst_ty subst) ts))
  | Ast.Ty_record fields ->
      mk
        (Ast.Ty_record
           (List.map
              (fun (f : Ast.field) -> { f with Ast.fty = subst_ty subst f.fty })
              fields))
  | Ast.Ty_fn sig_ -> mk (Ast.Ty_fn (subst_sig subst sig_))
  | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null
  | Ast.Ty_invalid ->
      ty

and subst_sig subst (sig_ : Ast.fn_sig) : Ast.fn_sig =
  {
    sig_ with
    Ast.params =
      List.map
        (fun (p : Ast.param) ->
          { p with Ast.pty = Option.map (subst_ty subst) p.pty })
        sig_.params;
    ret = Option.map (subst_ty subst) sig_.ret;
  }

(* Match [pattern] against [actual], binding pattern binders.
   [rigid] names in [actual] are another pattern's binders: a concrete
   pattern argument never matches one, a binder binds to it. *)
let match_pattern ~binders ~rigid (pattern : Ast.ty) (actual : Ast.ty) :
    (string * Ast.ty) list option =
  let bindings = ref [] in
  let rec go (pat : Ast.ty) (act : Ast.ty) : bool =
    match pat.tdesc with
    | Ast.Ty_name [ id ] when List.mem id.name binders -> (
        match List.assoc_opt id.name !bindings with
        | Some bound -> ty_equal bound act
        | None ->
            bindings := (id.name, act) :: !bindings;
            true)
    | _ -> (
        match act.tdesc with
        | Ast.Ty_name [ id ] when List.mem id.name rigid -> false
        | _ -> (
            match (pat.tdesc, act.tdesc) with
            | Ast.Ty_applied (pa, aa), Ast.Ty_applied (pb, ab) ->
                last_name pa = last_name pb
                && List.length aa = List.length ab
                && List.for_all2 go aa ab
            | Ast.Ty_pointer x, Ast.Ty_pointer y
            | Ast.Ty_optional x, Ast.Ty_optional y
            | Ast.Ty_many_pointer x, Ast.Ty_many_pointer y ->
                go x y
            | Ast.Ty_slice (ca, x), Ast.Ty_slice (cb, y) -> ca = cb && go x y
            | Ast.Ty_tuple xs, Ast.Ty_tuple ys
            | Ast.Ty_union xs, Ast.Ty_union ys ->
                List.length xs = List.length ys && List.for_all2 go xs ys
            | Ast.Ty_record fa, Ast.Ty_record fb ->
                List.length fa = List.length fb
                && List.for_all2
                     (fun (x : Ast.field) (y : Ast.field) ->
                       x.fname.name = y.fname.name && go x.fty y.fty)
                     fa fb
            | _ -> ty_equal pat act))
  in
  if go pattern actual then Some !bindings else None

(* Can both patterns match one instantiation? Binders on both sides
   are variables; a binder bound twice must agree. *)
let patterns_overlap ~binders_a (a : Ast.ty) ~binders_b (b : Ast.ty) : bool =
  let bindings = ref [] in
  let resolve side name = List.assoc_opt (side, name) !bindings in
  let rec go (x : Ast.ty) (y : Ast.ty) : bool =
    let x_binder =
      match x.tdesc with
      | Ast.Ty_name [ id ] when List.mem id.name binders_a -> Some id.name
      | _ -> None
    in
    let y_binder =
      match y.tdesc with
      | Ast.Ty_name [ id ] when List.mem id.name binders_b -> Some id.name
      | _ -> None
    in
    match (x_binder, y_binder) with
    | Some xn, Some yn -> (
        (* Link the two variables through a shared rigid marker. *)
        let marker side name : Ast.ty =
          {
            Ast.tdesc =
              Ast.Ty_name
                [ { Ast.name = "\x00" ^ side ^ name; nspan = x.tspan } ];
            tspan = x.tspan;
          }
        in
        match (resolve "a" xn, resolve "b" yn) with
        | None, None ->
            bindings :=
              (("a", xn), marker "a" xn)
              :: (("b", yn), marker "a" xn)
              :: !bindings;
            true
        | Some bound, None ->
            bindings := (("b", yn), bound) :: !bindings;
            true
        | None, Some bound ->
            bindings := (("a", xn), bound) :: !bindings;
            true
        | Some bx, Some by -> ty_equal bx by)
    | Some xn, None -> (
        match resolve "a" xn with
        | Some bound -> go bound y
        | None ->
            bindings := (("a", xn), y) :: !bindings;
            true)
    | None, Some yn -> (
        match resolve "b" yn with
        | Some bound -> go x bound
        | None ->
            bindings := (("b", yn), x) :: !bindings;
            true)
    | None, None -> (
        match (x.tdesc, y.tdesc) with
        | Ast.Ty_applied (pa, aa), Ast.Ty_applied (pb, ab) ->
            last_name pa = last_name pb
            && List.length aa = List.length ab
            && List.for_all2 go aa ab
        | Ast.Ty_pointer p, Ast.Ty_pointer q
        | Ast.Ty_optional p, Ast.Ty_optional q
        | Ast.Ty_many_pointer p, Ast.Ty_many_pointer q ->
            go p q
        | Ast.Ty_slice (ca, p), Ast.Ty_slice (cb, q) -> ca = cb && go p q
        | Ast.Ty_tuple xs, Ast.Ty_tuple ys | Ast.Ty_union xs, Ast.Ty_union ys ->
            List.length xs = List.length ys && List.for_all2 go xs ys
        | _ -> ty_equal x y)
  in
  go a b

(* [subsumes general specific]: every instantiation matching
   [specific] also matches [general]. *)
let subsumes ~binders_general general ~binders_specific specific =
  match_pattern ~binders:binders_general ~rigid:binders_specific general
    specific
  <> None

type specificity = Equal | More_specific | Less_specific | Incomparable

let specificity ~binders_a a ~binders_b b =
  let a_more_general =
    subsumes ~binders_general:binders_a a ~binders_specific:binders_b b
  in
  let b_more_general =
    subsumes ~binders_general:binders_b b ~binders_specific:binders_a a
  in
  match (a_more_general, b_more_general) with
  | true, true -> Equal
  | true, false -> Less_specific
  | false, true -> More_specific
  | false, false -> Incomparable

(* Exact signature check for a specialization against the more
   general definition, after substituting the general binders with
   the specialization pattern. Returns the differing part, if any.
   Owner-binder type parameters are already stripped by the caller;
   method-introduced type parameters remain and must match by name. *)
let signature_difference ~general_sig ~general_unsafe ~general_vis ~subst
    ~spec_sig ~spec_unsafe ~spec_vis : string option =
  let general_sig = subst_sig subst general_sig in
  let param_name (p : Ast.param) =
    match p.pdesc with
    | Ast.Param_name id -> Some id.name
    | Ast.Param_pattern _ -> None
    | Ast.Param_variadic -> Some "..."
  in
  let is_type_param (p : Ast.param) =
    match p.pty with
    | Some { Ast.tdesc = Ast.Ty_name [ id ]; _ } -> id.name = "type"
    | _ -> false
  in
  if general_unsafe <> spec_unsafe then
    Some
      (if spec_unsafe then "it is `unsafe` where the generic method is not"
       else "it is not `unsafe` where the generic method is")
  else if general_vis <> spec_vis then
    Some "its visibility differs from the generic method"
  else if
    List.map param_name (List.filter is_type_param general_sig.Ast.params)
    <> List.map param_name (List.filter is_type_param spec_sig.Ast.params)
  then Some "its method type parameters differ from the generic method"
  else
    let general_params =
      List.filter (fun p -> not (is_type_param p)) general_sig.Ast.params
    in
    let spec_params =
      List.filter (fun p -> not (is_type_param p)) spec_sig.Ast.params
    in
    if List.length general_params <> List.length spec_params then
      Some "its parameter count differs from the generic method"
    else
      let rec check_params = function
        | [] -> None
        | (g, s) :: rest ->
            if param_name g <> param_name s then
              Some
                (Printf.sprintf
                   "parameter `%s` is named `%s` in the generic method; named \
                    arguments are part of the call surface"
                   (Option.value (param_name s) ~default:"_")
                   (Option.value (param_name g) ~default:"_"))
            else if g.prest <> s.prest then
              Some "a rest parameter differs from the generic method"
            else if
              match (g.pty, s.pty) with
              | Some x, Some y -> not (ty_equal x y)
              | None, None -> false
              | _ -> true
            then
              let receiver = param_name g = Some "self" in
              Some
                (if receiver then
                   "its receiver form differs from the generic method"
                 else
                   Printf.sprintf
                     "parameter `%s` has a different type than in the generic \
                      method"
                     (Option.value (param_name g) ~default:"_"))
            else check_params rest
      in
      match check_params (List.combine general_params spec_params) with
      | Some _ as diff -> diff
      | None -> (
          match (general_sig.ret, spec_sig.ret) with
          | Some x, Some y when not (ty_equal x y) ->
              Some "its return type differs from the generic method"
          | Some _, None | None, Some _ ->
              Some "its return type differs from the generic method"
          | _ -> None)

(* Monotonic with specificity: replacing a binder by anything
   concrete, or nesting an applied pattern where a binder was,
   raises the score. Validation rejects incomparable overlaps, so
   the highest-scoring matching definition is the specialization
   that wins. *)
let rec specificity_score binders (ty : Ast.ty) : int =
  match ty.tdesc with
  | Ast.Ty_name [ id ] when List.mem id.name binders -> 0
  | Ast.Ty_applied (_, args) ->
      1 + List.fold_left (fun acc a -> acc + specificity_score binders a) 0 args
  | Ast.Ty_pointer t | Ast.Ty_optional t | Ast.Ty_many_pointer t ->
      1 + specificity_score binders t
  | Ast.Ty_slice (_, t) -> 1 + specificity_score binders t
  | Ast.Ty_tuple ts | Ast.Ty_union ts ->
      1 + List.fold_left (fun acc a -> acc + specificity_score binders a) 0 ts
  | Ast.Ty_record fields ->
      1
      + List.fold_left
          (fun acc (f : Ast.field) -> acc + specificity_score binders f.fty)
          0 fields
  | _ -> 1
