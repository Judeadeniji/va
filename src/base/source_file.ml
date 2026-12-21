type t = {
  id : Span.file_id;
  path : string;
}

let make ?(id = 0) path = { id; path }

let show f = Printf.sprintf "f%d:%s" f.id f.path
