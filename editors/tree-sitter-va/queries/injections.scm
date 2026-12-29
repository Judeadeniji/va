; Injection queries for VA.
;
; Doc comments are Markdown. Nothing else injects: format
; placeholders are plain string content nodes in the grammar, and
; asm templates have no single target language.

((doc_comment) @injection.content
  (#set! injection.language "markdown"))

((doc_block_comment) @injection.content
  (#set! injection.language "markdown"))
