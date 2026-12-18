import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart';

// Expression serializer (upstream serializeASTNode, Lang 1.2.0).
// Exact-output cases are written from upstream's CHANGELOG examples
// and the operand() threshold table in serialize.ts (left operand:
// precedence, right operand: precedence + 1, unary operand: 8,
// ternary branches: 2, member/index base: 9, ternary itself: 1,
// everything else: 10). React added no unit tests for the new bracket
// rules in 1.2.0 (serialize.test.ts has zero diff there), so the cases
// below are derived from the CHANGELOG and the precedence table.
// Round-trip cases prove the output re-parses with _ExprParser and
// evaluates to the same value.
void main() {
  final library = openUIStandardLibrary();

  Expr ref(String name) => RefExpr(name);
  Expr lit(Object? v) => LiteralExpr(v);

  // Renders the value of [src] as text through a TextContent, so a
  // serialized form can be checked for parseability and meaning.
  // Only for value expressions; component calls go through parseRoot.
  String renderValue(String src, {String setup = ''}) {
    final lines = <String>[];
    if (setup.isNotEmpty) lines.add(setup);
    lines.add('v = $src');
    lines.add('root = TextContent("" + v)');
    final r = parseOpenUI(lines.join('\n'), library);
    expect(r.errors, isEmpty, reason: src);
    return r.root!.stringOf('text');
  }

  // Parses [src] as the root component call and returns the root node.
  ElementNode parseRoot(String src) {
    final r = parseOpenUI('root = $src', library);
    expect(r.errors, isEmpty, reason: src);
    return r.root!;
  }

  group('CHANGELOG examples', () {
    test(r'"a " + ($c ? "x" : "y")', () {
      final e = BinaryExpr(
        '+',
        LiteralExpr('a '),
        TernaryExpr(VarExpr('c'), LiteralExpr('x'), LiteralExpr('y')),
      );
      expect(serializeExpr(e), r'"a " + ($c ? "x" : "y")');
    });

    test('a - (b - c)', () {
      final e = BinaryExpr('-', ref('a'), BinaryExpr('-', ref('b'), ref('c')));
      expect(serializeExpr(e), 'a - (b - c)');
    });

    test('-(a + b)', () {
      final e = UnaryExpr('-', BinaryExpr('+', ref('a'), ref('b')));
      expect(serializeExpr(e), '-(a + b)');
    });
  });

  group('binary precedence', () {
    test('left-associative chains stay flat', () {
      expect(
          serializeExpr(
              BinaryExpr('-', BinaryExpr('-', ref('a'), ref('b')), ref('c'))),
          'a - b - c');
      expect(
          serializeExpr(
              BinaryExpr('+', BinaryExpr('+', ref('a'), ref('b')), ref('c'))),
          'a + b + c');
      expect(
          serializeExpr(
              BinaryExpr('*', BinaryExpr('*', ref('a'), ref('b')), ref('c'))),
          'a * b * c');
      expect(
          serializeExpr(
              BinaryExpr('!=', BinaryExpr('==', ref('a'), ref('b')), ref('c'))),
          'a == b != c');
      expect(
          serializeExpr(
              BinaryExpr('%', BinaryExpr('/', ref('a'), ref('b')), ref('c'))),
          'a / b % c');
    });

    test('tighter right operand needs no parens', () {
      expect(
          serializeExpr(
              BinaryExpr('+', ref('a'), BinaryExpr('*', ref('b'), ref('c')))),
          'a + b * c');
      expect(
          serializeExpr(
              BinaryExpr('||', ref('a'), BinaryExpr('&&', ref('b'), ref('c')))),
          'a || b && c');
      expect(
          serializeExpr(
              BinaryExpr('==', ref('a'), BinaryExpr('<', ref('b'), ref('c')))),
          'a == b < c');
    });

    test('looser or equal right operand takes parens', () {
      expect(
          serializeExpr(
              BinaryExpr('*', ref('a'), BinaryExpr('+', ref('b'), ref('c')))),
          'a * (b + c)');
      expect(
          serializeExpr(
              BinaryExpr('+', ref('a'), BinaryExpr('-', ref('b'), ref('c')))),
          'a + (b - c)');
      expect(
          serializeExpr(
              BinaryExpr('%', ref('a'), BinaryExpr('*', ref('b'), ref('c')))),
          'a % (b * c)');
      expect(
          serializeExpr(
              BinaryExpr('||', ref('a'), BinaryExpr('||', ref('b'), ref('c')))),
          'a || (b || c)');
      expect(
          serializeExpr(
              BinaryExpr('*', ref('a'), BinaryExpr('/', ref('b'), ref('c')))),
          'a * (b / c)');
    });

    test('looser left operand takes parens', () {
      expect(
          serializeExpr(
              BinaryExpr('*', BinaryExpr('+', ref('a'), ref('b')), ref('c'))),
          '(a + b) * c');
      expect(
          serializeExpr(
              BinaryExpr('&&', BinaryExpr('||', ref('a'), ref('b')), ref('c'))),
          '(a || b) && c');
      expect(
          serializeExpr(
              BinaryExpr('<', BinaryExpr('==', ref('a'), ref('b')), ref('c'))),
          '(a == b) < c');
    });

    test('tighter left operand needs no parens', () {
      expect(
          serializeExpr(
              BinaryExpr('+', BinaryExpr('*', ref('a'), ref('b')), ref('c'))),
          'a * b + c');
      expect(
          serializeExpr(
              BinaryExpr('||', BinaryExpr('&&', ref('a'), ref('b')), ref('c'))),
          'a && b || c');
      expect(
          serializeExpr(
              BinaryExpr('==', BinaryExpr('<', ref('a'), ref('b')), ref('c'))),
          'a < b == c');
    });
  });

  group('unary', () {
    test('plain prefix operators', () {
      expect(serializeExpr(UnaryExpr('-', ref('a'))), '-a');
      expect(serializeExpr(UnaryExpr('!', ref('a'))), '!a');
      expect(serializeExpr(UnaryExpr('!', UnaryExpr('!', ref('a')))), '!!a');
      expect(serializeExpr(UnaryExpr('-', UnaryExpr('-', ref('a')))), '--a');
    });

    test('unary operand takes parens below precedence 8', () {
      expect(serializeExpr(UnaryExpr('-', BinaryExpr('*', ref('a'), ref('b')))),
          '-(a * b)');
      expect(
          serializeExpr(UnaryExpr('!', BinaryExpr('&&', ref('a'), ref('b')))),
          '!(a && b)');
      expect(
          serializeExpr(UnaryExpr('!', BinaryExpr('==', ref('a'), ref('b')))),
          '!(a == b)');
    });

    test('unary operand above precedence 8 needs no parens', () {
      expect(serializeExpr(BinaryExpr('*', UnaryExpr('-', ref('a')), ref('b'))),
          '-a * b');
      expect(
          serializeExpr(BinaryExpr('&&', UnaryExpr('!', ref('a')), ref('b'))),
          '!a && b');
      expect(
          serializeExpr(BinaryExpr('==', UnaryExpr('!', ref('a')), ref('b'))),
          '!a == b');
      expect(serializeExpr(UnaryExpr('-', FieldAccessExpr(ref('a'), 'b'))),
          '-a.b');
      expect(
          serializeExpr(UnaryExpr('-', IndexExpr(ref('a'), lit(0)))), '-a[0]');
    });
  });

  group('ternary', () {
    test('plain ternary', () {
      expect(serializeExpr(TernaryExpr(ref('a'), ref('b'), ref('c'))),
          'a ? b : c');
      expect(serializeExpr(TernaryExpr(VarExpr('c'), ref('x'), ref('y'))),
          r'$c ? x : y');
    });

    test('nested ternary in any branch takes parens', () {
      expect(
        serializeExpr(TernaryExpr(
            TernaryExpr(ref('a'), ref('b'), ref('c')), ref('d'), ref('e'))),
        '(a ? b : c) ? d : e',
      );
      expect(
        serializeExpr(TernaryExpr(
            ref('a'), TernaryExpr(ref('b'), ref('c'), ref('d')), ref('e'))),
        'a ? (b ? c : d) : e',
      );
      expect(
        serializeExpr(TernaryExpr(
            ref('a'), ref('b'), TernaryExpr(ref('c'), ref('d'), ref('e')))),
        'a ? b : (c ? d : e)',
      );
    });

    test('condition at precedence 2 or above needs no parens', () {
      expect(
        serializeExpr(TernaryExpr(
            BinaryExpr('||', ref('a'), ref('b')), ref('c'), ref('d'))),
        'a || b ? c : d',
      );
      expect(
        serializeExpr(TernaryExpr(
            BinaryExpr('+', ref('a'), ref('b')), ref('c'), ref('d'))),
        'a + b ? c : d',
      );
    });

    test('ternary as a binary operand takes parens', () {
      expect(
        serializeExpr(BinaryExpr(
            '+', ref('a'), TernaryExpr(ref('b'), ref('c'), ref('d')))),
        'a + (b ? c : d)',
      );
      expect(
        serializeExpr(BinaryExpr(
            '&&', TernaryExpr(ref('a'), ref('b'), ref('c')), ref('d'))),
        '(a ? b : c) && d',
      );
    });
  });

  group('member and index', () {
    test('plain chains need no parens', () {
      expect(serializeExpr(FieldAccessExpr(ref('a'), 'b')), 'a.b');
      expect(
          serializeExpr(FieldAccessExpr(FieldAccessExpr(ref('a'), 'b'), 'c')),
          'a.b.c');
      expect(serializeExpr(IndexExpr(ref('a'), lit(0))), 'a[0]');
      expect(
        serializeExpr(IndexExpr(FieldAccessExpr(ref('a'), 'b'), lit(0))),
        'a.b[0]',
      );
      expect(
        serializeExpr(FieldAccessExpr(
            IndexExpr(FieldAccessExpr(ref('a'), 'b'), lit(0)), 'c')),
        'a.b[0].c',
      );
      expect(serializeExpr(IndexExpr(IndexExpr(ref('a'), lit(0)), lit(1))),
          'a[0][1]');
      expect(
        serializeExpr(FieldAccessExpr(CallExpr('f', [ref('x')]), 'y')),
        'f(x).y',
      );
    });

    test('loose base takes parens', () {
      expect(
        serializeExpr(
            FieldAccessExpr(BinaryExpr('+', ref('a'), ref('b')), 'c')),
        '(a + b).c',
      );
      expect(
        serializeExpr(IndexExpr(BinaryExpr('+', ref('a'), ref('b')), lit(0))),
        '(a + b)[0]',
      );
      expect(
        serializeExpr(
            FieldAccessExpr(TernaryExpr(ref('a'), ref('b'), ref('c')), 'd')),
        '(a ? b : c).d',
      );
    });

    test('index is a full expression, no parens needed', () {
      expect(
        serializeExpr(IndexExpr(ref('a'), BinaryExpr('+', ref('b'), ref('c')))),
        'a[b + c]',
      );
      expect(
        serializeExpr(
            IndexExpr(ref('a'), TernaryExpr(ref('b'), ref('c'), ref('d')))),
        'a[b ? c : d]',
      );
    });
  });

  group('calls, lists, objects', () {
    test('component and function calls', () {
      expect(serializeExpr(CallExpr('f', [ref('a'), ref('b')])), 'f(a, b)');
      expect(serializeExpr(CallExpr('f', [])), 'f()');
      expect(
        serializeExpr(CallExpr('Stack', [
          ListExpr([
            CallExpr('TextContent', [LiteralExpr('a')])
          ])
        ])),
        'Stack([TextContent("a")])',
      );
      expect(
        serializeExpr(CallExpr('TextContent',
            [BinaryExpr('+', LiteralExpr('a'), LiteralExpr('b'))])),
        'TextContent("a" + "b")',
      );
      expect(
        serializeExpr(
            CallExpr('f', [TernaryExpr(ref('a'), ref('b'), ref('c'))])),
        'f(a ? b : c)',
      );
    });

    test('builtin @calls, actions, queries', () {
      expect(
        serializeExpr(AtCallExpr('Count', [
          ListExpr([lit(1), lit(2)])
        ])),
        '@Count([1, 2])',
      );
      expect(
        serializeExpr(ActionListExpr([
          AtCallExpr('Set', [VarExpr('x'), lit(1)])
        ])),
        r'Action([@Set($x, 1)])',
      );
      expect(
        serializeExpr(QueryExpr([
          LiteralExpr('tool'),
          ObjectExpr([MapEntry('limit', lit(5))])
        ])),
        'Query("tool", {limit: 5})',
      );
      expect(serializeExpr(QueryExpr([LiteralExpr('tool')], isMutation: true)),
          'Mutation("tool")');
    });

    test('lists', () {
      expect(serializeExpr(ListExpr([])), '[]');
      expect(
        serializeExpr(ListExpr(
            [lit(1), LiteralExpr('a'), LiteralExpr(true), LiteralExpr(null)])),
        '[1, "a", true, null]',
      );
    });

    test('objects', () {
      expect(serializeExpr(ObjectExpr([])), '{}');
      expect(
        serializeExpr(
            ObjectExpr([MapEntry('a', lit(1)), MapEntry('b', lit(2))])),
        '{a: 1, b: 2}',
      );
      expect(
        serializeExpr(ObjectExpr([
          MapEntry(
              'a',
              ObjectExpr([
                MapEntry('b', ListExpr([lit(1), lit(2)]))
              ]))
        ])),
        '{a: {b: [1, 2]}}',
      );
    });

    test('object keys are bare only for valid identifiers', () {
      expect(serializeExpr(ObjectExpr([MapEntry('my-key', lit(1))])),
          '{"my-key": 1}');
      expect(
          serializeExpr(ObjectExpr([MapEntry('123', lit(1))])), '{"123": 1}');
      expect(
          serializeExpr(ObjectExpr([MapEntry('a b', lit(1))])), '{"a b": 1}');
      expect(serializeExpr(ObjectExpr([MapEntry(r'$x', lit(1))])), r'{$x: 1}');
      expect(serializeExpr(ObjectExpr([MapEntry('foo\$bar', lit(1))])),
          r'{"foo$bar": 1}');
    });
  });

  group('literals', () {
    test('strings use double quotes with JSON escapes', () {
      expect(serializeExpr(LiteralExpr('')), '""');
      expect(serializeExpr(LiteralExpr('a')), '"a"');
      expect(serializeExpr(LiteralExpr('a "b"')), r'"a \"b\""');
      expect(serializeExpr(LiteralExpr('a\nb')), r'"a\nb"');
      expect(serializeExpr(LiteralExpr('a\\b')), r'"a\\b"');
      expect(serializeExpr(LiteralExpr('café')), '"café"');
    });

    test('numbers, booleans, null', () {
      expect(serializeExpr(lit(3)), '3');
      expect(serializeExpr(lit(3.5)), '3.5');
      expect(serializeExpr(lit(-5)), '-5');
      expect(serializeExpr(lit(0)), '0');
      expect(serializeExpr(lit(1000.0)), '1000.0');
      expect(serializeExpr(lit(0.5)), '0.5');
      expect(serializeExpr(LiteralExpr(true)), 'true');
      expect(serializeExpr(LiteralExpr(false)), 'false');
      expect(serializeExpr(LiteralExpr(null)), 'null');
    });

    test('variables and references', () {
      expect(serializeExpr(VarExpr('count')), r'$count');
      expect(serializeExpr(VarExpr('x')), r'$x');
      expect(serializeExpr(ref('rows')), 'rows');
      expect(
        serializeExpr(IndexExpr(FieldAccessExpr(ref('data'), 'rows'), lit(0))),
        'data.rows[0]',
      );
      expect(
        serializeExpr(
          FieldAccessExpr(
              IndexExpr(FieldAccessExpr(ref('data'), 'rows'), lit(0)), 'title'),
        ),
        'data.rows[0].title',
      );
    });

    test('unknown literals and node types fail loudly', () {
      expect(() => serializeExpr(LiteralExpr(Object())), throwsArgumentError);
      expect(() => serializeExpr(_UnknownExpr()), throwsArgumentError);
    });
  });

  group('round-trip', () {
    test('CHANGELOG examples re-parse and evaluate', () {
      const setup = 'a = 10\nb = 6\nc = 1';
      expect(renderValue('a - (b - c)', setup: setup), '5');
      expect(renderValue('a - ((b - c))', setup: setup), '5');
      final minus = serializeExpr(
          BinaryExpr('-', ref('a'), BinaryExpr('-', ref('b'), ref('c'))));
      expect(minus, 'a - (b - c)');
      expect(renderValue(minus, setup: setup), '5');

      expect(
          renderValue('"a " + (\$c ? "x" : "y")', setup: r'$c = true'), 'a x');
      expect(
          renderValue('"a " + (\$c ? "x" : "y")', setup: r'$c = false'), 'a y');
      final plus = serializeExpr(
        BinaryExpr('+', LiteralExpr('a '),
            TernaryExpr(VarExpr('c'), LiteralExpr('x'), LiteralExpr('y'))),
      );
      expect(plus, r'"a " + ($c ? "x" : "y")');
      expect(renderValue(plus, setup: r'$c = true'), 'a x');
      expect(renderValue(plus, setup: r'$c = false'), 'a y');

      expect(renderValue('-(a + b)', setup: 'a = 2\nb = 3'), '-5');
      final neg =
          serializeExpr(UnaryExpr('-', BinaryExpr('+', ref('a'), ref('b'))));
      expect(neg, '-(a + b)');
      expect(renderValue(neg, setup: 'a = 2\nb = 3'), '-5');
    });

    test('nested operators re-parse with the same meaning', () {
      expect(renderValue('(a + b) * c', setup: 'a = 2\nb = 3\nc = 4'), '20');
      final mul = serializeExpr(
          BinaryExpr('*', BinaryExpr('+', ref('a'), ref('b')), ref('c')));
      expect(mul, '(a + b) * c');
      expect(renderValue(mul, setup: 'a = 2\nb = 3\nc = 4'), '20');

      expect(renderValue('a ? b : c', setup: 'a = true\nb = 1\nc = 2'), '1');
      expect(renderValue('a ? b : c', setup: 'a = false\nb = 1\nc = 2'), '2');
      expect(
          renderValue('a || b ? c : d',
              setup: 'a = false\nb = true\nc = 1\nd = 2'),
          '1');
      expect(renderValue('--a', setup: 'a = 5'), '5');
      expect(renderValue('@Count([1, 2]) + 1'), '3');
      expect(renderValue('@Round(1.26, 1)'), '1.3');
    });

    test('right-operand parentheses survive re-parse and evaluation', () {
      // a / (b / c) = 4.0, (a / b) / c = 1.0
      final div = serializeExpr(
          BinaryExpr('/', ref('a'), BinaryExpr('/', ref('b'), ref('c'))));
      expect(div, 'a / (b / c)');
      expect(renderValue(div, setup: 'a = 12\nb = 6\nc = 2'), '4.0');
      // a % (b * c) = 4, (a % b) * c = 0
      final mod = serializeExpr(
          BinaryExpr('%', ref('a'), BinaryExpr('*', ref('b'), ref('c'))));
      expect(mod, 'a % (b * c)');
      expect(renderValue(mod, setup: 'a = 10\nb = 2\nc = 3'), '4');
    });

    test('member and index access re-parses', () {
      const setup = 'data = {rows: [{title: "hi"}]}';
      expect(renderValue('data.rows[0].title', setup: setup), 'hi');
      final title = serializeExpr(
        FieldAccessExpr(
            IndexExpr(FieldAccessExpr(ref('data'), 'rows'), lit(0)), 'title'),
      );
      expect(title, 'data.rows[0].title');
      expect(renderValue(title, setup: setup), 'hi');
    });

    test('strings with escapes re-parse', () {
      final escaped = serializeExpr(LiteralExpr('a "b"\n'));
      expect(escaped, r'"a \"b\"\n"');
      expect(renderValue(escaped), 'a "b"\n');
    });

    test('objects with quoted keys re-parse', () {
      final obj = serializeExpr(ObjectExpr([MapEntry('my-key', lit(1))]));
      expect(obj, '{"my-key": 1}');
      expect(renderValue(obj), '{my-key: 1}');
    });

    test('component calls re-parse as the same root', () {
      final call = serializeExpr(
        CallExpr('TextContent', [LiteralExpr('hi'), LiteralExpr('large')]),
      );
      expect(call, 'TextContent("hi", "large")');
      final root = parseRoot(call);
      expect(root.component, 'TextContent');
      expect(root.stringOf('text'), 'hi');
      expect(root.stringOf('size'), 'large');

      final stack = serializeExpr(
        CallExpr('Stack', [
          ListExpr([
            CallExpr('TextContent', [LiteralExpr('a')]),
            CallExpr('TextContent', [LiteralExpr('b')]),
          ]),
        ]),
      );
      expect(stack, 'Stack([TextContent("a"), TextContent("b")])');
      final stackRoot = parseRoot(stack);
      expect(stackRoot.component, 'Stack');
      expect(stackRoot.nodesOf('children').map((c) => c.stringOf('text')),
          ['a', 'b']);
    });

    test('query and mutation statements re-parse', () {
      final query = serializeExpr(
        QueryExpr([
          LiteralExpr('get_orders'),
          ObjectExpr([MapEntry('limit', lit(5))])
        ]),
      );
      expect(query, 'Query("get_orders", {limit: 5})');
      // Query/mutation requests are recorded when the statement is
      // evaluated, so root reads the statement here.
      final qr = parseOpenUI(
        'orders = $query\nroot = TextContent("" + orders)',
        library,
      );
      expect(qr.errors, isEmpty);
      expect(qr.queries, hasLength(1));
      expect(qr.queries.first.tool, 'get_orders');
      expect(qr.queries.first.statementName, 'orders');

      final mutation = serializeExpr(
        QueryExpr([
          LiteralExpr('save'),
          ObjectExpr([MapEntry('id', lit(1))])
        ], isMutation: true),
      );
      expect(mutation, 'Mutation("save", {id: 1})');
      final mr = parseOpenUI(
        'm = $mutation\nroot = TextContent("" + m)',
        library,
      );
      expect(mr.errors, isEmpty);
      expect(mr.mutations, hasLength(1));
      expect(mr.mutations.first.tool, 'save');
    });
  });
}

class _UnknownExpr extends Expr {}
