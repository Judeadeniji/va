let forbidden = [ "poison"; "undef"; "nsw"; "nuw"; "fast-math"; "unreachable" ]

let contains ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let rec go i =
    if i + nlen > hlen then false
    else if String.sub haystack i nlen = needle then true
    else go (i + 1)
  in
  go 0

let check ll =
  match List.find_opt (fun tok -> contains ~needle:tok ll) forbidden with
  | Some tok -> Error (Printf.sprintf "forbidden LLVM construct: %s" tok)
  | None -> Ok ()
