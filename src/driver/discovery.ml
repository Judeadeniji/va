open Va_base
let suffixes_for (t : Target.t) =
  let os = Target.os_to_string t.os and arch = Target.arch_to_string t.arch in
  [
    "_" ^ os ^ "_" ^ arch ^ ".va";
    "_" ^ os ^ ".va";
    "_" ^ arch ^ ".va";
    "_unix_" ^ arch ^ ".va";
    "_unix.va";
    ".va";
  ]

let accepts target path =
  List.exists
    (fun suffix ->
      let sl = String.length suffix and pl = String.length path in
      pl >= sl && String.sub path (pl - sl) sl = suffix)
    (suffixes_for target)
