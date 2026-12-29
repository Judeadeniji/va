(** Call hierarchy for the language server: prepare, incoming calls, and
    outgoing calls.

    Incoming callers come from the same verified workspace occurrence search as
    references and rename, so callers in files that are not open count, and a
    call site counts only when it resolves to the exact declaration. Outgoing
    callees come from walking the body in the syntax tree and resolving each
    callee name the same way go-to-definition does, so imported, standard
    library, method, and generic template callees land on their declaration, a
    payload variant constructor is a call to that variant, and a closure binding
    is a call to that binding. Intrinsics and compiler-provided members with no
    source declaration are left out rather than given a fake item. Calls inside
    a nested closure or nested function belong to that inner callable, not the
    outer one; a call inside an anonymous closure is attributed to the enclosing
    named callable. *)

val prepare :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  int ->
  Driver_lsp_json.json
(** [textDocument/prepareCallHierarchy]: a one-item array for a function,
    method, test, payload variant, or closure binding at the offset, [null] for
    anything else, intrinsics included. *)

val incoming :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  Driver_lsp_json.json ->
  Driver_lsp_json.json
(** [callHierarchy/incomingCalls] for the item the client sends back. Callers
    are grouped, with the exact call-site ranges in each caller's file.
    Recursion shows the function as its own caller. *)

val outgoing :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  Driver_lsp_json.json ->
  Driver_lsp_json.json
(** [callHierarchy/outgoingCalls] for the item the client sends back. Callees
    are grouped, with the exact callee-name ranges in the item's file. *)
