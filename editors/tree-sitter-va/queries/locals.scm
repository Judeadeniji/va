; Local scope queries for VA.

[
  (function_declaration)
  (extern_function_declaration)
  (closure_expression)
  (block)
  (for_statement)
  (switch_arm)
  (test_declaration)
] @local.scope

(parameter
  name: (identifier) @local.definition.parameter)
(parameter
  name: (type_identifier) @local.definition.type)
(binding_declaration
  pattern: (identifier) @local.definition.var)
(binding_declaration
  pattern: (type_identifier) @local.definition.constant)
(tuple_pattern
  (identifier) @local.definition.var)
(record_pattern
  (pattern_field
    name: (identifier) @local.definition.var))
(capture
  name: (identifier) @local.definition.var)
(for_statement
  pattern: (identifier) @local.definition.var)
(function_declaration
  name: (_) @local.definition.function)
(extern_function_declaration
  name: (_) @local.definition.function)
(struct_declaration
  name: (_) @local.definition.type)
(enum_declaration
  name: (_) @local.definition.type)
(type_alias_declaration
  name: (_) @local.definition.type)
(variant_declaration
  name: (_) @local.definition.enum_member)
(field_declaration
  name: (identifier) @local.definition.field)

(identifier) @local.reference
