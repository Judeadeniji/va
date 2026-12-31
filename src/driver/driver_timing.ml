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

type t = {
  mutable manifest : float;
  mutable load : float;
  mutable load_stdlib : float;
  mutable parse : float;
  mutable parse_stdlib : float;
  mutable typecheck : float;
  mutable typecheck_stdlib : float;
  mutable mir : float;
  mutable mir_stdlib : float;
  mutable codegen : float;
  mutable opt : float;
  mutable llc : float;
  mutable link : float;
  mutable modules : int;
  mutable modules_stdlib : int;
  mutable bodies_kept : int;
  mutable bodies_total : int;
}

let create () =
  {
    manifest = 0.0;
    load = 0.0;
    load_stdlib = 0.0;
    parse = 0.0;
    parse_stdlib = 0.0;
    typecheck = 0.0;
    typecheck_stdlib = 0.0;
    mir = 0.0;
    mir_stdlib = 0.0;
    codegen = 0.0;
    opt = 0.0;
    llc = 0.0;
    link = 0.0;
    modules = 0;
    modules_stdlib = 0;
    bodies_kept = 0;
    bodies_total = 0;
  }

let record t phase ~stdlib seconds =
  match phase with
  | Manifest -> t.manifest <- t.manifest +. seconds
  | Load ->
      t.load <- t.load +. seconds;
      if stdlib then t.load_stdlib <- t.load_stdlib +. seconds
  | Parse ->
      t.parse <- t.parse +. seconds;
      if stdlib then t.parse_stdlib <- t.parse_stdlib +. seconds
  | Typecheck ->
      t.typecheck <- t.typecheck +. seconds;
      if stdlib then t.typecheck_stdlib <- t.typecheck_stdlib +. seconds
  | Mir ->
      t.mir <- t.mir +. seconds;
      if stdlib then t.mir_stdlib <- t.mir_stdlib +. seconds
  | Codegen -> t.codegen <- t.codegen +. seconds
  | Opt -> t.opt <- t.opt +. seconds
  | Llc -> t.llc <- t.llc +. seconds
  | Link -> t.link <- t.link +. seconds

let record_module t ~stdlib =
  t.modules <- t.modules + 1;
  if stdlib then t.modules_stdlib <- t.modules_stdlib + 1

let record_bodies t ~kept ~total =
  t.bodies_kept <- t.bodies_kept + kept;
  t.bodies_total <- t.bodies_total + total

let phase_seconds t = function
  | Manifest -> t.manifest
  | Load -> t.load
  | Parse -> t.parse
  | Typecheck -> t.typecheck
  | Mir -> t.mir
  | Codegen -> t.codegen
  | Opt -> t.opt
  | Llc -> t.llc
  | Link -> t.link

let load_seconds t = t.load
let typecheck_seconds t = t.parse +. t.typecheck
let mir_seconds t = t.mir

let format t ~total =
  let ms seconds = int_of_float ((seconds *. 1000.0) +. 0.5) in
  Printf.sprintf
    "timing (ms): manifest %d, load %d (stdlib %d), parse %d (stdlib %d), \
     typecheck %d (stdlib %d), mir %d (stdlib %d), codegen %d, opt %d, llc %d, \
     link %d, total %d; module loads %d (stdlib %d); reached bodies %d/%d"
    (ms t.manifest) (ms t.load) (ms t.load_stdlib) (ms t.parse)
    (ms t.parse_stdlib) (ms t.typecheck) (ms t.typecheck_stdlib) (ms t.mir)
    (ms t.mir_stdlib) (ms t.codegen) (ms t.opt) (ms t.llc) (ms t.link)
    (ms total) t.modules t.modules_stdlib t.bodies_kept t.bodies_total
