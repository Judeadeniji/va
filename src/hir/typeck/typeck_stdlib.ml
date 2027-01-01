open Typeck_state

(** Known standard-library surface for compiler-backed members: [builtin],
    hosted [fmt] print family and [io] stdio, [thread] spawn/scope shapes, and
    vtable field shapes for contexts where the real [stdlib/] packages were not
    loaded (in-memory tests). Real package declarations take precedence when
    present. *)

let fn_ty params ret : Hir.ty =
  Hir.Ty_fn { Hir.params; ret; variadic = false; comptime_params = [] }

let param name ty = (Some name, ty, false)
let rest_param name ty = (Some name, Hir.Ty_slice (ty, true), true)
let builtin_type_names = [ "Os"; "Arch"; "Abi"; "Endian"; "Optimize" ]

let builtin_member_ty = function
  | "os" -> Some (Hir.Ty_named [ "builtin"; "Os" ])
  | "arch" -> Some (Hir.Ty_named [ "builtin"; "Arch" ])
  | "abi" -> Some (Hir.Ty_named [ "builtin"; "Abi" ])
  | "endian" -> Some (Hir.Ty_named [ "builtin"; "Endian" ])
  | "optimize" -> Some (Hir.Ty_named [ "builtin"; "Optimize" ])
  | "ptr_bits" -> Some (Hir.Ty_int Hir.U8)
  | "simd_bits" -> Some (Hir.Ty_int Hir.U16)
  | "cpu_has_fma" | "cpu_has_fp_round" -> Some Hir.Ty_bool
  | "compiler_version" -> Some Hir.Ty_str
  | "target_name" -> Some Hir.Ty_str
  | _ -> None

let io_error = Hir.Ty_named [ "io"; "IoError" ]
let alloc_error = Hir.Ty_named [ "mem"; "AllocError" ]
let usize = Hir.Ty_int Hir.Usize
let slice_u8 = Hir.Ty_slice (Hir.Ty_int Hir.U8, false)
let const_slice_u8 = Hir.Ty_slice (Hir.Ty_int Hir.U8, true)

let module_member_ty module_name member =
  (* An implementation module identity ([thread/src/parallel.va])
     names the same package surface as the entry ([thread]). *)
  let module_name =
    match String.split_on_char '/' module_name with
    | pkg :: _ :: _
      when List.mem pkg
             [
               "backdrop";
               "collections";
               "debug";
               "fmt";
               "fs";
               "io";
               "math";
               "mem";
               "os";
               "process";
               "string";
               "sync";
               "sys";
               "testing";
               "thread";
               "time";
             ] ->
        pkg
    | _ -> module_name
  in
  match (module_name, member) with
  | "builtin", m -> builtin_member_ty m
  | "mem", "Allocator" -> Some (Hir.Ty_named [ "mem"; "Allocator" ])
  | "io", "Reader" -> Some (Hir.Ty_named [ "io"; "Reader" ])
  | "io", "Writer" -> Some (Hir.Ty_named [ "io"; "Writer" ])
  | "io", "IoError" -> Some io_error
  | "mem", "AllocError" -> Some alloc_error
  | "io", ("stdin" | "stdout" | "stderr") ->
      Some (Hir.Ty_named [ "io"; "Writer" ])
  | "io", "sink" -> Some (fn_ty [] (Hir.Ty_named [ "io"; "Writer" ]))
  | "io", ("empty" | "zero") ->
      Some (fn_ty [] (Hir.Ty_named [ "io"; "Reader" ]))
  | "fmt", ("print" | "println" | "eprint" | "eprintln") ->
      Some
        (Hir.Ty_fn
           {
             Hir.params =
               [ param "template" Hir.Ty_str; rest_param "args" Hir.Ty_invalid ];
             ret = Hir.Ty_error_union (Hir.Ty_void, [ [ "io"; "IoError" ] ]);
             variadic = false;
             comptime_params = [];
           })
  | "fmt", ("write" | "writeln") ->
      Some
        (Hir.Ty_fn
           {
             Hir.params =
               [
                 param "bd" (Hir.Ty_named [ "backdrop"; "Backdrop" ]);
                 param "writer" (Hir.Ty_named [ "io"; "Writer" ]);
                 param "template" Hir.Ty_str;
                 rest_param "args" Hir.Ty_invalid;
               ];
             ret =
               Hir.Ty_error_union
                 ( Hir.Ty_void,
                   [ [ "io"; "IoError" ]; [ "backdrop"; "BackdropError" ] ] );
             variadic = false;
             comptime_params = [];
           })
  | "fmt", "buf_print" ->
      Some
        (Hir.Ty_fn
           {
             Hir.params =
               [
                 param "buf" slice_u8;
                 param "template" Hir.Ty_str;
                 rest_param "args" Hir.Ty_invalid;
               ];
             ret = Hir.Ty_error_union (Hir.Ty_str, [ [ "mem"; "AllocError" ] ]);
             variadic = false;
             comptime_params = [];
           })
  | "fmt", "frame_print" ->
      Some
        (Hir.Ty_fn
           {
             Hir.params =
               [ param "template" Hir.Ty_str; rest_param "args" Hir.Ty_invalid ];
             ret = Hir.Ty_str;
             variadic = false;
             comptime_params = [];
           })
  | "fmt", "alloc_print" ->
      Some
        (Hir.Ty_fn
           {
             Hir.params =
               [
                 param "alloc" (Hir.Ty_named [ "mem"; "Allocator" ]);
                 param "template" Hir.Ty_str;
                 rest_param "args" Hir.Ty_invalid;
               ];
             ret =
               Hir.Ty_error_union
                 ( Hir.Ty_named [ "collections"; "String" ],
                   [ [ "mem"; "AllocError" ] ] );
             variadic = false;
             comptime_params = [];
           })
  | "thread", "spawn" ->
      Some
        (fn_ty
           [ param "f" Hir.Ty_invalid; param "args" Hir.Ty_invalid ]
           (Hir.Ty_join_handle Hir.Ty_invalid))
  | "os", "errno" -> Some (fn_ty [] (Hir.Ty_int Hir.I32))
  | "thread", "scope" -> Some (fn_ty [ param "f" Hir.Ty_invalid ] Hir.Ty_void)
  | "backdrop", "Backdrop" -> Some (Hir.Ty_named [ "backdrop"; "Backdrop" ])
  | "backdrop", "CancelSource" ->
      Some (Hir.Ty_named [ "backdrop"; "CancelSource" ])
  | "backdrop", "OwnedBackdrop" ->
      Some (Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ])
  | "backdrop", "BackdropError" ->
      Some (Hir.Ty_named [ "backdrop"; "BackdropError" ])
  | "backdrop", "root" ->
      Some (fn_ty [] (Hir.Ty_named [ "backdrop"; "Backdrop" ]))
  | "backdrop", "with_cancel" ->
      (* Allocator-backed owned form: the node storage comes from
         the caller's allocator and is quarantined there until
         teardown; only the final OwnedBackdrop close cancels. *)
      Some
        (fn_ty
           [ param "alloc" (Hir.Ty_named [ "mem"; "Allocator" ]) ]
           (Hir.Ty_error_union
              ( Hir.Ty_tuple
                  [
                    Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ];
                    Hir.Ty_named [ "backdrop"; "CancelSource" ];
                  ],
                [ [ "mem"; "AllocError" ] ] )))
  | _ -> None

let method_ty ~struct_fields ctx ty name =
  match (ty, name) with
  | Hir.Ty_named [ "builtin"; "Os" ], "is_unix" -> Some (fn_ty [] Hir.Ty_bool)
  | Hir.Ty_join_handle inner, "join" ->
      Some
        (fn_ty [] (Hir.Ty_error_union (inner, [ [ "thread"; "PanicError" ] ])))
  | Hir.Ty_join_handle _, "detach" -> Some (fn_ty [] Hir.Ty_void)
  | Hir.Ty_named [ "backdrop"; "Backdrop" ], "child" ->
      Some (fn_ty [] (Hir.Ty_named [ "backdrop"; "Backdrop" ]))
  | Hir.Ty_named [ "backdrop"; "Backdrop" ], ("with_deadline" | "with_timeout")
    ->
      Some
        (fn_ty
           [ param "instant" (Hir.Ty_int Hir.I64) ]
           (Hir.Ty_named [ "backdrop"; "Backdrop" ]))
  | Hir.Ty_named [ "backdrop"; "Backdrop" ], "check" ->
      Some
        (fn_ty []
           (Hir.Ty_error_union (Hir.Ty_void, [ [ "backdrop"; "BackdropError" ] ])))
  | Hir.Ty_named [ "backdrop"; "Backdrop" ], "is_done" ->
      Some (fn_ty [] Hir.Ty_bool)
  | Hir.Ty_named [ "backdrop"; "CancelSource" ], ("close" | "cancel") ->
      Some (fn_ty [] Hir.Ty_void)
  | Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ], "clone" ->
      Some (fn_ty [] (Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ]))
  | Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ], "backdrop" ->
      Some (fn_ty [] (Hir.Ty_named [ "backdrop"; "Backdrop" ]))
  | Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ], "close" ->
      Some (fn_ty [] Hir.Ty_void)
  | Hir.Ty_slice _, "len" -> Some usize
  | Hir.Ty_array (Some n, _), "len" ->
      ignore n;
      Some usize
  | Hir.Ty_str, "len" -> Some usize
  | Hir.Ty_named path, _ -> (
      match struct_fields ctx path with
      | Some fields -> (
          match List.find_opt (fun f -> f.Hir.fname = name) fields with
          | Some f -> Some f.Hir.fty
          | None -> None)
      | None -> (
          (* Surface vtable shapes, matching stdlib/mem and
             stdlib/io, for contexts without loaded packages. *)
          let ctx_ty = Hir.Ty_pointer (Hir.Ty_int Hir.U8) in
          match (path, name) with
          | ( ([ "mem"; "Allocator" ] | [ "io"; "Reader" ] | [ "io"; "Writer" ]),
              "ctx" ) ->
              Some ctx_ty
          | [ "mem"; "Allocator" ], "alloc" ->
              Some
                (fn_ty
                   [
                     param "ctx" ctx_ty; param "len" usize; param "align" usize;
                   ]
                   (Hir.Ty_error_union
                      ( Hir.Ty_many_pointer (Hir.Ty_int Hir.U8),
                        [ [ "mem"; "AllocError" ] ] )))
          | [ "mem"; "Allocator" ], "resize" ->
              Some
                (fn_ty
                   [
                     param "ctx" ctx_ty;
                     param "buf" (Hir.Ty_many_pointer (Hir.Ty_int Hir.U8));
                     param "old" usize;
                     param "new" usize;
                     param "align" usize;
                   ]
                   Hir.Ty_bool)
          | [ "mem"; "Allocator" ], "remap" ->
              Some
                (fn_ty
                   [
                     param "ctx" ctx_ty;
                     param "buf" (Hir.Ty_many_pointer (Hir.Ty_int Hir.U8));
                     param "old" usize;
                     param "new" usize;
                     param "align" usize;
                   ]
                   (Hir.Ty_optional (Hir.Ty_many_pointer (Hir.Ty_int Hir.U8))))
          | [ "mem"; "Allocator" ], "free" ->
              Some
                (fn_ty
                   [
                     param "ctx" ctx_ty;
                     param "buf" (Hir.Ty_many_pointer (Hir.Ty_int Hir.U8));
                     param "len" usize;
                     param "align" usize;
                   ]
                   Hir.Ty_void)
          | [ "io"; "Reader" ], "read" ->
              Some
                (fn_ty
                   [
                     param "bd" (Hir.Ty_named [ "backdrop"; "Backdrop" ]);
                     param "buf" slice_u8;
                   ]
                   (Hir.Ty_error_union
                      ( usize,
                        [ [ "io"; "IoError" ]; [ "backdrop"; "BackdropError" ] ]
                      )))
          | [ "io"; "Writer" ], "write" ->
              Some
                (fn_ty
                   [
                     param "bd" (Hir.Ty_named [ "backdrop"; "Backdrop" ]);
                     param "data" const_slice_u8;
                   ]
                   (Hir.Ty_error_union
                      ( usize,
                        [ [ "io"; "IoError" ]; [ "backdrop"; "BackdropError" ] ]
                      )))
          | [ "io"; "Writer" ], "flush" ->
              Some
                (fn_ty
                   [ param "bd" (Hir.Ty_named [ "backdrop"; "Backdrop" ]) ]
                   (Hir.Ty_error_union
                      ( Hir.Ty_void,
                        [ [ "io"; "IoError" ]; [ "backdrop"; "BackdropError" ] ]
                      )))
          | _ -> None))
  | Hir.Ty_record fields, _ -> (
      match List.find_opt (fun (n, _, _) -> n = name) fields with
      | Some (_, t, _) -> Some t
      | None -> None)
  | _ -> None
