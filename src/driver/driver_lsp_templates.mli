(** Placeholder instantiations of generic templates for editor types.

    A function with a [T: type] parameter is a template: the compiler only
    typechecks its instantiations, so the HIR behind hover and inlay hints
    contains no trace of the template body until some call instantiates it, and
    then only in that call's concrete types. Writing generic code therefore
    showed no hints at all, or hints naming whichever instantiation happened to
    be analyzed.

    [augment] appends, to a copy of the file, one placeholder struct per type
    parameter name and one synthetic call per template with the placeholders as
    type arguments and [unreachable] for every value argument. Analyzing the
    copy instantiates each template once, abstractly: binding types come back in
    placeholder form ([collections.List(VaHint0T)]) and [substitute] rewrites
    the placeholders to the parameter names the user wrote
    ([collections.List(T)]). The original text is a prefix of the copy, so every
    span inside a template body keeps its offsets. Diagnostics never see the
    copy; only type display does. A template whose body uses operations a
    placeholder struct does not support (ordering, arithmetic, fields of [T])
    fails that statement in the copy, and partial analysis suppresses the types
    that depended on it, exactly as it does for a real error. *)

type augmentation = {
  text : string;
      (** The original text with placeholder declarations and synthetic
          instantiation calls appended. *)
  replacements : (string * string) list;
      (** (placeholder struct name, type parameter name) pairs. *)
  templates : (string * Va_base.Span.t) list;
      (** (function name, item span) per template in the original text. Only
          analysis entries inside these spans, plus the return type of the item
          at each span, are taken from the augmented analysis. *)
}

val augment : Va_base.Target.t -> string -> augmentation option
(** [None] when the file declares no module-level template with a body, so
    ordinary files pay for one analysis, not two. *)

val substitute : (string * string) list -> string -> string
(** Rewrite placeholder names in a rendered type to the type parameter names, on
    word boundaries. *)

val merge :
  augmentation ->
  Driver_lsp_binding_tys.analysis ->
  Driver_lsp_binding_tys.analysis ->
  Driver_lsp_binding_tys.analysis
(** [merge augmentation real abstract] folds the placeholder analysis into the
    real one: inside a template body the abstract [T] forms win over whichever
    concrete instantiation the real analysis contained, a template that was
    never instantiated gains types at all, and where the placeholder analysis
    could not prove a type the real entry stays as the fallback. Outside
    template bodies the real analysis is untouched. Argument hints are deduped,
    since each instantiation contributes the same labels at the same offsets. *)
