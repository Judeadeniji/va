(** Target resolution and precedence (decision 0079).

    Precedence, highest first:
    - [--target <arch>-<os>-<abi>]: the explicit ABI wins.
    - [--target <arch>-<os>]: arch/OS from the flag; the ABI comes from the
      manifest [targets] default when its OS matches the flag OS, otherwise the
      OS default ([none] everywhere).
    - No flag: the manifest [targets] default full triple.
    - No manifest default: the host arch/OS with ABI [none].

    The manifest is the nearest [va.toml] at or above the entry file, or the
    working directory when there is no entry file. *)

type resolution = {
  target : Va_base.Target.t;
  arch_source : string;
  os_source : string;
  abi_source : string;
  manifest_path : string option;
}

val resolve : Cli.config -> (resolution, string) result

(** Resolve, or print the plain error and exit 2. *)

val target_of_config : Cli.config -> Va_base.Target.t

val target_of_config_lenient : Cli.config -> Va_base.Target.t
(** Resolve, falling back to the host target on error instead of exiting. For
    the language server, where an invalid workspace manifest must not prevent
    startup. *)

(** Provenance and linkage lines for [va env]. *)

val describe : resolution -> string list

type check_plan = {
  plan_targets : Va_base.Target.t list;
  plan_notes : string list;
  plan_declared : string list;
}

val check_plan : Cli.config -> (check_plan, string) result
(** Targets [va check] must typecheck, sequentially, at the current optimize
    value (no mode multiplication): every declared [targets] supported triple by
    default, narrowed by [--target], [targets] check = "host" or "none"
    (printed), or the single resolved target when nothing is declared.
    Dependency target promises are validated; unspecified dependencies are
    noted. *)
