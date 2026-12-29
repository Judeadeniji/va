# Structs, enums, methods, visibility, namespaces

## Structs

```va
struct Point { pub x: i32, pub y: i32 }

fn sum(p: Point): i32 {
  return p.x + p.y
}

fn main(): i32 {
  const p = Point { x: 40, y: 2 }
  return sum(p)
}
```

Fields are private by default. `pub` is per field, so you control exactly
what other modules can touch. Layout is fields in declaration order with
natural alignment; C interop needs an explicit layout attribute.

## Methods

A method is a function whose first parameter is named `self`. Call it with
dot syntax:

```va
struct Point { pub x: i32, pub y: i32 }

fn sum(self: *Point): i32 {
  return self.x + self.y
}

fn main(): i32 {
  var p = Point { x: 40, y: 2 }
  return p.sum()
}
```

There are no classes, no inheritance, and no implicit dynamic dispatch.
Interfaces are explicit values: a type satisfies one by providing matching
functions and constructing the interface value.

## Enums

Enums are sum types. Variants may carry payloads, and `switch` over an enum
must be exhaustive (chapter 3). Enum values do not convert to integers
implicitly. Error sets are `enum(error)` (chapter 4).

## Visibility and namespaces

`pub` exports an item from its module. `pub(package)` limits it to the
package. Types and values live in separate namespaces, so a type and a value
may share a name without shadowing bugs.

No user generics in this version: generic type parameters are rejected with
a clear diagnostic. Built-in parameterized forms such as `?T`, `[]T`,
`T | E`, and `thread.JoinHandle(T)` are the exception.
