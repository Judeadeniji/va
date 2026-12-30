open Va_base
module H = Va_hir.Hir

(* Argument name hints, from the callee type the typechecker resolved.
   HIR arguments keep written order, so positional arguments map onto
   the remaining fixed parameters as the typechecker bound them, and
   positional arguments past the fixed parameters bind to the rest
   parameter. The first rest element is labelled [...xs:] to show
   where the trailing arguments start being collected; repeating the
   label on every element would bury the values, so later elements
   stay unlabelled. A spread argument fills the whole rest parameter,
   so it is labelled [xs:] instead. Method receivers, named
   arguments, and a plain identifier that already spells the
   parameter name get no hint; the first rest element is the one
   exception to that last rule, because the ellipsis says something
   the identifier alone does not. A bare extern [...] and a pattern
   rest parameter have no name, so their arguments stay unlabelled. *)
let argument_hints_of_calls calls =
  let hint_for_param name (arg : H.arg) =
    match name with
    | None | Some "" | Some "_" -> None
    | Some param_name -> (
        if arg.H.aname <> None || arg.H.aspread then None
        else
          match arg.H.aexpr.H.edesc with
          | H.Expr_name [ written ] when written = param_name -> None
          | _ ->
              Some
                ( arg.H.aspan.Span.start_off,
                  arg.H.aspan.Span.end_off,
                  param_name ^ ":" ))
  in
  (* [fmt.write(bd, writer, template, args)]: the backdrop and the
     writer earn names; the template is self-evident. The buffer
     and allocator print forms name their first argument. *)
  let fmt_names = function
    | "write" | "writeln" -> [ "bd"; "writer" ]
    | "buf_print" -> [ "buf" ]
    | "alloc_print" -> [ "alloc" ]
    | _ -> []
  in
  List.concat_map
    (fun (kind, (callee : H.expr), args) ->
      match kind with
      | H.Call_conversion -> []
      | H.Call_fmt -> (
          (* Print family: only the leading writer/buffer/allocator
             argument earns a name; templates are self-evident. *)
          match callee.H.edesc with
          | H.Expr_name [ _; member ] ->
              List.filter_map
                (fun (name, arg) -> hint_for_param (Some name) arg)
                (List.combine
                   (List.filteri
                      (fun index _ -> index < List.length args)
                      (fmt_names member))
                   (List.filteri
                      (fun index _ -> index < List.length (fmt_names member))
                      args))
          | _ -> [])
      | H.Call_normal | H.Call_extern | H.Call_method -> (
          match callee.H.ety with
          | H.Ty_fn fn_ty ->
              let fixed, rest_params =
                List.partition (fun (_, _, is_rest) -> not is_rest) fn_ty.params
              in
              let rest_name =
                match rest_params with [ (name, _, _) ] -> name | _ -> None
              in
              let named =
                List.filter_map (fun (arg : H.arg) -> arg.H.aname) args
              in
              let remaining =
                ref
                  (List.filter
                     (fun (name, _, _) ->
                       match name with
                       | Some name -> not (List.mem name named)
                       | None -> true)
                     fixed)
              in
              let rest_seen = ref false in
              let rest_hint (arg : H.arg) =
                match rest_name with
                | None | Some "" | Some "_" -> None
                | Some name ->
                    let first = not !rest_seen in
                    rest_seen := true;
                    if not first then None
                    else if arg.H.aspread then
                      (* The spread value is the whole slice for [name],
                         so the plain label reads right, and a spread
                         that already spells the name needs no label. *)
                      hint_for_param (Some name) { arg with H.aspread = false }
                    else
                      Some
                        ( arg.H.aspan.Span.start_off,
                          arg.H.aspan.Span.end_off,
                          "..." ^ name ^ ":" )
              in
              List.mapi
                (fun index (arg : H.arg) ->
                  if arg.H.aname <> None then None
                  else
                    match !remaining with
                    | (name, _, _) :: rest ->
                        remaining := rest;
                        if (kind = H.Call_method && index = 0) || arg.H.aspread
                        then None
                        else hint_for_param name arg
                    | [] ->
                        if kind = H.Call_method && index = 0 then None
                        else rest_hint arg)
                args
              |> List.filter_map Fun.id
          | _ -> []))
    calls
