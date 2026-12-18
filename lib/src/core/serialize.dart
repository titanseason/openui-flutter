import 'dart:convert';

import 'lang.dart';

/// Serializes a parsed expression back to OpenUI Lang source text.
///
/// A port of `@openuidev/lang-core` 1.2.0 `parser/serialize.ts`
/// (`serializeASTNode`, made a public export in 1.2.0) with its generic
/// `operand(node, min)` parenthesization rule: an operand is wrapped in
/// parentheses when its precedence is below the threshold the parent
/// position requires. The precedence table is upstream's
/// `parser/expressions.ts`: ternary 1, `||` 2, `&&` 3, `==`/`!=` 4,
/// comparisons 5, `+`/`-` 6, `*`/`/`/`%` 7, unary operand 8,
/// member/index base 9, everything else 10. Within a binary operator
/// the left operand takes the operator's precedence and the right
/// operand takes one more, which keeps left-associative chains flat
/// (`a - b - c`) while parenthesizing a same-precedence right operand
/// (`a - (b - c)`).
///
/// The output is syntax the Flutter `_ExprParser` accepts, so parsing
/// serialized output again preserves the expression's meaning. This is
/// what the `dataSources` port uses for the `expr` and `formulas`
/// texts.
///
/// Deliberate differences from upstream:
/// - Upstream's `operand(node, min, calls)` carries a `calls` argument
///   for its Comp/Call disambiguation. The Dart AST encodes the call
///   form in the node class itself (`CallExpr` prints `Name(...)`,
///   `AtCallExpr` prints `@Name(...)`, a bare `RefExpr` prints the
///   name), so there is nothing for a third argument to disambiguate
///   and the Dart port keeps `operand` to (node, min).
/// - Object keys are left bare only when they scan as one Flutter
///   identifier (a plain identifier, or one leading `$` followed by
///   identifier characters). Upstream uses the JavaScript identifier
///   test, which also allows `$` inside a name; the Flutter tokenizer
///   splits `foo$bar` into two identifiers, so such keys are quoted
///   here. Quoting more can never produce unparseable output.
/// - A negative number literal prints with its sign (`-5`). At the
///   start of an input that re-parses to the same literal; nested, the
///   tokenizer reads it as a unary minus, which evaluates to the same
///   value.
String serializeExpr(Expr expr) {
  if (expr is LiteralExpr) {
    final value = expr.value;
    if (value == null) return 'null';
    if (value is bool) return value ? 'true' : 'false';
    if (value is num) return value.toString();
    if (value is String) return jsonEncode(value);
    throw ArgumentError(
        'cannot serialize literal of type ${value.runtimeType}');
  }
  if (expr is RefExpr) return expr.name;
  if (expr is VarExpr) return '\$${expr.name}';
  if (expr is FieldAccessExpr) return '${_operand(expr.base, 9)}.${expr.field}';
  if (expr is IndexExpr) {
    return '${_operand(expr.base, 9)}[${serializeExpr(expr.index)}]';
  }
  if (expr is ListExpr) return '[${expr.items.map(serializeExpr).join(', ')}]';
  if (expr is ObjectExpr) {
    return '{${expr.entries.map((e) => '${_objectKey(e.key)}: ${serializeExpr(e.value)}').join(', ')}}';
  }
  if (expr is CallExpr) {
    return '${expr.name}(${expr.args.map(serializeExpr).join(', ')})';
  }
  if (expr is AtCallExpr) {
    return '@${expr.name}(${expr.args.map(serializeExpr).join(', ')})';
  }
  if (expr is ActionListExpr) {
    return 'Action([${expr.items.map(serializeExpr).join(', ')}])';
  }
  if (expr is TernaryExpr) {
    return '${_operand(expr.cond, 2)} ? ${_operand(expr.thenExpr, 2)} : ${_operand(expr.elseExpr, 2)}';
  }
  if (expr is BinaryExpr) {
    final prec = _binaryPrecedence(expr.op);
    return '${_operand(expr.left, prec)} ${expr.op} ${_operand(expr.right, prec + 1)}';
  }
  if (expr is UnaryExpr) return '${expr.op}${_operand(expr.expr, 8)}';
  if (expr is QueryExpr) {
    final name = expr.isMutation ? 'Mutation' : 'Query';
    return '$name(${expr.args.map(serializeExpr).join(', ')})';
  }
  throw ArgumentError('cannot serialize ${expr.runtimeType}');
}

/// Serializes [node], wrapping it in parentheses when its precedence is
/// below [min] — upstream's `operand(node, min)`.
String _operand(Expr node, int min) {
  final text = serializeExpr(node);
  return _precedence(node) < min ? '($text)' : text;
}

/// Precedence of an expression node, from upstream `expressions.ts`.
/// Higher binds tighter. A ternary is 1, member/index access is 9,
/// anything atomic (literal, reference, variable, call, list, object,
/// action, query) is 10.
int _precedence(Expr expr) {
  if (expr is TernaryExpr) return 1;
  if (expr is BinaryExpr) return _binaryPrecedence(expr.op);
  if (expr is UnaryExpr) return 8;
  if (expr is FieldAccessExpr || expr is IndexExpr) return 9;
  return 10;
}

/// Precedence of a binary operator, from upstream `expressions.ts`.
int _binaryPrecedence(String op) {
  switch (op) {
    case '||':
      return 2;
    case '&&':
      return 3;
    case '==':
    case '!=':
      return 4;
    case '<':
    case '<=':
    case '>':
    case '>=':
      return 5;
    case '+':
    case '-':
      return 6;
    case '*':
    case '/':
    case '%':
      return 7;
    default:
      // The parser only produces the operators above; an unknown
      // operator parenthesizes everywhere, which is always safe.
      return 0;
  }
}

/// An object key, bare when it scans as one Flutter identifier,
/// double-quoted otherwise (upstream 1.2.0: only valid identifiers go
/// unquoted).
String _objectKey(String key) => _isBareKey(key) ? key : jsonEncode(key);

/// True when [key] scans as a single Flutter identifier: a plain
/// identifier, or one leading `$` followed by identifier characters.
/// (The tokenizer splits `foo$bar` into two identifiers, so `$` is
/// only allowed as the first character here.)
bool _isBareKey(String key) =>
    RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(key) ||
    RegExp(r'^\$[A-Za-z_][A-Za-z0-9_]*$').hasMatch(key);
