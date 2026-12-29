open Va_base

let has_suffix ~suffix s =
  let sl = String.length suffix and pl = String.length s in
  pl >= sl && String.sub s (pl - sl) sl = suffix

let suffixes_for (t : Target.t) =
  let os = Target.os_to_string t.os and arch = Target.arch_to_string t.arch in
  let unix_suffixes =
    if Target.is_unix t.os then [ "_unix_" ^ arch ^ ".va"; "_unix.va" ] else []
  in
  [ "_" ^ os ^ "_" ^ arch ^ ".va"; "_" ^ os ^ ".va"; "_" ^ arch ^ ".va" ]
  @ unix_suffixes @ [ ".va" ]

let accepts (target : Target.t) path =
  let has suffix = has_suffix ~suffix path in
  let os_arch =
    List.concat_map
      (fun os ->
        List.map
          (fun arch ->
            ( "_" ^ Target.os_to_string os ^ "_" ^ Target.arch_to_string arch
              ^ ".va",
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
      (fun os -> ("_" ^ Target.os_to_string os ^ ".va", target.os = os))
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
  match
    List.find_map
      (fun (suffix, ok) -> if has suffix then Some ok else None)
      rules
  with
  | Some ok -> ok
  | None -> has ".va"

let filter (target : Target.t) paths = List.filter (accepts target) paths

type classification =
  | Generic
  | Targeted of { stem : string; selected : bool }
  | Near_miss of { stem : string; suggestion : string }
  | Not_va

let known_suffix_bodies =
  let os = List.map Target.os_to_string Target.all_os in
  let arch = List.map Target.arch_to_string Target.all_arch in
  os @ arch @ [ "unix" ]
  @ List.concat_map (fun o -> List.map (fun a -> o ^ "_" ^ a) arch) os
  @ List.map (fun a -> "unix_" ^ a) arch

let edit_distance a b =
  let la = String.length a and lb = String.length b in
  let prev = Array.init (lb + 1) (fun j -> j) in
  for i = 1 to la do
    let cur = Array.make (lb + 1) i in
    for j = 1 to lb do
      let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
      cur.(j) <- min (min (prev.(j) + 1) (cur.(j - 1) + 1)) (prev.(j - 1) + cost)
    done;
    Array.blit cur 0 prev 0 (lb + 1)
  done;
  prev.(lb)

let classify target path =
  let base = Filename.basename path in
  if not (has_suffix ~suffix:".va" base) then Not_va
  else
    let stem = String.sub base 0 (String.length base - 3) in
    let targeted =
      List.filter_map
        (fun body ->
          let suffix = "_" ^ body in
          if
            has_suffix ~suffix stem && String.length stem > String.length suffix
          then
            Some
              ( String.length body,
                String.sub stem 0 (String.length stem - String.length suffix),
                accepts target path )
          else None)
        known_suffix_bodies
      |> List.sort (fun (a, _, _) (b, _, _) -> compare b a)
    in
    match targeted with
    | (_, stem, selected) :: _ -> Targeted { stem; selected }
    | [] -> (
        (* A trailing component one or two edits from a known target
           word is almost certainly a misspelled suffix, not a generic
           file: warn instead of silently including it everywhere. *)
        let candidates =
          List.concat_map
            (fun body ->
              let rec splits i acc =
                if i >= String.length stem then acc
                else if stem.[i] = '_' && i > 0 then
                  let rest =
                    String.sub stem (i + 1) (String.length stem - i - 1)
                  in
                  splits (i + 1)
                    ((edit_distance rest body, String.sub stem 0 i, body) :: acc)
                else splits (i + 1) acc
              in
              splits 0 [])
            known_suffix_bodies
          |> List.filter (fun (d, _, body) ->
              d = 1 || (d = 2 && String.length body >= 4))
          |> List.sort (fun (a, _, _) (b, _, _) -> compare a b)
        in
        match candidates with
        | (_, stem, body) :: _ ->
            Near_miss { stem; suggestion = stem ^ "_" ^ body ^ ".va" }
        | [] -> Generic)
