(* Number, date, and time matching.

   Ported from tomli's [src/tomli/_re.py] (MIT License, Copyright
   (c) 2021 Taneli Hukkinen; see THIRD_PARTY_LICENSES.md). tomli uses
   three regular expressions, [RE_NUMBER], [RE_LOCALTIME], and
   [RE_DATETIME]; this port hand-writes the same matchers, with the
   same greedy, prefix-match behavior, because the driver may not
   take a regex library dependency. [match_to_*] mirror tomli's
   conversion functions of the same names. *)

type number_match = { number_end : int; is_float : bool; text : string }
(** [RE_NUMBER] match: end position, whether the [floatpart] group matched, and
    the matched text. *)

val match_number : string -> int -> number_match option

type time_match = {
  time_end : int;
  hour : string;
  minute : string;
  second : string option;
  micros : string option;
}
(** [_TIME_RE_STR] groups: hours, minutes, optional seconds, optional
    fractional-second digits (at most six kept). *)

val match_localtime : string -> int -> time_match option

type datetime_match = {
  datetime_end : int;
  year : string;
  month : string;
  day : string;
  time : time_match option;
  zulu : bool;
  offset_sign : string option;
  offset_hour : string option;
  offset_minute : string option;
}
(** [RE_DATETIME] groups. *)

val match_datetime : string -> int -> datetime_match option

val match_to_datetime :
  datetime_match -> (Driver_toml_state.datetime, string) result
(** [Error _] is tomli's [ValueError] from an invalid calendar date such as
    February 30 or year zero. *)

val match_to_localtime : time_match -> Driver_toml_state.datetime

val match_to_number :
  string -> int -> number_match -> (Driver_toml_state.value, string) result
(** Floats go through [float_of_string], tomli's default [parse_float]. Integers
    are TOML's signed 64-bit range; tomli returns a Python [int] of any size, so
    an out-of-range integer is the one deliberate deviation: [Error _] here,
    where tomli would succeed. The TOML specification fixes the 64-bit range. *)
