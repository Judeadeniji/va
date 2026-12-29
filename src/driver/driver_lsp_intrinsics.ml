(* The closed intrinsic set, for completion, hover, and signature help.

   The compiler source of truth is [check_intrinsic] in
   src/hir/typeck/typeck_ops.ml: every name it accepts is listed here
   with the arity, result, and unsafe gating it enforces, plus
   [@import], which it also handles there. Names the type checker
   rejects, such as [@atomic_lock_free] and [@frame_alloc], are
   deliberately absent, so completion never offers an intrinsic that
   then fails to compile. When check_intrinsic gains or drops a name,
   update this catalogue in the same change; the integration test
   cross-checks the names offered here against the names named in
   that file.

   Intrinsics have no source declaration, so go-to-definition on one
   returns null on purpose. Hover carries the signature and the
   explanation instead of a fake location. *)

type t = {
  name : string;  (** Without the [@]. *)
  signature : string;  (** Full spelling, for example [@size_of(T): usize]. *)
  params : string list;  (** Parameter labels for signature help. *)
  doc : string;  (** Plain explanation, one or two sentences. *)
  unsafe : bool;  (** True when an [unsafe] block is required. *)
  snippet : string;  (** Completion insert text after the [@], with tabstops. *)
}

let make ~name ~signature ~params ~doc ?(unsafe = false) ~snippet () =
  { name; signature; params; doc; unsafe; snippet }

let all =
  [
    make ~name:"import" ~signature:"@import(\"path\")" ~params:[ "\"path\"" ]
      ~doc:
        "Load a module or standard library package and return its namespace. \
         Bind it with const at file scope, then reach its members through the \
         binding, as in helper.add(1, 2)."
      ~snippet:"import(\"$1\")" ();
    make ~name:"size_of" ~signature:"@size_of(T): usize" ~params:[ "T: type" ]
      ~doc:"Size of type T in bytes, including padding. Known at compile time."
      ~snippet:"size_of($1)" ();
    make ~name:"align_of" ~signature:"@align_of(T): usize" ~params:[ "T: type" ]
      ~doc:"Alignment of type T in bytes. Known at compile time."
      ~snippet:"align_of($1)" ();
    make ~name:"offset_of" ~signature:"@offset_of(T, field): usize"
      ~params:[ "T: type"; "field" ]
      ~doc:
        "Byte offset of a field within struct type T. The field name is bare, \
         not a string."
      ~snippet:"offset_of($1, $2)" ();
    make ~name:"type_info" ~signature:"@type_info(T)" ~params:[ "T: type" ]
      ~doc:
        "Compile-time type information for T, as a value with size and align \
         fields."
      ~snippet:"type_info($1)" ();
    make ~name:"is_error" ~signature:"@is_error(x): bool" ~params:[ "x" ]
      ~doc:
        "Test whether an error union value holds an error. Inside the branch \
         where it is false, x narrows to the success type."
      ~snippet:"is_error($1)" ();
    make ~name:"int_cast" ~signature:"@int_cast(x): T" ~params:[ "x" ]
      ~doc:
        "Checked numeric conversion to the expected type T, taken from the \
         annotation or return type. Panics if the value does not fit."
      ~snippet:"int_cast($1)" ();
    make ~name:"truncate" ~signature:"@truncate(x): T" ~params:[ "x" ]
      ~doc:
        "Convert an integer to the expected type T by keeping the low bits and \
         discarding the rest. Never panics."
      ~snippet:"truncate($1)" ();
    make ~name:"bit_cast" ~signature:"@bit_cast(x): T" ~params:[ "x" ]
      ~doc:
        "Reinterpret the bits of x as the expected type T. Both types must \
         have the same size."
      ~snippet:"bit_cast($1)" ();
    make ~name:"ptr_cast" ~signature:"@ptr_cast(p): *U" ~params:[ "p" ]
      ~doc:
        "Reinterpret a pointer as pointing to a different type, or convert \
         between a pointer and an integer address. The target type comes from \
         the annotation or return type."
      ~unsafe:true ~snippet:"ptr_cast($1)" ();
    make ~name:"align_cast" ~signature:"@align_cast(p): *T" ~params:[ "p" ]
      ~doc:
        "Assert that a pointer has the alignment of the expected type T. You \
         are vouching for it; nothing is checked."
      ~unsafe:true ~snippet:"align_cast($1)" ();
    make ~name:"byte_swap" ~signature:"@byte_swap(x): T" ~params:[ "x" ]
      ~doc:
        "Reverse the byte order of an integer of at least 16 bits. The result \
         has the same type as the argument."
      ~snippet:"byte_swap($1)" ();
    make ~name:"clz" ~signature:"@clz(x)" ~params:[ "x" ]
      ~doc:
        "Count the leading zero bits of an integer, at the width of its type."
      ~snippet:"clz($1)" ();
    make ~name:"ctz" ~signature:"@ctz(x)" ~params:[ "x" ]
      ~doc:
        "Count the trailing zero bits of an integer, at the width of its type."
      ~snippet:"ctz($1)" ();
    make ~name:"pop_count" ~signature:"@pop_count(x)" ~params:[ "x" ]
      ~doc:"Count the set bits of an integer." ~snippet:"pop_count($1)" ();
    make ~name:"rotate_left" ~signature:"@rotate_left(x, n): T"
      ~params:[ "x"; "n" ]
      ~doc:"Rotate the bits of an integer left by n places."
      ~snippet:"rotate_left($1, $2)" ();
    make ~name:"rotate_right" ~signature:"@rotate_right(x, n): T"
      ~params:[ "x"; "n" ]
      ~doc:"Rotate the bits of an integer right by n places."
      ~snippet:"rotate_right($1, $2)" ();
    make ~name:"unaligned_load" ~signature:"@unaligned_load(p): T"
      ~params:[ "p" ] ~doc:"Load a value from a possibly unaligned address."
      ~unsafe:true ~snippet:"unaligned_load($1)" ();
    make ~name:"unaligned_store" ~signature:"@unaligned_store(p, value)"
      ~params:[ "p"; "value" ]
      ~doc:"Store a value at a possibly unaligned address." ~unsafe:true
      ~snippet:"unaligned_store($1, $2)" ();
    make ~name:"volatile_load" ~signature:"@volatile_load(p): T" ~params:[ "p" ]
      ~doc:
        "Load through a pointer in a way the compiler must not cache, merge, \
         or elide. For device registers. No unsafe block is required, but the \
         pointer still has to be valid."
      ~snippet:"volatile_load($1)" ();
    make ~name:"volatile_store" ~signature:"@volatile_store(p, value)"
      ~params:[ "p"; "value" ]
      ~doc:
        "Store through a pointer in a way the compiler must not cache, merge, \
         or elide. For device registers. No unsafe block is required, but the \
         pointer still has to be valid."
      ~snippet:"volatile_store($1, $2)" ();
    make ~name:"unchecked_index" ~signature:"@unchecked_index(xs, i): T"
      ~params:[ "xs"; "i" ]
      ~doc:
        "Index a slice or string with no bounds check. An out-of-range index \
         is on you."
      ~unsafe:true ~snippet:"unchecked_index($1, $2)" ();
  ]

let find name = List.find_opt (fun intrinsic -> intrinsic.name = name) all

(* The intrinsic whose name the cursor is on: the word at the offset,
   when the character right before it is [@]. The returned span covers
   the [@] as well, so hover highlights the whole spelling. *)
let at text offset =
  match Driver_lsp_pos.word_at text offset with
  | Some (word, start, stop) when start >= 1 && text.[start - 1] = '@' ->
      Option.map (fun intrinsic -> (intrinsic, start - 1, stop)) (find word)
  | _ -> None

let hover_markdown intrinsic =
  "```va\n" ^ intrinsic.signature ^ "\n```\n\n" ^ intrinsic.doc
  ^
  if intrinsic.unsafe then
    "\n\n\
     Requires an `unsafe` block. Outside one, the compiler reports that this \
     intrinsic requires an unsafe block."
  else ""

let hover_json text intrinsic start stop =
  Driver_lsp_json.JObj
    [
      ( "contents",
        Driver_lsp_json.JObj
          [
            ("kind", Driver_lsp_json.JStr "markdown");
            ("value", Driver_lsp_json.JStr (hover_markdown intrinsic));
          ] );
      ("range", Driver_lsp_pos.range_json text start stop);
    ]
