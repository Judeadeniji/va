val weak_mem_fns : string
val weak_str_fns : int -> string
val stack_guard_fns : Va_base.Target.t -> string
val alloc_fns : ?sanitize:string list -> Va_base.Target.t -> string
