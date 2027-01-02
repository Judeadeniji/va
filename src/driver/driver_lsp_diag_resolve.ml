open Va_base

(* Import resolution for editor diagnostics, split out of
   [Driver_lsp_diag] so that module stays under the file cap. The
   loader there owns demand and lowering; this module owns the
   shared context shape and turning an import literal into a path,
   a compiler-backed package, or one edge diagnostic. *)

include Driver_lsp_diag_cache

type broken = {
  hir : Va_hir.Hir.module_ option;
      (* Lowered HIR when typechecking succeeded and a later stage
         failed, so editor type display still works. *)
  diags : Diagnostic.t list;
  wrap : bool;
      (* True when [diags] are in the dependency's coordinates and the
         consumer should report one edge diagnostic embedding the
         first of them. False when the message already describes the
         import itself (unknown, ambiguous, cycle, unreadable). *)
  tainted : bool;
      (* Outcome depended on the import stack (a cycle), so it must
         not be memoized: reached through another path the same
         module may load cleanly. *)
}

type outcome =
  | Loaded of loaded * string (* subtree fingerprint *)
  | Compiler_backed
  | Broken of broken

type resolution =
  | Resolved of string * string (* path, canonical *)
  | Backed
  | Failed of broken

type context = {
  target : Target.t;
  roots : string list;
  buffers : (string * string) list; (* normalized path -> text *)
  cache : cache;
  root_package : string;
  memo : (string, Driver_reach.demand * outcome) Hashtbl.t;
  (* Per-analysis memos. Resolution probes the filesystem and parses
     the importing package's manifest for every import edge, and a
     diamond-shaped graph reaches the same edge, file, and package
     identity many times in one analysis; that probing, not
     lowering, was most of the edit-to-diagnostics latency on a file
     importing the standard library. The memos live for one analysis
     only, so resolution itself is still never cached across
     requests: files created, deleted, or repointed between calls
     are picked up exactly as before. *)
  resolve_memo : (string * string, resolution) Hashtbl.t;
  read_memo : (string, (string, unit) result) Hashtbl.t;
  canonical_memo : (string, string) Hashtbl.t;
  identity_memo : (string, string) Hashtbl.t;
  dep_paths : string list ref;
  lint_levels : Driver_lint_config.t;
  include_tests : bool;
      (* Typecheck [test]/[bench] bodies in the root document.
         [va check] prunes them, but the editor must not: a broken
         test body is exactly what the author is looking at, and
         [va test] would reject it, so diagnostics, hover, and
         inlay hints all include them. Dependencies keep [va check]
         semantics; only the root document's tests are checked. *)
}

let parse_import_error msg =
  (* Driver_modules.import_error returns a formatted
     [error[E0202]: ...] string; recover code and message. *)
  let prefix = "error[" in
  if String.starts_with ~prefix msg then
    match String.index_opt msg ']' with
    | Some close when close + 2 < String.length msg ->
        let code = String.sub msg 6 (close - 6) in
        let rest = String.sub msg (close + 2) (String.length msg - close - 2) in
        (code, String.trim rest)
    | _ -> ("E0202", msg)
  else ("E0202", msg)

let first_error diags =
  match
    List.find_opt
      (fun (d : Diagnostic.t) -> d.severity = Diagnostic.Error)
      diags
  with
  | Some d -> Some d
  | None -> ( match diags with d :: _ -> Some d | [] -> None)

let read_source ctx path =
  match Hashtbl.find_opt ctx.read_memo path with
  | Some result -> result
  | None ->
      let result =
        match List.assoc_opt (normalize_path path) ctx.buffers with
        | Some text -> Ok text
        | None -> (
            try Ok (In_channel.with_open_bin path In_channel.input_all)
            with Sys_error _ -> Error ())
      in
      Hashtbl.replace ctx.read_memo path result;
      result

let canonical_memoized ctx path =
  match Hashtbl.find_opt ctx.canonical_memo path with
  | Some canonical -> canonical
  | None ->
      let canonical = canonical_of_path path in
      Hashtbl.replace ctx.canonical_memo path canonical;
      canonical

let package_identity_memoized ctx file =
  match Hashtbl.find_opt ctx.identity_memo file with
  | Some identity -> identity
  | None ->
      let identity = Driver_modules.package_identity file in
      Hashtbl.replace ctx.identity_memo file identity;
      identity

(* An import of a file that exists only as an unsaved open buffer:
   filesystem resolution cannot see it yet, so check the candidate
   spellings [Driver_modules] resolution would probe against the
   buffer map before giving up. *)
let buffer_candidate ctx ~from_file literal =
  List.find_opt
    (fun path -> List.mem_assoc (normalize_path path) ctx.buffers)
    (Driver_modules.import_candidates ~from_file literal)

let resolve_literal_uncached ctx ~from_file written =
  (* [alias] shorthand expands exactly as in [Driver.load_hir]:
     the importing file's own va.toml is consulted, a sanctioned
     expansion may cross a package boundary, and a missing alias
     target reports the alias declaration, not an unknown import.
     Skipping expansion here is what made the editor reject
     @import("helper") that va check was asked to resolve. *)
  match Driver_modules.expand_alias ~from_file written with
  | Error msg ->
      let code, message = parse_import_error msg in
      Failed
        {
          hir = None;
          diags = [ Diagnostic.error ~code message ];
          wrap = false;
          tainted = false;
        }
  | Ok (literal, alias_sanctioned) -> (
      if
        (* builtin is compiler-generated; there is no stdlib module to
         typecheck, and a stray builtin folder must not shadow it. *)
        literal = "builtin"
      then Backed
      else
        match
          Driver_modules.import_error ~target:ctx.target ~alias_sanctioned
            ~from_file literal
        with
        | Some msg ->
            let code, message = parse_import_error msg in
            Failed
              {
                hir = None;
                diags = [ Diagnostic.error ~code message ];
                wrap = false;
                tainted = false;
              }
        | None -> (
            let relative =
              Driver_modules.resolve_import_path ~alias_sanctioned ~from_file
                literal
            in
            let manifest =
              match relative with
              | Some _ -> None
              | None ->
                  Driver_modules.resolve_manifest_import ~target:ctx.target
                    ~from_file literal
            in
            match (relative, manifest) with
            | Some path, _ | None, Some path ->
                Resolved (path, canonical_memoized ctx path)
            | None, None -> (
                (* Standard library source: the compiler's own search
                   first, then the workspace roots the editor gave
                   us, so diagnostics agree with ctrl-click about
                   where the package lives. The canonical identity
                   is the package name, matching
                   [Driver.canonical_path]; a realpath identity
                   would make nominal types mismatch every other
                   reference. *)
                match
                  Driver_lsp_resolve.find_stdlib_package ~roots:ctx.roots
                    ~from_file literal
                with
                | Some path -> Resolved (path, literal)
                | None -> (
                    match buffer_candidate ctx ~from_file literal with
                    | Some path -> Resolved (path, canonical_memoized ctx path)
                    | None ->
                        if List.mem literal Driver_modules.stdlib_names then
                          Backed
                        else
                          Failed
                            {
                              hir = None;
                              diags =
                                [
                                  Diagnostic.error ~code:"E0202"
                                    (Printf.sprintf
                                       "unknown import \"%s\"%s from %s: no \
                                        such file, manifest dependency, \
                                        [alias] target, or stdlib package. \
                                        Check the path, or declare it in \
                                        va.toml"
                                       written
                                       (if literal = written then ""
                                        else
                                          Printf.sprintf " (alias for \"%s\")"
                                            literal)
                                       from_file);
                                ];
                              wrap = false;
                              tainted = false;
                            }))))

let resolve_literal ctx ~from_file written =
  let key = (from_file, written) in
  match Hashtbl.find_opt ctx.resolve_memo key with
  | Some resolution -> resolution
  | None ->
      let resolution = resolve_literal_uncached ctx ~from_file written in
      Hashtbl.replace ctx.resolve_memo key resolution;
      resolution
