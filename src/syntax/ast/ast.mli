open Va_base
(** Untyped AST. Skeleton placeholder; real node kinds land with the parser. *)

type expr = { edesc : expr_desc; espan : Span.t }
and expr_desc = Placeholder

type stmt = { sdesc : stmt_desc; sspan : Span.t }
and stmt_desc = Placeholder

type item = { idesc : item_desc; ispan : Span.t }
and item_desc = Placeholder

type file = { fitems : item list; fspan : Span.t }
