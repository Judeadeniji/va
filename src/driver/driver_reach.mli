(** Reachability planning (Option B): demand-driven declaration analysis.
    Build/run root at entry points, check/test root at every own-package
    declaration, dependencies are always lazy: only declarations reachable from
    the demand set get typechecked and MIR-lowered. Type declarations and type
    re-exports are always kept (skeleton: layouts and classification), and
    unreached concrete functions, bindings, tests, and comptime blocks are
    removed before typechecking, so their errors and warnings surface only when
    reached or under [--check-deps].

    Demand is a set of names, deliberately over-approximate: a declaration is
    kept when its name (or [Owner.name]) occurs anywhere in kept code, plus
    implicit names the compiler may synthesize references to. Keeping extra
    bodies is safe; dropping a reached one is not, so every ambiguity resolves
    to keeping. *)

type roots =
  | Check
  | Build
      (** [Check]: every own-package declaration is a root. [Build]: [main],
          exported [extern] definitions, own-package global initializers, and
          (with no [main]) public exports. *)

type demand =
  | All
  | Names of string list
      (** What an importer needs from a module. [Names] includes member names
          referenced through the import alias plus every identifier in the
          importer's kept code, so method and associated-constructor names
          propagate to the defining module. *)

type plan = {
  file : Va_syntax.Ast.file;
  import_demands : (string * demand) list;
      (** Per import literal, in source order. [Names []] means the alias is
          never referenced by kept code. *)
  kept_bodies : int;
  total_bodies : int;
}

val plan :
  roots:roots ->
  own:bool ->
  demand:demand ->
  extra:string list ->
  Va_syntax.Ast.file ->
  plan
(** [own] is whether the module belongs to the root package. [extra] carries
    identifier names from importers (method names) that must propagate even
    through modules analyzed whole. *)

val demand_key : demand -> string
(** Stable cache-key fragment for a demand set. *)

val demand_covers : demand -> demand -> bool
(** [demand_covers have want]: a module already analyzed under [have] needs no
    re-analysis for [want]. *)

val demand_union : demand -> demand -> demand
(** The demand covering both inputs; a module reached again under a wider demand
    is re-analyzed under the union. *)
