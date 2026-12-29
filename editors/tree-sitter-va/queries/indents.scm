; Indent queries for VA (Neovim style).

[
  (block)
  (field_declaration_list)
  (variant_declaration_list)
  (switch_expression)
  (record_literal)
  (record_pattern)
  (list_literal)
  (parameters)
  (arguments)
  (parenthesized_expression)
] @indent.begin

[
  "}"
  "]"
  ")"
] @indent.branch @indent.end

[
  (comment)
  (block_comment)
  (doc_comment)
  (doc_block_comment)
  (string_literal)
  (raw_string_literal)
  (fenced_string_literal)
] @indent.auto
