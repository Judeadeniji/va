; Textobject queries for VA.

(function_declaration
  body: (block) @function.inner) @function.outer
(extern_function_declaration
  body: (block) @function.inner) @function.outer
(closure_expression
  body: (block) @function.inner) @function.outer
(test_declaration
  body: (block) @function.inner) @function.outer

(struct_declaration
  body: (field_declaration_list) @class.inner) @class.outer
(enum_declaration
  body: (variant_declaration_list) @class.inner) @class.outer

(block) @block.outer
(parameter) @parameter.inner @parameter.outer
(argument) @parameter.inner @parameter.outer
(call_expression) @call.outer
(call_expression
  arguments: (arguments) @call.inner)
(if_expression) @conditional.outer
(if_expression
  consequence: (block) @conditional.inner)
(while_expression) @loop.outer
(while_expression
  body: (block) @loop.inner)
(for_statement) @loop.outer
(for_statement
  body: (block) @loop.inner)
(switch_expression) @conditional.outer
(assignment_statement) @assignment.outer
(binding_declaration) @assignment.outer
[
  (comment)
  (block_comment)
  (doc_comment)
  (doc_block_comment)
] @comment.outer
