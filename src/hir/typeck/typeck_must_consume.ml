open Typeck_state
module Ast = Va_syntax.Ast

(* #[must_consume(using = [close, detach])] on a struct, an enum, or a
   type function returning one. The listed methods are the only ones
   that finish a value. A finisher is a method on the type, or a
   defining-module function taking the value as its [self] parameter
   (the backdrop-first shape, [fn wait(bd, self: Child)]), with
   receiver [self: T] or [self: *T]. Everything is validated at the
   declaration: a listed name that does not exist, is a field, is a
   free function without a receiver, belongs to another type, has the
   wrong receiver, or only exists for one specialization of a generic
   type is an error naming that name. *)

type decl_kind = Concrete | Generic of string list

let join_handle_decl =
  {
    Hir.mc_path = [ "thread"; "JoinHandle" ];
    mc_finishers = [ "join"; "detach" ];
    mc_finisher_sigs =
      [
        "join(self: thread.JoinHandle(T)): T | thread.PanicError";
        "detach(self: thread.JoinHandle(T)): void";
      ];
    mc_self_indices = [ 0; 0 ];
    mc_borrowers = [];
  }

(* Compiler-backed backdrop surface: when the backdrop package is
   not loaded (in-memory checking), these declarations carry the
   same obligation the annotated stdlib types declare, so deleting
   the hardcoded recognition table cannot lose it. When the package
   is loaded the real declarations say the same thing. *)
let backdrop_surface_decls =
  [
    {
      Hir.mc_path = [ "backdrop"; "CancelSource" ];
      mc_finishers = [ "close" ];
      mc_finisher_sigs = [ "close(self: CancelSource): void" ];
      mc_self_indices = [ 0 ];
      mc_borrowers = [ ("cancel", 0) ];
    };
    {
      Hir.mc_path = [ "backdrop"; "OwnedBackdrop" ];
      mc_finishers = [ "close" ];
      mc_finisher_sigs = [ "close(self: OwnedBackdrop): void" ];
      mc_self_indices = [ 0 ];
      mc_borrowers = [ ("backdrop", 0); ("clone", 0) ];
    };
  ]

let is_type_fn (f : Ast.item) =
  match f.idesc with
  | Ast.Item_fn fn -> (
      match fn.fsig.Ast.ret with
      | Some { Ast.tdesc = Ast.Ty_name [ id ]; _ } -> id.Ast.name = "type"
      | _ -> false)
  | _ -> false

let type_fn_binders (f : Ast.item) =
  match f.idesc with
  | Ast.Item_fn fn ->
      List.filter_map
        (fun (p : Ast.param) ->
          match (p.Ast.pdesc, p.Ast.pty) with
          | Ast.Param_name id, Some { Ast.tdesc = Ast.Ty_name [ t ]; _ }
            when t.Ast.name = "type" ->
              Some id.Ast.name
          | _ -> None)
        fn.fsig.Ast.params
  | _ -> []

(* The receiver type a finisher must take, as written: [T], [*T], or
   for a generic type [T(A, B)] / [*T(A, B)] with binder arguments. *)
let receiver_matches ~type_name ~kind (ty : Ast.ty) =
  let base_matches (ty : Ast.ty) =
    match (kind, ty.Ast.tdesc) with
    | Concrete, Ast.Ty_name [ id ] -> id.Ast.name = type_name
    | Generic binders, Ast.Ty_applied ([ id ], args) ->
        id.Ast.name = type_name
        && List.length args = List.length binders
        && List.for_all2
             (fun binder (arg : Ast.ty) ->
               match arg.Ast.tdesc with
               | Ast.Ty_name [ a ] -> a.Ast.name = binder
               | _ -> false)
             binders args
    | Generic _, Ast.Ty_name [ id ] -> id.Ast.name = type_name
    | _ -> false
  in
  match ty.Ast.tdesc with
  | Ast.Ty_pointer inner -> base_matches inner
  | _ -> base_matches ty

(* A receiver naming this type at one concrete instantiation, where
   the declaration is generic: a specialization-only finisher. *)
let receiver_is_specialization ~type_name ~kind (ty : Ast.ty) =
  match kind with
  | Concrete -> false
  | Generic _ ->
      let rec base (ty : Ast.ty) =
        match ty.Ast.tdesc with
        | Ast.Ty_pointer inner -> base inner
        | Ast.Ty_applied ([ id ], _) -> id.Ast.name = type_name
        | _ -> false
      in
      base ty && not (receiver_matches ~type_name ~kind ty)

let owner_matches ~type_name ~kind (item : Ast.item) =
  match item.idesc with
  | Ast.Item_fn fn -> (
      match fn.fowner with
      | None -> false
      | Some owner -> (
          Ast.owner_base_name fn.fowner = Some type_name
          &&
          match kind with
          | Concrete -> true
          | Generic _ -> (
              Ast.head_is_generic fn.fowner_binders fn.fowner
              ||
              match owner.Ast.tdesc with
              | Ast.Ty_name [ id ] -> id.Ast.name = type_name
              | _ -> false)))
  | _ -> false

let owner_is_specialization ~type_name ~kind (item : Ast.item) =
  match (kind, item.idesc) with
  | Generic _, Ast.Item_fn fn ->
      Ast.owner_base_name fn.fowner = Some type_name
      && not (owner_matches ~type_name ~kind item)
  | _ -> false

let self_param (item : Ast.item) =
  match item.idesc with
  | Ast.Item_fn fn ->
      List.find_map
        (fun (p : Ast.param) ->
          match (p.Ast.pdesc, p.Ast.pty) with
          | Ast.Param_name id, Some ty when id.Ast.name = "self" -> Some ty
          | _ -> None)
        fn.fsig.Ast.params
  | _ -> None

let fn_name (item : Ast.item) =
  match item.idesc with Ast.Item_fn fn -> Some fn.fname.Ast.name | _ -> None

type candidate =
  | Valid
  | Wrong_receiver of string
  | Specialization_only
  | Not_a_method of string

let classify ~type_name ~kind ~fields items name =
  let named = List.filter (fun item -> fn_name item = Some name) items in
  let verdicts =
    List.map
      (fun item ->
        let owner =
          Ast.owner_base_name
            (match (item : Ast.item).idesc with
            | Ast.Item_fn fn -> fn.fowner
            | _ -> None)
        in
        match self_param item with
        | Some _ when Option.is_some owner && owner <> Some type_name ->
            Not_a_method
              ("it is a method on `"
              ^ Option.value owner ~default:"?"
              ^ "`, not on `" ^ type_name ^ "`")
        | Some ty when receiver_matches ~type_name ~kind ty ->
            if owner_matches ~type_name ~kind item || owner = None then Valid
            else
              Not_a_method
                ("it is a method on `"
                ^ Option.value owner ~default:"?"
                ^ "`, not on `" ^ type_name ^ "`")
        | Some ty when receiver_is_specialization ~type_name ~kind ty ->
            Specialization_only
        | Some ty ->
            if owner_is_specialization ~type_name ~kind item then
              Specialization_only
            else
              Wrong_receiver
                ("its receiver is `self: " ^ Ast.ty_display [] ty
               ^ "`, but a finisher for `" ^ type_name ^ "` must take `self: "
               ^ type_name ^ "` or `self: *" ^ type_name ^ "`")
        | None -> (
            match owner with
            | Some other when other <> type_name ->
                Not_a_method
                  ("it is a method on `" ^ other ^ "`, not on `" ^ type_name
                 ^ "`")
            | Some _ ->
                Wrong_receiver
                  ("it has no `self` receiver, so it cannot finish a `"
                 ^ type_name ^ "` value")
            | None ->
                Not_a_method "it is a free function without a `self` receiver"))
      named
  in
  if List.mem Valid verdicts then Valid
  else if List.mem Specialization_only verdicts then Specialization_only
  else
    match verdicts with
    | Wrong_receiver msg :: _ -> Wrong_receiver msg
    | Not_a_method msg :: _ -> Not_a_method msg
    | _ ->
        if List.mem name fields then
          Not_a_method ("`" ^ name ^ "` is a field of `" ^ type_name ^ "`")
        else Not_a_method "no such method is defined in this module"

let method_names ~type_name ~kind items =
  List.filter_map
    (fun item ->
      match fn_name item with
      | Some name when classify ~type_name ~kind ~fields:[] items name = Valid
        ->
          Some name
      | _ -> None)
    items
  |> List.sort_uniq compare

(* Display signature and receiver index of the valid finisher item, for
   diagnostics and call-site classification. Type parameters are not
   value arguments and stay out of both. *)
let finisher_info ~type_name ~kind items name =
  let valid item =
    fn_name item = Some name
    && classify ~type_name ~kind ~fields:[] items name = Valid
    &&
    match self_param item with
    | Some ty -> receiver_matches ~type_name ~kind ty
    | None -> false
  in
  match List.find_opt valid items with
  | Some { idesc = Ast.Item_fn fn; _ } ->
      let is_type_param (param : Ast.param) =
        match param.pty with
        | Some { Ast.tdesc = Ast.Ty_name [ id ]; _ } -> id.Ast.name = "type"
        | _ -> false
      in
      let params =
        List.filter (fun param -> not (is_type_param param)) fn.fsig.Ast.params
      in
      let display (param : Ast.param) =
        let pname =
          match param.pdesc with
          | Ast.Param_name id -> id.Ast.name
          | Ast.Param_pattern _ -> "_"
          | Ast.Param_variadic -> "..."
        in
        match param.pty with
        | Some ty -> pname ^ ": " ^ Ast.ty_display [] ty
        | None -> pname
      in
      let ret =
        match fn.fsig.Ast.ret with
        | Some ty -> Ast.ty_display [] ty
        | None -> "void"
      in
      let self_index =
        let rec go i = function
          | [] -> 0
          | (param : Ast.param) :: rest -> (
              match param.pdesc with
              | Ast.Param_name id when id.Ast.name = "self" -> i
              | _ -> go (i + 1) rest)
        in
        go 0 params
      in
      ( name ^ "(" ^ String.concat ", " (List.map display params) ^ "): " ^ ret,
        self_index )
  | _ -> (name, 0)

let validate_decl ctx items ~type_name ~kind ~fields (attr : Ast.attribute) =
  let required =
    "#[must_consume(using = [close])] naming the methods that finish a `"
    ^ type_name ^ "` value"
  in
  let finishers =
    match (attr.Ast.aargs, attr.Ast.anamed) with
    | [], [ (key, value) ] when key.Ast.name = "using" -> (
        match value.Ast.edesc with
        | Ast.Expr_list elems ->
            if elems = [] then
              error ctx "E0520" value.Ast.espan
                ("#[must_consume] on `" ^ type_name
               ^ "` lists no finishers: write " ^ required
               ^ ", with at least one method");
            List.filter_map
              (fun (e : Ast.expr) ->
                match e.Ast.edesc with
                | Ast.Expr_name [ id ] -> Some (id.Ast.name, id.Ast.nspan)
                | _ ->
                    error ctx "E0520" e.Ast.espan
                      ("a finisher in #[must_consume(using = [...])] on `"
                     ^ type_name ^ "` must be a plain method name");
                    None)
              elems
        | _ ->
            error ctx "E0520" value.Ast.espan
              ("#[must_consume] on `" ^ type_name
             ^ "` takes a list of finisher names: write " ^ required);
            [])
    | _ ->
        error ctx "E0520" attr.Ast.aspan
          ("#[must_consume] on `" ^ type_name ^ "` must be written as "
         ^ required);
        []
  in
  let seen = ref [] in
  List.iter
    (fun (name, span) ->
      if List.mem name !seen then
        error ctx "E0520" span
          ("finisher `" ^ name ^ "` is listed twice in #[must_consume] on `"
         ^ type_name ^ "`")
      else seen := name :: !seen)
    finishers;
  List.iter
    (fun (name, span) ->
      match classify ~type_name ~kind ~fields items name with
      | Valid -> ()
      | Specialization_only ->
          error ctx "E0522" span
            ("finisher `" ^ name ^ "` for generic type `" ^ type_name
           ^ "` only exists for one specialization, so other instantiations \
              would have no way to finish. Define it for every instantiation, \
              for example `fn " ^ type_name ^ "(T: type)." ^ name ^ "(self: "
           ^ type_name ^ "(T))`")
      | Wrong_receiver msg ->
          error ctx "E0522" span
            ("`" ^ name ^ "` cannot finish a `" ^ type_name ^ "` value: " ^ msg)
      | Not_a_method msg ->
          let known = method_names ~type_name ~kind items in
          error ctx "E0521" span
            ("`" ^ name ^ "` cannot finish a `" ^ type_name ^ "` value: " ^ msg
            ^
            if known = [] then ""
            else
              ". Methods on `" ^ type_name ^ "` are: "
              ^ String.concat ", " known))
    finishers;
  let infos =
    List.map
      (fun (name, _) -> finisher_info ~type_name ~kind items name)
      finishers
  in
  {
    Hir.mc_path = [ ctx.module_name; type_name ];
    mc_finishers = List.map fst finishers;
    mc_finisher_sigs = List.map fst infos;
    mc_self_indices = List.map snd infos;
    mc_borrowers =
      List.filter_map
        (fun item ->
          match fn_name item with
          | Some name
            when (not (List.mem name (List.map fst finishers)))
                 && classify ~type_name ~kind ~fields:[] items name = Valid ->
              Some (name, snd (finisher_info ~type_name ~kind items name))
          | _ -> None)
        items
      |> List.sort_uniq compare;
  }

let validate ctx (items : Ast.item list) =
  List.concat_map
    (fun (item : Ast.item) ->
      List.concat_map
        (fun (attr : Ast.attribute) ->
          if attr.Ast.aname.Ast.name <> "must_consume" then []
          else
            match item.idesc with
            | Ast.Item_struct s ->
                [
                  validate_decl ctx items ~type_name:s.sname.Ast.name
                    ~kind:Concrete
                    ~fields:
                      (List.map
                         (fun (f : Ast.field) -> f.fname.Ast.name)
                         s.sfields)
                    attr;
                ]
            | Ast.Item_enum e when not e.eerror ->
                [
                  validate_decl ctx items ~type_name:e.ename.Ast.name
                    ~kind:Concrete ~fields:[] attr;
                ]
            | Ast.Item_fn fn when is_type_fn item ->
                [
                  validate_decl ctx items ~type_name:fn.fname.Ast.name
                    ~kind:(Generic (type_fn_binders item))
                    ~fields:[] attr;
                ]
            | Ast.Item_enum e ->
                error ctx "E0523" attr.Ast.aspan
                  ("#[must_consume] cannot be declared on error enum `"
                 ^ e.ename.Ast.name
                 ^ "`: declare it on a struct, an enum, or a type function \
                    returning one");
                []
            | Ast.Item_type_alias t ->
                error ctx "E0523" attr.Ast.aspan
                  ("#[must_consume] cannot be declared on type alias `"
                 ^ t.tname.Ast.name
                 ^ "`: an alias is another name for the original type, so \
                    declare it where that type is defined");
                []
            | Ast.Item_fn fn ->
                error ctx "E0523" attr.Ast.aspan
                  ("#[must_consume] cannot be declared on function `"
                 ^ fn.fname.Ast.name
                 ^ "`: declare it on the struct or enum it finishes, or on the \
                    type function returning one");
                []
            | Ast.Item_binding _ | Ast.Item_test _ | Ast.Item_comptime _
            | Ast.Item_invalid ->
                error ctx "E0523" attr.Ast.aspan
                  "#[must_consume] can only be declared on a struct, an enum, \
                   or a type function returning one";
                [])
        item.iattrs)
    items

(* Whether a named type path is an annotated must-consume type.
   A bare name is local to the module being checked; a qualified
   path matches the defining module, with stdlib package and
   implementation-module spellings naming the same package. *)
let is_annotated_named ctx path =
  let base name =
    match String.index_opt name '$' with
    | Some i -> String.sub name 0 i
    | None -> name
  in
  let stdlib_pkg identity =
    match String.split_on_char '/' identity with
    | pkg :: _ :: _
      when List.mem pkg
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
               "testing";
               "thread";
               "time";
             ] ->
        Some pkg
    | _ -> None
  in
  let same_module a b =
    a = b
    ||
    match (stdlib_pkg a, stdlib_pkg b) with
    | Some p, Some q -> p = q
    | Some p, None -> p = b
    | None, Some q -> a = q
    | None, None -> false
  in
  match List.rev path with
  | [] -> false
  | name :: rest ->
      let module_id = match rest with [] -> ctx.module_name | m :: _ -> m in
      List.exists
        (fun (d : Hir.must_consume_decl) ->
          match d.mc_path with
          | [ decl_module; decl_name ] ->
              decl_name = base name && same_module decl_module module_id
          | _ -> false)
        ctx.must_consume_decls
