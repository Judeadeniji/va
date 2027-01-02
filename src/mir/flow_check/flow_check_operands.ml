open Va_hir

let operands_of = function
  | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
  | Mir.Addr_of _ | Mir.Global_ref _ | Mir.Fn_ref _ | Mir.Fn_value _ ->
      []
  | Mir.Store (_, v) -> [ v ]
  | Mir.Load_ptr v -> [ v ]
  | Mir.Store_ptr (a, v) -> [ a; v ]
  | Mir.Field_addr (v, _) -> [ v ]
  | Mir.Index_addr (a, b) -> [ a; b ]
  | Mir.Binary (_, a, b, _) -> [ a; b ]
  | Mir.Unary (_, v) -> [ v ]
  | Mir.Call (callee, args, _) -> callee :: args
  | Mir.Intrinsic (_, _, _, args) -> args
  | Mir.Convert (v, _) -> [ v ]
  | Mir.Aggregate (_, vs) -> vs
  | Mir.Extract (v, _) -> [ v ]
  | Mir.Make_optional None -> []
  | Mir.Make_optional (Some v) -> [ v ]
  | Mir.Make_error_union (v, _) -> [ v ]
  | Mir.Is_error v -> [ v ]
  | Mir.Unwrap_error v -> [ v ]
  | Mir.Unwrap_optional v -> [ v ]
  | Mir.Is_null v -> [ v ]
  | Mir.Make_slice (a, b, c) -> [ a; b; c ]
  | Mir.Slice_len v -> [ v ]
  | Mir.Bounds_check (a, b) -> [ a; b ]
  | Mir.Utf8_boundary_check (a, b, c) -> [ a; b; c ]
  | Mir.Make_range (a, b, _) -> [ a; b ]
  | Mir.Closure (_, captures) -> captures
  | Mir.Asm (_, operands, _) -> List.map fst operands
  | Mir.Discriminant (v, _) -> [ v ]
  | Mir.Defer_mark _ -> []
