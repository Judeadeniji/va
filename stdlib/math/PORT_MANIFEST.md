# libm port manifest

Upstream: rust-lang/compiler-builtins `libm/src`, pinned `ff60a335aed2146fe2c33c4af4a6a235024cb697`.
License: MIT (musl-derived algorithms; CORE-MATH functions carry
their INRIA/CERN attribution in-file). VA destination is relative
to `stdlib/math/`. Status: not-started, translated, reviewed,
tested. Deviations must name the difference; none is silent.

Public scope: 128 f32/f64 functions (64 f64, 64 f32; every f64 function has an f32 form). Excluded: 23 f16, 22 f128, arch implementations not selected below, relaxed variants.

Lint-clean restructure (2026-12-31, bit-identical output verified
against a golden sweep): redundant type annotations removed where
the initializer carries the width (`f32(...)` casts, f64 literals);
exact float comparisons spelled through `support/traits.exact_eq`
(bit patterns, IEEE `==` semantics including +0/-0 and NaN);
comment-only FP-flag branches removed with comments preserved;
nested/redundant branches collapsed; `rem_pio2_large` returns a
tuple instead of writing a caller slice. No numerical deviation.

| Upstream | VA destination | Kind | Status | Deviations | Tests |
| --- | --- | --- | --- | --- | --- |
| lib.rs | src/lib.va | internal | not-started | - | - |
| libm_helper.rs | src/libm_helper.va | internal | not-started | - | - |
| math/acos.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/acosf.rs | src/trig.va | public f32 (wrapper name acos_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/acosh.rs | src/hyperbolic.va | public f64 | tested | domain NaN via log/log1p/sqrt | hyperbolic.va test block; max 1 ulp, 985/1200 exact |
| math/acoshf.rs | src/hyperbolic.va | public f32 (wrapper name acosh_f32) | tested | domain NaN via log/log1p/sqrt | hyperbolic.va test block; max 1 ulp, 884/1200 exact |
| math/arch/aarch64/fma.rs | src/fma.va | arch selection | tested | NaN payload/sign unspecified on hardware path; generic fallback retained | fma.va test blocks; aarch64 qemu execution sweep vs generic |
| math/arch/aarch64/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/aarch64/rounding.rs | src/rounding.va | arch selection | tested | rint only; trunc/ceil/floor stay generic on aarch64; NaN payload/sign unspecified on hardware path; generic fallback retained | rounding.va test block; aarch64 qemu execution sweep vs generic |
| math/arch/aarch64/sqrt.rs | src/roots.va | arch selection | tested | NaN payload/sign unspecified on hardware path; generic fallback retained | roots.va test blocks; aarch64 qemu execution sweep vs generic |
| math/arch/arm/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/arm/sqrt.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/i586/exp_all.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/i586/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/i586/rounding.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/loongarch/fma.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/loongarch/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/loongarch/rounding.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/loongarch/sqrt.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/wasm32/fabs.rs | src/basic.va | arch selection | tested | payload-exact, including signaling NaN; generic fallback retained | basic.va test block; wasm32 execution sweep in Node vs generic |
| math/arch/wasm32/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/wasm32/rounding.rs | src/rounding.va | arch selection | tested | trunc/ceil/floor/rint only; round and roundeven stay generic; NaN payload/sign unspecified on wasm path; generic fallback retained | rounding.va test block; wasm32 execution sweep in Node vs generic |
| math/arch/wasm32/sqrt.rs | src/roots.va | arch selection | tested | NaN payload/sign unspecified on wasm path; generic fallback retained | roots.va test blocks; wasm32 execution sweep in Node vs generic |
| math/arch/x86/detect.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/x86/fma.rs | src/fma.va | arch selection | tested | compile-time CPU-level gating instead of upstream runtime CPUID dispatch; NaN payload/sign unspecified on hardware path; generic fallback retained | fma.va test blocks; native x86_64 baseline and x86-64-v3 execution sweeps vs generic |
| math/arch/x86/mod.rs | - | excluded: arch implementation, generic path ported | excluded | - | - |
| math/arch/x86/sqrt.rs | src/roots.va | arch selection | tested | NaN payload/sign unspecified on hardware path; generic fallback retained | roots.va test blocks; native x86_64 execution sweep vs generic |
| math/asin.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/asinf.rs | src/trig.va | public f32 (wrapper name asin_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/asinh.rs | src/hyperbolic.va | public f64 | tested | force_eval x+0x1p120 dropped (inexact flag only) | hyperbolic.va test block; max 1 ulp, 1074/1200 exact |
| math/asinhf.rs | src/hyperbolic.va | public f32 (wrapper name asinh_f32) | tested | force_eval x+0x1p120 dropped (inexact flag only) | hyperbolic.va test block; max 1 ulp, 1025/1200 exact |
| math/atan.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/atan2.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/atan2f.rs | src/trig.va | public f32 (wrapper name atan2_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/atanf.rs | src/trig.va | public f32 (wrapper name atan_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/atanh.rs | src/hyperbolic.va | public f64 | tested | force_eval y as f32 dropped (underflow flag only) | hyperbolic.va test block; max 1 ulp, 1037/1200 exact |
| math/atanhf.rs | src/hyperbolic.va | public f32 (wrapper name atanh_f32) | tested | force_eval x*x dropped (underflow flag only) | hyperbolic.va test block; max 1 ulp, 1043/1200 exact |
| math/cbrt.rs | src/roots.va | public f64 | tested | directed-rounding branches not ported (round-to-nearest only) | roots.va test block; 2022/2022 exact vs Fraction oracle |
| math/cbrtf.rs | src/roots.va | public f32 (wrapper name cbrt_f32) | tested | - | roots.va test block; 2020/2020 exact |
| math/ceil.rs | src/rounding.va | public f64 | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/copysign.rs | src/basic.va | public f64 | tested | - | basic.va test block |
| math/cos.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/cosf.rs | src/trig.va | public f32 (wrapper name cos_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/cosh.rs | src/hyperbolic.va | public f64 | tested | force_eval x+0x1p120 dropped (inexact flag only) | hyperbolic.va test block; max 1 ulp, 1096/1200 exact |
| math/coshf.rs | src/hyperbolic.va | public f32 (wrapper name cosh_f32) | tested | force_eval x+0x1p120 dropped (inexact flag only) | hyperbolic.va test block; max 1 ulp, 1102/1200 exact |
| math/erf.rs | src/special.va | public f64 | tested | also defines erfc (same upstream file) | special.va test block; 1200-point mpmath sweep max 1 ulp (erfc 2 ulp) |
| math/erff.rs | src/special.va | public f32 (wrapper name erf_f32) | tested | also defines erfc_f32 (same upstream file) | special.va test block; 1200-point mpmath sweep max 1 ulp (erfc_f32 2 ulp) |
| math/exp.rs | src/exp.va | public f64 | tested | force_eval dropped | exp.va test block; mpmath sweep max 1 ulp |
| math/exp10.rs | src/exp.va | public f64 | tested | not correctly rounded upstream, preserved (max 2 ulp in sweep) | exp.va test block; max 2 ulp |
| math/exp10f.rs | src/exp.va | public f32 (wrapper name exp10_f32) | tested | force_eval dropped | exp.va test block; max 2 ulp |
| math/exp2.rs | src/exp.va | public f64 | tested | force_eval dropped | exp.va test block; max 1 ulp |
| math/exp2f.rs | src/exp.va | public f32 (wrapper name exp2_f32) | tested | force_eval dropped | exp.va test block; max 0 ulp |
| math/exp2m1.rs | src/exp.va | public f64 | tested | uses ported fma as fma64 | exp.va test block; 0 ulp on 1000 random + 208 exception cases |
| math/exp2m1f.rs | src/exp.va | public f32 (wrapper name exp2m1_f32) | tested | uses ported fma as fma64 | exp.va test block; max 0 ulp |
| math/exp2m1f16.rs | - | excluded: f16/f128, VA has no such types (D-TYP-2) | excluded | - | - |
| math/expf.rs | src/exp.va | public f32 (wrapper name exp_f32) | tested | force_eval dropped | exp.va test block; max 1 ulp |
| math/expm1.rs | src/exp.va | public f64 | tested | not correctly rounded upstream, preserved | exp.va test block; max 1 ulp |
| math/expm1f.rs | src/exp.va | public f32 (wrapper name expm1_f32) | tested | force_eval dropped | exp.va test block; max 1 ulp |
| math/expo2.rs | src/exp.va | internal | tested | lives in exp.va, not kernels.va (depends on exp) | exp.va test block |
| math/fabs.rs | src/basic.va | public f64 | tested | - | basic.va test block |
| math/fdim.rs | src/basic.va | public f64 | tested | - | basic.va test block |
| math/floor.rs | src/rounding.va | public f64 | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/fma.rs | src/fma.va | public f64 | tested | FpResult status dropped | fma.va/roots.va test blocks; 2000/2000 exact |
| math/fmaf16.rs | - | excluded: f16/f128, VA has no such types (D-TYP-2) | excluded | - | - |
| math/fmin_fmax.rs | src/fmin_fmax.va | internal | not-started | - | - |
| math/fminimum_fmaximum.rs | src/fminimum_fmaximum.va | internal | not-started | - | - |
| math/fminimum_fmaximum_num.rs | src/fminimum_fmaximum_num.va | internal | not-started | - | - |
| math/fmod.rs | src/remainder.va | public f64 | tested | single exact reduction loop instead of three paths; results identical | remainder.va test block |
| math/frexp.rs | src/exponent.va | public f64 | tested | - | exponent.va test block |
| math/generic/ceil.rs | src/rounding.va | generic implementation + wrappers | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/generic/copysign.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fabs.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fdim.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/floor.rs | src/rounding.va | generic implementation + wrappers | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/generic/fma.rs | src/fma.va | generic implementation + wrappers | tested | FpResult status dropped; force_eval dropped | fma.va test block; 2000/2000 exact |
| math/generic/fma_wide.rs | src/fma.va | generic implementation + wrappers | tested | unreachable status branch dropped | fma.va test block incl. constructed halfway case; 2000/2000 exact |
| math/generic/fmax.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fmaximum.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fmaximum_num.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fmin.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fminimum.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fminimum_num.rs | src/basic.va | generic implementation + wrappers | tested | - | basic.va test block |
| math/generic/fmod.rs | src/remainder.va | generic implementation + wrappers | tested | single exact reduction loop instead of three paths; results identical | remainder.va test block |
| math/generic/frexp.rs | src/exponent.va | generic implementation + wrappers | tested | - | exponent.va test block |
| math/generic/ilogb.rs | src/exponent.va | generic implementation + wrappers | tested | force_eval flag-raising dropped (no FP flags) | exponent.va test block |
| math/generic/mod.rs | src/mod.va | generic implementation + wrappers | not-started | - | - |
| math/generic/rint.rs | src/rounding.va | generic implementation + wrappers | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/generic/round.rs | src/rounding.va | generic implementation + wrappers | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/generic/scalbn.rs | src/exponent.va | generic implementation + wrappers | tested | - | exponent.va test block |
| math/generic/sqrt.rs | src/roots.va | generic implementation + wrappers | tested | FpResult status dropped; zero-round sets skipped as identity | roots.va test block; 2011/2011 f64 and 2010/2010 f32 exact |
| math/generic/trunc.rs | src/rounding.va | generic implementation + wrappers | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/hypot.rs | src/roots.va | public f64 | tested | errno/flag save-restore dropped | roots.va test block; 2000/2000 exact |
| math/hypotf.rs | src/roots.va | public f32 (wrapper name hypot_f32) | tested | max 1 ulp, upstream double rounding preserved | roots.va test block; 1854/2000 exact, max 1 ulp, bit-identical to upstream simulation |
| math/ilogb.rs | src/exponent.va | public f64 | tested | force_eval flag-raising dropped (no FP flags) | exponent.va test block |
| math/j0.rs | src/special.va | public f64 | tested | also y0 in same file; sin/cos from src/trig.va | special.va test block; mpmath sweep 1400 pts/function (600 x in (0,2), 600 in [2,50], 200 in (50,10000]; jn/yn n in {0,1,2,3,5,10,20,-1,-2,-3,-10,50}), max ulp (0,2)/[2,50]/(50,10000], near-zero points inflate ulp: j0 2/40/3, y0 196/3/3 (y0 near zero at 0.89, j0 near zero at 33.78; abs err in [2,50] at most 1.2e-16) |
| math/j0f.rs | src/special.va | public f32 (wrapper name j0_f32) | tested | also y0_f32 in same file; sin_f32/cos_f32 from src/trig.va | special.va test block; mpmath sweep 1400 pts/function (600 x in (0,2), 600 in [2,50], 200 in (50,10000]; jn/yn n in {0,1,2,3,5,10,20,-1,-2,-3,-10,50}), max ulp (0,2)/[2,50]/(50,10000], near-zero points inflate ulp: j0_f32 2/47/3, y0_f32 337/4/3 (near zeros at 0.89 and 33.78) |
| math/j1.rs | src/special.va | public f64 | tested | also y1 in same file; sin/cos from src/trig.va | special.va test block; mpmath sweep 1400 pts/function (600 x in (0,2), 600 in [2,50], 200 in (50,10000]; jn/yn n in {0,1,2,3,5,10,20,-1,-2,-3,-10,50}), max ulp (0,2)/[2,50]/(50,10000], near-zero points inflate ulp: j1 1/8247/3, y1 7/23/2 (j1 near zero at 13.32; abs err in [2,50] at most 1.2e-16) |
| math/j1f.rs | src/special.va | public f32 (wrapper name j1_f32) | tested | also y1_f32 in same file; sin_f32/cos_f32 from src/trig.va | special.va test block incl. both upstream test vectors exact; mpmath sweep 1400 pts/function (600 x in (0,2), 600 in [2,50], 200 in (50,10000]; jn/yn n in {0,1,2,3,5,10,20,-1,-2,-3,-10,50}), max ulp (0,2)/[2,50]/(50,10000], near-zero points inflate ulp: j1_f32 1/1567/3, y1_f32 5/38/3 (j1_f32 near zero at 13.32) |
| math/jn.rs | src/special.va | public f64 | tested | also yn in same file; sin/cos from src/trig.va in asymptotic branch | special.va test block; mpmath sweep 1400 pts/function (600 x in (0,2), 600 in [2,50], 200 in (50,10000]; jn/yn n in {0,1,2,3,5,10,20,-1,-2,-3,-10,50}), max ulp (0,2)/[2,50]/(50,10000], near-zero points inflate ulp: jn 14/171/11, yn 15/83/20 (recurrence seeds via j0/j1/y0/y1; asymptotic branch x>2^302 not swept) |
| math/jnf.rs | src/special.va | public f32 (wrapper name jn_f32) | tested | also yn_f32 in same file; sin_f32/cos_f32 from src/trig.va | special.va test block; mpmath sweep 1400 pts/function (600 x in (0,2), 600 in [2,50], 200 in (50,10000]; jn/yn n in {0,1,2,3,5,10,20,-1,-2,-3,-10,50}), max ulp (0,2)/[2,50]/(50,10000], near-zero points inflate ulp: jn_f32 12/273/9, yn_f32 8/44/12 (overflow-to-inf agreement counted 0 ulp) |
| math/k_cos.rs | src/kernels.va | internal | tested | force_eval dropped; bounds-checked indexing | kernels.va test block |
| math/k_cosf.rs | src/kernels.va | internal | tested | force_eval dropped; bounds-checked indexing | kernels.va test block |
| math/k_expo2.rs | src/exp.va | internal | tested | lives in exp.va, not kernels.va | exp.va test block |
| math/k_expo2f.rs | src/exp.va | internal | tested | lives in exp.va, not kernels.va | exp.va test block |
| math/k_sin.rs | src/kernels.va | internal | tested | force_eval dropped; bounds-checked indexing | kernels.va test block |
| math/k_sinf.rs | src/kernels.va | internal | tested | force_eval dropped; bounds-checked indexing | kernels.va test block |
| math/k_tan.rs | src/kernels.va | internal | tested | force_eval dropped; bounds-checked indexing | kernels.va test block |
| math/k_tanf.rs | src/kernels.va | internal | tested | force_eval dropped; bounds-checked indexing | kernels.va test block |
| math/ldexp.rs | src/exponent.va | public f64 | tested | - | exponent.va test block |
| math/lgamma.rs | src/special.va | public f64 | tested | - | special.va test block; 1200-point mpmath sweep max 13 ulp (near zero crossings; abs err ~1e-16) |
| math/lgamma_r.rs | src/special.va | public f64 | tested | returns [value, sign] tuple, no signgam global; k_sin/k_cos from src/kernels.va | special.va test block; 1200-point mpmath sweep max 837 ulp at a zero crossing (abs err 1.8e-16), sign always correct |
| math/lgammaf.rs | src/special.va | public f32 (wrapper name lgamma_f32) | tested | - | special.va test block; 1200-point mpmath sweep max 24 ulp (near zero crossings) |
| math/lgammaf_r.rs | src/special.va | public f32 (wrapper name lgamma_r_f32) | tested | returns [value, sign] tuple, no signgam global; k_sinf/k_cosf from src/kernels.va; destination/kind corrected from src/lgammaf_r.va public f64 | special.va test block; 1200-point mpmath sweep max 18 ulp, sign always correct |
| math/log.rs | src/log.va | public f64 | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log10.rs | src/log.va | public f64 | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log10f.rs | src/log.va | public f32 (wrapper name log10_f32) | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log1p.rs | src/log.va | public f64 | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log1pf.rs | src/log.va | public f32 (wrapper name log1p_f32) | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log2.rs | src/log.va | public f64 | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log2f.rs | src/log.va | public f32 (wrapper name log2_f32) | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/log2p1.rs | src/log.va | public f64 | tested | DSig private to log.va, free functions | log.va test block; 0 ulp on 1000 random + 247 exception cases |
| math/log2p1f.rs | src/log.va | public f32 (wrapper name log2p1_f32) | tested | DSig private to log.va | log.va test block; max 0 ulp |
| math/logf.rs | src/log.va | public f32 (wrapper name log_f32) | tested | force_eval dropped | log.va test block; max 1 ulp |
| math/mod.rs | src/mod.va | internal | not-started | - | - |
| math/modf.rs | src/exponent.va | public f64 | tested | - | exponent.va test block |
| math/modff.rs | src/exponent.va | public f32 (wrapper name modf_f32) | tested | - | exponent.va test block |
| math/nextafter.rs | src/basic.va | public f64 | tested | force_eval flag-raising dropped (no FP flags) | basic.va test block |
| math/nextafterf.rs | src/basic.va | public f32 (wrapper name nextafter_f32) | tested | force_eval flag-raising dropped (no FP flags) | basic.va test block |
| math/pow.rs | src/pow.va | public f64 | tested | calls shared roots.sqrt | pow.va test block; max 1 ulp |
| math/powf.rs | src/pow.va | public f32 (wrapper name pow_f32) | tested | calls shared roots.sqrt_f32 | pow.va test block; max 1 ulp |
| math/relaxed/cbrtf64.rs | - | excluded: relaxed-accuracy variant, not ruled in | excluded | - | - |
| math/relaxed/hypotf64.rs | - | excluded: relaxed-accuracy variant, not ruled in | excluded | - | - |
| math/relaxed/mod.rs | - | excluded: relaxed-accuracy variant, not ruled in | excluded | - | - |
| math/rem_pio2.rs | src/kernels.va | internal | tested | force_eval dropped; 64-bit IPIO2 table used on all targets; bounds-checked indexing | kernels.va test block |
| math/rem_pio2_large.rs | src/kernels.va | internal | tested | force_eval dropped; 64-bit IPIO2 table used on all targets; bounds-checked indexing | kernels.va test block |
| math/rem_pio2f.rs | src/kernels.va | internal | tested | force_eval dropped; 64-bit IPIO2 table used on all targets; bounds-checked indexing | kernels.va test block |
| math/remainder.rs | src/remainder.va | public f64 | tested | - | remainder.va test block |
| math/remainderf.rs | src/remainder.va | public f32 (wrapper name remainder_f32) | tested | - | remainder.va test block |
| math/remquo.rs | src/remainder.va | public f64 | tested | - | remainder.va test block |
| math/remquof.rs | src/remainder.va | public f32 (wrapper name remquo_f32) | tested | - | remainder.va test block |
| math/rint.rs | src/rounding.va | public f64 | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/round.rs | src/rounding.va | public f64 | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/roundeven.rs | src/rounding.va | public f64 | tested | FpResult status dropped (no FP flags) | rounding.va test block |
| math/scalbn.rs | src/exponent.va | public f64 | tested | - | exponent.va test block |
| math/sin.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/sincos.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/sincosf.rs | src/trig.va | public f32 (wrapper name sincos_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/sinf.rs | src/trig.va | public f32 (wrapper name sin_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 0 ulp |
| math/sinh.rs | src/hyperbolic.va | public f64 | tested | - | hyperbolic.va test block; max 1 ulp, 1030/1200 exact |
| math/sinhf.rs | src/hyperbolic.va | public f32 (wrapper name sinh_f32) | tested | - | hyperbolic.va test block; max 1 ulp, 1053/1200 exact |
| math/sqrt.rs | src/roots.va | public f64 | tested | FpResult status dropped | roots.va test block |
| math/support/big/tests.rs | src/support/tests.va | support | not-started | - | - |
| math/support/big.rs | src/support/big.va | support | tested | u128 layer added in support/wide.va | wide.va test block |
| math/support/dsigfloat.rs | src/log.va (private) | support | tested | private DSig in log.va, free functions instead of methods | log.va test block via log2p1 |
| math/support/env.rs | src/support/env.va | support | not-started | - | - |
| math/support/feature_detect.rs | src/support/feature_detect.va | support | not-started | - | - |
| math/support/float_traits.rs | src/support/float_traits.va | support | tested | trait becomes type functions in support/traits.va | traits.va test block |
| math/support/hex_float.rs | src/support/hex_float.va | support | not-started | - | - |
| math/support/int_traits/narrowing_div.rs | src/support/narrowing_div.va | support | not-started | - | - |
| math/support/int_traits.rs | src/support/int_traits.va | support | not-started | - | - |
| math/support/macros.rs | src/support/macros.va | support | not-started | - | - |
| math/support/mod.rs | src/support/mod.va | support | not-started | - | - |
| math/support/modular.rs | src/support/modular.va | support | not-started | - | - |
| math/tan.rs | src/trig.va | public f64 | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/tanf.rs | src/trig.va | public f32 (wrapper name tan_f32) | tested | force_eval dropped | trig.va test block; mpmath sweep 1200 random max 1 ulp |
| math/tanh.rs | src/hyperbolic.va | public f64 | tested | force_eval x as f32 dropped (underflow flag only) | hyperbolic.va test block; max 1 ulp, 1181/1200 exact |
| math/tanhf.rs | src/hyperbolic.va | public f32 (wrapper name tanh_f32) | tested | force_eval x*x dropped (underflow flag only) | hyperbolic.va test block; max 1 ulp, 1163/1200 exact |
| math/tgamma.rs | src/special.va | public f64 | tested | force_eval underflow flag-raising dropped (no FP flags); k_sin/k_cos from src/kernels.va | special.va test block; 1200-point mpmath sweep max 5 ulp |
| math/tgammaf.rs | src/special.va | public f32 (wrapper name tgamma_f32) | tested | - | special.va test block; mpmath sweep max 0 ulp where finite |
| math/trunc.rs | src/rounding.va | public f64 | tested | FpResult status dropped (no FP flags) | rounding.va test block |

VA extras, not upstream functions and so not rows above: `abs`,
`min`, `max`, `clamp`, `gcd`, `pow_i64`, `checked_add`,
`checked_sub`, `checked_mul`, `wrapping_add`, `wrapping_sub`,
`wrapping_mul`, `saturating_add`, `saturating_sub`, and the
constants `PI`, `TAU`, `E` in `src/int.va`; `is_nan`, `is_inf`,
and `pow_f64` in `src/basic.va`. The pre-port approximate
`src/float.va` is deleted; every float function it used to
provide is now the ported one, except the three extras above.
