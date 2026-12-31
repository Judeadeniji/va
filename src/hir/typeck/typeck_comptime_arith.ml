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

(* Exact compile-time float intrinsics (decision 0098): [@fabs],
   [@ceil], [@floor], [@trunc], [@rint], [@sqrt], and [@fma] must
   agree bit for bit with the runtime instruction and must not leak
   host behavior, so none of them calls a host math library.
   Rounding and fabs are bit operations; fma is exact integer
   arithmetic rounded once; sqrt is the hardware operation, IEEE
   correctly rounded by definition.
   Values are f64 here: an f32 operand is exact in f64, and
   rounding the f64 result to f32 afterwards is innocuous for
   these operations because 53 >= 2 * 24 + 2. *)

let float_fabs x =
  Int64.float_of_bits (Int64.logand (Int64.bits_of_float x) 0x7fffffffffffffffL)

let float_is_nan x = x <> x
let float_is_inf x = x = Float.infinity || x = Float.neg_infinity

(* Round to an integral value by masking mantissa bits. [mode] is
   the intrinsic name. Signed zero, infinities, NaN, and values
   already integral pass through unchanged. *)
let float_round_integral mode x =
  if float_is_nan x || float_is_inf x || x = 0.0 then x
  else
    let bits = Int64.bits_of_float x in
    let negative = Int64.shift_right_logical bits 63 = 1L in
    let exp_field =
      Int64.to_int (Int64.logand (Int64.shift_right_logical bits 52) 0x7ffL)
    in
    let e = exp_field - 1023 in
    if e >= 52 then x
    else if e < -1 then
      (* |x| < 0.5: only the directed modes can reach 1. *)
      match (mode, negative) with
      | "ceil", false -> 1.0
      | "floor", true -> -1.0
      | _ -> if negative then -0.0 else 0.0
    else
      let frac_bits = 52 - e in
      let mask = Int64.sub (Int64.shift_left 1L frac_bits) 1L in
      let remainder = Int64.logand bits mask in
      if remainder = 0L then x
      else
        let truncated = Int64.logand bits (Int64.lognot mask) in
        let half = Int64.shift_left 1L (frac_bits - 1) in
        let increment =
          match mode with
          | "ceil" -> not negative
          | "floor" -> negative
          | "trunc" -> false
          | "rint" ->
              remainder > half
              || remainder = half
                 && Int64.logand truncated (Int64.shift_left 1L frac_bits) <> 0L
          | _ -> false
        in
        if increment then
          Int64.float_of_bits
            (Int64.add truncated (Int64.shift_left 1L frac_bits))
        else Int64.float_of_bits truncated

(* Decompose a finite nonzero f64 into (negative, mantissa,
   exponent) with value = mantissa * 2^exponent, mantissa a
   positive integer of at most 53 bits. *)
let decompose x =
  let bits = Int64.bits_of_float x in
  let negative = Int64.shift_right_logical bits 63 = 1L in
  let exp_field =
    Int64.to_int (Int64.logand (Int64.shift_right_logical bits 52) 0x7ffL)
  in
  let frac = Int64.logand bits 0xfffffffffffffL in
  if exp_field = 0 then (negative, frac, -1074)
  else (negative, Int64.logor frac 0x10000000000000L, exp_field - 1075)

(* Unsigned big integer as a little-endian bit array. Compile-time
   only; clarity over speed. *)
module Big = struct
  type t = bool array

  let of_int64_shifted (n : int64) shift =
    let a = Array.make (shift + 64) false in
    for i = 0 to 62 do
      if Int64.logand n (Int64.shift_left 1L i) <> 0L then a.(shift + i) <- true
    done;
    a

  let mul_int64 (a : int64) (b : int64) =
    let r = Array.make 128 false in
    for i = 0 to 62 do
      if Int64.logand a (Int64.shift_left 1L i) <> 0L then (
        let carry = ref false in
        for j = 0 to 62 do
          let bit = Int64.logand b (Int64.shift_left 1L j) <> 0L in
          let idx = i + j in
          let sum =
            (if r.(idx) then 1 else 0)
            + (if bit then 1 else 0)
            + if !carry then 1 else 0
          in
          r.(idx) <- sum land 1 = 1;
          carry := sum >= 2
        done;
        let idx = i + 63 in
        if !carry then r.(idx) <- not r.(idx))
    done;
    r

  let length a =
    let rec go i = if i < 0 then 0 else if a.(i) then i + 1 else go (i - 1) in
    go (Array.length a - 1)

  let compare a b =
    let la = length a and lb = length b in
    if la <> lb then compare la lb
    else
      let rec go i =
        if i < 0 then 0
        else if a.(i) = b.(i) then go (i - 1)
        else if a.(i) then 1
        else -1
      in
      go (la - 1)

  let add a b =
    let n = max (Array.length a) (Array.length b) + 1 in
    let r = Array.make n false in
    let carry = ref false in
    for i = 0 to n - 1 do
      let av = i < Array.length a && a.(i) in
      let bv = i < Array.length b && b.(i) in
      let sum =
        (if av then 1 else 0) + (if bv then 1 else 0) + if !carry then 1 else 0
      in
      r.(i) <- sum land 1 = 1;
      carry := sum >= 2
    done;
    r

  (* [sub a b] requires [a >= b]. *)
  let sub a b =
    let r = Array.make (Array.length a) false in
    let borrow = ref false in
    for i = 0 to Array.length a - 1 do
      let av = a.(i) in
      let bv = i < Array.length b && b.(i) in
      let diff =
        (if av then 1 else 0) - (if bv then 1 else 0) - if !borrow then 1 else 0
      in
      r.(i) <- diff land 1 = 1;
      borrow := diff < 0
    done;
    r

  let any_below a n =
    let rec go i = i < n && i < Array.length a && (a.(i) || go (i + 1)) in
    go 0

  let bit a i = i < Array.length a && a.(i)
end

(* Round the exact value [negative, magnitude * 2^exp] to f64,
   nearest ties to even, gradual underflow, overflow to infinity. *)
let round_exact negative magnitude exp =
  let len = Big.length magnitude in
  if len = 0 then if negative then -0.0 else 0.0
  else
    (* Value is in [2^(len-1+exp), 2^(len+exp)). The rounding
       quantum is 2^(len-53+exp) for normals, 2^-1074 below that. *)
    let quantum_exp = max (len - 53 + exp) (-1074) in
    let shift = quantum_exp - exp in
    let kept = ref 0L in
    for i = 0 to 63 do
      if Big.bit magnitude (shift + i) then
        kept := Int64.logor !kept (Int64.shift_left 1L i)
    done;
    let guard = shift > 0 && Big.bit magnitude (shift - 1) in
    let sticky = shift > 1 && Big.any_below magnitude (shift - 1) in
    let kept =
      if guard && (sticky || Int64.logand !kept 1L = 1L) then Int64.add !kept 1L
      else !kept
    in
    if kept = 0L then if negative then -0.0 else 0.0
    else
      (* Recompute from kept * 2^quantum_exp. kept has at most 54
         bits (rounding up can carry into a new bit). *)
      let kept_len =
        let rec go i =
          if i < 0 then 0
          else if Int64.logand kept (Int64.shift_left 1L i) <> 0L then i + 1
          else go (i - 1)
        in
        go 62
      in
      let top_exp = kept_len - 1 + quantum_exp in
      if top_exp > 1023 then
        if negative then Float.neg_infinity else Float.infinity
      else
        let sign_bit = if negative then Int64.min_int else 0L in
        if top_exp >= -1022 then
          (* Normal: mantissa is kept shifted to 53 bits. *)
          let mantissa =
            if kept_len > 53 then Int64.shift_right_logical kept (kept_len - 53)
            else Int64.shift_left kept (53 - kept_len)
          in
          let frac = Int64.logand mantissa 0xfffffffffffffL in
          Int64.float_of_bits
            (Int64.logor sign_bit
               (Int64.logor
                  (Int64.shift_left (Int64.of_int (top_exp + 1023)) 52)
                  frac))
        else
          (* Subnormal: quantum is 2^-1074 and kept is the fraction. *)
          Int64.float_of_bits (Int64.logor sign_bit kept)

let float_fma a b c =
  if float_is_nan a || float_is_nan b || float_is_nan c then Float.nan
  else if float_is_inf a || float_is_inf b then
    if a = 0.0 || b = 0.0 then Float.nan
    else
      let product_negative = a < 0.0 <> (b < 0.0) in
      if float_is_inf c && c < 0.0 <> product_negative then Float.nan
      else if product_negative then Float.neg_infinity
      else Float.infinity
  else if float_is_inf c then c
  else if a = 0.0 || b = 0.0 then
    (* Exact product is a signed zero; the sum is c, except that
       opposite-signed zeros sum to +0. *)
    if c <> 0.0 then c
    else
      let product_negative =
        Int64.bits_of_float a < 0L <> (Int64.bits_of_float b < 0L)
      in
      if product_negative && Int64.bits_of_float c < 0L then -0.0 else 0.0
  else
    let neg_a, ma, ea = decompose a in
    let neg_b, mb, eb = decompose b in
    let product = Big.mul_int64 ma mb in
    let product_exp = ea + eb in
    let product_negative = neg_a <> neg_b in
    if c = 0.0 then round_exact product_negative product product_exp
    else
      let neg_c, mc, ec = decompose c in
      let exp = min product_exp ec in
      let product_shifted =
        if product_exp = exp then product
        else
          let shift = product_exp - exp in
          let r = Array.make (Array.length product + shift) false in
          Array.blit product 0 r shift (Array.length product);
          r
      in
      let c_shifted = Big.of_int64_shifted mc (ec - exp) in
      if product_negative = neg_c then
        round_exact product_negative (Big.add product_shifted c_shifted) exp
      else
        match Big.compare product_shifted c_shifted with
        | 0 -> 0.0
        | n when n > 0 ->
            round_exact product_negative (Big.sub product_shifted c_shifted) exp
        | _ -> round_exact neg_c (Big.sub c_shifted product_shifted) exp

let float_sqrt x =
  if float_is_nan x then Float.nan
  else if x < 0.0 then Float.nan
  else
    (* The hardware square root instruction, IEEE correctly rounded
       by definition on every host the compiler runs on; not a math
       library call. Signed zero and infinity pass through it. *)
    Float.sqrt x
