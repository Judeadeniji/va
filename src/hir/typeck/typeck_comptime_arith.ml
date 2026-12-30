(** Checked compile-time integer arithmetic: overflow, division by zero, and
    out-of-range shifts are compile errors with plain messages, never silent
    wrapping (checked VA arithmetic panics at runtime, so the same expression in
    comptime must fail at compile time). *)

exception Fail_msg of string

let fail_msg msg = raise (Fail_msg msg)

let checked_add x y =
  let r = Int64.add x y in
  if (y > 0L && r < x) || (y < 0L && r > x) then
    fail_msg
      ("integer overflow: " ^ Int64.to_string x ^ " + " ^ Int64.to_string y
     ^ " is too large to compute at compile time")
  else r

let checked_sub x y =
  let r = Int64.sub x y in
  if (y < 0L && r < x) || (y > 0L && r > x) then
    fail_msg
      ("integer overflow: " ^ Int64.to_string x ^ " - " ^ Int64.to_string y
     ^ " is too large to compute at compile time")
  else r

let checked_mul x y =
  if x = 0L || y = 0L then 0L
  else if (x = -1L && y = Int64.min_int) || (y = -1L && x = Int64.min_int) then
    fail_msg "integer overflow in compile-time multiplication"
  else
    let r = Int64.mul x y in
    if Int64.div r x <> y then
      fail_msg
        ("integer overflow: " ^ Int64.to_string x ^ " * " ^ Int64.to_string y
       ^ " is too large to compute at compile time")
    else r

let checked_div x y =
  if y = 0L then fail_msg "division by zero at compile time"
  else if x = Int64.min_int && y = -1L then
    fail_msg "integer overflow in compile-time division"
  else Int64.div x y

(* Remainder shares division's exceptional conditions (decision
   0091): zero divisor and MIN % -1 fail, matching the runtime
   panic, instead of returning the mathematical 0. *)
let checked_rem x y =
  if y = 0L then fail_msg "division by zero at compile time"
  else if x = Int64.min_int && y = -1L then
    fail_msg "integer overflow in compile-time remainder"
  else Int64.rem x y

let checked_shift op x y =
  if y < 0L || y >= 64L then
    fail_msg
      ("shift count " ^ Int64.to_string y
     ^ " is out of range at compile time: shifts must be between 0 and 63")
  else
    match op with
    | `Shl -> Int64.shift_left x (Int64.to_int y)
    | `Shr -> Int64.shift_right x (Int64.to_int y)

let saturate_add x y =
  try checked_add x y
  with Fail_msg _ -> if y > 0L then Int64.max_int else Int64.min_int

let saturate_sub x y =
  try checked_sub x y
  with Fail_msg _ -> if y < 0L then Int64.max_int else Int64.min_int

let saturate_mul x y =
  try checked_mul x y
  with Fail_msg _ ->
    if x < 0L = (y < 0L) then Int64.max_int else Int64.min_int

(* Range of a primitive integer type name, for compile-time casts. *)
let int_range_of_name = function
  | "i8" -> Some (-128L, 127L)
  | "i16" -> Some (-32768L, 32767L)
  | "i32" -> Some (-2147483648L, 2147483647L)
  | "i64" | "isize" -> Some (Int64.min_int, Int64.max_int)
  | "u8" -> Some (0L, 255L)
  | "u16" -> Some (0L, 65535L)
  | "u32" -> Some (0L, 4294967295L)
  | "u64" | "usize" -> Some (0L, Int64.max_int)
  | "char" -> Some (0L, 1114111L)
  | _ -> None

(* Width-checked arithmetic: an operation on a u8/i32/... value at compile
   time must fail exactly where the checked runtime operation would panic,
   not silently compute in 64 bits. *)
let width_bits = function
  | "i8" | "u8" -> Some 8
  | "i16" | "u16" -> Some 16
  | "i32" | "u32" | "char" -> Some 32
  | "i64" | "u64" | "isize" | "usize" -> Some 64
  | _ -> None

let check_in_width width n =
  match int_range_of_name width with
  | Some (lo, hi) ->
      if n < lo || n > hi then
        fail_msg
          ("integer overflow: value " ^ Int64.to_string n ^ " does not fit in "
         ^ width ^ " at compile time")
      else n
  | None -> n

let wrap_in_width width n =
  match width_bits width with
  | None | Some 64 -> n
  | Some bits ->
      let mask = Int64.sub (Int64.shift_left 1L bits) 1L in
      let masked = Int64.logand n mask in
      let signed =
        match int_range_of_name width with
        | Some (lo, _) -> lo < 0L
        | None -> false
      in
      if signed && Int64.logand masked (Int64.shift_left 1L (bits - 1)) <> 0L
      then Int64.sub masked (Int64.shift_left 1L bits)
      else masked

let clamp_in_width width n =
  match int_range_of_name width with
  | Some (lo, hi) -> if n < lo then lo else if n > hi then hi else n
  | None -> n

(* The narrower of two widths wins when both operands are typed; an
   untyped operand (literal, plain comptime const) adopts the other's. *)
let common_width a b =
  match (a, b) with
  | None, w | w, None -> w
  | Some x, Some y -> (
      match (width_bits x, width_bits y) with
      | Some bx, Some by -> Some (if bx <= by then x else y)
      | _ -> Some x)
