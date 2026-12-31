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
    fam "unused" "W0001" Deny
      "Declarations, imports, parameters, and locals that are never used.";
    fam "deprecated" "W0002" Warn
      "Use of a declaration marked #[deprecated(...)].";
    fam "legacy_method" "W0003" Warn
      "Legacy pub(package) method definitions; methods are owner-qualified.";
    fam "dead_store" "W0004" Deny
      "A value overwritten before anything reads it.";
    fam "constant_condition" "W0005" Deny
      "A condition that always has the same outcome, or a check an earlier \
       check already settled.";
    fam "shadow" "W0006" Warn
      "A binding that shadows an outer binding with the same name.";
    fam "identical_branches" "W0007" Warn
      "Branches or switch arms that do exactly the same thing.";
    fam "unreachable_arm" "W0008" Warn
      "A switch arm an earlier arm already covers.";
    fam "self_assignment" "W0009" Deny "Assigning a variable to itself.";
    fam "loop_progress" "W0010" Warn
      "A loop whose body cannot change its condition or leave it.";
    fam "defer_in_loop" "W0011" Warn
      "A defer inside a loop, registering one more call per iteration.";
    fam "redundant_cast" "W0012" Deny
      "A cast to the type the value already has.";
    fam "self_comparison" "W0013" Deny
      "Comparing a value with itself, so the outcome is already known.";
    fam "duplicate_condition" "W0014" Deny
      "The same pure condition operand checked twice.";
    fam "identity_operation" "W0015" Warn
      "An operation that returns its operand unchanged, like x * 1 or !!x.";
    fam "discarded_result" "W0016" Warn "A pure value computed and thrown away.";
    fam "float_equality" "W0017" Warn
      "Exact float equality outside a NaN or exact-zero test.";
    fam "empty_block" "W0018" Warn "A block with no statements.";
    fam "needless_return" "W0019" Warn
      "A bare return as the last statement of a void or void-or-error function.";
    fam "redundant_else" "W0020" Warn
      "An else after a branch that always leaves.";
    fam "collapsible_if" "W0021" Warn
      "An if whose only statement is another if.";
    fam "needless_var" "W0022" Warn
      "A var that is never changed after declaration.";
    fam "redundant_annotation" "W0023" Warn
      "A type annotation that repeats the initializer.";
    fam "redundant_pub" "W0024" Warn
      "pub where nothing outside can name the declaration.";
    fam "unnecessary_unsafe" "W0025" Warn
      "An unsafe block that needs no unsafe, or nests inside one.";
    fam "inline_import" "W0026" Warn
      "An import inside a function or block instead of the file top.";
    fam "naming" "W0027" Allow
      "Naming conventions: snake_case functions, variables, parameters, and \
       fields; CamelCase types and variants; SCREAMING_SNAKE_CASE constants. \
       Off unless the package opts in.";
    fam "unused_allow" "W0028" Warn "A #[allow(...)] that suppresses nothing.";
    fam "unreachable" "E0503" Deny
      "Code that can never run, an error in every build mode.";
  ]

let group_name = "lint"
let find name = List.find_opt (fun f -> f.fname = name) families

let of_code code =
  match code with
  | "W0503" -> find "unreachable"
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
