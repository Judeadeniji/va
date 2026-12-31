Optional pointers: `?*T` is null or a `*T` value. Unwrapping
gives the `*T`; `.?` on null panics. There are no pointers into
optionals: `&maybe.?` is rejected, and `null` is never a `*T`.

  $ cat > main.va <<'EOF'
  > struct Counter { pub n: i32 }
  > fn get(self: Counter): i32 { return self.n }
  > fn main(): i32 {
  >     var x: i32 = 42
  >     var p: ?*i32 = &x
  >     var q: ?*i32 = null
  >     if p == null { return 1 }
  >     if q != null { return 2 }
  >     if (p) |ptr| {
  >         if unsafe { *ptr } != 42 { return 3 }
  >     } else { return 4 }
  >     if unsafe { *p.? } != 42 { return 5 }
  >     var c: ?Counter = Counter { n: 42 }
  >     if c.?.get() != 42 { return 7 }
  >     var copied = c.?
  >     var copied_ptr = &copied
  >     if copied_ptr.n != 42 { return 8 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run --mode debug main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:4:12
    |
  4 |     var x: i32 = 42
    |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:5:9
    |
  5 |     var p: ?*i32 = &x
    |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:6:9
    |
  6 |     var q: ?*i32 = null
    |         ^
  warning[W0022]: `c` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:13:9
     |
  13 |     var c: ?Counter = Counter { n: 42 }
     |         ^
  warning[W0022]: `copied_ptr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:16:9
     |
  16 |     var copied_ptr = &copied
     |         ^^^^^^^^^^
  exit=42
  $ ../../src/main.exe run --mode release-safe main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:4:12
    |
  4 |     var x: i32 = 42
    |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:5:9
    |
  5 |     var p: ?*i32 = &x
    |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:6:9
    |
  6 |     var q: ?*i32 = null
    |         ^
  warning[W0022]: `c` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:13:9
     |
  13 |     var c: ?Counter = Counter { n: 42 }
     |         ^
  warning[W0022]: `copied_ptr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:16:9
     |
  16 |     var copied_ptr = &copied
     |         ^^^^^^^^^^
  exit=42
  $ ../../src/main.exe run --mode release-fast main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:4:12
    |
  4 |     var x: i32 = 42
    |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:5:9
    |
  5 |     var p: ?*i32 = &x
    |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:6:9
    |
  6 |     var q: ?*i32 = null
    |         ^
  warning[W0022]: `c` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:13:9
     |
  13 |     var c: ?Counter = Counter { n: 42 }
     |         ^
  warning[W0022]: `copied_ptr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:16:9
     |
  16 |     var copied_ptr = &copied
     |         ^^^^^^^^^^
  exit=42
  $ ../../src/main.exe run --mode release-small main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:4:12
    |
  4 |     var x: i32 = 42
    |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:5:9
    |
  5 |     var p: ?*i32 = &x
    |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
    --> main.va:6:9
    |
  6 |     var q: ?*i32 = null
    |         ^
  warning[W0022]: `c` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:13:9
     |
  13 |     var c: ?Counter = Counter { n: 42 }
     |         ^
  warning[W0022]: `copied_ptr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:16:9
     |
  16 |     var copied_ptr = &copied
     |         ^^^^^^^^^^
  exit=42

Unwrapping a null optional pointer panics:

  $ cat > null_unwrap.va <<'EOF'
  > fn main(): i32 {
  >     var p: ?*i32 = null
  >     return unsafe { *p.? }
  > }
  > EOF
  $ ../../src/main.exe run null_unwrap.va 2>/dev/null; echo exit=$?
  exit=101

No pointer into an optional payload, directly or through a field,
even in unsafe:

  $ cat > payload.va <<'EOF'
  > struct Big { pub a: i32, pub b: i32 }
  > fn main(): i32 {
  >     var u: ?Big = Big { a: 40, b: 2 }
  >     var p = &u.?
  >     u = null
  >     return p.a + p.b
  > }
  > EOF
  $ ../../src/main.exe check payload.va 2>&1 | grep -o 'no pointers into optionals'
  no pointers into optionals
  $ cat > payload_field.va <<'EOF'
  > struct Big { pub a: i32 }
  > struct Holder { pub maybe: ?Big }
  > fn main(): i32 {
  >     var h = Holder { maybe: Big { a: 1 } }
  >     var p = unsafe { &h.maybe.?.a }
  >     return unsafe { *p }
  > }
  > EOF
  $ ../../src/main.exe check payload_field.va 2>&1 | grep -o 'no pointers into optionals'
  no pointers into optionals

A pointer-receiver method would implicitly take the payload address:

  $ cat > payload_method.va <<'EOF'
  > struct Counter { pub n: i32 }
  > fn bump(self: *Counter): void { unsafe { (*self).n += 1 } }
  > fn main(): i32 {
  >     var c: ?Counter = Counter { n: 41 }
  >     c.?.bump()
  >     return c.?.n
  > }
  > EOF
  $ ../../src/main.exe check payload_method.va 2>&1 | grep -o 'no pointers into optionals'
  no pointers into optionals

`null` is never a plain pointer:

  $ cat > null_ptr.va <<'EOF'
  > fn main(): i32 {
  >     var p: *i32 = null
  >     return unsafe { *p }
  > }
  > EOF
  $ ../../src/main.exe check null_ptr.va 2>&1 | grep -o 'use `?[*]i32` instead of `[*]i32`'
  use `?*i32` instead of `*i32`

`?*T` is pointer-sized, with null as address 0. Nesting keeps a
tag, because the inner optional can itself be null:

  $ cat > niche.va <<'EOF'
  > const collections = @import("collections")
  > type OptPtr = ?*i32
  > struct Holder { pub p: ?*i32, pub n: i32 }
  > fn id(p: ?*i32): ?*i32 { return p }
  > fn main(): i32 {
  >     if @size_of(?*i32) != @size_of(*i32) { return 1 }
  >     if @align_of(?*i32) != @align_of(*i32) { return 2 }
  >     if @size_of(Holder) != 2 * @size_of(*i32) { return 3 }
  >     if @offset_of(Holder, n) != @size_of(*i32) { return 4 }
  >     if @size_of(??*i32) <= @size_of(?*i32) { return 5 }
  >     var x: i32 = 42
  >     var p: ?*i32 = &x
  >     var q: ?*i32 = null
  >     if id(p) != p || id(q) != null { return 6 }
  >     var nested: ??*i32 = p
  >     if nested == null || nested.? != p { return 7 }
  >     var nested_inner_null: ??*i32 = q
  >     if nested_inner_null == null || nested_inner_null.? != null { return 8 }
  >     var nested_null: ??*i32 = null
  >     if nested_null != null { return 9 }
  >     var arr: [2]?*i32 = [p, q]
  >     if arr[0] != p || arr[1] != null { return 10 }
  >     var buf: [2]?*i32 = [null, null]
  >     var xs: collections.List(OptPtr) = collections.List(OptPtr).on_buf(buf[0..2])
  >     _ = xs.push(&x)
  >     _ = xs.push(null)
  >     if xs.get(0).? != &x { return 11 }
  >     if xs.get(1).? != null { return 12 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run --mode debug niche.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> niche.va:11:12
     |
  11 |     var x: i32 = 42
     |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:12:9
     |
  12 |     var p: ?*i32 = &x
     |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:13:9
     |
  13 |     var q: ?*i32 = null
     |         ^
  warning[W0022]: `nested` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:15:9
     |
  15 |     var nested: ??*i32 = p
     |         ^^^^^^
  warning[W0022]: `nested_inner_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:17:9
     |
  17 |     var nested_inner_null: ??*i32 = q
     |         ^^^^^^^^^^^^^^^^^
  warning[W0022]: `nested_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:19:9
     |
  19 |     var nested_null: ??*i32 = null
     |         ^^^^^^^^^^^
  warning[W0022]: `arr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:21:9
     |
  21 |     var arr: [2]?*i32 = [p, q]
     |         ^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:23:9
     |
  23 |     var buf: [2]?*i32 = [null, null]
     |         ^^^
  exit=42
  $ ../../src/main.exe run --mode release-safe niche.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> niche.va:11:12
     |
  11 |     var x: i32 = 42
     |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:12:9
     |
  12 |     var p: ?*i32 = &x
     |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:13:9
     |
  13 |     var q: ?*i32 = null
     |         ^
  warning[W0022]: `nested` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:15:9
     |
  15 |     var nested: ??*i32 = p
     |         ^^^^^^
  warning[W0022]: `nested_inner_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:17:9
     |
  17 |     var nested_inner_null: ??*i32 = q
     |         ^^^^^^^^^^^^^^^^^
  warning[W0022]: `nested_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:19:9
     |
  19 |     var nested_null: ??*i32 = null
     |         ^^^^^^^^^^^
  warning[W0022]: `arr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:21:9
     |
  21 |     var arr: [2]?*i32 = [p, q]
     |         ^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:23:9
     |
  23 |     var buf: [2]?*i32 = [null, null]
     |         ^^^
  exit=42
  $ ../../src/main.exe run --mode release-fast niche.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> niche.va:11:12
     |
  11 |     var x: i32 = 42
     |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:12:9
     |
  12 |     var p: ?*i32 = &x
     |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:13:9
     |
  13 |     var q: ?*i32 = null
     |         ^
  warning[W0022]: `nested` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:15:9
     |
  15 |     var nested: ??*i32 = p
     |         ^^^^^^
  warning[W0022]: `nested_inner_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:17:9
     |
  17 |     var nested_inner_null: ??*i32 = q
     |         ^^^^^^^^^^^^^^^^^
  warning[W0022]: `nested_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:19:9
     |
  19 |     var nested_null: ??*i32 = null
     |         ^^^^^^^^^^^
  warning[W0022]: `arr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:21:9
     |
  21 |     var arr: [2]?*i32 = [p, q]
     |         ^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:23:9
     |
  23 |     var buf: [2]?*i32 = [null, null]
     |         ^^^
  exit=42
  $ ../../src/main.exe run --mode release-small niche.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> niche.va:11:12
     |
  11 |     var x: i32 = 42
     |            ^^^
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:12:9
     |
  12 |     var p: ?*i32 = &x
     |         ^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:13:9
     |
  13 |     var q: ?*i32 = null
     |         ^
  warning[W0022]: `nested` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:15:9
     |
  15 |     var nested: ??*i32 = p
     |         ^^^^^^
  warning[W0022]: `nested_inner_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:17:9
     |
  17 |     var nested_inner_null: ??*i32 = q
     |         ^^^^^^^^^^^^^^^^^
  warning[W0022]: `nested_null` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:19:9
     |
  19 |     var nested_null: ??*i32 = null
     |         ^^^^^^^^^^^
  warning[W0022]: `arr` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:21:9
     |
  21 |     var arr: [2]?*i32 = [p, q]
     |         ^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> niche.va:23:9
     |
  23 |     var buf: [2]?*i32 = [null, null]
     |         ^^^
  exit=42

C interop: an extern returning `?[*:0]u8` is a plain C pointer,
null when absent:

  $ cat > c_getenv.va <<'EOF'
  > extern "c" fn getenv(name: [*:0]u8): ?[*:0]u8
  > fn main(): i32 {
  >     if unsafe { getenv("PATH") } == null { return 1 }
  >     if unsafe { getenv("VA_DEFINITELY_MISSING_12345") } != null { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu c_getenv.va; echo exit=$?
  exit=42

No pointers into union or error-union payloads either: narrowing
does not make the payload place addressable, because assigning
another variant would leave the pointer reading stale storage.
The whole-union pointer and copying the payload out stay legal:

  $ cat > union_payload.va <<'EOF'
  > enum(error) E { Bad }
  > struct Inner { pub x: i32, pub y: i32 }
  > struct Big { pub inner: Inner, pub b: i32 }
  > fn main(): i32 {
  >     var u: Big | E = Big { inner: Inner { x: 40, y: 2 }, b: 0 }
  >     if @is_error(u) { return 1 }
  >     var p = &u.inner
  >     u = E.Bad
  >     return p.x + p.y
  > }
  > EOF
  $ ../../src/main.exe check union_payload.va 2>&1 | grep -o 'no pointers into unions'
  no pointers into unions
  $ cat > union_payload_field.va <<'EOF'
  > enum(error) E { Bad }
  > struct Inner { pub x: i32 }
  > struct Big { pub inner: Inner }
  > struct Holder { pub u: Big | E }
  > fn main(): i32 {
  >     var h = Holder { u: Big { inner: Inner { x: 42 } } }
  >     if @is_error(h.u) { return 1 }
  >     var p = unsafe { &h.u.inner }
  >     return p.x
  > }
  > EOF
  $ ../../src/main.exe check union_payload_field.va 2>&1 | grep -o 'no pointers into unions'
  no pointers into unions
  $ cat > union_payload_method.va <<'EOF'
  > enum(error) E { Bad }
  > struct Big { pub a: i32 }
  > fn bump(self: *Big): void { unsafe { (*self).a += 1 } }
  > fn main(): i32 {
  >     var u: Big | E = Big { a: 41 }
  >     if @is_error(u) { return 1 }
  >     u.bump()
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check union_payload_method.va 2>&1 | grep -o 'no pointers into unions'
  no pointers into unions
  $ cat > general_union_payload.va <<'EOF'
  > struct Big { pub a: i32, pub b: i32 }
  > fn main(): i32 {
  >     var u: Big | str = Big { a: 40, b: 2 }
  >     if u is Big {
  >         var p = &u.a
  >         u = "x"
  >         return unsafe { *p } + 2
  >     }
  >     return 1
  > }
  > EOF
  $ ../../src/main.exe check general_union_payload.va 2>&1 | grep -o 'no pointers into unions'
  no pointers into unions
  $ cat > union_copy_out.va <<'EOF'
  > enum(error) E { Bad }
  > struct Big { pub a: i32, pub b: i32 }
  > fn main(): i32 {
  >     var u: Big | E = Big { a: 40, b: 2 }
  >     var whole = &u
  >     _ = whole
  >     if @is_error(u) { return 1 }
  >     var copied = u
  >     var q = &copied
  >     return q.a + q.b
  > }
  > EOF
  $ ../../src/main.exe run --mode debug union_copy_out.va; echo exit=$?
  warning[W0022]: `whole` is declared with `var` but never changed; use `const` so readers know it stays put
    --> union_copy_out.va:5:9
    |
  5 |     var whole = &u
    |         ^^^^^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
    --> union_copy_out.va:9:9
    |
  9 |     var q = &copied
    |         ^
  exit=42
  $ ../../src/main.exe run --mode release-fast union_copy_out.va; echo exit=$?
  warning[W0022]: `whole` is declared with `var` but never changed; use `const` so readers know it stays put
    --> union_copy_out.va:5:9
    |
  5 |     var whole = &u
    |         ^^^^^
  warning[W0022]: `q` is declared with `var` but never changed; use `const` so readers know it stays put
    --> union_copy_out.va:9:9
    |
  9 |     var q = &copied
    |         ^
  exit=42
