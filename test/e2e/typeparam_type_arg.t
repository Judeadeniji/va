Regression: a type parameter passed as a type argument to another
type function, where the callee returns a type-function struct and
the result is bound to a local. Receiver-type inference for the
binding resolved the call's type arguments with an empty
substitution, instantiating Norm(T, I) with the outer template's
unsubstituted parameters and failing with unknown type `I`. This is
the exact minimal repro, pinned by name.

  $ cat > typeparam_type_arg_repro.va <<'EOF'
  > fn Norm(T: type, I: type): type {
  >     return struct { m: I, e: i32 }
  > }
  > fn norm_from_float(T: type, I: type, x: T): Norm(T, I) {
  >     return { m: I(1), e: 0 }
  > }
  > fn outer(T: type, I: type, x: T): T {
  >     const nx = norm_from_float(T, I, x)
  >     if nx.e == 0 { return x }
  >     return x
  > }
  > pub fn main(): i32 {
  >     if outer(f64, u64, 1.5) > 1.0 { return 42 }
  >     return 7
  > }
  > EOF
  $ ../../src/main.exe run typeparam_type_arg_repro.va; echo "exit=$?"
  exit=42

Variants: annotated local with reassignment, member access on the
result, a chained associated-constructor method call
Box(T).make(value).get(), and a nested type-function argument
Box(Norm(T, I)).

  $ cat > typeparam_type_arg_variants.va <<'EOF'
  > fn Norm(T: type, I: type): type {
  >     return struct { m: I, e: i32 }
  > }
  > fn norm_from_float(T: type, I: type, x: T): Norm(T, I) {
  >     return { m: I(1), e: 0 }
  > }
  > fn Box(T: type): type {
  >     return struct { value: T }
  > }
  > pub fn Box(T).make(T: type, value: T): Box(T) {
  >     const B = Box(T)
  >     return B { value: value }
  > }
  > pub fn Box(T).get(T: type, self: Box(T)): T {
  >     return self.value
  > }
  > fn outer(T: type, I: type, x: T): T {
  >     const nx = norm_from_float(T, I, x)
  >     if nx.e == 0 { return x }
  >     return x
  > }
  > fn annotated(T: type, I: type, x: T): T {
  >     var nx: Norm(T, I) = norm_from_float(T, I, x)
  >     if nx.e == 0 { return x }
  >     nx = norm_from_float(T, I, x)
  >     if nx.m == I(1) { return x }
  >     return x
  > }
  > fn chained(T: type, value: T): T {
  >     return Box(T).make(value).get()
  > }
  > fn nested(T: type, I: type, x: T): T {
  >     const b = Box(Norm(T, I)).make(norm_from_float(T, I, x))
  >     if b.value.e == 0 { return x }
  >     return x
  > }
  > pub fn main(): i32 {
  >     if outer(f64, u64, 1.5) > 1.0 && annotated(f64, u64, 2.5) > 2.0 && chained(i32, 3) == 3 && nested(f64, u64, 4.5) > 4.0 { return 42 }
  >     return 7
  > }
  > EOF
  $ ../../src/main.exe run typeparam_type_arg_variants.va; echo "exit=$?"
  exit=42

An associated constructor that returns a tuple, not the owner type,
still gives the tuple elements their method types
(Channel(T).init_page returning [Sender(T), Receiver(T)]):

  $ cat > assoc_tuple.va <<'EOF'
  > pub fn Box(T: type): type {
  >     return struct { pub value: T }
  > }
  > pub fn Box(T).get(T: type, self: Box(T)): T { return self.value }
  > pub fn Pair(T: type): type {
  >     return struct { pub value: T }
  > }
  > pub fn Pair(T).make(T: type, v: T): [Box(T), Pair(T)] {
  >     const B: type = Box(T)
  >     const P: type = Pair(T)
  >     return [B { value: v }, P { value: v }]
  > }
  > pub fn Pair(T).get(T: type, self: Pair(T)): T { return self.value }
  > fn main(): i32 {
  >     const pair = Pair(i64).make(42)
  >     const a = pair.0
  >     const b = pair.1
  >     if a.get() != 42 { return 1 }
  >     if b.get() != 42 { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run assoc_tuple.va; echo "exit=$?"
  exit=42
