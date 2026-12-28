val weak_mem_fns : string
val stack_guard_fns : Va_base.Target.t -> string
val alloc_fns : ?sanitize:string list -> Va_base.Target.t -> string
