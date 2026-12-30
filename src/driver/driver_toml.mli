(* A TOML parser, ported from tomli.

   This is a faithful OCaml port of tomli
   (https://github.com/hukkin/tomli), MIT License, Copyright
   (c) 2021 Taneli Hukkinen; the full license text is in
   [THIRD_PARTY_LICENSES.md] at the repository root. tomli is also
   the basis of Python's standard-library [tomllib]. The port keeps
   tomli's structure: {!Driver_toml_re} maps [_re.py],
   {!Driver_toml_parse} and this module map [_parser.py], and
   {!Driver_toml_state} maps its [Flags]/[NestedDict]/[Output]
   classes. Error messages and positions match tomli's.

   Deliberate deviations, all forced by the host language:
   - positions and columns count UTF-8 bytes, tomli counts Unicode
     code points (identical on ASCII);
   - integers are the TOML specification's signed 64-bit range,
     tomli returns arbitrary-size Python integers;
   - invalid UTF-8 is a decode error here, where tomli's [load]
     raises [UnicodeDecodeError] before parsing;
   - nesting and key-part limits raise a decode error, where tomli
     raises [RecursionError].

   The manifest resolver in {!Driver_package} is built on [loads]:
   [va.toml] is parsed as real TOML first, then checked against the
   manifest schema. *)

type date = Driver_toml_state.date = { year : int; month : int; day : int }

type time = Driver_toml_state.time = {
  hour : int;
  minute : int;
  second : int;
  microsecond : int;
}

type datetime = Driver_toml_state.datetime =
  | Offset_datetime of date * time * int
  | Local_datetime of date * time
  | Local_date of date
  | Local_time of time

type value = Driver_toml_state.value =
  | String of string
  | Integer of int64
  | Float of float
  | Bool of bool
  | Datetime of datetime
  | Array of value list
  | Table of table

and table = Driver_toml_state.table = {
  mutable entries : (string * value) list;
  mutable count : int;
  mutable index : (string, value) Hashtbl.t option;
}

type decode_error = Driver_toml_state.decode_error = {
  msg : string;
  doc : string;
  pos : int;
  lineno : int;
  colno : int;
}

val loads : string -> (table, decode_error) result
(** Parse a TOML document, tomli's [loads]. [Error e] is tomli's
    [TOMLDecodeError]; [format_error e] renders it as tomli does. *)

val format_error : decode_error -> string
val type_name : value -> string
val find : table -> string -> value option
