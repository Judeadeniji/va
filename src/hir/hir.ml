open Va_base

type expr = { hexpr_desc : expr_desc; hexpr_span : Span.t }
and expr_desc = Placeholder

type item = { hitem_desc : item_desc; hitem_span : Span.t }
and item_desc = Placeholder

type module_ = { mname : string; mitems : item list }
