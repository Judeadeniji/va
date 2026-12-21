open Va_base
open Va_hir
let lower_fn (_target : Target.t) (_item : Hir.item) : Mir.fn =
  { fname = "<fn>"; fblocks = [ { bname = "entry"; binstrs = [] } ] }

let lower_item _target (item : Hir.item) : Mir.fn = lower_fn _target item

let lower_module (_target : Target.t) (m : Hir.module_) : Mir.module_ =
  { mfns = List.map (fun (item : Hir.item) -> lower_fn Target.default item) m.Hir.mitems }
