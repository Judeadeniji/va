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
  dparams : string list;
  dchildren : decl list;
  dty : string list option;
  dimport : string option;
  dself : string option;
  dmethod : string option;
      (** Receiver method name for a method-only [pub(package)] prefixed
          definition ([arena_reset] offers [reset]); [None] otherwise. *)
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
  dinitializer : Span.t option;
      (** Span of the initializer a binding's name is not yet in scope inside,
          so [const x = x + 1] still sees an outer [x]. A closure initializer is
          exempt: it may call itself. *)
}

let make ~uri ~kind ~name ~span ~full ~detail ?(note = "") ?(hover = "")
    ?(doc = "") ?(pub = false) ?(params = []) ?(children = []) ?ty ?import ?self
    ?method_ ?parent ?init ?(param_spans = []) ?(synthetic = false)
    ?(annotated = false) ?init_span () =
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
    dparams = params;
    dchildren = children;
    dty = ty;
    dimport = import;
    dself = self;
    dmethod = method_;
    dparent = parent;
    dinit = init;
    dparam_spans = param_spans;
    dsynthetic = synthetic;
    dannotated = annotated;
    dinitializer = init_span;
  }

let clean_doc (docs : A.doc list) =
  let strip line =
    let line = String.trim line in
    let drop_prefix prefix s =
      if String.starts_with ~prefix s then
        String.trim
          (String.sub s (String.length prefix)
             (String.length s - String.length prefix))
      else s
    in
    line |> drop_prefix "///" |> drop_prefix "/**" |> drop_prefix "*/"
    |> drop_prefix "*"
  in
  docs
  |> List.concat_map (fun (d : A.doc) -> String.split_on_char '\n' d.dtext)
  |> List.map strip
  |> List.filter (fun l -> l <> "")
  |> String.concat "\n"

let is_pub = function A.Pub | A.Pub_package -> true | A.Private -> false
