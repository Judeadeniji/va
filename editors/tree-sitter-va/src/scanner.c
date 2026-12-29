#include "tree_sitter/parser.h"

// External scanner for tree-sitter-va.
//
// Two jobs, both things a single grammar token cannot express:
//
// 1. VA block comments nest, so /* ... /* ... */ ... */ is one
//    comment. A /** ... */ block is a doc comment; /**/ is an
//    ordinary empty block comment.
// 2. The statement terminator. VA statements end at newlines, so at
//    a newline this scanner emits _terminator whenever the grammar
//    can accept one there. Where it cannot (a continuation line the
//    grammar did not model, say), the newline stays ordinary
//    whitespace for the internal lexer. This is the same trick the
//    Go grammar uses for semicolon insertion.
// 3. String content, so that a comment opener inside a string literal
//    is never mistaken for a comment: while string content is a
//    valid symbol, this scanner only produces string content (or
//    nothing, letting the internal lexer handle escapes, format
//    placeholders, and the closing quote).

enum TokenType {
  BLOCK_COMMENT,
  DOC_BLOCK_COMMENT,
  STRING_CONTENT,
  TERMINATOR,
};

void *tree_sitter_va_external_scanner_create(void) { return NULL; }

void tree_sitter_va_external_scanner_destroy(void *payload) {
  (void)payload;
}

unsigned tree_sitter_va_external_scanner_serialize(void *payload,
                                                   char *buffer) {
  (void)payload;
  (void)buffer;
  return 0;
}

void tree_sitter_va_external_scanner_deserialize(void *payload,
                                                 const char *buffer,
                                                 unsigned length) {
  (void)payload;
  (void)buffer;
  (void)length;
}

static bool scan_string_content(TSLexer *lexer) {
  bool consumed = false;
  while (!lexer->eof(lexer)) {
    int32_t c = lexer->lookahead;
    if (c == '"' || c == '\\' || c == '{' || c == '\n') {
      break;
    }
    lexer->advance(lexer, false);
    consumed = true;
  }
  if (!consumed) {
    return false;
  }
  lexer->result_symbol = STRING_CONTENT;
  return true;
}

static bool scan_block_comment(TSLexer *lexer, const bool *valid_symbols) {
  if (lexer->lookahead != '/') {
    return false;
  }
  lexer->advance(lexer, false);
  if (lexer->lookahead != '*') {
    return false;
  }
  lexer->advance(lexer, false);

  bool is_doc = false;
  if (lexer->lookahead == '*') {
    // /** opens a doc comment, but /**/ is an empty block comment.
    lexer->advance(lexer, false);
    if (lexer->lookahead != '/') {
      is_doc = true;
    } else {
      lexer->advance(lexer, false);
      lexer->result_symbol = BLOCK_COMMENT;
      return valid_symbols[BLOCK_COMMENT];
    }
  }

  unsigned depth = 1;
  while (!lexer->eof(lexer) && depth > 0) {
    int32_t c = lexer->lookahead;
    lexer->advance(lexer, false);
    if (c == '/' && lexer->lookahead == '*') {
      lexer->advance(lexer, false);
      depth++;
    } else if (c == '*' && lexer->lookahead == '/') {
      lexer->advance(lexer, false);
      depth--;
    }
  }

  if (is_doc && valid_symbols[DOC_BLOCK_COMMENT]) {
    lexer->result_symbol = DOC_BLOCK_COMMENT;
    return true;
  }
  lexer->result_symbol = BLOCK_COMMENT;
  return valid_symbols[BLOCK_COMMENT];
}

bool tree_sitter_va_external_scanner_scan(void *payload, TSLexer *lexer,
                                          const bool *valid_symbols) {
  (void)payload;
  if (valid_symbols[STRING_CONTENT]) {
    return scan_string_content(lexer);
  }
  while (lexer->lookahead == ' ' || lexer->lookahead == '\t' ||
         lexer->lookahead == '\r') {
    lexer->advance(lexer, true);
  }
  if (lexer->lookahead == '\n' && valid_symbols[TERMINATOR]) {
    lexer->advance(lexer, false);
    lexer->result_symbol = TERMINATOR;
    return true;
  }
  return scan_block_comment(lexer, valid_symbols);
}
