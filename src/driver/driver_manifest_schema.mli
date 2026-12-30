(** The [va.toml] manifest schema as data.

    This is the single description of the manifest surface: the resolver in
    {!Driver_package} accepts exactly what is listed here, and the language
    server completes, hovers, and diagnoses [va.toml] from the same data, so
    editor intellisense cannot drift from the compiler. A cross-check test
    probes the resolver with every entry below and fails if the two disagree.

    The schema describes the manifest as the resolver accepts it today. Ruled
    but unimplemented surface (assembly and objects under [[link]], decision
    0095) is deliberately absent: the editor must not complete keys the compiler
    rejects. *)

type value_kind =
  | String  (** A quoted string. *)
  | Path  (** A quoted relative path inside the package. *)
  | Version  (** A quoted version, for example ["0.1.0"]. *)
  | Version_req  (** A quoted version requirement, for example ["^1.2"]. *)
  | Enum of string list  (** One of the listed quoted strings. *)
  | Target_triple  (** A full [<arch>-<os>-<abi>] triple. *)
  | String_array  (** An array of quoted strings. *)
  | Target_array  (** An array of full target triples. *)
  | Table  (** A table, written as a section. *)
  | Dependency  (** A dependency: version/path string or inline table. *)
  | Import_target  (** A quoted import target for an alias. *)

type key = {
  kname : string;
  kkind : value_kind;
  kdoc : string;  (** One or two plain sentences, for hover. *)
  kexample : string;  (** A complete example assignment. *)
  krequired : bool;
  kdeprecated : string option;
      (** Deprecation note naming the replacement, if deprecated. *)
}

type section = {
  sname : string;
  sdoc : string;
  sexample : string;  (** A complete example section, valid as written. *)
  skeys : key list;
  sdynamic : value_kind option;
      (** [Some kind] when the section maps user-chosen names to values of
          [kind], as [[dependencies]] and [[alias]] do. [skeys] then describes
          the nested table, if any. *)
  sdeprecated : string option;
}

val root_keys : key list
(** Keys of the root table, before any section header. *)

val sections : section list
(** Every supported section. [[target]] holds target-specific dependency tables
    and is described by [target_section]. *)

val dependency_keys : key list
(** Keys of a dependency inline table. *)

val stdlib_names : string list
(** Standard library package names. They need no declaration in [[dependencies]]
    and cannot be alias names. *)

val kind_name : value_kind -> string
(** Short human name of a value kind, for completion detail. *)

val find_section : string -> section option
val find_root_key : string -> key option
val find_key : section -> string -> key option

val suggest : string -> string list -> string option
(** Closest known name within edit distance 2, for did-you-mean. *)
