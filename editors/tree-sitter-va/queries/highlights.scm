; Highlight queries for VA.
;
; Types and switch patterns share the expression grammar, so type
; highlighting keys off position: the type, return_type, and
; backing_type fields, applied type names, and scoped type paths.
; The enum keyword, the error qualifier, and the enum name are
; three separate captures, matching the VS Code extension.

; Comments
(comment) @comment
(block_comment) @comment
(doc_comment) @comment.documentation
(doc_block_comment) @comment.documentation
(shebang) @comment

; Literals
(integer_literal) @number
(float_literal) @number.float
(char_literal) @character
(string_literal) @string
(raw_string_literal) @string
(fenced_string_literal) @string
(escape_sequence) @string.escape
(format_placeholder) @string.special
(true) @boolean
(false) @boolean
(null) @constant.builtin
(unreachable) @keyword.exception
(wildcard_pattern) @variable.builtin

; Keywords
[
  "fn"
  "struct"
  "enum"
  "type"
  "const"
  "var"
  "comptime"
  "extern"
  "unsafe"
  "asm"
  "test"
  "bench"
] @keyword.declaration

[
  "if"
  "else"
  "switch"
  "case"
  "for"
  "while"
  "in"
  "is"
] @keyword.conditional

[
  "return"
  "break"
  "continue"
  "defer"
  "errdefer"
] @keyword.return

(visibility_modifier) @keyword.modifier

; The error in enum(error) IoError is a modifier, distinct from the
; enum keyword above and from the type name below.
(enum_declaration
  qualifier: "error" @keyword.modifier)

; The universal error type and error values.
(error_expression
  "error" @type.builtin)

; Types by position
(type_identifier) @type
(scoped_type_identifier
  name: (_) @type)
(applied_type
  name: (_) @type)
(parameter
  type: (identifier) @type)
(field_declaration
  type: (identifier) @type)
(binding_declaration
  type: (identifier) @type)
(type_alias_declaration
  type: (identifier) @type)
(function_declaration
  return_type: (identifier) @type)
(extern_function_declaration
  return_type: (identifier) @type)
(closure_expression
  return_type: (identifier) @type)
(enum_declaration
  backing_type: (identifier) @type)
(union_type
  left: (identifier) @type
  right: (identifier) @type)
(type_unary_expression
  argument: (identifier) @type)
(slice_type
  element: (identifier) @type)
(many_pointer_type
  element: (identifier) @type)
(sentinel_pointer_type
  element: (identifier) @type)
(array_type
  element: (identifier) @type)
(is_expression
  right: (identifier) @type)

; Built-in types wherever they appear in type position.
((identifier) @type.builtin
  (#match? @type.builtin
    "^(i8|i16|i32|i64|i128|isize|u8|u16|u32|u64|u128|usize|f16|f32|f64|bool|char|str|void|never|type)$"))

; Declaration names
(function_declaration
  name: (_) @function)
(extern_function_declaration
  name: (_) @function)
(struct_declaration
  name: (_) @type)
(enum_declaration
  name: (_) @type)
(type_alias_declaration
  name: (_) @type)
(variant_declaration
  name: (_) @constructor)
(test_declaration
  name: (string_literal) @string.special)

; Enum variants and error members in use: a capitalized field is a
; variant, a lowercase field is a field or method.
(variant_identifier) @constructor
(shorthand_variant
  name: (_) @constructor)
((field_expression
  field: (identifier) @constructor)
  (#match? @constructor "^[A-Z]"))
(scoped_type_identifier
  name: (variant_identifier) @constructor)
; Color.Green: the variant lexes as a type name, so key off the
; capitalized scope to tell it from mem.Allocator.
(field_expression
  argument: (type_identifier)
  field: (type_identifier) @constructor)

; Fields, parameters, and bindings
(field_declaration
  name: (identifier) @variable.member)
(record_field
  name: (identifier) @variable.member)
(pattern_field
  name: (identifier) @variable.member)
(argument
  name: (identifier) @variable.parameter)
(parameter
  name: (identifier) @variable.parameter)
(parameter
  name: (type_identifier) @type.parameter)
(capture
  name: (identifier) @variable.parameter)
(binding_declaration
  pattern: (identifier) @variable)
(binding_declaration
  pattern: (type_identifier) @constant)
(for_statement
  pattern: (identifier) @variable)
(label
  (identifier) @label)

; Calls and members
(call_expression
  function: (identifier) @function.call)
(call_expression
  function: (field_expression
    field: (identifier) @function.method.call))
(block_argument_expression
  function: (field_expression
    field: (identifier) @function.method.call))
(field_expression
  field: (identifier) @variable.member)
(field_expression
  field: (integer_literal) @number)

; Intrinsics are distinct from ordinary calls. @import binds a
; module, so its binding name is a namespace.
(intrinsic_expression
  "@" @function.builtin
  name: (identifier) @function.builtin)
(binding_declaration
  pattern: (identifier) @module
  value: (intrinsic_expression
    name: (identifier) @_import)
  (#eq? @_import "import"))

; Attributes
(attribute
  "#[" @attribute
  name: (identifier) @attribute
  "]" @attribute)

; Operators and punctuation
[
  "+"
  "-"
  "*"
  "/"
  "%"
  "+%"
  "-%"
  "*%"
  "+|"
  "-|"
  "*|"
  "<<"
  ">>"
  "&"
  "^"
  "|"
  "=="
  "!="
  "<"
  "<="
  ">"
  ">="
  "&&"
  "||"
  "!"
  "~"
  "?"
  ".?"
  ".."
  "..="
  "=>"
  "="
  "+="
  "-="
  "*="
  "/="
  "%="
  "&="
  "|="
  "^="
  "<<="
  ">>="
  "..."
] @operator

[
  "("
  ")"
  "["
  "]"
  "{"
  "}"
] @punctuation.bracket

[
  ","
  ":"
  "."
] @punctuation.delimiter
