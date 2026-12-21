type file_id = int

type t = {
  file_id : file_id;
  start_off : int;
  end_off : int;
}

let dummy = { file_id = -1; start_off = 0; end_off = 0 }

let make ?(file_id = 0) start_off end_off =
  let start_off = max 0 start_off in
  let end_off = max start_off end_off in
  { file_id; start_off; end_off }

let show s =
  if s.file_id < 0 then "dummy"
  else Printf.sprintf "f%d:%d..%d" s.file_id s.start_off s.end_off
