(* The explain registry: one long-form entry per diagnostic code,
   printed by [va explain <code>]. *)

let registry =
  [
    ( "E0000",
      "Something is wrong with this code. The message above says what to \
       change." );
    ( "E0100",
      "This character cannot appear here. Remove it, or check for a typo." );
    ( "E0101",
      "This is not VA syntax. The message above shows the VA spelling to use \
       instead." );
    ( "E0102",
      "This string or comment is never closed. Add the closing quote or \
       comment marker." );
    ( "E0103",
      "This literal is not written correctly. Check its spelling against the \
       examples in the message above." );
    ( "E0104",
      "This escape sequence is not recognised. Common escapes are backslash-n \
       for newline, backslash-t for tab, and backslash-backslash for a \
       backslash." );
    ( "E0105",
      "This number is not written correctly. Remove stray letters, or check \
       the base prefix (0x, 0o, 0b)." );
    ( "E0106",
      "A character literal holds exactly one character, for example 'a'. Use a \
       string with double quotes for longer text." );
    ( "E0107",
      "The compiler could not read this part of the file. Check for stray \
       characters or an unclosed string or comment." );
    ( "E0108",
      "Something else was expected here. The message above says what belongs \
       in this spot." );
    ( "E0109",
      "A declaration or statement was expected here, for example `fn main() { \
       ... }` or `const x = 42`." );
    ( "E0110",
      "Generic types like `Box<T>` are not supported. Use a type function \
       instead, for example `fn Box(T: type): type` returning a struct, then \
       `const IntBox = Box(i32)`." );
    ( "E0322",
      "This type function or compile-time value is not valid. The message \
       above shows the supported form, for example `fn List(T: type): type` \
       with no `comptime` keyword, because a `type` is always known at compile \
       time." );
    ( "E0111",
      "An expression was expected here, for example a value like `42`, a name, \
       or a call like `f(x)`." );
    ( "E0112",
      "Statements end at the newline. Put the next statement on its own line; \
       VA does not use semicolons." );
    ( "E0113",
      "Only declarations belong at the top level of a file. Move statements \
       inside a function, for example `fn main() { ... }`." );
    ( "E0115",
      "That keyword is not VA syntax. The message above shows what to write \
       instead." );
    ( "E0116",
      "A slice type is `[]T` for a mutable view or `[]const T` for a read-only \
       view. A `[]T` can be passed where `[]const T` is expected, never the \
       other way round." );
    ( "E0117",
      "A pattern was expected here, for example a name, `_`, or `Shape.Circle` \
       in a switch arm." );
    ( "E0118",
      "A name was expected here. Names start with a letter or underscore and \
       contain letters, digits, and underscores." );
    ( "E0119",
      "This attribute is not written correctly. Attributes look like `#[name]` \
       or `#[name(argument)]` before a declaration." );
    ( "E0120",
      "This declaration is not written correctly. The message above points at \
       the part to fix." );
    ( "E0121",
      "The compiler could not make sense of this code and skipped ahead. Fix \
       the first error reported in this area; later ones may disappear." );
    ( "E0200",
      "This name is not defined here. Check the spelling, or declare it before \
       this point." );
    ( "E0201",
      "This name is already defined. Rename one of them, or remove the \
       duplicate." );
    ( "E0202",
      "That module has no member with this name. Check the spelling against \
       what the module declares with `pub`." );
    ( "E0203",
      "This name cannot be used here. The message above explains why and what \
       to write instead." );
    ( "E0300",
      "These types do not match. The message above shows the expected and \
       actual types; convert explicitly, for example `i64(x)`, if that is what \
       you meant." );
    ( "E0301",
      "This value cannot be called or used that way. Check that it is a \
       function, and that you are not calling a plain value." );
    ( "E0302",
      "Wrong number of arguments. Compare the call with the function \
       declaration and add or remove arguments to match." );
    ( "E0303",
      "An argument has the wrong type. The message above shows what was \
       expected; convert it explicitly if needed, for example `i64(x)`." );
    ( "E0304",
      "This field or variant does not exist. Check the spelling against the \
       type declaration." );
    ( "E0305",
      "This operation does not work on this type. The message above says which \
       types it works on." );
    ( "E0306",
      "This number is too large or too small for its type. Use a wider type, \
       for example `i64` instead of `i32`, or a smaller value." );
    ( "E0308",
      "These types do not match. The message above shows the expected and \
       actual types; convert explicitly if that is what you meant." );
    ( "E0307",
      "You cannot assign to this. Only `var` bindings, fields of mutable \
       values, and elements of mutable slices can be assigned to." );
    ( "E0310",
      "The `?` operator only works on a value that can fail, inside a function \
       that can return that same error. Check both sides." );
    ( "E0311",
      "This optional value may be `null`. Handle both cases, for example with \
       `if (x) |value| { ... }` or a fallback `x || default`." );
    ( "E0312",
      "This switch does not cover every case, or an arm is wrong. Add the \
       missing arms named above, or an `else` arm." );
    ( "E0313",
      "This conversion is not allowed. The message above says which \
       conversions exist between these types." );
    ( "E0314",
      "This type contains itself by value, so it would need infinite space. \
       Break the cycle with a pointer `*T` or a slice `[]T`." );
    ( "E0315",
      "This control flow is not allowed here. The message above says where \
       `return`, `break`, and `continue` may appear, and what `main` must look \
       like." );
    ( "E0316",
      "This name appears twice in the same declaration. Remove or rename the \
       duplicate." );
    ( "E0317",
      "This compiler intrinsic is used incorrectly. The message above shows \
       the correct form, for example `@size_of(i32)`." );
    ( "E0318",
      "This format string does not match its arguments. Check that every \
       placeholder has a matching argument of a compatible type." );
    ( "E0319",
      "This method call does not work. Check the receiver type and that a \
       function with that name takes it as the first parameter." );
    ( "E0320",
      "This return value does not match what the function promises to return. \
       Change the value or the declared return type." );
    ( "E0321",
      "This code does not type-check. The message above explains the mismatch \
       and how to fix it." );
    ( "E0324",
      "This method definition or method call does not follow the owner        \
       rules. A generic owner declares its parameters in the head, for        \
       example `fn List(T: type).push(self: *List(T), value: T)`, the        \
       receiver repeats the owner, and a specialization such as        `fn \
       Box(u8).get(self: Box(u8))` keeps the generic signature exactly.        \
       The message above names the part to change." );
    ( "E0400",
      "This operation is unsafe, so it is only allowed inside an `unsafe { ... \
       }` block. Wrap it if you have checked it is safe, or use a safe \
       alternative." );
    ( "E0500",
      "This value might be read before it is set on some path. Give it a \
       starting value, for example `var x: i32 = 0`." );
    ( "E0501",
      "This handle must be finished with exactly once, for example by calling \
       `join()` or `close()`. It is currently dropped, overwritten, or stored \
       where it can be forgotten." );
    ( "E0502",
      "This handle was already finished with, so it cannot be used again. Keep \
       a copy of the result instead." );
    ( "E0503",
      "This code can never run because control flow never reaches it. Remove \
       it, or fix the condition or return above it." );
    ( "E0510",
      "This value points into the current function call, so it would dangle \
       after the function returns. Return a copy, or allocate it with an \
       allocator that outlives the call." );
    ( "E0511",
      "A backdrop.Backdrop view is frame-bound: it may live in a local, be \
       passed down to callees, and be handed to thread.scope children, but it \
       cannot be returned, stored, captured, or sent to another thread. Store \
       and send a backdrop.OwnedBackdrop instead, and derive the view with \
       owned.backdrop() where it is used." );
    ( "E0512",
      "This value would outlive the storage it points into. Return a copy, or \
       allocate it somewhere that lives longer." );
    ( "E0513",
      "This needs a hosted runtime (an operating system underneath), so \
       it        cannot be used in a freestanding build. Remove the hosted \
       import, or        drop `--freestanding`." );
    ( "E0514",
      "This value cannot cross to another thread in safe code, because        \
       another thread could write the storage behind it at the same        \
       time. Copy the data into the child, share it through a        \
       synchronized type, or wrap the spawn in an unsafe block if you        \
       have arranged the synchronization yourself." );
    ( "E0515",
      "This value is not allowed in a synchronization primitive here,        \
       because mutable storage would be reachable from it across \
       threads.        Copy plain data in, or restructure so no mutable \
       storage is        reachable from the value." );
    ( "E0516",
      "This method breaks a #[synchronized] type: the compiler cannot        \
       prove every operation reachable in safe code is internally        \
       synchronized, so the type cannot cross threads until the method        \
       is fixed. Keep fields private, return no pointer, slice, or        \
       reference into internal state, and touch shared state only        \
       through synchronized operations." );
    ( "E0517",
      "This container form cannot preserve the obligation to finish each \
       handle it holds exactly once. An owning container, mutex, rwlock, or \
       channel admits a must-consume element with a receiver-only finisher and \
       finishes every remaining element at teardown. A handle retained in an \
       optional or error union, an unannotated aggregate containing a handle, \
       a handle under a slice, a must-consume map key, a handle in fixed \
       storage, and a handle payload that is copied out on read stay rejected, \
       as do operations that copy an admitted element out while the container \
       keeps it. Store the handle itself as the element, annotate the \
       aggregate with a finisher, or keep each handle in its own named binding \
       and finish it explicitly." );
    ( "E0518",
      "This handle cannot be stored or moved there yet, because the obligation \
       to finish it exactly once could be lost: it could be forgotten, left \
       queued or unclosed when an operation fails, or copied out and finished \
       twice. Keep it in its own named binding, extract it immediately with \
       `?` or `switch`, and finish it explicitly. A file, stream, or child may \
       be passed or captured into `thread.spawn`, where generated cleanup \
       finishes it if starting the child fails; it cannot be returned from a \
       child, queued in a channel, shared across parallel workers, or kept \
       under a slice or pointer." );
    ( "E0519",
      "An allocator view taken from this owner points at this binding, so the \
       owner cannot move while the view may still be used. Finish the owner \
       here with `unsafe { owner.deinit() }` after the view's last use, or \
       move the owner before taking the view." );
    ( "E0520",
      "This #[must_consume] declaration is malformed. Write it as \
       #[must_consume(using = [close])], listing at least one method that \
       finishes the value, each name once." );
    ( "E0521",
      "A method listed in #[must_consume(using = [...])] does not exist as a \
       method on that type in its defining module. Define the finisher with \
       the type, or list a method that exists." );
    ( "E0522",
      "A method listed in #[must_consume(using = [...])] cannot finish this \
       type: its receiver must be self: T or self: *T for the annotated type, \
       for every instantiation of a generic type." );
    ( "E0523",
      "#[must_consume] can only be declared on a struct, an enum, or a type \
       function returning one. An alias is another name for the original type, \
       so declare it where that type is defined." );
    ( "W0503",
      "This code can never run because control flow never reaches it. Remove \
       it, or fix the condition or return above it." );
    ( "W0002",
      "This is marked deprecated, meaning it still works but should not be \
       used in new code. Follow the replacement named in the warning, or add \
       #[allow(deprecated)] above the function if you must keep using it." );
    ( "W0004",
      "This assigned value is overwritten before anything reads it. \
       Remove        the assignment, or read the value before replacing it." );
    ( "W0005",
      "This condition always has the same outcome, or an earlier check        \
       already settled it. Remove the redundant check or fix the condition." );
    ( "W0006",
      "This binding shadows an outer binding with the same name, so \
       reads        below refer to the inner one. Rename one of them." );
    ( "W0007",
      "These branches do exactly the same thing, so the choice between        \
       them has no effect. Merge them or fix one branch." );
    ( "W0008",
      "This switch arm can never match because an earlier arm covers \
       every        value it matches. Remove it or narrow the earlier arm." );
    ( "W0009",
      "Assigning a variable to itself does nothing. Remove the assignment." );
    ( "W0010",
      "Nothing in this loop body can change the condition or leave the        \
       loop, so it either never runs or never ends. Change the \
       condition        variable, or add a break." );
    ( "W0011",
      "A defer inside a loop registers another deferred call on every        \
       iteration, and all of them run when the function returns. Move \
       it        out of the loop if that is not intended." );
    ( "W0012",
      "This cast converts a value to the type it already has, so it does \
       nothing. Remove the cast and use the value directly, or fix the type if \
       a conversion was intended." );
    ( "W0003",
      "This method uses the old name-prefixed definition. Define it        \
       owner-qualified, for example `pub fn Owner.method(self: Owner)`, \
       or        run `va check --fix` for an unambiguous conversion." );
    ( "W0013",
      "Comparing a value with itself always has the same outcome, \
       except        the NaN test `x != x`. Fix one side, or use \
       `math.is_nan(x)`. This        is an error by default; \
       #[allow(self_comparison)] suppresses it." );
    ( "W0014",
      "The same pure condition operand is checked twice, so the second        \
       check cannot change the outcome. Remove the duplicate. This is \
       an        error by default; #[allow(duplicate_condition)] suppresses \
       it." );
    ( "W0015",
      "This operation is the identity: it returns its operand \
       unchanged,        like `x * 1`, `x == true`, or `!!x`. Remove it. \
       Adding 0 is only        flagged for a known integer, because float -0.0 \
       + 0 is +0.0." );
    ( "W0016",
      "This value is computed and thrown away, and computing it has no        \
       other effect. Use the value or remove the expression." );
    ( "W0017",
      "Floats are rounded, so exact equality usually fails for computed        \
       values. Compare against a tolerance, or use `math.is_nan(x)` for \
       a        NaN test. Comparing against exact 0 is not flagged." );
    ( "W0018",
      "This block is empty. Remove it, or write the code it was meant \
       to        hold." );
    ( "W0019",
      "A bare `return` as the last statement does nothing: in a function       \
       that returns nothing it is redundant, and in a function that           \
       returns success or an error, falling off the end already returns       \
       success. Remove it." );
    ( "W0020",
      "The branch above always leaves, so the `else` is not needed. \
       Move        its code after the `if` and drop the `else`." );
    ( "W0021",
      "An `if` whose only statement is another `if` can be one `if` \
       with        the conditions joined by `&&`." );
    ( "W0022",
      "This `var` is never changed after it is declared. Use `const` so        \
       readers know it stays put." );
    ( "W0023",
      "This type annotation only repeats what the initializer already        \
       says. Remove it. A literal initializer is not flagged: `var sum: i32 = \
       0` pins the type on purpose." );
    ( "W0024",
      "`pub` here does nothing because nothing outside can name the        \
       declaration. Remove `pub`, or widen the enclosing declaration." );
    ( "W0025",
      "Nothing in this `unsafe` block needs `unsafe`, or it is already        \
       inside one. Remove it so genuinely unsafe code stands out." );
    ( "W0026",
      "Imports belong at the top of the file, where the module's        \
       dependencies are visible in one place. Move this import there." );
    ( "W0027",
      "This name does not follow the naming conventions this package \
       opted        into: snake_case for functions, variables, parameters, and \
       fields,        CamelCase for types and variants, SCREAMING_SNAKE_CASE \
       for constants.        Rename it, or allow the naming lint for this \
       declaration." );
    ( "W0028",
      "This #[allow(...)] suppresses nothing, so it only hides future        \
       warnings. Remove it, or fix the name it was meant to allow." );
    ( "E0323",
      "This #[allow(...)] names a warning family that does not exist, so \
       it        would suppress nothing. Check the spelling against the family \
       names        in the message above." );
    ( "W0001",
      "This is declared but never used. Remove it, or rename it with a leading \
       underscore like `_x` if it is intentional." );
  ]
