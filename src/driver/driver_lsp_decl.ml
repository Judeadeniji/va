open Va_base
module A = Va_syntax.Ast

(* The declaration record every editor surface shares, split from
   Driver_lsp_decls so enum and variant construction
   (Driver_lsp_variant) can build declarations without a module
   cycle. Driver_lsp_decls includes this module, so existing callers
   see one surface. *)

let builtin_types =
  [
    "i8";
    "i16";
    "i32";
    "i64";
    "i128";
    "isize";
    "u8";
    "u16";
    "u32";
    "u64";
    "u128";
    "usize";
    "f16";
    "f32";
    "f64";
    "bool";
    "str";
    "void";
    "never";
    "char";
    "error";
  ]

let is_builtin_type name = List.mem name builtin_types
let render_ty = Driver_lsp_render.render_ty
let render_param = Driver_lsp_render.render_param

(* Named type path of an annotation, looking through pointers, optionals,
   and slices: *Point and ?io.Writer still name their type. *)
let rec type_path (t : A.ty) =
  match t.tdesc with
  | A.Ty_name ids -> Some (List.map (fun i -> i.A.name) ids)
  | A.Ty_applied (ids, _) -> Some (List.map (fun i -> i.A.name) ids)
  | A.Ty_optional inner
  | A.Ty_pointer inner
  | A.Ty_many_pointer inner
  | A.Ty_slice (_, inner) ->
      type_path inner
  | A.Ty_sentinel_pointer (_, inner) | A.Ty_array (_, inner) -> type_path inner
  | A.Ty_error | A.Ty_tuple _ | A.Ty_union _ | A.Ty_literal _ | A.Ty_null
  | A.Ty_record _ | A.Ty_fn _ | A.Ty_invalid ->
      None

(* How a binding without a type annotation got its value, when the
   initializer shape names a type: a record literal, a call whose
   return type is known, another name, or a list whose first element
   names the element type. Go-to-definition on [p.x] where [p] was
   inferred from [Point { ... }] or [make_point()] needs this. *)
type init_hint =
  | Init_record of string list
  | Init_call of string list
  | Init_name of string list
  | Init_list of init_hint

type kind =
  | KFn
  | KStruct
  | KEnum
  | KType
  | KConst
  | KVar
  | KField
  | KVariant
  | KModule
  | KParam
  | KTest

type decl = {
  dname : string;
  dspan : Span.t;
  dfull : Span.t;
  ddetail : string;
  dnote : string;
      (** One plain sentence under the signature in hover, for facts the
          signature alone does not carry. Empty when there is nothing to add. *)
  dhover : string;
      (** Hover form when it differs from [ddetail], for example a variant's
          [Green: Color = 5] against its qualified detail [Color.Green]. Empty
          means hover shows [ddetail]. *)
  ddoc : string;
  duri : string;
  dkind : kind;
  dpub : bool;
  dpkg : bool;  (** Unmarked: visible only inside its own package. *)
  dparams : string list;
  dchildren : decl list;
  dty : string list option;
  dimport : string option;
  dself : string option;
  dfirst : string option;
      (** Type name of the first non-type parameter, for same-module receiver
          calls ([fn sum(p: Point)] completes as [p.sum()]). *)
  dmethod : string option;
      (** Receiver method name for a method-only prefixed definition
          ([arena_reset] offers [reset]); [None] otherwise. *)
  dparent : string option;  (** Enclosing type name for fields and variants. *)
  dinit : init_hint option;
  dparam_spans : (string * Span.t * string) list;
      (** (name, name span, rendered parameter) for functions, so a named
          argument can jump to the parameter it names. *)
  dsynthetic : bool;
      (** Compiler-provided, with no source declaration to rename. *)
  dannotated : bool;
      (** The declaration wrote its type in source. Inlay hints only fill in
          types the user did not write. *)
  dmust_consume : string list;
      (** Finisher names from #[must_consume(using = [...])] on a type
          declaration. Empty for ordinary declarations. *)
  dfinisher_for : string option;
      (** Type name this method finishes, when it is listed in that type's
          #[must_consume(using = [...])]. *)
  dinitializer : Span.t option;
      (** Span of the initializer a binding's name is not yet in scope inside,
          so [const x = x + 1] still sees an outer [x]. A closure initializer is
          exempt: it may call itself. *)
}

let make ~uri ~kind ~name ~span ~full ~detail ?(note = "") ?(hover = "")
    ?(doc = "") ?(pub = false) ?(pkg = false) ?(params = []) ?(children = [])
    ?ty ?import ?self ?first ?method_ ?parent ?init ?(param_spans = [])
    ?(synthetic = false) ?(annotated = false) ?(must_consume = []) ?finisher_for
    ?init_span () =
  {
    dname = name;
    dspan = span;
    dfull = full;
    ddetail = detail;
    dnote = note;
    dhover = hover;
    ddoc = doc;
    duri = uri;
    dkind = kind;
    dpub = pub;
    dpkg = pkg;
    dparams = params;
    dchildren = children;
    dty = ty;
    dimport = import;
    dself = self;
    dfirst = first;
    dmethod = method_;
    dparent = parent;
    dinit = init;
    dparam_spans = param_spans;
    dsynthetic = synthetic;
    dannotated = annotated;
    dmust_consume = must_consume;
    dfinisher_for = finisher_for;
    dinitializer = init_span;
  }

(* Doc text as markdown: markers stripped, everything else kept.
   A blank [///] line is a paragraph break, a line starting with
   [*] is a list item, and indentation after the marker is code, so
   none of those may be trimmed away. Block docs lose the [/**],
   the closing [*/], and the leading [*] alignment on each line. *)
let clean_doc (docs : A.doc list) =
  let drop_prefix prefix s =
    if String.starts_with ~prefix s then
      String.sub s (String.length prefix)
        (String.length s - String.length prefix)
    else s
  in
  let drop_one_space s = drop_prefix " " s in
  let rtrim s =
    let rec go n =
      if n > 0 && (s.[n - 1] = ' ' || s.[n - 1] = '\t' || s.[n - 1] = '\r') then
        go (n - 1)
      else n
    in
    String.sub s 0 (go (String.length s))
  in
  let line_doc text = text |> drop_prefix "///" |> drop_one_space |> rtrim in
  let block_doc text =
    let body =
      text |> drop_prefix "/**" |> fun s ->
      if String.ends_with ~suffix:"*/" s then
        String.sub s 0 (String.length s - 2)
      else s
    in
    body |> String.split_on_char '\n'
    |> List.map (fun line ->
        let trimmed = String.trim line in
        if String.starts_with ~prefix:"*" trimmed then
          trimmed |> drop_prefix "*" |> drop_one_space |> rtrim
        else trimmed)
  in
  let lines =
    List.concat_map
      (fun (d : A.doc) ->
        match d.dstyle with
        | Va_syntax.Token.Line_doc -> [ line_doc d.dtext ]
        | Va_syntax.Token.Block_doc -> block_doc d.dtext)
      docs
  in
  (* Collapse runs of blank lines to one paragraph break and drop
     blanks at the edges, so hover never starts or ends empty. *)
  let rec tidy acc = function
    | [] -> List.rev acc
    | "" :: rest -> (
        match acc with
        | [] -> tidy acc rest
        | "" :: _ -> tidy acc rest
        | _ -> tidy ("" :: acc) rest)
    | line :: rest -> tidy (line :: acc) rest
  in
  let rec drop_trailing_blank = function
    | "" :: rest -> drop_trailing_blank rest
    | lines -> lines
  in
  lines |> tidy [] |> List.rev |> drop_trailing_blank |> List.rev
  |> String.concat "\n"

let is_pub = function A.Pub -> true | A.Private -> false
let is_pkg = function A.Private -> true | A.Pub -> false

(* A doc block at the very top of a file, separated from what
   follows by a blank line, documents the module, not the first
   declaration: stdlib [lib.va] files open with one describing the
   package, and attaching it to the first import or struct made
   that declaration's hover carry the package prose while the
   module itself showed nothing. A doc block touching the first
   declaration, or followed by that declaration's own doc block,
   still belongs to the declaration. Returns (module docs,
   declaration docs) for the first item. *)
let split_module_doc text (item : A.item) =
  let blank_between start stop =
    if start < 0 || stop > String.length text || start > stop then false
    else
      let segment = String.sub text start (stop - start) in
      let newlines =
        String.fold_left
          (fun count c -> if c = '\n' then count + 1 else count)
          0 segment
      in
      newlines >= 2
      && String.for_all
           (fun c -> c = ' ' || c = '\t' || c = '\r' || c = '\n')
           segment
  in
  match item.idocs with
  | [] -> ([], [])
  | first :: _ ->
      let before = String.sub text 0 first.dspan.Span.start_off in
      let at_top =
        String.for_all
          (fun c -> c = ' ' || c = '\t' || c = '\r' || c = '\n')
          before
        || String.starts_with ~prefix:"#!" before
      in
      if not at_top then ([], item.idocs)
      else
        let rec split (acc : A.doc list) : A.doc list -> A.doc list * A.doc list
            = function
          | [] -> ([], item.idocs)
          | [ last ] ->
              if blank_between last.dspan.Span.end_off item.ispan.Span.start_off
              then (List.rev (last :: acc), [])
              else ([], item.idocs)
          | doc :: (next :: _ as rest) ->
              if blank_between doc.dspan.Span.end_off next.dspan.Span.start_off
              then (List.rev (doc :: acc), rest)
              else split (doc :: acc) rest
        in
        split [] item.idocs

let module_doc target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  match file.fitems with
  | [] -> ""
  | first :: _ ->
      let module_docs, _ = split_module_doc text first in
      clean_doc module_docs
