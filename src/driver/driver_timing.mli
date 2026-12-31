(** Per-phase compile timings for [va build -v] and [va check -v].

    Frontend phases (load, parse, typecheck, MIR) accumulate across every module
    load, imports included, with the standard-library share tracked separately
    so a slow build says whether the time went to the program or to the library
    it imported. Backend phases (codegen, opt, llc, link) are whole-program. *)

type phase =
  | Manifest
  | Load
  | Parse
  | Typecheck
  | Mir
  | Codegen
  | Opt
  | Llc
  | Link

type t

val create : unit -> t

val record : t -> phase -> stdlib:bool -> float -> unit
(** [record t phase ~stdlib seconds] adds one timed span. [stdlib] only splits
    the frontend phases; pass [false] for the rest. *)

val record_module : t -> stdlib:bool -> unit
(** Count one module load (a file reached again through another import path
    counts again, because it is checked again). *)

val record_bodies : t -> kept:int -> total:int -> unit
(** Reachability: function bodies analyzed out of bodies present. *)

val phase_seconds : t -> phase -> float
val load_seconds : t -> float
val typecheck_seconds : t -> float
val mir_seconds : t -> float

val format : t -> total:float -> string
(** One line:
    [timing (ms): manifest N, load N (stdlib N), ..., total N; module loads N
     (stdlib N)]. *)
