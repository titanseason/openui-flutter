import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart';

// Tests for dataSources(): the static core of Lang 1.2.0's
// data-sources, ported from lang-core's parser/data-sources.ts.
// Upstream has no unit test for it (its coverage lives in cloud
// tests), so the cases here are written from data-sources.ts and
// the Lang 1.2.0 CHANGELOG.
void main() {
  final library = openUIStandardLibrary();

  ProgramSources sourcesOf(String program) {
    final result = parseOpenUI(program, library);
    final found = dataSources(result);
    expect(found, isNotNull, reason: 'dataSources returned null');
    return found!;
  }

  ComponentSources component(ProgramSources s, String id) {
    final c = s.components[id];
    expect(c, isNotNull, reason: 'missing component $id');
    return c!;
  }

  test('reads a query directly', () {
    final s = sourcesOf('''
q = Query("sales", {"region": "us"})
root = TextContent("" + @Count(q.rows))
''');
    expect(s.components.keys, ['root']);
    final text = component(s, 'root').props['text']!;
    expect(text.queries, ['q']);
    expect(text.via, isEmpty);
    expect(text.state, isEmpty);
    expect(text.components, isEmpty);
    expect(text.expr, '"" + @Count(q.rows)');
    expect(s.formulas, isEmpty);
  });

  test('reads a query through an intermediate statement: via and formulas', () {
    // The Lang 1.2.0 CHANGELOG example: `now = @First(totals.rows)`.
    final s = sourcesOf('''
totals = Query("totals", {})
now = @First(totals.rows)
root = TextContent(now.revenue)
''');
    final text = component(s, 'root').props['text']!;
    expect(text.queries, ['totals']);
    expect(text.via, ['now']);
    expect(text.state, isEmpty);
    expect(text.components, isEmpty);
    expect(text.expr, 'now.revenue');
    expect(s.formulas, {'now': '@First(totals.rows)'});
  });

  test('reads a \$variable used in a query argument', () {
    final s = sourcesOf('''
\$region = "us"
q = Query("sales", {"region": \$region})
root = TextContent(q.count)
''');
    final text = component(s, 'root').props['text']!;
    expect(text.queries, ['q']);
    expect(text.via, isEmpty);
    expect(text.state, ['region']);
    expect(text.expr, 'q.count');
  });

  test('reads a \$variable directly', () {
    final s = sourcesOf('''
\$note = "hi"
root = TextContent(\$note)
''');
    final text = component(s, 'root').props['text']!;
    expect(text.queries, isEmpty);
    expect(text.via, isEmpty);
    expect(text.state, ['note']);
    expect(text.expr, '\$note');
  });

  test('follows an alias to the same component', () {
    final s = sourcesOf('''
other = Card([TextContent("x")])
card = other
root = Stack([card])
''');
    expect(s.components.keys,
        unorderedEquals(['other', 'other.0', 'card', 'root']));
    expect(identical(s.components['card'], s.components['other']), isTrue);
    final card = component(s, 'card');
    expect(card.props['children']!.components, ['other.0']);
    final root = component(s, 'root');
    expect(root.props['children']!.components, ['card']);
    expect(root.queries, isEmpty);
    expect(root.via, isEmpty);
    expect(root.state, isEmpty);
  });

  test('a component in a prop gathers its sources into the parent', () {
    final s = sourcesOf('''
q = Query("sales", {})
root = Table([Col("Revenue", q.rows)])
''');
    final table = component(s, 'root');
    // The columns prop itself reads no query; the column does.
    expect(table.props['columns']!.queries, isEmpty);
    expect(table.props['columns']!.components, ['root.0']);
    // The gather phase merges the column's query into the table.
    expect(table.queries, ['q']);
    final col = component(s, 'root.0');
    expect(col.props['label']!.expr, '"Revenue"');
    expect(col.props['data']!.queries, ['q']);
    expect(col.props['data']!.expr, 'q.rows');
    expect(col.queries, ['q']);
  });

  test('@Each binding shadows a statement of the same name', () {
    final s = sourcesOf('''
item = Query("other", {})
items = Query("items", {})
root = Stack([@Each(items.rows, item, TextContent(item.name))])
''');
    expect(s.components.keys, unorderedEquals(['root', 'root.0']));
    final children = component(s, 'root').props['children']!;
    expect(children.queries, ['items']);
    expect(children.components, ['root.0']);
    // The loop variable reads the loop's list, not the statement.
    final text = component(s, 'root.0').props['text']!;
    expect(text.queries, ['items']);
    expect(text.expr, 'item.name');
    // The shadowed query statement is read nowhere.
    for (final c in s.components.values) {
      expect(c.queries, isNot(contains('item')));
    }
  });

  test('actions and mutations are not sources', () {
    final s = sourcesOf('''
q = Query("sales", {})
m = Mutation("save", {"id": q.id})
root = Stack([Button("Save", Action([Run(q)]))])
''');
    final button = component(s, 'root.0');
    expect(button.props['label']!.expr, '"Save"');
    final action = button.props['action']!;
    expect(action.queries, isEmpty);
    expect(action.via, isEmpty);
    expect(action.state, isEmpty);
    expect(action.components, isEmpty);
    expect(action.expr, 'Action([Run(q)])');
    // Neither the query inside the action nor the mutation's query
    // argument is read by any component.
    for (final c in s.components.values) {
      expect(c.queries, isEmpty);
      expect(c.via, isEmpty);
    }
    expect(s.formulas, isEmpty);
  });

  test('reading a mutation statement yields no sources', () {
    final s = sourcesOf('''
m = Mutation("save", {})
root = TextContent("" + m)
''');
    final text = component(s, 'root').props['text']!;
    expect(text.queries, isEmpty);
    expect(text.via, isEmpty);
    expect(text.state, isEmpty);
  });

  test('an alias cycle does not hang', () {
    final s = sourcesOf('''
a = b
b = a
root = TextContent(a)
''');
    final text = component(s, 'root').props['text']!;
    expect(text.queries, isEmpty);
    expect(text.state, isEmpty);
    // Each step of the cycle is listed once, innermost first.
    expect(text.via, ['b', 'a']);
    expect(s.formulas, {'b': 'a', 'a': 'b'});
  });

  test('a component in query args is a prop component, not top-level', () {
    final s = sourcesOf('''
q = Query("sales", {"filter": Card([TextContent("x")])})
root = TextContent("" + @Count(q.rows))
''');
    expect(s.components.keys, ['root']);
    final text = component(s, 'root').props['text']!;
    expect(text.queries, ['q']);
    expect(text.components, ['q.0']);
    expect(text.expr, '"" + @Count(q.rows)');
  });

  test('an orphaned statement component is not listed', () {
    final s = sourcesOf('''
root = TextContent("ok")
unused = Card([TextContent("no")])
''');
    expect(s.components.keys, ['root']);
  });

  test('@Each binding does not reach a same-named value statement', () {
    final s = sourcesOf('''
items = Query("items", {})
item = Card([TextContent("shadowed")])
root = Stack([@Each(items.rows, item, TextContent(item.name))])
''');
    // The loop variable shadows the statement: the Card is never
    // materialized, so it stays orphaned and is not listed.
    expect(s.components.keys, unorderedEquals(['root', 'root.0']));
  });

  test('no entry without a value statement calling the root component', () {
    final s = sourcesOf('''
\$x = Stack([TextContent("x")])
other = Card([TextContent("y")])
''');
    // No `root`, and the only Stack caller is a `$` statement, which
    // upstream's entry rule does not consider: nothing is orphaned.
    expect(s.components.keys,
        unorderedEquals([r'$x', r'$x.0', 'other', 'other.0']));
  });

  test('an unknown component argument does not reach', () {
    final s = sourcesOf('''
root = Stack([NoSuch(other)])
other = Card([TextContent("y")])
''');
    expect(s.components.keys, unorderedEquals(['root', 'root.0']));
  });

  test('a component argument past its parameter count does not reach', () {
    // Label takes one parameter (text); the second argument is never
    // materialized upstream, so the statement it names stays orphaned.
    final s = sourcesOf('''
root = Label("a", other)
other = Card([TextContent("y")])
''');
    expect(s.components.keys, ['root']);
  });

  test('a bare builtin call is a reference, not a call', () {
    final s = sourcesOf('''
items = Query("items", {})
root = Stack([Each(items.rows, item, TextContent(item.name))])
''');
    // Without the @, `Each` is a reference to a statement of that
    // name (there is none); its arguments never enter an expression,
    // so the TextContent inside is not listed and nothing is read.
    expect(s.components.keys, ['root']);
    expect(component(s, 'root').props['children']!.queries, isEmpty);
    expect(component(s, 'root').props['children']!.components, isEmpty);
  });

  test('a hand-built result with no program returns null', () {
    const result =
        ParseResult(root: null, errors: [], unresolved: []);
    expect(dataSources(result), isNull);
  });

  test('a deep chain of 201 statements resolves in order', () {
    final buf = StringBuffer();
    for (var i = 0; i < 200; i++) {
      buf.writeln('a$i = a${i + 1}');
    }
    buf.writeln('a200 = q.rows');
    buf.writeln('q = Query("sales", {})');
    buf.writeln('root = TextContent(a0)');
    final s = sourcesOf(buf.toString());
    final text = component(s, 'root').props['text']!;
    expect(text.queries, ['q']);
    // a0..a200: 201 statements between the component and the query.
    expect(text.via.length, 201);
    // Innermost first: the statement nearest the query comes first.
    expect(text.via.first, 'a200');
    expect(text.via.last, 'a0');
    expect(s.formulas.length, 201);
    expect(s.formulas['a200'], 'q.rows');
    expect(s.formulas['a199'], 'a200');
    expect(s.formulas['a0'], 'a1');
  });

  test('a too-deep chain leaves the component out and keeps the rest', () {
    // 50,000 links: each link reads the next link and the same
    // component statement, so every followed result stays tiny and
    // only the descent depth grows. Dart's stack overflows past
    // ~20,000 links (a 20,000-link chain still resolves); the
    // per-component guard catches it, so the component is left out
    // and the rest of the result stays complete.
    final buf = StringBuffer();
    buf.writeln(r'$flag = true');
    buf.writeln(r'root = $flag ? TextContent("ok") : TextContent(a0)');
    buf.writeln('card = Card([TextContent("x")])');
    const links = 50000;
    for (var i = 0; i < links; i++) {
      buf.writeln('a$i = [a${i + 1}, card]');
    }
    buf.writeln('a$links = [1, card]');
    final s = sourcesOf(buf.toString());
    expect(s.components.containsKey('root.1'), isFalse);
    expect(s.components.keys, containsAll(['root.0', 'card', 'card.0']));
    expect(component(s, 'root.0').props['text']!.expr, '"ok"');
  });
}
