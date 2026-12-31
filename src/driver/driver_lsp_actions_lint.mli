(** Quick fixes for control-flow lint diagnostics (W0004, W0008, W0009), wired
    by code into the registry in {!Driver_lsp_actions_quick}. Each returns []
    when the diagnostic shape has no honest mechanical fix. *)

val self_assignment_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Remove the [x = x] statement the diagnostic spans. *)

val dead_store_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Remove a dead assignment whose value is a literal or plain read. Declaration
    form and call values get no fix. *)

val unreachable_arm_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Remove the switch arm the diagnostic spans. *)

val payload_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** The diagnostic's own fix payload, the same edit [va lint --fix] applies. *)

val duplicate_condition_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Remove the repeated operand with the [&&] or [||] before it. *)

val redundant_else_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Move the else block's statements after the [if] and drop the [else]. *)

val redundant_pub_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Remove the [pub] keyword before the declaration. *)

val inline_import_fix :
  Driver_lsp_action_edit.context ->
  Va_base.Diagnostic.t ->
  Driver_lsp_json.json list
(** Move a plain [const x = @import("y")] declaration to the file top. *)
