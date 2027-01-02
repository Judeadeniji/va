open Va_hir

type decl = Hir.must_consume_decl

val decl_of_ty :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> decl option

val is_annotated_ty :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val contains_annotated_in :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val must_consume_in :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val contains_non_owner_in :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val resource_like_in :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val has_nested_obligation :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val is_bare_annotated :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool

val finisher_sigs_of :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> string list option

type call_class = Borrow | Finish | Transfer

val classify_call :
  decl list ->
  Mir.type_decl list ->
  string ->
  string list ->
  Mir.value list ->
  int ->
  Hir.ty ->
  call_class

type entry_class = Entry_borrow | Entry_finish | Entry_normal

val classify_entry :
  decl list -> Mir.type_decl list -> string -> Mir.fn -> Hir.ty -> entry_class

val contains_retained_form_in :
  decl list -> Mir.type_decl list -> string -> Hir.ty -> bool
