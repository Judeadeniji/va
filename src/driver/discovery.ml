open Va_base

let has_suffix ~suffix s =
  let sl = String.length suffix and pl = String.length s in
  pl >= sl && String.sub s (pl - sl) sl = suffix

let suffixes_for (t : Target.t) =
  let os = Target.os_to_string t.os and arch = Target.arch_to_string t.arch in
  let unix_suffixes =
    if Target.is_unix t.os then
      [ "_unix_" ^ arch ^ ".va"; "_unix.va" ]
    else []
  in
  [
    "_" ^ os ^ "_" ^ arch ^ ".va";
    "_" ^ os ^ ".va";
    "_" ^ arch ^ ".va";
  ]
  @ unix_suffixes @ [ ".va" ]

let accepts (target : Target.t) path =
  let has suffix = has_suffix ~suffix path in
  let os_arch =
    List.concat_map
      (fun os ->
        List.map
          (fun arch ->
            ( "_" ^ Target.os_to_string os ^ "_"
              ^ Target.arch_to_string arch ^ ".va",
              target.os = os && target.arch = arch ))
          Target.all_arch)
      Target.all_os
  in
  let unix_arch =
    List.map
      (fun arch ->
        ( "_unix_" ^ Target.arch_to_string arch ^ ".va",
          Target.is_unix target.os && target.arch = arch ))
      Target.all_arch
  in
  let os_only =
    List.map
      (fun os ->
        ("_" ^ Target.os_to_string os ^ ".va", target.os = os))
      Target.all_os
  in
  let arch_only =
    List.map
      (fun arch ->
        ("_" ^ Target.arch_to_string arch ^ ".va", target.arch = arch))
      Target.all_arch
  in
  let rules =
    os_arch @ unix_arch @ os_only
    @ [ ("_unix.va", Target.is_unix target.os) ]
    @ arch_only
  in
  match List.find_map (fun (suffix, ok) -> if has suffix then Some ok else None) rules with
  | Some ok -> ok
  | None -> has ".va"

let filter (target : Target.t) paths =
  List.filter (accepts target) paths
