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

(** Provenance and linkage lines for [va env]. *)

val describe : resolution -> string list
