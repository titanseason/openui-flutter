import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart';

// Component ids stamped at parse time (upstream componentId, Lang
// 1.2.0): a statement's own call takes the statement name, an inline
// call takes `name.n` in pre-order walk order. React has no unit
// tests for stamping in lang-core, so the cases below are written
// from the CHANGELOG and parser.ts buildResult.
void main() {
  final library = openUIStandardLibrary();

  test('top-level call takes the statement name', () {
    final r = parseOpenUI('''
root = Stack([TextContent("a")])
''', library);
    expect(r.errors, isEmpty);
    expect(r.root!.component, 'Stack');
    expect(r.root!.statementId, 'root');
    expect(r.root!.componentId, 'root');
  });

  test('inline calls take name.n in walk order', () {
    // CHANGELOG example: lead.2 is the third component in lead.
    final r = parseOpenUI('''
lead = Stack([TextContent("a"), TextContent("b"), TextContent("c")])
''', library);
    expect(r.errors, isEmpty);
    expect(r.root!.componentId, 'lead');
    final children = r.root!.nodesOf('children');
    expect(children.map((c) => c.componentId), ['lead.0', 'lead.1', 'lead.2']);
  });

  test('nested inline calls number in pre-order', () {
    final r = parseOpenUI('''
root = Stack([Card([TextContent("a"), TextContent("b")]), TextContent("c")])
''', library);
    expect(r.errors, isEmpty);
    expect(r.root!.componentId, 'root');
    final children = r.root!.nodesOf('children');
    expect(children[0].component, 'Card');
    expect(children[0].componentId, 'root.0');
    expect(children[0].nodesOf('children').map((c) => c.componentId),
        ['root.1', 'root.2']);
    expect(children[1].componentId, 'root.3');
  });

  test('ternary root has no bare id; branches are inline', () {
    final r = parseOpenUI(r'''
$compact = false
root = $compact ? TextContent("compact") : TextContent("full")
''', library);
    expect(r.errors, isEmpty);
    expect(r.root!.component, 'TextContent');
    expect(r.root!.stringOf('text'), 'full');
    expect(r.root!.statementId, 'root');
    // Walk order is cond, then, else: "compact" is root.0, "full" is
    // root.1, and the false branch renders here.
    expect(r.root!.componentId, 'root.1');
    final r2 = parseOpenUI(r'''
$compact = true
root = $compact ? TextContent("compact") : TextContent("full")
''', library);
    expect(r2.root!.stringOf('text'), 'compact');
    expect(r2.root!.componentId, 'root.0');
  });

  test('alias keeps the original statement id', () {
    final r = parseOpenUI('''
other = Card([TextContent("x")])
card = other
root = Stack([card])
''', library);
    expect(r.errors, isEmpty);
    final node = r.root!.nodesOf('children')[0];
    expect(node.component, 'Card');
    // statementId is re-stamped to the alias, componentId still
    // names where the component was written.
    expect(node.statementId, 'card');
    expect(node.componentId, 'other');
    expect(node.nodesOf('children')[0].componentId, 'other.0');
  });

  test('component in a \$variable default takes the \$ name', () {
    final r = parseOpenUI(r'''
$t = TextContent("x")
root = Stack([$t])
''', library);
    expect(r.errors, isEmpty);
    expect(r.root!.nodesOf('children')[0].componentId, r'$t');
  });

  test('components in Query params take ids', () {
    final r = parseOpenUI('''
q = Query("search", {"panel": Card([TextContent("x")])}, Stack([]))
root = Stack([q])
''', library);
    expect(r.errors, isEmpty);
    expect(r.queries, hasLength(1));
    final panel = r.queries.single.params['panel'];
    expect(panel, isA<ElementNode>());
    panel as ElementNode;
    expect(panel.component, 'Card');
    expect(panel.componentId, 'q.0');
    expect(panel.nodesOf('children')[0].componentId, 'q.1');
  });

  test('components in Mutation params take ids', () {
    final r = parseOpenUI('''
m = Mutation("save", {"panel": Card([TextContent("x")])})
root = Stack([m])
''', library);
    expect(r.errors, isEmpty);
    expect(r.mutations, hasLength(1));
    final panel = r.mutations.single.params['panel'];
    expect(panel, isA<ElementNode>());
    panel as ElementNode;
    expect(panel.component, 'Card');
    expect(panel.componentId, 'm.0');
    expect(panel.nodesOf('children')[0].componentId, 'm.1');
  });

  test('components in @Each templates take ids', () {
    final r = parseOpenUI('''
rows = [{"priority": "p1"}, {"priority": "p2"}]
tags = @Each(rows, "t", TextContent(t.priority))
root = Stack([tags])
''', library);
    expect(r.errors, isEmpty);
    final children = r.root!.nodesOf('children');
    expect(children.map((c) => c.component), ['TextContent', 'TextContent']);
    expect(children.map((c) => c.componentId), ['tags.0', 'tags.0']);
    expect(children.map((c) => c.stringOf('text')), ['p1', 'p2']);
  });

  // An unknown component in its own statement is stamped, then dropped
  // in materialize; it only affects numbering inside its own statement,
  // so siblings in other statements are unaffected.
  test(
      'unknown component in its own statement is dropped and does not break siblings',
      () {
    final r = parseOpenUI('''
root = Stack([ok, bad])
ok = TextContent("ok")
bad = NoSuch("x")
''', library);
    expect(r.errors.map((e) => e.code), contains('unknown-component'));
    final children = r.root!.nodesOf('children');
    expect(children.map((c) => c.component), ['TextContent']);
    expect(children[0].componentId, 'ok');
  });

  test('unknown component in the same statement consumes a number', () {
    // Upstream stamps unknown components before dropping them, so the
    // surviving sibling takes root.1, not root.0.
    final r = parseOpenUI('''
root = Stack([NoSuch("x"), TextContent("c")])
''', library);
    expect(r.errors.map((e) => e.code), contains('unknown-component'));
    final children = r.root!.nodesOf('children');
    expect(children.map((c) => c.component), ['TextContent']);
    expect(children[0].componentId, 'root.1');
  });

  test('last definition wins keeps the surviving ids', () {
    final r = parseOpenUI('''
root = TextContent("old")
root = TextContent("new")
''', library);
    expect(r.errors, isEmpty);
    expect(r.root!.stringOf('text'), 'new');
    expect(r.root!.componentId, 'root');
  });

  test('streaming reuse does not renumber', () {
    const text = '''
root = Stack([a, b])
a = TextContent("a")
b = Card([TextContent("b")])
''';
    List<String?> collectIds(ParseResult r) {
      final out = <String?>[];
      void walk(ElementNode node) {
        out.add(node.componentId);
        for (final value in node.props.values) {
          if (value is ElementNode) walk(value);
          if (value is List) {
            for (final item in value) {
              if (item is ElementNode) walk(item);
            }
          }
        }
      }

      if (r.root != null) walk(r.root!);
      return out;
    }

    final full = parseOpenUI(text, library);
    final expected = collectIds(full);
    expect(expected, ['root', 'a', 'b', 'b.0']);

    // Feed the program line by line, then re-parse the same text:
    // reused statements keep the ids they were stamped with.
    final parser = IncrementalOpenUIParser(library);
    var acc = '';
    ParseResult? last;
    for (final line in text.split('\n')) {
      acc += '$line\n';
      last = parser.parse(acc, streaming: true);
    }
    last = parser.parse(text, streaming: false);
    expect(collectIds(last), expected);
    final again = parser.parse(text, streaming: false);
    expect(collectIds(again), expected);
  });

  test('adding a line does not renumber existing statements', () {
    final parser = IncrementalOpenUIParser(library);
    var r = parser.parse('root = Stack([a])\na = TextContent("a")\n',
        streaming: true);
    expect(r.root!.nodesOf('children')[0].componentId, 'a');
    r = parser.parse(
        'root = Stack([a, b])\na = TextContent("a")\nb = TextContent("b")\n',
        streaming: false);
    expect(r.errors, isEmpty);
    final children = r.root!.nodesOf('children');
    expect(children.map((c) => c.componentId), ['a', 'b']);
  });
}
