open Va_mir
let emit_module (_m : Mir.module_) =
  "define void @va_placeholder() {\nentry:\n  ret void\n}\n"
