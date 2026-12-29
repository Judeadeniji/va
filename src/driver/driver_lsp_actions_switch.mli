(** Missing switch arm generation for the non-exhaustive switch diagnostic. *)

val switch_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Add the missing enum, error-enum, bool, literal-union, union, error-union,
    or optional arms with an [unreachable] placeholder body, or an [else] arm
    where the missing cases have no pattern spelling. Also removes a duplicate
    arm. Empty for other switch diagnostics. *)
