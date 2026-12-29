(* LLVM atomic helpers behind the [sync] package. Ordering and size
   arrive as small integer codes from VA; the compiler validates the
   ordering at the call site, and invalid codes trap here rather than
   silently choosing an ordering. No libc and no lock fallback: every
   operation is one LLVM atomic instruction at the object's natural
   alignment. *)

let orderings =
  [
    (0, "monotonic");
    (1, "acquire");
    (2, "release");
    (3, "acq_rel");
    (4, "seq_cst");
  ]

let sizes = [ 1; 4; 8 ]
let ty_of_size = function 1 -> "i8" | 4 -> "i32" | _ -> "i64"

let trap_block label =
  Printf.sprintf "%s:\n  call void @llvm.trap()\n  br label %%%s\n" label label

let switch_on var cases default =
  let arms =
    List.map
      (fun (code, label) -> Printf.sprintf "    i32 %d, label %%%s" code label)
      cases
    |> String.concat "\n"
  in
  Printf.sprintf "  switch i32 %s, label %%%s [\n%s\n  ]\n" var default arms

let widen size value suffix =
  match size with
  | 8 -> Printf.sprintf "  ret i64 %s\n" value
  | _ ->
      Printf.sprintf "  %%wide%s = zext %s %s to i64\n  ret i64 %%wide%s\n"
        suffix (ty_of_size size) value suffix

let narrow size value suffix =
  match size with 8 -> value | _ -> "%narrow" ^ suffix

let narrow_line size value suffix =
  match size with
  | 8 -> ""
  | _ ->
      Printf.sprintf "  %%narrow%s = trunc i64 %s to %s\n" suffix value
        (ty_of_size size)

let load_fn =
  let buf = Buffer.create 4096 in
  Buffer.add_string buf
    "define i64 @__va_atomic_load(ptr %ptr, i32 %size, i32 %ordering) {\n\
     entry:\n";
  Buffer.add_string buf
    (switch_on "%size"
       (List.map (fun s -> (s, Printf.sprintf "size%d" s)) sizes)
       "bad");
  List.iter
    (fun size ->
      Buffer.add_string buf (Printf.sprintf "size%d:\n" size);
      Buffer.add_string buf
        (switch_on "%ordering"
           (List.map
              (fun (code, _) -> (code, Printf.sprintf "load%d_%d" size code))
              (List.filter (fun (c, _) -> c = 0 || c = 1 || c = 4) orderings))
           "bad");
      List.iter
        (fun (code, name) ->
          if code = 0 || code = 1 || code = 4 then
            Buffer.add_string buf
              (Printf.sprintf
                 "load%d_%d:\n\
                 \  %%v%d_%d = load atomic %s, ptr %%ptr %s, align %d\n\
                  %s"
                 size code size code (ty_of_size size) name size
                 (widen size
                    (Printf.sprintf "%%v%d_%d" size code)
                    (Printf.sprintf "%d_%d" size code))))
        orderings)
    sizes;
  Buffer.add_string buf (trap_block "bad");
  Buffer.add_string buf "}\n";
  Buffer.contents buf

let store_fn =
  let buf = Buffer.create 4096 in
  Buffer.add_string buf
    "define void @__va_atomic_store(ptr %ptr, i32 %size, i64 %value, i32 \
     %ordering) {\n\
     entry:\n";
  Buffer.add_string buf
    (switch_on "%size"
       (List.map (fun s -> (s, Printf.sprintf "size%d" s)) sizes)
       "bad");
  List.iter
    (fun size ->
      Buffer.add_string buf (Printf.sprintf "size%d:\n" size);
      Buffer.add_string buf
        (switch_on "%ordering"
           (List.map
              (fun (code, _) -> (code, Printf.sprintf "store%d_%d" size code))
              (List.filter (fun (c, _) -> c = 0 || c = 2 || c = 4) orderings))
           "bad");
      List.iter
        (fun (code, name) ->
          if code = 0 || code = 2 || code = 4 then
            Buffer.add_string buf
              (Printf.sprintf
                 "store%d_%d:\n\
                  %s  store atomic %s %s, ptr %%ptr %s, align %d\n\
                 \  ret void\n"
                 size code
                 (narrow_line size "%value" (Printf.sprintf "%d_%d" size code))
                 (ty_of_size size)
                 (narrow size "%value" (Printf.sprintf "%d_%d" size code))
                 name size))
        orderings)
    sizes;
  Buffer.add_string buf (trap_block "bad");
  Buffer.add_string buf "}\n";
  Buffer.contents buf

let rmw_fn name extra_arg ops =
  let buf = Buffer.create 8192 in
  Buffer.add_string buf
    (Printf.sprintf
       "define i64 @__va_atomic_%s(ptr %%ptr, i32 %%size, %si64 %%value, i32 \
        %%ordering) {\n\
        entry:\n"
       name extra_arg);
  Buffer.add_string buf
    (switch_on "%size"
       (List.map (fun s -> (s, Printf.sprintf "size%d" s)) sizes)
       "bad");
  List.iter
    (fun size ->
      Buffer.add_string buf (Printf.sprintf "size%d:\n" size);
      (match ops with
      | [ _ ] ->
          Buffer.add_string buf
            (switch_on "%ordering"
               (List.map
                  (fun (code, _) ->
                    (code, Printf.sprintf "rmw%d_0_%d" size code))
                  orderings)
               "bad")
      | _ ->
          Buffer.add_string buf
            (switch_on "%op"
               (List.mapi (fun i _ -> (i, Printf.sprintf "op%d_%d" size i)) ops)
               "bad");
          List.iteri
            (fun i _ ->
              Buffer.add_string buf (Printf.sprintf "op%d_%d:\n" size i);
              Buffer.add_string buf
                (switch_on "%ordering"
                   (List.map
                      (fun (code, _) ->
                        (code, Printf.sprintf "rmw%d_%d_%d" size i code))
                      orderings)
                   "bad"))
            ops);
      List.iteri
        (fun i op ->
          List.iter
            (fun (code, ord) ->
              Buffer.add_string buf
                (Printf.sprintf
                   "rmw%d_%d_%d:\n\
                    %s  %%old%d_%d_%d = atomicrmw %s ptr %%ptr, %s %s %s, \
                    align %d\n\
                    %s"
                   size i code
                   (narrow_line size "%value"
                      (Printf.sprintf "%d_%d_%d" size i code))
                   size i code op (ty_of_size size)
                   (narrow size "%value"
                      (Printf.sprintf "%d_%d_%d" size i code))
                   ord size
                   (widen size
                      (Printf.sprintf "%%old%d_%d_%d" size i code)
                      (Printf.sprintf "%d_%d_%d" size i code))))
            orderings)
        ops)
    sizes;
  Buffer.add_string buf (trap_block "bad");
  Buffer.add_string buf "}\n";
  Buffer.contents buf

let rank = function 0 -> 0 | 1 -> 1 | 2 -> 1 | 3 -> 2 | _ -> 3

let cmpxchg_fn =
  let buf = Buffer.create 16384 in
  Buffer.add_string buf
    "define i64 @__va_atomic_compare_exchange(ptr %ptr, i32 %size, i64 \
     %expected, i64 %desired, i32 %success, i32 %failure, i8 zeroext %weak, \
     ptr %ok) {\n\
     entry:\n";
  Buffer.add_string buf
    (switch_on "%size"
       (List.map (fun s -> (s, Printf.sprintf "size%d" s)) sizes)
       "bad");
  List.iter
    (fun size ->
      Buffer.add_string buf (Printf.sprintf "size%d:\n" size);
      Buffer.add_string buf
        (switch_on "%success"
           (List.map
              (fun (code, _) -> (code, Printf.sprintf "succ%d_%d" size code))
              orderings)
           "bad");
      List.iter
        (fun (scode, sname) ->
          Buffer.add_string buf (Printf.sprintf "succ%d_%d:\n" size scode);
          let failures =
            List.filter
              (fun (fcode, _) ->
                (fcode = 0 || fcode = 1 || fcode = 4)
                && rank fcode <= rank scode)
              orderings
          in
          Buffer.add_string buf
            (switch_on "%failure"
               (List.map
                  (fun (fcode, _) ->
                    (fcode, Printf.sprintf "fail%d_%d_%d" size scode fcode))
                  failures)
               "bad");
          List.iter
            (fun (fcode, fname) ->
              Buffer.add_string buf
                (Printf.sprintf "fail%d_%d_%d:\n" size scode fcode);
              Buffer.add_string buf
                (Printf.sprintf
                   "  %%isweak%d_%d_%d = icmp ne i8 %%weak, 0\n\
                   \  br i1 %%isweak%d_%d_%d, label %%weak_"
                   size scode fcode size scode fcode);
              Buffer.add_string buf
                (Printf.sprintf "%d_%d_%d, label %%strong_%d_%d_%d\n" size scode
                   fcode size scode fcode);
              List.iter
                (fun (weak, wname) ->
                  Buffer.add_string buf
                    (Printf.sprintf "%s_%d_%d_%d:\n" wname size scode fcode);
                  Buffer.add_string buf
                    (narrow_line size "%expected"
                       (Printf.sprintf "%s_%d_%d_%d" wname size scode fcode));
                  let expected =
                    narrow size "%expected"
                      (Printf.sprintf "%s_%d_%d_%d" wname size scode fcode)
                  in
                  Buffer.add_string buf
                    (match size with
                    | 8 -> ""
                    | _ ->
                        Printf.sprintf
                          "  %%desired_n%s_%d_%d_%d = trunc i64 %%desired to %s\n"
                          wname size scode fcode (ty_of_size size));
                  let desired =
                    match size with
                    | 8 -> "%desired"
                    | _ ->
                        Printf.sprintf "%%desired_n%s_%d_%d_%d" wname size scode
                          fcode
                  in
                  Buffer.add_string buf
                    (Printf.sprintf
                       "  %%pair%s_%d_%d_%d = cmpxchg%s ptr %%ptr, %s %s, %s \
                        %s %s %s, align %d\n\
                       \  %%old%s_%d_%d_%d = extractvalue { %s, i1 } \
                        %%pair%s_%d_%d_%d, 0\n\
                       \  %%done%s_%d_%d_%d = extractvalue { %s, i1 } \
                        %%pair%s_%d_%d_%d, 1\n\
                       \  %%done32%s_%d_%d_%d = zext i1 %%done%s_%d_%d_%d to i32\n\
                       \  store i32 %%done32%s_%d_%d_%d, ptr %%ok\n\
                        %s"
                       wname size scode fcode
                       (if weak then " weak" else "")
                       (ty_of_size size) expected (ty_of_size size) desired
                       sname fname size wname size scode fcode (ty_of_size size)
                       wname size scode fcode wname size scode fcode
                       (ty_of_size size) wname size scode fcode wname size scode
                       fcode wname size scode fcode wname size scode fcode
                       (widen size
                          (Printf.sprintf "%%old%s_%d_%d_%d" wname size scode
                             fcode)
                          (Printf.sprintf "%s_%d_%d_%d" wname size scode fcode))))
                [ (true, "weak"); (false, "strong") ])
            failures)
        orderings)
    sizes;
  Buffer.add_string buf (trap_block "bad");
  Buffer.add_string buf "}\n";
  Buffer.contents buf

let fence_fn =
  let buf = Buffer.create 1024 in
  Buffer.add_string buf
    "define void @__va_atomic_fence(i32 %ordering) {\nentry:\n";
  Buffer.add_string buf
    (switch_on "%ordering"
       (List.map
          (fun (code, _) -> (code, Printf.sprintf "fence%d" code))
          (List.filter (fun (c, _) -> c <> 0) orderings))
       "bad");
  List.iter
    (fun (code, name) ->
      if code <> 0 then
        Buffer.add_string buf
          (Printf.sprintf "fence%d:\n  fence %s\n  ret void\n" code name))
    orderings;
  Buffer.add_string buf (trap_block "bad");
  Buffer.add_string buf "}\n";
  Buffer.contents buf

let emit () =
  load_fn ^ store_fn
  ^ rmw_fn "swap" "" [ "xchg" ]
  ^ rmw_fn "fetch" "i32 %op, " [ "add"; "sub"; "and"; "or"; "xor" ]
  ^ cmpxchg_fn ^ fence_fn
