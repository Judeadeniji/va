open Va_base
open Va_hir

let lower_fn (_target : Target.t) (_item : Hir.item) : Mir.fn =
  {
    fname = "main";
    fblocks =
      [ { bname = "entry"; binstrs = [ Mir.Ret_const 42L ] } ];
  }

let lower_item = lower_fn

let lower_module (target : Target.t) (m : Hir.module_) : Mir.module_ =
  { mfns = List.map (fun item -> lower_fn target item) m.Hir.mitems }
