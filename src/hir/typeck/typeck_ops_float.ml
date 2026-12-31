open Va_base
open Typeck_state

(* The float hardware intrinsics (decision 0098): [@sqrt], [@fabs],
   [@ceil], [@floor], [@trunc], [@rint], and [@fma]. Scalar [f32] or
   [f64] only, one shared type. Availability is a feature fact of
   the declared target: where no instruction is guaranteed the use
   is a compile error naming the fix, never a libm call, because VA
   does not link libm. Portable code branches on
   [builtin.cpu_has_fma] / [builtin.cpu_has_fp_round] (or
   [builtin.arch] for [@sqrt]) and the dead branch is pruned before
   this check runs. *)

let names = [ "sqrt"; "fabs"; "ceil"; "floor"; "trunc"; "rint"; "fma" ]
let is_float_intrinsic name = List.mem name names

let available target = function
  | "fabs" -> true
  | "sqrt" -> (
      match target.Target.arch with
      | Target.X86_64 | Target.Aarch64 | Target.Wasm32 | Target.Arm -> true
      | Target.X86 | Target.Riscv64 -> false)
  | "ceil" | "floor" | "trunc" | "rint" -> Target.cpu_has_fp_round target
  | "fma" -> Target.cpu_has_fma target
  | _ -> false

let unavailable_hint target name =
  match (name, target.Target.arch) with
  | "fma", Target.X86_64 ->
      "Build with `--cpu x86-64-v3` or higher (the binary then requires that \
       CPU), or branch on `builtin.cpu_has_fma` and use a fallback such as \
       `math.fma` on targets without it"
  | "fma", Target.Wasm32 ->
      "Base wasm has no scalar fused multiply-add instruction. Branch on \
       `builtin.cpu_has_fma` and use a fallback such as `math.fma` here"
  | ("ceil" | "floor" | "trunc" | "rint"), Target.X86_64 ->
      "Build with `--cpu x86-64-v2` or higher (the binary then requires that \
       CPU), or branch on `builtin.cpu_has_fp_round` and use a fallback such \
       as the `math` package function on targets without it"
  | "sqrt", Target.X86 ->
      "On 32-bit x86 the square root instruction is x87 excess precision, not \
       a correctly rounded f32/f64 operation. Branch on `builtin.arch` and use \
       `math.sqrt` here"
  | _, Target.Riscv64 ->
      "VA's riscv64 baseline does not enable the floating-point extensions, so \
       this would need a math library call, and VA does not link one. Branch \
       on the feature fact and use the `math` package function here"
  | _ ->
      "Branch on the matching `builtin` feature fact and use the `math` \
       package function on targets without the instruction"

let check ctx span name (hargs : Hir.expr list) =
  let arity = if name = "fma" then 3 else 1 in
  if List.length hargs <> arity then (
    error ctx "E0318" span
      (Printf.sprintf "@%s takes %d argument(s), got %d" name arity
         (List.length hargs));
    Hir.Ty_invalid)
  else
    let tys = List.map (fun (a : Hir.expr) -> a.ety) hargs in
    match tys with
    | Hir.Ty_float bits :: rest
      when (bits = 32 || bits = 64)
           && List.for_all (fun t -> t = Hir.Ty_float bits) rest ->
        if available ctx.target name then Hir.Ty_float bits
        else (
          error ctx "E0318" span
            (Printf.sprintf
               "@%s is not available on %s: this target guarantees no \
                instruction for it, and VA does not link a math library to \
                call instead. %s"
               name
               (Target.target_name ctx.target)
               (unavailable_hint ctx.target name));
          Hir.Ty_float bits)
    | _ ->
        let got = String.concat ", " (List.map Hir_pp.ty_to_string tys) in
        error ctx "E0318" span
          (if name = "fma" then
             "@fma takes three arguments of one type, f32 or f64, got " ^ got
           else "@" ^ name ^ " takes one f32 or f64 argument, got " ^ got);
        Hir.Ty_invalid
