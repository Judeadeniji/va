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

and table = {
  mutable entries : (string * value) list;
  mutable count : int;
  mutable index : (string, value) Hashtbl.t option;
}
(* During parsing [entries] is newest-first (cons, not append) and
   [index] mirrors it for O(1) lookup/duplicate checks; [finalize]
   reverses [entries] into insertion order before [loads] returns.
   Array-of-tables values are likewise newest-first in [index] until
   [finalize] reverses the arrays registered in [nested_dict]. *)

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
  mutable nested : (string, flag_node) Hashtbl.t option;
}

type flags = {
  mutable root : (string, flag_node) Hashtbl.t option;
  mutable pending : (key * int) list;
  mutable pending_set : (key * int, unit) Hashtbl.t option;
}

let frozen = 0
let explicit_nest = 1
let make_flags () = { root = None; pending = []; pending_set = None }

let flags_root flags =
  match flags.root with
  | Some root -> root
  | None ->
      let root = Hashtbl.create 16 in
      flags.root <- Some root;
      root

let make_node () = { flags = []; recursive_flags = []; nested = None }

let node_nested node =
  match node.nested with
  | Some nested -> nested
  | None ->
      let nested = Hashtbl.create 4 in
      node.nested <- Some nested;
      nested

let flags_add_pending flags key flag =
  let set =
    match flags.pending_set with
    | Some set -> set
    | None ->
        let set = Hashtbl.create 16 in
        flags.pending_set <- Some set;
        set
  in
  if not (Hashtbl.mem set (key, flag)) then (
    Hashtbl.add set (key, flag) ();
    flags.pending <- (key, flag) :: flags.pending)

let rec split_last = function
  | [] -> invalid_arg "split_last"
  | [ x ] -> ([], x)
  | x :: rest ->
      let parent, stem = split_last rest in
      (x :: parent, stem)

let flags_set flags key flag ~recursive =
  let rec go nodes = function
    | [] -> ()
    | [ stem ] ->
        let node =
          match Hashtbl.find_opt nodes stem with
          | Some node -> node
          | None ->
              let node = make_node () in
              Hashtbl.add nodes stem node;
              node
        in
        if recursive then (
          if not (List.mem flag node.recursive_flags) then
            node.recursive_flags <- flag :: node.recursive_flags)
        else if not (List.mem flag node.flags) then
          node.flags <- flag :: node.flags
    | k :: rest ->
        let node =
          match Hashtbl.find_opt nodes k with
          | Some node -> node
          | None ->
              let node = make_node () in
              Hashtbl.add nodes k node;
              node
        in
        go (node_nested node) rest
  in
  go (flags_root flags) key

let flags_finalize_pending flags =
  List.iter
    (fun (key, flag) -> flags_set flags key flag ~recursive:false)
    flags.pending;
  flags.pending <- [];
  match flags.pending_set with Some set -> Hashtbl.clear set | None -> ()

let flags_unset_all flags key =
  let parent, stem = split_last key in
  let rec go nodes = function
    | [] -> Hashtbl.remove nodes stem
    | k :: rest -> (
        match Hashtbl.find_opt nodes k with
        | Some node -> (
            match node.nested with Some nested -> go nested rest | None -> ())
        | None -> ())
  in
  match flags.root with Some root -> go root parent | None -> ()

let flags_is flags key flag =
  match key with
  | [] -> false (* document root has no flags *)
  | _ -> (
      let parent, stem = split_last key in
      let rec go nodes = function
        | [] -> (
            match Hashtbl.find_opt nodes stem with
            | Some node ->
                List.mem flag node.flags || List.mem flag node.recursive_flags
            | None -> false)
        | k :: rest -> (
            match Hashtbl.find_opt nodes k with
            | None -> false
            | Some node -> (
                if List.mem flag node.recursive_flags then true
                else
                  match node.nested with
                  | Some nested -> go nested rest
                  | None -> false))
      in
      match flags.root with Some root -> go root parent | None -> false)

type nested_dict = { dict : table; mutable list_arrays : (table * string) list }

let make_table () = { entries = []; count = 0; index = None }
let make_nested_dict () = { dict = make_table (); list_arrays = [] }

(* Cons onto [entries] (newest-first during parsing) and mirror in
   [index]. Callers check duplicates via [table_mem] first. *)
(* Small tables (most inline tables) skip the hash index entirely;
   it is built once a table grows past [index_threshold]. *)
let index_threshold = 16

let table_add table key value =
  table.entries <- (key, value) :: table.entries;
  table.count <- table.count + 1;
  match table.index with
  | Some index -> Hashtbl.replace index key value
  | None ->
      if table.count > index_threshold then (
        let index = Hashtbl.create (table.count * 2) in
        List.iter (fun (k, v) -> Hashtbl.replace index k v) table.entries;
        table.index <- Some index)

let table_mem table key =
  match table.index with
  | Some index -> Hashtbl.mem index key
  | None -> List.mem_assoc key table.entries

let table_find table key =
  match table.index with
  | Some index -> Hashtbl.find_opt index key
  | None -> List.assoc_opt key table.entries

let table_replace table key value =
  match table.index with
  | Some index -> Hashtbl.replace index key value
  | None ->
      let index = Hashtbl.create 8 in
      List.iter (fun (k, v) -> Hashtbl.replace index k v) table.entries;
      Hashtbl.replace index key value;
      table.index <- Some index

let get_or_create_nest_from start key ~access_lists =
  let rec go (cont : table) = function
    | [] -> Ok cont
    | k :: rest -> (
        let child =
          match table_find cont k with
          | Some value -> value
          | None ->
              let value = Table (make_table ()) in
              table_add cont k value;
              value
        in
        match child with
        | Table table -> go table rest
        | Array values when access_lists -> (
            (* Array-of-tables values are newest-first during parsing,
               so the current nest is the head. *)
            match values with
            | Table table :: _ -> go table rest
            | _ -> Error "There is no nest behind this key")
        | _ -> Error "There is no nest behind this key")
  in
  go start key

let get_or_create_nest nested key ~access_lists =
  get_or_create_nest_from nested.dict key ~access_lists

let append_nest_to_list nested key =
  let parent, stem = split_last key in
  match get_or_create_nest nested parent ~access_lists:true with
  | Error _ as e -> e
  | Ok cont -> (
      match table_find cont stem with
      | Some (Array values) ->
          (* Newest-first in [index] only; [entries] is synced by
             [finalize], so appending stays O(1). *)
          table_replace cont stem (Array (Table (make_table ()) :: values));
          Ok ()
      | Some _ -> Error "An object other than list found behind this key"
      | None ->
          table_add cont stem (Array [ Table (make_table ()) ]);
          nested.list_arrays <- (cont, stem) :: nested.list_arrays;
          Ok ())

(* Restore insertion order everywhere: reverse each table's
   [entries], reverse registered array-of-tables values (syncing
   [entries] with [index]), and recurse into nested values. *)
let finalize nested =
  List.iter
    (fun (cont, stem) ->
      match table_find cont stem with
      | Some (Array values) ->
          let values = List.rev values in
          table_replace cont stem (Array values);
          cont.entries <-
            List.map
              (fun (name, value) ->
                if name = stem then (name, Array values) else (name, value))
              cont.entries
      | _ -> ())
    nested.list_arrays;
  let rec table t =
    t.entries <- List.rev t.entries;
    List.iter (fun (_, value) -> value_ value) t.entries
  and value_ = function
    | Table t -> table t
    | Array values -> List.iter value_ values
    | String _ | Integer _ | Float _ | Bool _ | Datetime _ -> ()
  in
  table nested.dict

type output = { data : nested_dict; flags : flags }

let make_output () = { data = make_nested_dict (); flags = make_flags () }
