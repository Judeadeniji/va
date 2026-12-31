(* Two scans, because initial and optimized IR have different authors.

   [check] scans the IR VA itself emits. VA must never assert a
   precondition it has not established, so every token below is
   forbidden: [poison], [undef], [unreachable], the integer
   no-overflow flags, and every fast-math flag. The fast-math flags
   are listed individually: [contract] alone would permit FMA fusion
   of a separate multiply and add, and the others each license a
   transform VA's floating-point contract forbids (reassociation,
   NaN/infinity assumptions, signed-zero elimination, reciprocal and
   approximate-function substitution). The [allow-*] spellings are
   the same permissions in the form other front ends write them;
   VA emits neither form.

   [check_optimized] scans the IR after LLVM's [opt] pipeline.
   [opt] legitimately introduces some of these tokens as proven
   refinements: [nsw]/[nuw] where it proved no overflow, [nnan]/
   [ninf] where it proved no NaN or infinity reaches the operation,
   [poison] in vector-splat and aggregate-building idioms and for
   arguments it proved dead, and [unreachable] after calls it proved
   never return and in switch defaults it proved dead. A strict scan
   of optimized IR would reject every real program (measured
   2026-12-31: all 49 compilable bench programs contain optimizer-
   introduced [nsw], [nuw], [poison], and [unreachable] after
   [default<O3>]). What [opt] must never introduce is a token that
   changes observable semantics rather than refining it: [contract],
   [reassoc], [arcp], [afn], [nsz], [fast], and the [allow-*]
   spellings. Those stay forbidden in optimized IR, as do [poison]
   and [undef] outside the refinement idioms above (a [store] or
   [ret] of poison is not an idiom) and [unreachable] anywhere other
   than after a call or in a block LLVM itself named unreachable. *)

let forbidden_initial =
  [
    "poison";
    "undef";
    "nsw";
    "nuw";
    "fast-math";
    "fast";
    "contract";
    "reassoc";
    "nnan";
    "ninf";
    "nsz";
    "arcp";
    "afn";
    "allow-contract";
    "allow-reassoc";
    "allow-reciprocal";
    "approx-func";
    "unsafe-fp-math";
    "unreachable";
  ]

let forbidden_optimized =
  [
    "fast-math";
    "fast";
    "contract";
    "reassoc";
    "nsz";
    "arcp";
    "afn";
    "allow-contract";
    "allow-reassoc";
    "allow-reciprocal";
    "approx-func";
    "unsafe-fp-math";
  ]

(* Token-boundary match so identifiers containing the substring (a slot
   or function named [answer]) do not trip the [nsw] scan. A following
   colon means a basic-block label definition (the runtime formatter
   has a [ninf:] label), and a preceding [%] or [@] means a value or
   symbol reference, not an instruction flag. Searches from each
   occurrence of the needle's first character instead of allocating a
   substring at every position: optimized IR for a math program is
   over half a megabyte and this scan runs on every build. *)
let contains ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let ident c =
    match c with
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '.' | '$' -> true
    | _ -> false
  in
  let matches_at i =
    let rec go j = j >= nlen || (haystack.[i + j] = needle.[j] && go (j + 1)) in
    i + nlen <= hlen && go 0
  in
  let rec search from =
    match String.index_from_opt haystack from needle.[0] with
    | None -> false
    | Some i ->
        if
          matches_at i
          && (i = 0
             || (not (ident haystack.[i - 1]))
                && haystack.[i - 1] <> '%'
                && haystack.[i - 1] <> '@')
          && (i + nlen >= hlen
             || ((not (ident haystack.[i + nlen])) && haystack.[i + nlen] <> ':')
             )
        then true
        else search (i + 1)
  in
  nlen > 0 && search 0

(* Blank out string literal contents (c"..." constants, asm templates,
   attribute values) and comments so user text such as a function named
   [answer] does not trip the [nsw] scan. *)
let strip_strings ll =
  let buf = Buffer.create (String.length ll) in
  let i = ref 0 in
  let n = String.length ll in
  while !i < n do
    match ll.[!i] with
    | '"' ->
        Buffer.add_char buf '"';
        incr i;
        while !i < n && ll.[!i] <> '"' do
          if ll.[!i] = '\\' && !i + 1 < n then i := !i + 2 else incr i
        done;
        if !i < n then (
          Buffer.add_char buf '"';
          incr i)
    | ';' ->
        while !i < n && ll.[!i] <> '\n' do
          incr i
        done
    | c ->
        Buffer.add_char buf c;
        incr i
  done;
  Buffer.contents buf

let check ll =
  let stripped = strip_strings ll in
  match
    List.find_opt (fun tok -> contains ~needle:tok stripped) forbidden_initial
  with
  | Some tok -> Error (Printf.sprintf "forbidden LLVM construct: %s" tok)
  | None -> Ok ()

let trim s =
  let n = String.length s in
  let rec first i =
    if i < n && (s.[i] = ' ' || s.[i] = '\t') then first (i + 1) else i
  in
  let rec last i =
    if i > 0 && (s.[i - 1] = ' ' || s.[i - 1] = '\t' || s.[i - 1] = '\r') then
      last (i - 1)
    else i
  in
  let a = first 0 and b = last n in
  if b <= a then "" else String.sub s a (b - a)

(* Contexts where [opt] writes [poison]/[undef] as a refinement:
   building a vector or aggregate whose lanes are all overwritten,
   a phi incoming value from an edge that cannot be taken, an
   argument to a call that cannot observe it, a debug record for
   a value that no longer exists, or a [freeze] that turns it into
   an ordinary unspecified value. Anywhere else (stored, returned,
   selected, branched on) it is not an idiom and fails the scan. *)
let poison_idiom line =
  List.exists
    (fun needle -> contains ~needle line)
    [ "insertelement"; "insertvalue"; "shufflevector"; "freeze"; "phi" ]
  || String.starts_with ~prefix:"#dbg_" (trim line)
  || contains ~needle:"call" line

let check_optimized ll =
  let stripped = strip_strings ll in
  match
    List.find_opt (fun tok -> contains ~needle:tok stripped) forbidden_optimized
  with
  | Some tok ->
      Error
        (Printf.sprintf
           "forbidden LLVM construct in optimized IR: %s (the optimizer must \
            never introduce a floating-point permission VA did not grant; this \
            is a compiler bug, please report it)"
           tok)
  | None ->
      let lines = String.split_on_char '\n' stripped in
      let rec go prev = function
        | [] -> Ok ()
        | line :: rest ->
            let trimmed = trim line in
            if trimmed = "" then go prev rest
            else if
              (contains ~needle:"poison" line || contains ~needle:"undef" line)
              && not (poison_idiom line)
            then
              Error
                (Printf.sprintf
                   "forbidden LLVM construct in optimized IR: %s outside a \
                    refinement idiom: %s (this is a compiler bug, please \
                    report it)"
                   (if contains ~needle:"poison" line then "poison" else "undef")
                   trimmed)
            else if
              contains ~needle:"unreachable" line
              && not
                   (contains ~needle:"call" prev
                   || String.ends_with ~suffix:":" (trim prev)
                      && String.length prev >= 11
                      &&
                      let rec has_sub i =
                        i + 11 <= String.length prev
                        && (String.sub prev i 11 = "unreachable"
                           || has_sub (i + 1))
                      in
                      has_sub 0)
            then
              Error
                (Printf.sprintf
                   "forbidden LLVM construct in optimized IR: unreachable not \
                    after a call: %s (this is a compiler bug, please report \
                    it)"
                   trimmed)
            else go line rest
      in
      go "" lines
