type value_kind =
  | String
  | Path
  | Version
  | Version_req
  | Enum of string list
  | Target_triple
  | String_array
  | Target_array
  | Table
  | Dependency
  | Import_target

type key = {
  kname : string;
  kkind : value_kind;
  kdoc : string;
  kexample : string;
  krequired : bool;
  kdeprecated : string option;
}

type section = {
  sname : string;
  sdoc : string;
  sexample : string;
  skeys : key list;
  sdynamic : value_kind option;
  sdeprecated : string option;
}

let key ?(required = false) ?deprecated kname kkind kdoc kexample =
  {
    kname;
    kkind;
    kdoc;
    kexample;
    krequired = required;
    kdeprecated = deprecated;
  }

let name_key =
  key "name" String "Package name. It is the identity other packages depend on."
    "name = \"app\""

let version_key =
  key "version" Version "Package version, as a quoted version number."
    "version = \"0.1.0\""

let edition_key =
  key "edition" String "Language edition the package is written against."
    "edition = \"0.1\""

let root_keys =
  [
    name_key;
    version_key;
    edition_key;
    key "entry" Path
      "Library entry file, relative to the package root. Imports of this \
       package resolve through it."
      "entry = \"lib.va\"";
    key "bin" Path
      "Program entry file, relative to the package root. It must define main."
      "bin = \"main.va\"";
  ]

let dependency_keys =
  [
    key "path" Path
      "Local package directory, relative to this package. One dependency \
       source only: path, version, git, or url."
      "path = \"../greeter\"";
    key "version" Version_req
      "Version requirement for a registry package, for example \"^1.2\"."
      "version = \"^1.2\"";
    key "git" String "Git repository URL to fetch the package from."
      "git = \"https://github.com/example/greeter\"";
    key "rev" String "Git revision to check out. Pin one of rev or tag."
      "rev = \"0123abc\"";
    key "tag" String "Git tag to check out. Pin one of rev or tag."
      "tag = \"v1.2.0\"";
    key "branch" String
      "Git branch to track. A pinned rev or tag is reproducible; a branch is \
       not."
      "branch = \"main\"";
    key "url" String "Tarball URL to fetch the package from."
      "url = \"https://example.com/greeter.tar.gz\"";
    key "sha256" String "Checksum of the tarball at url."
      "sha256 = \"0123abcd\"";
  ]

let lint_keys =
  let levels = [ "allow"; "warn"; "deny"; "forbid" ] in
  key "lint" (Enum levels)
    "Level for every lint family at once. Entries apply in the order      \
     written, so a family named after this line overrides the group, and      \
     a group line after a family overrides that family."
    "lint = \"warn\""
  :: List.map
       (fun f ->
         key f.Va_base.Lint_family.fname (Enum levels)
           (f.Va_base.Lint_family.fdoc
          ^ " Level: allow silences it, warn reports a warning, \
             deny               reports an error, forbid reports an error a \
             local               #[allow(...)] cannot lower."
           ^
           if f.Va_base.Lint_family.fdefault = Va_base.Lint_family.Allow then
             " Off by default: this family is opt-in only."
           else "")
           (f.Va_base.Lint_family.fname ^ " = \"warn\""))
       Va_base.Lint_family.families

let sections =
  [
    {
      sname = "package";
      sdoc =
        "Package identity. The same keys also work in the root table, which is \
         the current spelling.";
      sexample = "[package]\nname = \"app\"\nversion = \"0.1.0\"";
      skeys =
        [
          name_key;
          version_key;
          edition_key;
          key
            ~deprecated:
              "entry belongs in the root table; run va check --fix va.toml to \
               move it"
            "entry" Path
            "Library entry file. Deprecated here: entry belongs in the root \
             table."
            "entry = \"lib.va\"";
        ];
      sdynamic = None;
      sdeprecated = None;
    };
    {
      sname = "dependencies";
      sdoc =
        "Third-party and local packages this package depends on. Standard \
         library packages need no declaration; import them directly.";
      sexample = "[dependencies]\ngreeter = { path = \"../greeter\" }";
      skeys = dependency_keys;
      sdynamic = Some Dependency;
      sdeprecated = None;
    };
    {
      sname = "alias";
      sdoc =
        "Import-path shorthand: a short name for a package, module, or folder. \
         An alias is only a shorter spelling; the target keeps its identity. \
         The target is read relative to this manifest and may point at a \
         sibling package entry file, or name a standard library package.";
      sexample =
        "[alias]\n\
         helpers = \"src/helpers\"\n\
         # then in VA: const helpers = @import(\"helpers\")\n\
         # a sibling package entry, or the package name itself:\n\
         # helper = \"../collections/lib.va\"  (same as \"collections\")";
      skeys = [];
      sdynamic = Some Import_target;
      sdeprecated = None;
    };
    {
      sname = "link";
      sdoc =
        "Everything linked into the final binary. Dependency packages' entries \
         are honored too.";
      sexample = "[link]\nlibs = [\"m\"]";
      skeys =
        [
          key "libs" String_array
            "System libraries to link, by name without the lib prefix."
            "libs = [\"m\"]";
        ];
      sdynamic = None;
      sdeprecated = None;
    };
    {
      sname = "native";
      sdoc = "Old name for [link]. Rename the section to [link].";
      sexample = "[link]\nlibs = [\"m\"]";
      skeys =
        [
          key "libs" String_array
            "System libraries to link. Move this section to [link]."
            "libs = [\"m\"]";
        ];
      sdynamic = None;
      sdeprecated = Some "rename the section to [link]";
    };
    {
      sname = "files";
      sdoc =
        "Which package files va fmt and va check select by default. Patterns \
         are package-relative globs; exclude wins over include. Naming a file \
         explicitly always overrides this section.";
      sexample = "[files]\nexclude = [\"fixtures/**\"]";
      skeys =
        [
          key "include" String_array
            "Only select files matching one of these globs, for example \
             src/**. Empty means every eligible file."
            "include = [\"src/**\", \"main.va\"]";
          key "exclude" String_array
            "Never select files matching one of these globs during traversal, \
             for example fixtures/**. Explicitly named files still process."
            "exclude = [\"fixtures/**\"]";
        ];
      sdynamic = None;
      sdeprecated = None;
    };
    {
      sname = "lint";
      sdoc =
        "Lint levels for this package. Each key is a lint family and \
         each          value is allow, warn, deny, or forbid. Naming \
         conventions are off          unless this section turns them on. \
         Command-line -W flags override          this section.";
      sexample = "[lint]\nnaming = \"warn\"\nunused = \"deny\"";
      skeys = lint_keys;
      sdynamic = None;
      sdeprecated = None;
    };
    {
      sname = "targets";
      sdoc = "Declared build targets for this package.";
      sexample = "[targets]\ndefault = \"x86_64-linux-gnu\"\ncheck = \"all\"";
      skeys =
        [
          key "default" Target_triple
            "Default target as a full triple including the ABI."
            "default = \"x86_64-linux-gnu\"";
          key "supported" Target_array
            "Targets this package supports, as full triples including the ABI."
            "supported = [\"x86_64-linux-none\"]";
          key "check"
            (Enum [ "all"; "host"; "none" ])
            "Which declared targets va check verifies." "check = \"all\"";
        ];
      sdynamic = None;
      sdeprecated = None;
    };
    {
      sname = "target";
      sdoc =
        "Target-specific dependencies, as [target.'cfg(os = \
         \"linux\")'.dependencies] or [target.x86_64-linux.dependencies].";
      sexample =
        "[target.'cfg(os = \"linux\")'.dependencies]\n\
         greeter = { path = \"../greeter\" }";
      skeys = dependency_keys;
      sdynamic = Some Table;
      sdeprecated = None;
    };
  ]

let stdlib_names =
  [
    "builtin";
    "mem";
    "heap";
    "collections";
    "string";
    "fmt";
    "io";
    "fs";
    "math";
    "os";
    "process";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

let kind_name = function
  | String -> "string"
  | Path -> "path"
  | Version -> "version"
  | Version_req -> "version requirement"
  | Enum values -> String.concat " | " values
  | Target_triple -> "target triple"
  | String_array -> "array of strings"
  | Target_array -> "array of target triples"
  | Table -> "table"
  | Dependency -> "dependency"
  | Import_target -> "import target"

let find_section name = List.find_opt (fun s -> s.sname = name) sections
let find_root_key name = List.find_opt (fun k -> k.kname = name) root_keys

let find_key section name =
  List.find_opt (fun k -> k.kname = name) section.skeys

let edit_distance a b =
  let la = String.length a and lb = String.length b in
  let prev = Array.init (lb + 1) Fun.id in
  let cur = Array.make (lb + 1) 0 in
  for i = 1 to la do
    cur.(0) <- i;
    for j = 1 to lb do
      let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
      cur.(j) <- min (min (prev.(j) + 1) (cur.(j - 1) + 1)) (prev.(j - 1) + cost)
    done;
    Array.blit cur 0 prev 0 (lb + 1)
  done;
  prev.(lb)

let suggest name known =
  match
    List.sort compare (List.map (fun k -> (edit_distance name k, k)) known)
  with
  | (d, k) :: _ when d <= 2 && k <> name -> Some k
  | _ -> None
