(* Cancellable blocking helpers (cancellation A). Linux x86_64 and
   aarch64: poll/ppoll on the target descriptor plus a lazily created
   per-node eventfd for every backdrop node in the parent chain.
   The target descriptor's file status flags are never touched, so
   inherited stdio shared with other processes is unaffected; the
   wait is readiness plus a bounded read/write. Regular files are
   chunked and cannot be cancelled in flight. Other hosted targets
   get precheck-plus-blocking fallbacks and are unverified; the
   macOS kqueue terminal path is designed but not implemented.
   Return codes: >= 0 count/status, negative errno, -10001 explicit
   cancel, -10002 deadline. Cancel wins a tie with the deadline. *)
open Va_base

type numbers = {
  read : int;
  write : int;
  close : int;
  fstat : int;
  ppoll : int;
  eventfd2 : int;
  pidfd_open : int;
  wait4 : int;
  mode_off : int;
}

let numbers (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      Some
        {
          read = 0;
          write = 1;
          close = 3;
          fstat = 5;
          ppoll = 271;
          eventfd2 = 290;
          pidfd_open = 434;
          wait4 = 61;
          mode_off = 24;
        }
  | Target.Aarch64, Target.Linux ->
      Some
        {
          read = 63;
          write = 64;
          close = 57;
          fstat = 80;
          ppoll = 73;
          eventfd2 = 19;
          pidfd_open = 434;
          wait4 = 260;
          mode_off = 16;
        }
  | _ -> None

(* On 64-bit targets the width templates produce same-width casts;
   rewrite them as add-zero, as the fmt runtime does. *)
let fix_same_width_casts text =
  let fix needle replacement_suffix text =
    let n = String.length text and m = String.length needle in
    let buf = Buffer.create n in
    let rec go i =
      if i >= n then Buffer.contents buf
      else if i + m <= n && String.sub text i m = needle then (
        match String.index_from_opt text (i + m) ' ' with
        | Some j
          when j + String.length replacement_suffix <= n
               && String.sub text j (String.length replacement_suffix)
                  = replacement_suffix ->
            Buffer.add_string buf "add i64 %";
            Buffer.add_string buf (String.sub text (i + m) (j - i - m));
            Buffer.add_string buf ", 0\n";
            go (j + String.length replacement_suffix)
        | _ ->
            Buffer.add_char buf text.[i];
            go (i + 1))
      else (
        Buffer.add_char buf text.[i];
        go (i + 1))
    in
    go 0
  in
  text |> fix "sext i64 %" " to i64\n" |> fix "trunc i64 %" " to i64\n"
