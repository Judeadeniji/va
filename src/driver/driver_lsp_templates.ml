open Va_base
module A = Va_syntax.Ast
open Driver_lsp_binding_tys

(* See the .mli for why placeholder instantiations exist. *)

type augmentation = {
  text : string;
  replacements : (string * string) list;
  templates : (string * Span.t) list;
}

let is_word_char = Driver_lsp_pos.is_word_char

(* Replace whole-word occurrences of [name] in [text]. Rendered
   types and owner spellings are the only inputs, so a word is an
   identifier run; [List(T)] rewrites the [T] and leaves [List]. *)
let replace_word name replacement text =
  let n = String.length text in
  let m = String.length name in
  if m = 0 then text
  else
    let buffer = Buffer.create (n + 16) in
    let rec go i =
      if i < n then
        if
          i + m <= n
          && String.sub text i m = name
          && (i = 0 || not (is_word_char text.[i - 1]))
          && (i + m = n || not (is_word_char text.[i + m]))
        then (
          Buffer.add_string buffer replacement;
          go (i + m))
        else (
          Buffer.add_char buffer text.[i];
          go (i + 1))
    in
    go 0;
    Buffer.contents buffer

let substitute replacements rendered =
  List.fold_left
    (fun acc (placeholder, param) -> replace_word placeholder param acc)
    rendered replacements

let contains_substring text needle =
  let n = String.length text in
  let m = String.length needle in
  let rec go i = i + m <= n && (String.sub text i m = needle || go (i + 1)) in
  m = 0 || go 0

(* A generated name the file does not already use. Placeholder
   struct names carry no underscore: generic instantiation mangling
   encodes type arguments with underscores as separators and the
   display demangler turns them back into dots, so [VaHint0T]
   survives rendering as itself where [__va_hint_T] would come
   back as [..va.hint.T]. *)
let fresh_name text base =
  let rec go candidate =
    if contains_substring text candidate then go (candidate ^ "X")
    else candidate
  in
  go base

let sanitize name =
  String.concat ""
    (List.filter_map
       (fun c ->
         if
           (c >= 'a' && c <= 'z')
           || (c >= 'A' && c <= 'Z')
           || (c >= '0' && c <= '9')
         then Some (String.make 1 c)
         else None)
       (List.init (String.length name) (String.get name)))

type template = {
  tname : string;
  tspan : Span.t;
  towner : A.ty option;
  tunsafe : bool;
  tparams : A.param list;
  ttype_params : string list;
  treturns_type : bool;
}

let type_param_name (param : A.param) =
  match (param.pdesc, param.pty) with
  | A.Param_name id, Some { A.tdesc = A.Ty_name [ ty ]; _ }
    when ty.name = "type" ->
      Some id.name
  | _ -> None

let returns_type (sig_ : A.fn_sig) =
  match sig_.ret with
  | Some { A.tdesc = A.Ty_name [ ty ]; _ } -> ty.name = "type"
  | _ -> false

let templates_of target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  List.filter_map
    (fun (item : A.item) ->
      match item.idesc with
      | A.Item_fn fn
        when fn.fbody <> None && fn.fextern = None && fn.fsig.capture = None
             && not
                  (List.exists
                     (fun (param : A.param) -> param.pdesc = A.Param_variadic)
                     fn.fsig.params) ->
          let type_params =
            List.map (fun (id : A.ident) -> id.name) fn.fowner_binders
            @ List.filter_map type_param_name fn.fsig.params
          in
          if type_params = [] then None
          else
            Some
              {
                tname = fn.fname.name;
                tspan = item.ispan;
                towner = fn.fowner;
                tunsafe = fn.funsafe;
                tparams = fn.fsig.params;
                ttype_params = type_params;
                treturns_type = returns_type fn.fsig;
              }
      | _ -> None)
    file.fitems

let augment target text =
  if String.length text > 1_000_000 then None
  else
    match templates_of target text with
    | [] -> None
    | templates ->
        let param_names =
          templates
          |> List.concat_map (fun template -> template.ttype_params)
          |> List.sort_uniq String.compare
        in
        let replacements =
          List.mapi
            (fun index param ->
              ( fresh_name text ("VaHint" ^ string_of_int index ^ sanitize param),
                param ))
            param_names
        in
        let placeholder_of param =
          match List.find_opt (fun (_, name) -> name = param) replacements with
          | Some (placeholder, _) -> placeholder
          | None -> param
        in
        let arg_of (param : A.param) =
          if param.prest then None
          else
            match type_param_name param with
            | Some name -> Some (placeholder_of name)
            | None -> Some "unreachable"
        in
        let call_of template =
          match template.towner with
          | None ->
              template.tname ^ "("
              ^ String.concat ", " (List.filter_map arg_of template.tparams)
              ^ ")"
          | Some owner ->
              (* Owner-qualified form: [Box(VaHint0T).get(unreachable)].
                 Type parameters the owner already names are read
                 from it, so only the remaining parameters are
                 passed, in declaration order. *)
              let owner_text = Driver_lsp_render.render_ty owner in
              let owner_args =
                List.fold_left
                  (fun acc param ->
                    replace_word param (placeholder_of param) acc)
                  owner_text template.ttype_params
              in
              let passed =
                List.filter_map
                  (fun (param : A.param) ->
                    match type_param_name param with
                    | Some name
                      when replace_word name "\000" owner_text <> owner_text ->
                        None
                    | _ -> arg_of param)
                  template.tparams
              in
              owner_args ^ "." ^ template.tname ^ "("
              ^ String.concat ", " passed ^ ")"
        in
        let buffer = Buffer.create (String.length text + 1024) in
        Buffer.add_string buffer text;
        if not (String.ends_with ~suffix:"\n" text) then
          Buffer.add_char buffer '\n';
        List.iter
          (fun (placeholder, _) ->
            Buffer.add_string buffer
              ("\nstruct " ^ placeholder ^ " {\n    pub vahintfield: i32\n}\n"))
          replacements;
        List.iteri
          (fun index template ->
            let fn_name =
              fresh_name text ("__va_hint_instantiate_" ^ string_of_int index)
            in
            let call = call_of template in
            let call =
              if template.tunsafe then "unsafe { " ^ call ^ " }" else call
            in
            Buffer.add_string buffer ("\nfn " ^ fn_name ^ "() {\n");
            if template.treturns_type then
              Buffer.add_string buffer
                ("    const "
                ^ fresh_name text ("VaHintAlias" ^ string_of_int index)
                ^ " = " ^ call ^ "\n    return\n")
            else Buffer.add_string buffer ("    return " ^ call ^ "\n");
            Buffer.add_string buffer "}\n")
          templates;
        Some
          {
            text = Buffer.contents buffer;
            replacements;
            templates =
              List.map
                (fun template -> (template.tname, template.tspan))
                templates;
          }

(* Merge the placeholder-instantiation analysis (see
   Driver_lsp_templates) into the real one. Inside a template body
   the abstract [T] forms win over whichever concrete instantiation
   the real analysis happened to contain, and a template that was
   never instantiated gains types at all. Outside template bodies
   the real analysis is untouched, and where the placeholder
   analysis could not prove a type (the body uses operations a
   placeholder struct does not support) the real entry stays as
   the fallback rather than vanishing. Argument hints are deduped:
   each instantiation of a template contributes the same labels at
   the same offsets, and the editor would render them stacked. *)
let merge (augmentation : augmentation) (real : Driver_lsp_binding_tys.analysis)
    (abstract : Driver_lsp_binding_tys.analysis) =
  let substitute = substitute augmentation.replacements in
  let inside span =
    List.exists
      (fun (_, template_span) ->
        template_span.Span.start_off <= span.Span.start_off
        && span.Span.end_off <= template_span.Span.end_off)
      augmentation.templates
  in
  (* The augmented analysis still contains the file's real
     instantiations beside the placeholder one, so one site can
     arrive twice: [copy: i32] from a call and [copy: T] from the
     placeholder. Keep one entry per site, preferring the form that
     names a type parameter. *)
  let mentions_param rendered =
    List.exists
      (fun (_, param) -> replace_word param "\000" rendered <> rendered)
      augmentation.replacements
  in
  let merge_by key rendered_of abstract_entries real_entries =
    let abstract_entries =
      List.fold_left
        (fun kept entry ->
          match List.find_opt (fun other -> key other = key entry) kept with
          | None -> entry :: kept
          | Some existing ->
              if
                mentions_param (rendered_of entry)
                && not (mentions_param (rendered_of existing))
              then
                entry :: List.filter (fun other -> key other <> key entry) kept
              else kept)
        [] abstract_entries
      |> List.rev
    in
    let abstract_keys = List.map key abstract_entries in
    abstract_entries
    @ List.filter
        (fun entry -> not (List.mem (key entry) abstract_keys))
        real_entries
  in
  let bindings =
    merge_by
      (fun binding ->
        (binding.bname, binding.bspan.Span.start_off, binding.bspan.Span.end_off))
      (fun binding -> binding.bty)
      (abstract.bindings
      |> List.filter (fun binding -> inside binding.bspan)
      |> List.map (fun binding -> { binding with bty = substitute binding.bty })
      )
      real.bindings
  in
  let pattern_tys =
    merge_by
      (fun (span, _) -> (span.Span.start_off, span.Span.end_off))
      snd
      (abstract.pattern_tys
      |> List.filter (fun (span, _) -> inside span)
      |> List.map (fun (span, rendered) -> (span, substitute rendered)))
      real.pattern_tys
  in
  (* The instantiation item carries the template's span under a
     mangled name; renaming it back is what lets the return hint
     and hover find a generic function's inferred return type. *)
  let fn_returns =
    merge_by
      (fun (_, span, _) -> span.Span.start_off)
      (fun (_, _, rendered) -> rendered)
      (abstract.fn_returns
      |> List.filter_map (fun (_, span, rendered) ->
          match
            List.find_opt
              (fun (_, template_span) ->
                template_span.Span.start_off = span.Span.start_off)
              augmentation.templates
          with
          | Some (name, _) -> Some (name, span, substitute rendered)
          | None -> None))
      real.fn_returns
  in
  let closure_returns =
    merge_by fst snd
      (abstract.closure_returns
      |> List.filter (fun (offset, _) ->
          inside { Span.file_id = 0; start_off = offset; end_off = offset })
      |> List.map (fun (offset, rendered) -> (offset, substitute rendered)))
      real.closure_returns
  in
  let member_tys =
    merge_by
      (fun (span, _) -> (span.Span.start_off, span.Span.end_off))
      snd
      (abstract.member_tys
      |> List.filter (fun (span, _) -> inside span)
      |> List.map (fun (span, rendered) -> (span, substitute rendered)))
      real.member_tys
  in
  let arg_hints =
    List.sort_uniq compare
      (real.arg_hints
      @ List.filter
          (fun (offset, end_off, _) ->
            inside { Span.file_id = 0; start_off = offset; end_off })
          abstract.arg_hints)
  in
  ({ bindings; pattern_tys; fn_returns; arg_hints; closure_returns; member_tys }
    : Driver_lsp_binding_tys.analysis)
