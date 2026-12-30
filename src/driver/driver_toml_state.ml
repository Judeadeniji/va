(* Ported from tomli (https://github.com/hukkin/tomli), MIT License,
   Copyright (c) 2021 Taneli Hukkinen. See THIRD_PARTY_LICENSES.md.
   Maps tomli's TOMLDecodeError, Flags, NestedDict, and Output. *)

type date = { year : int; month : int; day : int }
type time = { hour : int; minute : int; second : int; microsecond : int }

type datetime =
  | Offset_datetime of date * time * int
  | Local_datetime of date * time
  | Local_date of date
  | Local_time of time

type value =
  | String of string
  | Integer of int64
  | Float of float
  | Bool of bool
  | Datetime of datetime
  | Array of value list
  | Table of table

and table = { mutable entries : (string * value) list }

type decode_error = {
  msg : string;
  doc : string;
  pos : int;
  lineno : int;
  colno : int;
}

exception Decode_error of decode_error

let raise_error msg doc pos =
  let lineno = ref 1 and last_newline = ref (-1) in
  for i = 0 to min pos (String.length doc) - 1 do
    if doc.[i] = '\n' then (
      incr lineno;
      last_newline := i)
  done;
  let colno = if !lineno = 1 then pos + 1 else pos - !last_newline in
  raise (Decode_error { msg; doc; pos; lineno = !lineno; colno })

let format_error e =
  if e.pos >= String.length e.doc then e.msg ^ " (at end of document)"
  else Printf.sprintf "%s (at line %d, column %d)" e.msg e.lineno e.colno

let type_name = function
  | String _ -> "string"
  | Integer _ -> "integer"
  | Float _ -> "float"
  | Bool _ -> "boolean"
  | Datetime _ -> "datetime"
  | Array _ -> "array"
  | Table _ -> "table"

let find table key = List.assoc_opt key table.entries

type key = string list

let key_repr key =
  let parts = List.map (fun part -> "'" ^ part ^ "'") key in
  match parts with
  | [ single ] -> "(" ^ single ^ ",)"
  | _ -> "(" ^ String.concat ", " parts ^ ")"

(* tomli stores flags in a nested dict of
   {"flags": set, "recursive_flags": set, "nested": {...}} nodes. *)
type flag_node = {
  mutable flags : int list;
  mutable recursive_flags : int list;
  mutable nested : (string * flag_node) list;
}

type flags = {
  mutable root : (string * flag_node) list;
  mutable pending : (key * int) list;
}

let frozen = 0
let explicit_nest = 1
let make_flags () = { root = []; pending = [] }
let make_node () = { flags = []; recursive_flags = []; nested = [] }

let flags_add_pending flags key flag =
  if not (List.mem (key, flag) flags.pending) then
    flags.pending <- (key, flag) :: flags.pending

let rec split_last = function
  | [] -> invalid_arg "split_last"
  | [ x ] -> ([], x)
  | x :: rest ->
      let parent, stem = split_last rest in
      (x :: parent, stem)

let flags_set flags key flag ~recursive =
  let rec go nodes = function
    | [] -> nodes
    | [ stem ] ->
        let node =
          match List.assoc_opt stem nodes with
          | Some node -> node
          | None -> make_node ()
        in
        if recursive then (
          if not (List.mem flag node.recursive_flags) then
            node.recursive_flags <- flag :: node.recursive_flags)
        else if not (List.mem flag node.flags) then
          node.flags <- flag :: node.flags;
        if List.mem_assoc stem nodes then nodes else nodes @ [ (stem, node) ]
    | k :: rest ->
        let node =
          match List.assoc_opt k nodes with
          | Some node -> node
          | None -> make_node ()
        in
        node.nested <- go node.nested rest;
        if List.mem_assoc k nodes then nodes else nodes @ [ (k, node) ]
  in
  flags.root <- go flags.root key

let flags_finalize_pending flags =
  List.iter
    (fun (key, flag) -> flags_set flags key flag ~recursive:false)
    flags.pending;
  flags.pending <- []

let flags_unset_all flags key =
  let parent, stem = split_last key in
  let rec go nodes = function
    | [] -> List.filter (fun (name, _) -> name <> stem) nodes
    | k :: rest ->
        if not (List.mem_assoc k nodes) then nodes
        else
          List.map
            (fun (name, n) ->
              if name = k then (name, { n with nested = go n.nested rest })
              else (name, n))
            nodes
  in
  flags.root <- go flags.root parent

let flags_is flags key flag =
  match key with
  | [] -> false (* document root has no flags *)
  | _ ->
      let parent, stem = split_last key in
      let rec go nodes = function
        | [] -> (
            match List.assoc_opt stem nodes with
            | Some node ->
                List.mem flag node.flags || List.mem flag node.recursive_flags
            | None -> false)
        | k :: rest -> (
            match List.assoc_opt k nodes with
            | None -> false
            | Some node ->
                if List.mem flag node.recursive_flags then true
                else go node.nested rest)
      in
      go flags.root parent

type nested_dict = { dict : table }

let make_nested_dict () = { dict = { entries = [] } }

let get_or_create_nest nested key ~access_lists =
  let rec go (cont : table) = function
    | [] -> Ok cont
    | k :: rest -> (
        let child =
          match List.assoc_opt k cont.entries with
          | Some value -> value
          | None ->
              let value = Table { entries = [] } in
              cont.entries <- cont.entries @ [ (k, value) ];
              value
        in
        match child with
        | Table table -> go table rest
        | Array values when access_lists -> (
            match List.rev values with
            | Table table :: _ -> go table rest
            | _ -> Error "There is no nest behind this key")
        | _ -> Error "There is no nest behind this key")
  in
  go nested.dict key

let append_nest_to_list nested key =
  let parent, stem = split_last key in
  match get_or_create_nest nested parent ~access_lists:true with
  | Error _ as e -> e
  | Ok cont -> (
      match List.assoc_opt stem cont.entries with
      | Some (Array values) ->
          cont.entries <-
            List.map
              (fun (name, value) ->
                if name = stem then
                  (name, Array (values @ [ Table { entries = [] } ]))
                else (name, value))
              cont.entries;
          Ok ()
      | Some _ -> Error "An object other than list found behind this key"
      | None ->
          cont.entries <-
            cont.entries @ [ (stem, Array [ Table { entries = [] } ]) ];
          Ok ())

type output = { data : nested_dict; flags : flags }

let make_output () = { data = make_nested_dict (); flags = make_flags () }
