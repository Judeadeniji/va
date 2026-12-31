# 0103 Method owner binders and specialization

Status: Accepted (method-self design, 2026-12-31)

Generic owners declare type parameters as binders in the head:
`pub fn List(T: type).get(self: *List(T)): T`. The binder is in scope
for the whole definition and is never retyped in the parameter list.
Binders nest (`Pair(Box(T: type), B: type)`); a bare head argument is
concrete and specializes that instantiation. The most specific
matching definition wins, independent of definition order. A
specialization keeps the generic signature exactly, including
parameter names, receiver form, `unsafe`, and visibility; only the
body may differ. Overlapping heads where neither is more specific are
a definition error. An alias shares the method set by identity, and a
receiver method defined on an alias that collides with the underlying
type's method is a duplicate, not a specialization.

The old spelling `List(T).get(T: type, ...)` is an error detected
before resolution, and `va check --fix` moves the parameter into the
head. Method-introduced type parameters are inferred from argument
values and the expected type; type arguments are not passed at method
call sites. Pointer receivers require a mutable place: `const`
bindings and temporaries are errors. Orphan methods across packages
are forbidden; in-package methods may live apart from the type.
Primitive and enum receivers are supported, records keep
plain-function sugar, and union owners are held. Variadic methods and
a callable field sharing a method's name are definition errors.
Comptime value binders such as `Arr(N: usize)` are deferred with a
diagnostic until value parameters exist.

This supersedes the generic-owner spelling in decision 0092; the
owner-qualified model itself is unchanged.
