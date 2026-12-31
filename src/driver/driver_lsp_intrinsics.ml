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
   that file. Every signature is complete: typed parameters and an
   explicit return type, with the constraint the type checker
   enforces spelled in the parameter type. Where the target type
   comes from context (the casts), the signature names it T and the
   doc says where T comes from. Parameter labels for signature help
   and inlay hints are derived from the signature, so the three
   surfaces cannot drift apart.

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

(* Parameter labels are the signature's parameter list, split at
   top-level commas: [@offset_of(T: type, field: name): usize]
   gives [["T: type"; "field: name"]]. *)
let params_of_signature signature =
  match (String.index_opt signature '(', String.rindex_opt signature ')') with
  | Some open_paren, Some close_paren when close_paren > open_paren ->
      let inside =
        String.sub signature (open_paren + 1) (close_paren - open_paren - 1)
      in
      let parts = ref [] in
      let depth = ref 0 in
      let start = ref 0 in
      for i = 0 to String.length inside - 1 do
        match inside.[i] with
        | '(' | '[' | '{' -> incr depth
        | ')' | ']' | '}' -> decr depth
        | ',' when !depth = 0 ->
            parts := String.sub inside !start (i - !start) :: !parts;
            start := i + 1
        | _ -> ()
      done;
      List.rev
        (String.sub inside !start (String.length inside - !start) :: !parts)
      |> List.map String.trim
      |> List.filter (fun part -> part <> "")
  | _ -> []

let make ~name ~signature ~doc ?(unsafe = false) ~snippet () =
  {
    name;
    signature;
    params = params_of_signature signature;
    doc;
    unsafe;
    snippet;
  }

let all =
  [
    make ~name:"import" ~signature:"@import(path: str): module"
      ~doc:
        "Load a module or standard library package and return its namespace. \
         The path is a string literal. Bind it with const at file scope, then \
         reach its members through the binding, as in helper.add(1, 2)."
      ~snippet:"import(\"$1\")" ();
    make ~name:"size_of" ~signature:"@size_of(T: type): usize"
      ~doc:"Size of type T in bytes, including padding. Known at compile time."
      ~snippet:"size_of($1)" ();
    make ~name:"align_of" ~signature:"@align_of(T: type): usize"
      ~doc:"Alignment of type T in bytes. Known at compile time."
      ~snippet:"align_of($1)" ();
    make ~name:"offset_of" ~signature:"@offset_of(T: type, field: name): usize"
      ~doc:
        "Byte offset of a field within struct type T. The field name is bare, \
         not a string."
      ~snippet:"offset_of($1, $2)" ();
    make ~name:"type_info"
      ~signature:"@type_info(T: type): { size: usize, align: usize }"
      ~doc:
        "Compile-time type information for T, as a value with size and align \
         fields."
      ~snippet:"type_info($1)" ();
    make ~name:"is_zero_valid" ~signature:"@is_zero_valid(T: type): bool"
      ~doc:
        "Whether all-zero bytes are a valid value of T, known at compile time. \
         True for integers, floats, bool, char, str, slices, optionals, and \
         structs, arrays, and enums built from those with a zero variant. \
         False for non-optional pointers, function values, and vtables. The \
         safe mem zeroing helpers require it."
      ~snippet:"is_zero_valid($1)" ();
    make ~name:"is_any_bits_valid"
      ~signature:"@is_any_bits_valid(T: type): bool"
      ~doc:
        "Whether every bit pattern is a valid value of T, known at compile \
         time. True for integers, floats, and aggregates built only from \
         those. False for bool, char, enums, pointers, slices, and tagged \
         types. Safe mem byte reinterpretation requires it."
      ~snippet:"is_any_bits_valid($1)" ();
    make ~name:"type_eq"
      ~signature:
        "@type_eq(A: type, B: type): bool, @type_eq(value, T: type): bool"
      ~doc:
        "Whether A and B are the same type, known at compile time. Aliases \
         expand to their target and re-exports name the original declaration, \
         while distinct structs with identical fields are different types. The \
         same test is written A == B; @type_eq takes full type syntax on both \
         sides, as in @type_eq([]u8, T). With a value first, @type_eq(value, \
         T) reflects: whether the type of value is T. The value is not \
         evaluated."
      ~snippet:"type_eq($1, $2)" ();
    make ~name:"is_error" ~signature:"@is_error(x: T | E): bool"
      ~doc:
        "Test whether an error union value (T | E) holds an error. Inside the \
         branch where it is false, x narrows to the success type T."
      ~snippet:"is_error($1)" ();
    make ~name:"name_of" ~signature:"@name_of(decl: declaration): str"
      ~doc:
        "Compile-time name of a declaration as a str: the last identifier as \
         written, for types, functions, consts, fields, variants, bindings, \
         and module members. The operand is not evaluated."
      ~snippet:"name_of($1)" ();
    make ~name:"variant_of" ~signature:"@variant_of(value: enum): str"
      ~doc:
        "Variant name of an enum or error-enum value as a str, for example \
         @variant_of(color) is \"Green\" when color is Color.Green. Formatting \
         an enum with {} prints its backing integer instead."
      ~snippet:"variant_of($1)" ();
    make ~name:"int_cast" ~signature:"@int_cast(x: numeric): T"
      ~doc:
        "Checked numeric conversion to the target type T. T is not written at \
         the call site; it comes from the expected type, the annotation or \
         return type, and is required. Panics if the value does not fit."
      ~snippet:"int_cast($1)" ();
    make ~name:"truncate" ~signature:"@truncate(x: integer): T"
      ~doc:
        "Convert an integer to the target integer type T by keeping the low \
         bits and discarding the rest. T comes from the expected type, the \
         annotation or return type, and is required. Never panics."
      ~snippet:"truncate($1)" ();
    make ~name:"bit_cast" ~signature:"@bit_cast(x: U): T"
      ~doc:
        "Reinterpret the bits of x, of type U, as the target type T. T comes \
         from the expected type, the annotation or return type, and is \
         required. U and T must have the same size."
      ~snippet:"bit_cast($1)" ();
    make ~name:"splat" ~signature:"@splat(vec(T, N), x: T): vec(T, N)"
      ~doc:
        "Vector with every lane equal to x. There is no implicit scalar \
         broadcast; this is how a scalar becomes a vector."
      ~snippet:"splat($1, $2)" ();
    make ~name:"vec_load"
      ~signature:
        "@vec_load(vec(T, N), xs: []const T, offset: integer): vec(T, N)"
      ~doc:
        "Load N lanes from a slice starting at offset. Bounds-checked in every \
         mode: offset + N must not exceed the slice length, or the program \
         panics. No alignment is required; an unaligned offset is defined."
      ~snippet:"vec_load($1, $2, $3)" ();
    make ~name:"vec_store"
      ~signature:"@vec_store(xs: []T, offset: integer, v: vec(T, N)): void"
      ~doc:
        "Store the lanes of v into a slice starting at offset. Bounds-checked \
         in every mode, and the slice must not be read-only. No alignment is \
         required; an unaligned offset is defined."
      ~snippet:"vec_store($1, $2, $3)" ();
    make ~name:"shuffle"
      ~signature:"@shuffle(a: vec(T, N), b: vec(T, N), mask: [M]i32): vec(T, M)"
      ~doc:
        "Build a vector by picking lanes from a (indices 0 to N-1) and b \
         (indices N to 2N-1). The mask is a compile-time list whose length M \
         is a power of two from 2 to 64; a -1 lane is a zero lane."
      ~snippet:"shuffle($1, $2, [$3])" ();
    make ~name:"select"
      ~signature:
        "@select(mask: vec(bool, N), a: vec(T, N), b: vec(T, N)): vec(T, N)"
      ~doc:
        "Pick each lane from a where the mask lane is true, and from b where \
         it is false."
      ~snippet:"select($1, $2, $3)" ();
    make ~name:"reduce_add" ~signature:"@reduce_add(v: vec(T, N)): T"
      ~doc:
        "Sum the lanes in a fixed pairwise tree: adjacent pairs combine level \
         by level. Integer nodes are checked in every build mode; a node can \
         overflow and panic even when the total would fit."
      ~snippet:"reduce_add($1)" ();
    make ~name:"reduce_mul" ~signature:"@reduce_mul(v: vec(T, N)): T"
      ~doc:
        "Multiply the lanes in a fixed pairwise tree: adjacent pairs combine \
         level by level. Integer nodes are checked in every build mode."
      ~snippet:"reduce_mul($1)" ();
    make ~name:"reduce_min" ~signature:"@reduce_min(v: vec(T, N)): T"
      ~doc:
        "Smallest lane, combined in a fixed pairwise tree. For float lanes a \
         NaN lane makes the result NaN, and min of -0 and +0 is -0."
      ~snippet:"reduce_min($1)" ();
    make ~name:"reduce_max" ~signature:"@reduce_max(v: vec(T, N)): T"
      ~doc:
        "Largest lane, combined in a fixed pairwise tree. For float lanes a \
         NaN lane makes the result NaN, and max of -0 and +0 is +0."
      ~snippet:"reduce_max($1)" ();
    make ~name:"reduce_and" ~signature:"@reduce_and(v: vec(T, N)): T"
      ~doc:
        "Bitwise AND of integer or bool lanes, combined in a fixed pairwise \
         tree."
      ~snippet:"reduce_and($1)" ();
    make ~name:"reduce_or" ~signature:"@reduce_or(v: vec(T, N)): T"
      ~doc:
        "Bitwise OR of integer or bool lanes, combined in a fixed pairwise \
         tree."
      ~snippet:"reduce_or($1)" ();
    make ~name:"reduce_xor" ~signature:"@reduce_xor(v: vec(T, N)): T"
      ~doc:
        "Bitwise XOR of integer or bool lanes, combined in a fixed pairwise \
         tree."
      ~snippet:"reduce_xor($1)" ();
    make ~name:"ptr_cast"
      ~signature:"@ptr_cast(p: *U or integer): *T or integer"
      ~doc:
        "Reinterpret a pointer as pointing to a different type, or convert \
         between a pointer and an integer address. The target type T comes \
         from the expected type, the annotation or return type, and is \
         required."
      ~unsafe:true ~snippet:"ptr_cast($1)" ();
    make ~name:"align_cast" ~signature:"@align_cast(p: *U): *T"
      ~doc:
        "Assert that a pointer has the alignment of the target type T, taken \
         from the expected type when there is one. You are vouching for it; \
         nothing is checked."
      ~unsafe:true ~snippet:"align_cast($1)" ();
    make ~name:"const_cast" ~signature:"@const_cast(x: []const T): []T"
      ~doc:
        "Remove constness from the type of x: []const T becomes []T, including \
         read-only slices nested in optionals, arrays, tuples, and records. A \
         value with no read-only slice in its type is returned unchanged and \
         the cast is safe, because copying it cannot mutate the original. \
         Stripping a read-only slice requires an unsafe block: you are \
         asserting the underlying storage really is writable."
      ~snippet:"const_cast($1)" ();
    make ~name:"sqrt" ~signature:"@sqrt(x: T): T"
      ~doc:
        "Correctly rounded square root of an f32 or f64. Available \
         where          the target guarantees the instruction (x86_64, \
         aarch64, wasm32,          arm); a compile error elsewhere, never a \
         libm call."
      ~snippet:"sqrt($1)" ();
    make ~name:"fabs" ~signature:"@fabs(x: T): T"
      ~doc:
        "Clear the sign bit of an f32 or f64, changing nothing else. \
         A          NaN keeps its payload exactly. Available on every target."
      ~snippet:"fabs($1)" ();
    make ~name:"ceil" ~signature:"@ceil(x: T): T"
      ~doc:
        "Round an f32 or f64 toward positive infinity to an integral          \
         value. Needs builtin.cpu_has_fp_round on the declared target."
      ~snippet:"ceil($1)" ();
    make ~name:"floor" ~signature:"@floor(x: T): T"
      ~doc:
        "Round an f32 or f64 toward negative infinity to an integral          \
         value. Needs builtin.cpu_has_fp_round on the declared target."
      ~snippet:"floor($1)" ();
    make ~name:"trunc" ~signature:"@trunc(x: T): T"
      ~doc:
        "Round an f32 or f64 toward zero to an integral value. Needs          \
         builtin.cpu_has_fp_round on the declared target."
      ~snippet:"trunc($1)" ();
    make ~name:"rint" ~signature:"@rint(x: T): T"
      ~doc:
        "Round an f32 or f64 to the nearest integral value, ties to          \
         even. Always ties to even; VA has no dynamic rounding mode.          \
         Needs builtin.cpu_has_fp_round on the declared target."
      ~snippet:"rint($1)" ();
    make ~name:"fma" ~signature:"@fma(a: T, b: T, c: T): T"
      ~doc:
        "Fused multiply-add: the exact a * b + c rounded once. The \
         only          fusion in VA; a written-out a * b + c is never \
         contracted.          Needs builtin.cpu_has_fma on the declared \
         target."
      ~snippet:"fma($1, $2, $3)" ();
    make ~name:"byte_swap" ~signature:"@byte_swap(x: T): T"
      ~doc:
        "Reverse the byte order of an integer T of at least 16 bits. The \
         result has the same type T as the argument."
      ~snippet:"byte_swap($1)" ();
    make ~name:"clz" ~signature:"@clz(x: T): T"
      ~doc:
        "Count the leading zero bits of an integer T, at the width of T. The \
         result has type T."
      ~snippet:"clz($1)" ();
    make ~name:"ctz" ~signature:"@ctz(x: T): T"
      ~doc:
        "Count the trailing zero bits of an integer T, at the width of T. The \
         result has type T."
      ~snippet:"ctz($1)" ();
    make ~name:"pop_count" ~signature:"@pop_count(x: T): T"
      ~doc:"Count the set bits of an integer T. The result has type T."
      ~snippet:"pop_count($1)" ();
    make ~name:"rotate_left" ~signature:"@rotate_left(x: T, n: integer): T"
      ~doc:
        "Rotate the bits of an integer T left by n places. The result has type \
         T."
      ~snippet:"rotate_left($1, $2)" ();
    make ~name:"rotate_right" ~signature:"@rotate_right(x: T, n: integer): T"
      ~doc:
        "Rotate the bits of an integer T right by n places. The result has \
         type T."
      ~snippet:"rotate_right($1, $2)" ();
    make ~name:"unaligned_load" ~signature:"@unaligned_load(p: *T): T"
      ~doc:"Load a value from a possibly unaligned address." ~unsafe:true
      ~snippet:"unaligned_load($1)" ();
    make ~name:"unaligned_store"
      ~signature:"@unaligned_store(p: *T, value: T): void"
      ~doc:"Store a value at a possibly unaligned address." ~unsafe:true
      ~snippet:"unaligned_store($1, $2)" ();
    make ~name:"volatile_load" ~signature:"@volatile_load(p: *T): T"
      ~doc:
        "Load through a pointer in a way the compiler must not cache, merge, \
         or elide. For device registers. No unsafe block is required for \
         scalar types, but a vector load does require one; in safe code use \
         @vec_load from a slice."
      ~snippet:"volatile_load($1)" ();
    make ~name:"volatile_store"
      ~signature:"@volatile_store(p: *T, value: T): void"
      ~doc:
        "Store through a pointer in a way the compiler must not cache, merge, \
         or elide. For device registers. No unsafe block is required for \
         scalar types, but a vector store does require one; in safe code use \
         @vec_store to a slice."
      ~snippet:"volatile_store($1, $2)" ();
    make ~name:"unchecked_index"
      ~signature:"@unchecked_index(xs: []T, i: integer): T"
      ~doc:
        "Index a slice []T or a string with no bounds check, giving the \
         element T (u8 for a string). An out-of-range index is on you."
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

(* Parameter-name inlay hints at intrinsic call sites, from the
   catalogue: [@offset_of(T: Point, field: x)] and
   [@rotate_left(x: value, n: 3)] with the names rendered by the
   editor. Same noise rule as function calls: an argument that
   already spells the parameter name gets no hint. [@import] gets
   none: the string literal path is the whole story, and a [path:]
   label before it would only repeat the binding form. The inferred
   result type needs no call-site hint either; it already shows on
   the declaration the result is bound to. *)
let argument_hints target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  Driver_lsp_action_edit.all_exprs file
  |> List.concat_map (fun (e : Va_syntax.Ast.expr) ->
      match e.edesc with
      | Va_syntax.Ast.Expr_intrinsic (id, args) when id.name <> "import" -> (
          match find id.name with
          | None -> []
          | Some intrinsic ->
              let names =
                List.map
                  (fun param ->
                    match String.index_opt param ':' with
                    | Some colon -> String.sub param 0 colon
                    | None -> param)
                  intrinsic.params
              in
              List.combine
                (List.filteri (fun i _ -> i < List.length args) names)
                (List.filteri (fun i _ -> i < List.length names) args)
              |> List.filter_map (fun (name, arg) ->
                  match arg with
                  | { Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_name [ id ]; _ }
                    when id.name = name ->
                      None
                  | _ ->
                      Some
                        ( arg.espan.Va_base.Span.start_off,
                          arg.espan.Va_base.Span.end_off,
                          name ^ ":" )))
      | _ -> [])
