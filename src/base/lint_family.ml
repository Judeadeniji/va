type level = Allow | Warn | Deny | Forbid

type family = {
  fname : string;
  fcode : string;
  fdefault : level;
  fdoc : string;
}

let fam fname fcode fdefault fdoc = { fname; fcode; fdefault; fdoc }

let families =
  [
    fam "unused" "W0001" Warn
      "Declarations, imports, parameters, and locals that are never used.";
    fam "deprecated" "W0002" Warn
      "Use of a declaration marked #[deprecated(...)].";
    fam "legacy_method" "W0003" Warn
      "Legacy pub(package) method definitions; methods are owner-qualified.";
    fam "dead_store" "W0004" Warn
      "A value overwritten before anything reads it.";
    fam "constant_condition" "W0005" Warn
      "A condition that always has the same outcome, or a check an earlier \
       check already settled.";
    fam "shadow" "W0006" Warn
      "A binding that shadows an outer binding with the same name.";
    fam "identical_branches" "W0007" Warn
      "Branches or switch arms that do exactly the same thing.";
    fam "unreachable_arm" "W0008" Warn
      "A switch arm an earlier arm already covers.";
    fam "self_assignment" "W0009" Warn "Assigning a variable to itself.";
    fam "loop_progress" "W0010" Warn
      "A loop whose body cannot change its condition or leave it.";
    fam "defer_in_loop" "W0011" Warn
      "A defer inside a loop, registering one more call per iteration.";
    fam "redundant_cast" "W0012" Warn
      "A cast to the type the value already has.";
    fam "naming" "W0013" Allow
      "Naming conventions: snake_case functions, variables, parameters, and \
       fields; CamelCase types and variants; SCREAMING_SNAKE_CASE constants. \
       Off unless the package opts in.";
    fam "unused_allow" "W0014" Warn "A #[allow(...)] that suppresses nothing.";
    fam "unreachable" "W0503" Warn
      "Code that can never run. In release modes this is the error E0503 \
       regardless of level.";
  ]

let group_name = "lint"
let find name = List.find_opt (fun f -> f.fname = name) families

let of_code code =
  match code with
  | "E0503" -> find "unreachable"
  | _ -> List.find_opt (fun f -> f.fcode = code) families

let is_known_name name = name = group_name || find name <> None
let names = group_name :: List.map (fun f -> f.fname) families

let level_of_string = function
  | "allow" -> Some Allow
  | "warn" -> Some Warn
  | "deny" -> Some Deny
  | "forbid" -> Some Forbid
  | _ -> None

let level_to_string = function
  | Allow -> "allow"
  | Warn -> "warn"
  | Deny -> "deny"
  | Forbid -> "forbid"
