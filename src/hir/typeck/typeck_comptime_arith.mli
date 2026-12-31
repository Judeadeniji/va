exception Fail_msg of string

val fail_msg : string -> 'a
val checked_add : int64 -> int64 -> int64
val checked_sub : int64 -> int64 -> int64
val checked_mul : int64 -> int64 -> int64
val checked_div : int64 -> int64 -> int64
val checked_rem : int64 -> int64 -> int64
val checked_shift : [ `Shl | `Shr ] -> int64 -> int64 -> int64
val saturate_add : int64 -> int64 -> int64
val saturate_sub : int64 -> int64 -> int64
val saturate_mul : int64 -> int64 -> int64
val int_range_of_name : string -> (int64 * int64) option
val width_bits : string -> int option
val check_in_width : string -> int64 -> int64
val wrap_in_width : string -> int64 -> int64
val clamp_in_width : string -> int64 -> int64
val common_width : string option -> string option -> string option
val float_fabs : float -> float
val float_round_integral : string -> float -> float
val float_fma : float -> float -> float -> float
val float_sqrt : float -> float
