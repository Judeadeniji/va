# Known issues

Tracked separately from feature work. Each entry states the symptom,
a reproduction, and what is known about the cause.

## llc crashes on a 64K stack array in main

Status: open, reproduced 2026-12-29.

```va
fn main(): i32 {
    var buf: [65536]u8
    buf[65535] = 42
    return i32(buf[65535])
}
```

`va build` on this program makes LLVM's `llc` terminate by signal
(SelectionDAG, probe-stack interaction) instead of producing a
binary. Smaller stack arrays work; the mem-routine tests use 8192
bytes. The failure is in machine-code generation for the large
stack frame, not in type checking: `va check` accepts the program.
Until fixed, keep single stack arrays well under 64K or allocate
through an explicit allocator.
