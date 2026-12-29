/**
 * tree-sitter grammar for VA.
 *
 * Maintained from the normative EBNF in grammar/va.ebnf and checked
 * against the compiler parser in src/syntax/parser/. Where the two
 * disagree, the compiler wins and the disagreement is a bug to report.
 *
 * Two design choices keep this grammar tractable:
 *
 * 1. VA statements end at newlines and there are no semicolons, so
 *    the external scanner emits a _terminator token at a newline
 *    whenever the grammar can accept one, the same trick the Go
 *    grammar uses for semicolon insertion. A line continues after an
 *    operator, comma, colon, equals, dot, or arrow, and inside
 *    brackets, matching the compiler.
 *
 * 2. Types and switch patterns share the expression grammar. A union
 *    type is a binary `|` expression, an optional type is a prefix
 *    `?`, an applied type is a call, a variant pattern is a field
 *    expression, and so on. Keeping separate type and pattern
 *    grammars that overlap expressions everywhere makes the parser
 *    state count explode. The node fields still say which role an
 *    expression plays (type, return_type, pattern), so highlight
 *    queries can tell types from values by position. The compiler
 *    remains the authority on what is actually a type.
 *
 * Diagnostics stay with `va check` and `va lsp`, never with this
 * grammar.
 */

const PREC = {
  range: 1,
  or: 2,
  and: 3,
  compare: 4,
  bit_or: 5,
  bit_xor: 6,
  bit_and: 7,
  shift: 8,
  add: 9,
  mul: 10,
  unary: 11,
  postfix: 12,
  call: 13,
};

function commaSep(rule) {
  return optional(commaSep1(rule));
}

function commaSep1(rule) {
  return seq(rule, repeat(seq(',', rule)), optional(','));
}

// Newlines that continue a construct rather than ending a statement.
function term($) {
  return repeat($._terminator);
}

// Inside brackets newlines are insignificant: items are comma
// separated with terminators allowed around them. Keeping the commas
// required matters: without them, a function body block reads as a
// record literal whose fields are the body's statements.
function bracketed($, rule) {
  return commaSep(rule);
}

// Record braces are the one bracketed context where a terminator can
// be valid (the same brace could open a block), so the scanner may
// emit one there and the grammar must consume it.
function braced($, rule) {
  return seq(term($), commaSep(seq(rule, term($))), term($));
}

module.exports = grammar({
  name: 'va',

  word: ($) => $.identifier,

  // Nested block comments cannot be a single token, and extras must
  // be tokens, so block comments live in the external scanner, along
  // with string content (so the scanner never eats a comment opener
  // inside a string) and the statement terminator.
  externals: ($) => [
    $.block_comment,
    $.doc_block_comment,
    $.string_content,
    $._terminator,
  ],

  extras: ($) => [
    /\s/,
    $.comment,
    $.doc_comment,
    $.block_comment,
    $.doc_block_comment,
    $.shebang,
  ],

  supertypes: ($) => [
    $._declaration,
    $._statement,
    $._expression,
    $._type_expression,
    $._pattern_expression,
    $._condition_expression,
    $._literal,
  ],

  conflicts: ($) => [
    [$.closure_expression, $.closure_expression],
    [$.if_expression],
    [$.while_expression],
    [$.binding_declaration],
    [$.extern_function_declaration],
    [$.continue_statement],
    [$.type_alias_declaration, $._expression],
    [$.record_pattern, $.block, $.record_literal],
    [$.pattern_field, $.record_field],
    [$._binding_pattern, $._expression],
    [$.tuple_pattern, $.list_literal],
    [$.intrinsic_expression],
    [$.parameter, $._binding_pattern],
    [$.closure_expression],
    [$._statement, $.assignment_statement],
    [$.type_identifier, $.variant_identifier],
    [$._expression, $.comptime_block],
    [$.record_pattern],
    [$.parenthesized_expression, $.argument],
    [$.record_literal],
    [$.for_statement, $._expression],
    [$.pattern_field, $._expression, $.record_field],
    [$._expression, $.record_field],
    [$._expression, $.while_expression],
    [$._expression, $._type_expression],
    [$._expression, $._type_expression, $._pattern_expression],
    [$._expression, $._pattern_expression],
    [$._type_expression, $._pattern_expression],
    [$._expression, $._condition_expression],
    [$.condition_field_expression, $.shorthand_variant],
    [$._condition_expression, $.capture],
    [$.record_type],
    [$.record_pattern, $.block, $.record_literal, $.record_type],
    [$.field_declaration, $.pattern_field, $._expression, $.record_field],
    [$.field_declaration, $._expression],
    [$.field_declaration, $._expression, $.record_field],
    [$._binding_pattern, $._expression, $._type_expression],
  ],

  rules: {
    source_file: ($) => repeat(choice($._statement, $._terminator)),

    // ----- Lexical -----

    identifier: (_) => /[A-Za-z_][A-Za-z0-9_]*/,

    // Type and variant names are PascalCase by VA convention. Giving
    // them their own tokens lets the lexer tell `Point { x: 1 }` (a
    // record literal) from `ready { ... }` (a condition and its
    // block), which a single identifier token cannot. Lowercase
    // built-in types (i32, str, void) are ordinary identifiers.
    type_identifier: (_) => token(prec(1, /[A-Z][A-Za-z0-9_]*/)),

    variant_identifier: (_) => token(prec(1, /[A-Z][A-Za-z0-9_]*/)),

    shebang: (_) => token(prec(2, /#!.*/)),

    comment: (_) => token(seq('//', /.*/)),

    doc_comment: (_) =>
      choice(
        token(prec(1, seq('///', /[^\/].*/))),
        token(prec(1, '///')),
      ),

    integer_literal: (_) =>
      token(
        choice(
          /0[xX][0-9a-fA-F][0-9a-fA-F_]*/,
          /0[oO][0-7][0-7_]*/,
          /0[bB][01][01_]*/,
          /[0-9][0-9_]*/,
        ),
      ),

    float_literal: (_) =>
      token(
        prec(
          1,
          choice(
            /[0-9][0-9_]*\.[0-9][0-9_]*([eE][+-]?[0-9][0-9_]*)?/,
            /[0-9][0-9_]*[eE][+-]?[0-9][0-9_]*/,
            /0[xX][0-9a-fA-F][0-9a-fA-F_]*(\.[0-9a-fA-F_]*)?[pP][+-]?[0-9][0-9_]*/,
          ),
        ),
      ),

    string_literal: ($) =>
      seq(
        '"',
        repeat(
          choice(
            $.string_content,
            $.escape_sequence,
            $.format_placeholder,
          ),
        ),
        '"',
      ),

    escape_sequence: (_) =>
      token(
        prec(
          2,
          /\\(?:[nt\\"'0]|x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]{1,6}\}|.)/,
        ),
      ),

    // Format placeholders in VA strings: {}, {name}, {0:.2}, {name:>8}.
    // A lone { that does not start a placeholder stays content
    // through the fallback token below.
    format_placeholder: (_) =>
      token(
        prec(
          2,
          choice(
            /\{(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+)?(?::[^{}]*)?\}/,
            /\{/,
          ),
        ),
      ),

    raw_string_literal: (_) => token(prec(1, seq('r"', /[^"]*/, '"'))),

    fenced_string_literal: (_) =>
      token(prec(1, /```(?:[^`]|`[^`]|``[^`])*```/)),

    char_literal: (_) =>
      token(prec(1, /'(?:\\(?:[nt\\'"0]|x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]{1,6}\})|[^'\\\n])'/)),

    true: (_) => 'true',
    false: (_) => 'false',
    null: (_) => 'null',
    unreachable: (_) => 'unreachable',

    _literal: ($) =>
      choice(
        $.integer_literal,
        $.float_literal,
        $.string_literal,
        $.raw_string_literal,
        $.fenced_string_literal,
        $.char_literal,
        $.true,
        $.false,
      ),

    // ----- Declarations -----

    _declaration: ($) =>
      choice(
        $.function_declaration,
        $.extern_function_declaration,
        $.struct_declaration,
        $.enum_declaration,
        $.type_alias_declaration,
        $.binding_declaration,
        $.test_declaration,
        $.comptime_if_declaration,
      ),

    visibility_modifier: (_) =>
      seq('pub', optional(seq('(', 'package', ')'))),

    attribute: ($) =>
      seq(
        '#[',
        field('name', $.identifier),
        optional(seq('(', bracketed($, $._expression), ')')),
        ']',
      ),

    function_declaration: ($) =>
      prec.dynamic(
        2,
        seq(
          repeat($.attribute),
          optional($.visibility_modifier),
          'fn',
          field('name', choice($.identifier, $.type_identifier)),
          field('parameters', $.parameters),
          optional(
            seq(':', field('return_type', $._type_expression)),
          ),
          field('body', $.block),
        ),
      ),

    extern_function_declaration: ($) =>
      prec.dynamic(
        2,
        seq(
          repeat($.attribute),
          optional($.visibility_modifier),
          'extern',
          optional(field('linkage', $.string_literal)),
          'fn',
          field('name', choice($.identifier, $.type_identifier)),
          field('parameters', $.parameters),
          optional(
            seq(':', field('return_type', $._type_expression)),
          ),
          optional(field('body', $.block)),
        ),
      ),

    parameters: ($) => seq('(', bracketed($, $.parameter), ')'),

    parameter: ($) =>
      choice(
        seq(
          optional('comptime'),
          optional('...'),
          field(
            'name',
            choice(
              $.identifier,
              $.type_identifier,
              $._binding_pattern,
            ),
          ),
          ':',
          field('type', $._type_expression),
        ),
        alias('...', $.variadic_parameter),
      ),

    struct_declaration: ($) =>
      prec.dynamic(
        2,
        seq(
          repeat($.attribute),
          optional($.visibility_modifier),
          'struct',
          field('name', choice($.type_identifier, $.identifier)),
          field('body', $.field_declaration_list),
        ),
      ),

    field_declaration_list: ($) =>
      seq(
        '{',
        repeat(choice($.field_declaration, ',', $._terminator)),
        '}',
      ),

    field_declaration: ($) =>
      seq(
        repeat($.attribute),
        optional($.visibility_modifier),
        field('name', $.identifier),
        optional('?'),
        ':',
        field('type', $._type_expression),
      ),

    // enum Color { ... } and enum(error) IoError { ... } are one
    // node. The error qualifier is its own token so queries can
    // capture the enum keyword, the error modifier, and the type
    // name separately.
    enum_declaration: ($) =>
      prec.dynamic(
        2,
        seq(
          repeat($.attribute),
          optional($.visibility_modifier),
          'enum',
          optional(seq('(', field('qualifier', 'error'), ')')),
          field('name', choice($.type_identifier, $.identifier)),
          optional(
            seq(':', field('backing_type', $._type_expression)),
          ),
          field('body', $.variant_declaration_list),
        ),
      ),

    variant_declaration_list: ($) =>
      seq(
        '{',
        repeat(choice($.variant_declaration, ',', $._terminator)),
        '}',
      ),

    variant_declaration: ($) =>
      seq(
        repeat($.attribute),
        field('name', choice($.variant_identifier, $.identifier)),
        optional(
          choice(
            field(
              'payload',
              seq('(', bracketed($, $.field_declaration), ')'),
            ),
            seq('=', field('value', $._expression)),
          ),
        ),
      ),

    type_alias_declaration: ($) =>
      seq(
        repeat($.attribute),
        optional($.visibility_modifier),
        'type',
        field('name', choice($.type_identifier, $.identifier)),
        '=',
        field('type', $._type_expression),
      ),

    binding_declaration: ($) =>
      seq(
        repeat($.attribute),
        optional($.visibility_modifier),
        choice('const', seq('comptime', 'const'), 'var'),
        field('pattern', $._binding_pattern),
        optional(seq(':', field('type', $._type_expression))),
        optional(seq('=', field('value', $._expression))),
      ),

    // test and bench are contextual keywords at item position only.
    test_declaration: ($) =>
      seq(
        repeat($.attribute),
        optional($.visibility_modifier),
        choice('test', 'bench'),
        field('name', $.string_literal),
        field('body', $.block),
      ),

    comptime_if_declaration: ($) =>
      seq('comptime', field('body', $.if_expression)),

    // ----- Binding patterns -----
    // Switch patterns are expressions (see the header note); only
    // binding positions keep a dedicated pattern grammar.

    _binding_pattern: ($) =>
      choice(
        $.identifier,
        $.type_identifier,
        alias('_', $.wildcard_pattern),
        $.tuple_pattern,
        $.record_pattern,
      ),

    tuple_pattern: ($) =>
      seq('[', bracketed($, $._binding_pattern), ']'),

    record_pattern: ($) =>
      seq(
        optional(
          field(
            'name',
            choice($.type_identifier, $.field_expression),
          ),
        ),
        '{',
        braced($, $.pattern_field),
        '}',
      ),

    pattern_field: ($) =>
      seq(
        field('name', $.identifier),
        optional(
          seq(':', field('pattern', $._binding_pattern)),
        ),
      ),

    // ----- Statements -----

    _statement: ($) =>
      choice(
        $._declaration,
        $.return_statement,
        $.break_statement,
        $.continue_statement,
        $.defer_statement,
        $.errdefer_statement,
        $.for_statement,
        $.assignment_statement,
        $._expression,
      ),

    block: ($) =>
      seq('{', repeat(choice($._statement, $._terminator)), '}'),

    return_statement: ($) =>
      prec.right(seq('return', optional($._expression))),

    break_statement: ($) =>
      prec.right(
        seq(
          'break',
          optional(field('label', $.label)),
          optional($._expression),
        ),
      ),

    continue_statement: ($) =>
      seq('continue', optional(field('label', $.label))),

    label: ($) => seq(':', $.identifier),

    defer_statement: ($) => seq('defer', $._expression),

    errdefer_statement: ($) => seq('errdefer', $._expression),

    for_statement: ($) =>
      prec.dynamic(
        2,
        seq(
          optional(field('label', $.label)),
          'for',
          field('pattern', $._binding_pattern),
          'in',
          field('iterable', $._condition_expression),
          field('body', choice($.block, $._statement)),
        ),
      ),

    assignment_statement: ($) =>
      prec.right(
        seq(
          field(
            'left',
            choice(
              $._expression,
              $.tuple_pattern,
              $.record_pattern,
            ),
          ),
          field(
            'operator',
            choice(
              '=',
              '+=',
              '-=',
              '*=',
              '/=',
              '%=',
              '&=',
              '|=',
              '^=',
              '<<=',
              '>>=',
            ),
          ),
          field('right', $._expression),
        ),
      ),

    // ----- Expressions -----
    // Types and switch patterns are expressions here: `i32 | Error`
    // is a binary expression in return_type position, `?T` and `*T`
    // are unary, `List(i32)` is a call, `Color.Red` as a pattern is
    // a field expression, `'0'..='9'` is a range.

    _expression: ($) =>
      choice(
        $.identifier,
        // A capitalized name in value position: an enum or type
        // function used through a member, as in Color.Green.
        $.type_identifier,
        alias('type', $.type_identifier),
        $._literal,
        $.null,
        $.unreachable,
        $.shorthand_variant,
        $.error_expression,
        $.intrinsic_expression,
        $.parenthesized_expression,
        $.list_literal,
        $.record_literal,
        $.slice_type,
        $.many_pointer_type,
        $.sentinel_pointer_type,
        $.array_type,
        $.closure_expression,
        $.struct_type,
        $.block,
        $.closure_expression,
        $.if_expression,
        $.switch_expression,
        $.while_expression,
        $.unsafe_block,
        $.comptime_block,
        $.asm_expression,
        $.call_expression,
        $.block_argument_expression,
        $.field_expression,
        $.index_expression,
        $.slice_expression,
        $.propagate_expression,
        $.unwrap_optional_expression,
        $.unary_expression,
        $.binary_expression,
        $.is_expression,
        $.range_expression,
      ),

    // A type in type position: the expression forms a type can
    // take, minus the ones that could absorb a following body
    // block (record literals, block arguments, blocks, control
    // flow). Without this, `fn f(): Backdrop { ... }` reads the
    // body as a record literal. Union and prefix forms get their
    // own nodes here; everything else is shared with expressions.
    _type_expression: ($) =>
      choice(
        $.union_type,
        $.type_unary_expression,
        $.applied_type,
        $.identifier,
        $.type_identifier,
        alias('type', $.type_identifier),
        $._literal,
        $.null,
        $.error_expression,
        $.parenthesized_expression,
        $.list_literal,
        $.slice_type,
        $.many_pointer_type,
        $.sentinel_pointer_type,
        $.array_type,
        $.closure_expression,
        $.struct_type,
        $.record_type,
        $.scoped_type_identifier,
      ),

    // A qualified type or variant path: mem.Allocator, Color.Red.
    // This is deliberately not field_expression: a field expression
    // in type position lets its argument absorb a following body
    // block as a record literal through state merging.
    scoped_type_identifier: ($) =>
      prec(
        PREC.postfix,
        seq(
          field(
            'scope',
            choice(
              $.identifier,
              $.type_identifier,
              $.scoped_type_identifier,
            ),
          ),
          '.',
          field(
            'name',
            choice(
              $.identifier,
              $.type_identifier,
              $.variant_identifier,
            ),
          ),
        ),
      ),

    union_type: ($) =>
      prec.left(
        1,
        seq(
          field('left', $._type_expression),
          '|',
          field('right', $._type_expression),
        ),
      ),

    // Prefix ? is an optional type, * a pointer type, - a negative
    // literal type.
    type_unary_expression: ($) =>
      prec(
        PREC.unary,
        seq(
          field('operator', choice('?', '*', '-')),
          field('argument', $._type_expression),
        ),
      ),

    // A type function instantiation: List(i32), JoinHandle(str).
    applied_type: ($) =>
      prec(
        PREC.call,
        seq(
          field(
            'name',
            choice(
              $.identifier,
              $.type_identifier,
              $.scoped_type_identifier,
            ),
          ),
          '(',
          bracketed($, $._type_expression),
          ')',
        ),
      ),

    // A switch pattern: type forms, literals, ranges, variant
    // paths and payload constructors, record patterns. Like type
    // position, it cannot absorb the arm body block.
    _pattern_expression: ($) =>
      choice(
        $.union_type,
        $.range_pattern,
        $.type_unary_expression,
        $.applied_type,
        $.call_expression,
        $.record_pattern,
        $.shorthand_variant,
        $.identifier,
        $.type_identifier,
        $._literal,
        $.null,
        $.error_expression,
        $.parenthesized_expression,
        $.list_literal,
        $.slice_type,
        $.many_pointer_type,
        $.sentinel_pointer_type,
        $.array_type,
        $.closure_expression,
        $.struct_type,
        $.scoped_type_identifier,
      ),

    range_pattern: ($) =>
      prec.left(
        PREC.range,
        seq(
          field('start', $._pattern_expression),
          choice('..', '..='),
          field('end', $._pattern_expression),
        ),
      ),

    // A header expression: an if or while condition, a switch
    // value, a for iterable. Like type position, it cannot absorb
    // the body block that follows it, so `if n > buf.len { ... }`
    // does not read the body as a block argument to buf.len.
    // Operands recurse through this rule; bracketed subexpressions
    // (call arguments, indexes, parentheses) are full expressions.
    _condition_expression: ($) =>
      choice(
        alias($.condition_binary_expression, $.binary_expression),
        alias($.condition_unary_expression, $.unary_expression),
        alias($.condition_is_expression, $.is_expression),
        alias($.condition_range_expression, $.range_expression),
        alias($.condition_call_expression, $.call_expression),
        alias($.condition_field_expression, $.field_expression),
        alias($.condition_index_expression, $.index_expression),
        alias($.condition_slice_expression, $.slice_expression),
        alias($.condition_propagate_expression, $.propagate_expression),
        alias($.condition_unwrap_expression, $.unwrap_optional_expression),
        $.identifier,
        $.type_identifier,
        alias('type', $.type_identifier),
        $._literal,
        $.null,
        $.unreachable,
        $.shorthand_variant,
        $.error_expression,
        $.intrinsic_expression,
        $.parenthesized_expression,
        $.list_literal,
        $.slice_type,
        $.many_pointer_type,
        $.sentinel_pointer_type,
        $.array_type,
        $.closure_expression,
        $.struct_type,
        $.unsafe_block,
        $.comptime_block,
        $.asm_expression,
        $.if_expression,
        $.switch_expression,
        $.while_expression,
      ),

    condition_binary_expression: ($) => {
      const table = [
        [PREC.mul, choice('*', '/', '%', '*%', '*|')],
        [PREC.add, choice('+', '-', '+%', '-%', '+|', '-|')],
        [PREC.shift, choice('<<', '>>')],
        [PREC.bit_and, '&'],
        [PREC.bit_xor, '^'],
        [PREC.bit_or, '|'],
        [PREC.compare, choice('==', '!=', '<', '<=', '>', '>=')],
        [PREC.and, '&&'],
        [PREC.or, '||'],
      ];
      return choice(
        ...table.map(([precedence, operator]) =>
          prec.left(
            precedence,
            seq(
              field('left', $._condition_expression),
              field('operator', operator),
              field('right', $._condition_expression),
            ),
          ),
        ),
      );
    },

    condition_unary_expression: ($) =>
      prec(
        PREC.unary,
        seq(
          field(
            'operator',
            choice('-', '!', '~', '&', '*', '?'),
          ),
          field('argument', $._condition_expression),
        ),
      ),

    condition_is_expression: ($) =>
      prec.left(
        PREC.compare,
        seq(
          field('left', $._condition_expression),
          'is',
          field('right', $._type_expression),
        ),
      ),

    condition_range_expression: ($) =>
      prec.left(
        PREC.range,
        seq(
          field('left', $._condition_expression),
          field('operator', choice('..', '..=')),
          field('right', $._condition_expression),
        ),
      ),

    condition_call_expression: ($) =>
      prec(
        PREC.call,
        seq(
          field('function', $._condition_expression),
          field('arguments', $.arguments),
        ),
      ),

    condition_field_expression: ($) =>
      prec(
        PREC.postfix,
        seq(
          field('argument', $._condition_expression),
          '.',
          field(
            'field',
            choice(
              $.identifier,
              $.variant_identifier,
              $.type_identifier,
              $.integer_literal,
            ),
          ),
        ),
      ),

    condition_index_expression: ($) =>
      prec(
        PREC.postfix,
        seq(
          field('argument', $._condition_expression),
          '[',
          field('index', $._expression),
          ']',
        ),
      ),

    condition_slice_expression: ($) =>
      prec(
        PREC.postfix + 1,
        seq(
          field('argument', $._condition_expression),
          '[',
          optional(field('start', $._expression)),
          choice('..', '..='),
          optional(field('end', $._expression)),
          ']',
        ),
      ),

    condition_propagate_expression: ($) =>
      prec(PREC.postfix, seq($._condition_expression, '?')),

    condition_unwrap_expression: ($) =>
      prec(PREC.postfix, seq($._condition_expression, '.?')),

    // Dynamic precedence below field access: with juxtaposed
    // statements, `a.b` could also read as statement `a` then
    // shorthand `.b`. Field access is the right reading wherever
    // both are possible; a shorthand with no left-hand side, as in
    // `const c: Color = .Green`, still parses.
    shorthand_variant: ($) =>
      prec.dynamic(
        -3,
        prec(
          PREC.postfix,
          seq(
            '.',
            field(
              'name',
              choice($.variant_identifier, $.identifier),
            ),
          ),
        ),
      ),

    // The universal error type and error values: error,
    // error.Context(...).
    error_expression: ($) =>
      prec.right(
        PREC.postfix,
        seq('error', repeat(seq('.', $.identifier))),
      ),

    intrinsic_expression: ($) =>
      prec(
        PREC.call,
        seq(
          '@',
          field('name', $.identifier),
          optional(
            seq('(', bracketed($, $._expression), ')'),
          ),
        ),
      ),

    parenthesized_expression: ($) =>
      seq(
        '(',
        commaSep1(seq($._expression, term($))),
        ')',
      ),

    list_literal: ($) =>
      seq('[', bracketed($, $._expression), ']'),

    record_literal: ($) =>
      prec.dynamic(
        -10,
        prec(
          2,
          seq(
            optional(
              field(
                'name',
                choice($.type_identifier, $.field_expression),
              ),
            ),
            '{',
            braced($, $.record_field),
            '}',
          ),
        ),
      ),

    record_field: ($) =>
      seq(
        field('name', $.identifier),
        optional(seq(':', field('value', $._expression))),
      ),

    // Bracketed type forms that are not ordinary expressions.
    // Their element is an expression, which is how the unified
    // grammar reads the element type.
    slice_type: ($) =>
      prec(
        2,
        seq(
          '[',
          ']',
          optional('const'),
          field('element', $._type_expression),
        ),
      ),

    many_pointer_type: ($) =>
      prec(
        2,
        seq('[', '*', ']', field('element', $._type_expression)),
      ),

    sentinel_pointer_type: ($) =>
      prec(
        2,
        seq(
          '[',
          '*',
          ':',
          field('sentinel', $._expression),
          ']',
          field('element', $._type_expression),
        ),
      ),

    array_type: ($) =>
      prec(
        2,
        seq(
          '[',
          field('length', choice($._expression, '_')),
          ']',
          field('element', $._type_expression),
        ),
      ),

    // An anonymous struct type, as returned by a type function:
    // return struct { items: []T, len: usize }
    struct_type: ($) =>
      prec.dynamic(
        2,
        seq('struct', field('body', $.field_declaration_list)),
      ),

    // An anonymous record type: { w: f64, h: f64 }
    record_type: ($) =>
      seq('{', braced($, $.field_declaration), '}'),

    // A closure, or a function type when it has no body:
    // fn(x: i32): i32 { return x } against fn(x: i32): i32.
    // One rule, because the two share a prefix and separate rules
    // let the type reading swallow the colon before the body.
    closure_expression: ($) =>
      prec.dynamic(
        5,
        seq(
          optional(
            seq(
              'extern',
              optional(field('linkage', $.string_literal)),
            ),
          ),
          'fn',
          optional(field('capture', seq('[', $.identifier, ']'))),
          field('parameters', $.parameters),
          optional(
            seq(':', field('return_type', $._type_expression)),
          ),
          optional(field('body', $.block)),
        ),
      ),

    capture: ($) =>
      seq('|', bracketed($, field('name', $.identifier)), '|'),

    if_expression: ($) =>
      prec.dynamic(
        2,
        prec.right(
          seq(
            optional('comptime'),
            'if',
            field('condition', $._condition_expression),
            optional(field('capture', $.capture)),
            field('consequence', $.block),
            optional(
              seq(
                'else',
                field(
                  'alternative',
                  choice($.block, $.if_expression),
                ),
              ),
            ),
          ),
        ),
      ),

    switch_expression: ($) =>
      prec.dynamic(
        2,
        seq(
          'switch',
          field('value', $._condition_expression),
          '{',
          repeat(choice($.switch_arm, $._terminator)),
          '}',
        ),
      ),

    switch_arm: ($) =>
      choice(
        seq(
          'case',
          field('pattern', $._pattern_expression),
          optional(seq('if', field('guard', $._condition_expression))),
          optional(seq('=>', term($))),
          optional(field('capture', $.capture)),
          field('body', $.block),
        ),
        seq(
          'else',
          optional(seq('=>', term($))),
          field('body', $.block),
        ),
      ),

    while_expression: ($) =>
      prec.dynamic(
        2,
        seq(
          optional(field('label', $.label)),
          'while',
          field('condition', $._condition_expression),
          optional(field('capture', $.capture)),
          field('body', choice($.block, $._statement)),
        ),
      ),

    unsafe_block: ($) => seq('unsafe', field('body', $.block)),

    comptime_block: ($) => seq('comptime', field('body', $.block)),

    asm_expression: ($) =>
      seq(
        'asm',
        '(',
        field('template', $.string_literal),
        repeat(
          seq(
            ',',
            field('operand', $._expression),
            ':',
            field('constraint', $.identifier),
          ),
        ),
        ')',
      ),

    call_expression: ($) =>
      prec(
        PREC.call,
        seq(
          field('function', $._expression),
          field('arguments', $.arguments),
        ),
      ),

    arguments: ($) => seq('(', bracketed($, $.argument), ')'),

    argument: ($) =>
      seq(
        optional(seq(field('name', $.identifier), ':', term($))),
        optional('...'),
        $._expression,
      ),

    // A trailing block argument: thread.scope { ... }. The callee is
    // a field path, never a full expression or a bare name, so a
    // binary condition like `if a == 0 { ... }` and a return type
    // like `fn f(): void { ... }` cannot be misread as block
    // arguments. A bare imported `scope { ... }` reads as a name
    // statement followed by a block, which highlights the same.
    block_argument_expression: ($) =>
      prec.dynamic(
        -10,
        prec(
          PREC.call,
          seq(
            field('function', $.field_expression),
            field('body', $.block),
          ),
        ),
      ),

    field_expression: ($) =>
      prec(
        PREC.postfix,
        seq(
          field('argument', $._expression),
          '.',
          field(
            'field',
            choice(
              $.identifier,
              $.variant_identifier,
              $.type_identifier,
              $.integer_literal,
            ),
          ),
        ),
      ),

    index_expression: ($) =>
      prec(
        PREC.postfix,
        seq(
          field('argument', $._expression),
          '[',
          field('index', $._expression),
          ']',
        ),
      ),

    slice_expression: ($) =>
      prec(
        PREC.postfix + 1,
        seq(
          field('argument', $._expression),
          '[',
          optional(field('start', $._expression)),
          choice('..', '..='),
          optional(field('end', $._expression)),
          ']',
        ),
      ),

    // Postfix ? propagates an error union; .? unwraps an optional.
    propagate_expression: ($) =>
      prec(PREC.postfix, seq($._expression, '?')),

    unwrap_optional_expression: ($) =>
      prec(PREC.postfix, seq($._expression, '.?')),

    // Prefix ? and * are the optional and pointer type forms in
    // type position; the field that holds the expression says
    // which reading applies.
    unary_expression: ($) =>
      prec(
        PREC.unary,
        seq(
          field(
            'operator',
            choice('-', '!', '~', '&', '*', '?'),
          ),
          field('argument', $._expression),
        ),
      ),

    binary_expression: ($) => {
      const table = [
        [PREC.mul, choice('*', '/', '%', '*%', '*|')],
        [PREC.add, choice('+', '-', '+%', '-%', '+|', '-|')],
        [PREC.shift, choice('<<', '>>')],
        [PREC.bit_and, '&'],
        [PREC.bit_xor, '^'],
        [PREC.bit_or, '|'],
        [PREC.compare, choice('==', '!=', '<', '<=', '>', '>=')],
        [PREC.and, '&&'],
        [PREC.or, '||'],
      ];
      return choice(
        ...table.map(([precedence, operator]) =>
          prec.left(
            precedence,
            seq(
              field('left', $._expression),
              field('operator', operator),
              field('right', $._expression),
            ),
          ),
        ),
      );
    },

    is_expression: ($) =>
      prec.left(
        PREC.compare,
        seq(
          field('left', $._expression),
          'is',
          field('right', $._type_expression),
        ),
      ),

    range_expression: ($) =>
      prec.left(
        PREC.range,
        seq(
          field('left', $._expression),
          field('operator', choice('..', '..=')),
          field('right', $._expression),
        ),
      ),
  },
});
