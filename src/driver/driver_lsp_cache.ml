(* Bounded least-recently-used cache for language-server analysis.

   The caches it replaces cleared themselves whole when they passed a
   size threshold: opening enough files evicted the standard
   library's lowered modules along with everything else, and the
   next keystroke paid to lower them again. Here a hit marks the
   entry recent, and storing past the cap evicts only the least
   recently used entries, so hot dependency entries survive while
   one-off document entries cycle out. The cap is also the memory
   bound: a long session cannot retain every analysis it ever ran. *)

type ('k, 'v) t = {
  cap : int;
  table : ('k, 'v) Hashtbl.t;
  order : 'k list ref; (* most recently used first *)
}

let create ~cap = { cap; table = Hashtbl.create 64; order = ref [] }
let length cache = Hashtbl.length cache.table

let touch cache key =
  cache.order := key :: List.filter (fun k -> k <> key) !(cache.order)

let find_opt cache key =
  match Hashtbl.find_opt cache.table key with
  | Some value ->
      touch cache key;
      Some value
  | None -> None

let replace cache key value =
  Hashtbl.replace cache.table key value;
  touch cache key;
  let rec evict order =
    if Hashtbl.length cache.table <= cache.cap then order
    else
      match List.rev order with
      | [] -> order
      | oldest :: rest_rev ->
          Hashtbl.remove cache.table oldest;
          evict (List.rev rest_rev)
  in
  cache.order := evict !(cache.order)

let clear cache =
  Hashtbl.clear cache.table;
  cache.order := []

let remove_where cache predicate =
  let kept =
    List.filter
      (fun key ->
        if predicate key then (
          Hashtbl.remove cache.table key;
          false)
        else true)
      !(cache.order)
  in
  cache.order := kept
