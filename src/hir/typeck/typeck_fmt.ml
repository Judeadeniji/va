open Typeck_state

let decode_string_literal text =
  let n = String.length text in
  if n < 2 || text.[0] <> '"' || text.[n - 1] <> '"' then None
  else
    let buf = Buffer.create n in
    let rec go i =
      if i >= n - 1 then Some (Buffer.contents buf)
      else if text.[i] = '\\' && i + 1 < n - 1 then (
        (match text.[i + 1] with
        | 'n' -> Buffer.add_char buf '\n'
        | 't' -> Buffer.add_char buf '\t'
        | 'r' -> Buffer.add_char buf '\r'
        | '0' -> Buffer.add_char buf '\000'
        | c -> Buffer.add_char buf c);
        go (i + 2))
      else (
        Buffer.add_char buf text.[i];
        go (i + 1))
    in
    go 1

type placeholder = {
  index : int option;
  name : string option;
  spec : string;
  raw : string;
}

let parse_placeholders ctx span template =
  let n = String.length template in
  let rec go i acc =
    if i >= n then List.rev acc
    else if template.[i] = '{' && i + 1 < n && template.[i + 1] = '{' then
      go (i + 2) acc
    else if template.[i] = '}' && i + 1 < n && template.[i + 1] = '}' then
      go (i + 2) acc
    else if template.[i] = '{' then
      match String.index_from_opt template i '}' with
      | None ->
          error ctx "E0310" span "unterminated fmt placeholder `{`";
          List.rev acc
      | Some j ->
          let inner = String.sub template (i + 1) (j - i - 1) in
          let head, spec =
            match String.index_opt inner ':' with
            | Some k ->
                ( String.sub inner 0 k,
                  String.sub inner (k + 1) (String.length inner - k - 1) )
            | None -> (inner, "")
          in
          let index, name =
            if head = "" then (None, None)
            else
              match int_of_string_opt head with
              | Some idx -> (Some idx, None)
              | None -> (None, Some head)
          in
          go (j + 1) ({ index; name; spec; raw = inner } :: acc)
    else if template.[i] = '}' then (
      error ctx "E0310" span "unmatched `}` in fmt template; write `}}`";
      go (i + 1) acc)
    else go (i + 1) acc
  in
  go 0 []

let specifier_of spec =
  let n = String.length spec in
  if n = 0 then None
  else
    let c = spec.[n - 1] in
    if
      List.mem c
        [
          'd';
          'x';
          'X';
          'o';
          'b';
          'p';
          'c';
          's';
          'q';
          'e';
          'E';
          'f';
          'F';
          'g';
          '?';
        ]
    then Some c
    else None

let spec_valid spec =
  let allowed c =
    List.mem c
      [
        '<';
        '>';
        '^';
        '=';
        '+';
        '-';
        ' ';
        '#';
        '0';
        '1';
        '2';
        '3';
        '4';
        '5';
        '6';
        '7';
        '8';
        '9';
        '.';
        '*';
        'd';
        'x';
        'X';
        'o';
        'b';
        'p';
        'c';
        's';
        'q';
        'e';
        'E';
        'f';
        'F';
        'g';
        '?';
      ]
  in
  let rec go i = i >= String.length spec || (allowed spec.[i] && go (i + 1)) in
  go 0

let spec_accepts spec ty =
  match specifier_of spec with
  | None -> true
  | Some '?' -> true
  | Some ('d' | 'x' | 'X' | 'o' | 'b') -> Typeck_types.is_int ty
  | Some ('e' | 'E' | 'f' | 'F' | 'g') ->
      Typeck_types.is_float ty || Typeck_types.is_int ty
  | Some 's' -> ty = Hir.Ty_str
  | Some 'q' ->
      ty = Hir.Ty_str
      || ty = Hir.Ty_slice (Hir.Ty_int Hir.U8, false)
      || ty = Hir.Ty_slice (Hir.Ty_int Hir.U8, true)
  | Some 'c' -> ty = Hir.Ty_char || ty = Hir.Ty_int Hir.U8
  | Some 'p' -> (
      match ty with
      | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
      | Hir.Ty_slice _ ->
          true
      | _ -> false)
  | Some _ -> true

let validate ctx span ~template ~positional ~named =
  let placeholders = parse_placeholders ctx span template in
  let auto_index = ref 0 in
  let reported_auto_arity = ref false in
  let used_positional = ref [] in
  List.iter
    (fun ph ->
      if not (spec_valid ph.spec) then
        error ctx "E0310" span ("invalid fmt specifier `{" ^ ph.raw ^ "}`");
      let arg_ty =
        match (ph.index, ph.name) with
        | Some idx, None ->
            used_positional := idx :: !used_positional;
            if idx < 0 || idx >= List.length positional then (
              error ctx "E0310" span
                ("fmt placeholder index " ^ string_of_int idx
               ^ " out of bounds for "
                ^ string_of_int (List.length positional)
                ^ " argument(s)");
              None)
            else Some (List.nth positional idx)
        | None, Some name -> (
            match named name with
            | Some ty -> Some ty
            | None ->
                error ctx "E0310" span
                  ("fmt named placeholder `{" ^ name
                 ^ "}` does not match a local in scope");
                None)
        | None, None ->
            let idx = !auto_index in
            incr auto_index;
            used_positional := idx :: !used_positional;
            if idx >= List.length positional then (
              if not !reported_auto_arity then (
                reported_auto_arity := true;
                error ctx "E0310" span
                  ("fmt template needs at least "
                  ^ string_of_int
                      (List.length
                         (List.filter
                            (fun p -> p.index = None && p.name = None)
                            placeholders))
                  ^ " positional argument(s), got "
                  ^ string_of_int (List.length positional)));
              None)
            else Some (List.nth positional idx)
        | Some _, Some _ -> None
      in
      match arg_ty with
      | Some ty when not (spec_accepts ph.spec ty) ->
          error ctx "E0310" span
            ("fmt specifier `{" ^ ph.raw ^ "}` is not compatible with type "
           ^ Hir_pp.ty_to_string ty)
      | Some _ | None -> ())
    placeholders;
  let extra =
    List.length positional
    - List.length (List.sort_uniq compare !used_positional)
  in
  if extra > 0 && placeholders <> [] then
    error ctx "E0310" span
      ("fmt call passes " ^ string_of_int extra
     ^ " unused positional argument(s)")
