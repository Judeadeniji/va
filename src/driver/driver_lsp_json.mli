type json =
  | JNull
  | JBool of bool
  | JNum of float
  | JStr of string
  | JArr of json list
  | JObj of (string * json) list

val parse_json : string -> json option
val escape_json : string -> string
val json_to_string : json -> string
val field : string -> json -> json option
val as_string : json -> string option
val as_int : json -> int option
