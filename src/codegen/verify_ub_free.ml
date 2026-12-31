(* The fast-math flag tokens are listed individually: [contract] alone
   would permit FMA fusion of a separate multiply and add, and the
   others each license a transform VA's floating-point contract
   forbids (reassociation, NaN/infinity assumptions, signed-zero
   elimination, reciprocal and approximate-function substitution). *)
let forbidden =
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
    "unreachable";
  ]

(* Token-boundary match so identifiers containing the substring (a slot
   or function named [answer]) do not trip the [nsw] scan. A following
   colon means a basic-block label definition (the runtime formatter
   has a [ninf:] label), and a preceding [%] or [@] means a value or
   symbol reference, not an instruction flag. *)
let contains ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let ident c =
    match c with
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '.' | '$' -> true
    | _ -> false
  in
  let rec go i =
    if i + nlen > hlen then false
    else if
      String.sub haystack i nlen = needle
      && (i = 0
         || (not (ident haystack.[i - 1]))
            && haystack.[i - 1] <> '%'
            && haystack.[i - 1] <> '@')
      && (i + nlen >= hlen
         || ((not (ident haystack.[i + nlen])) && haystack.[i + nlen] <> ':'))
    then true
    else go (i + 1)
  in
  go 0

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
  match List.find_opt (fun tok -> contains ~needle:tok stripped) forbidden with
  | Some tok -> Error (Printf.sprintf "forbidden LLVM construct: %s" tok)
  | None -> Ok ()
