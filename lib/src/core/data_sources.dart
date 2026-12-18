import 'lang.dart';
import 'serialize.dart';

/// A prop's sources: the queries it reads, directly or through
/// other statements, the statements in between, the `$variables` it
/// uses, the argument as written, and the components written in it.
/// No queries and no state: written in the program, not read from
/// data. (Upstream `PropSources`, which extends `Sources`.)
///
/// (No `Sources` base class here: that name is already a widget in
/// primitives.dart.)
class PropSources {
  const PropSources({
    this.queries = const [],
    this.via = const [],
    this.state = const [],
    required this.expr,
    this.components = const [],
  });

  /// Query statements it reads, directly or through other statements.
  final List<String> queries;

  /// Statements between it and those queries, e.g. `now` in
  /// `now = @First(totals.rows)`.
  final List<String> via;

  /// `$variables` it, or a statement it reads, uses.
  final List<String> state;

  /// The argument as written, e.g. `now.revenue`.
  final String expr;

  /// The components written in it, by id: its children, which have
  /// their own sources.
  final List<String> components;
}

/// What a component reads: the queries it reads, directly or through
/// other statements, the statements in between, the `$variables` it
/// uses, its props, and the components written in them. Each prop:
/// its own. (Upstream `ComponentSources`, which extends `Sources`.)
///
/// The query/via/state lists are assembled during [dataSources]; the
/// gather phase merges a component's children's sources into them in
/// place. Callers should treat the result as read-only.
class ComponentSources {
  const ComponentSources({
    this.queries = const [],
    this.via = const [],
    this.state = const [],
    required this.props,
  });

  /// Query statements it reads, directly or through other statements.
  final List<String> queries;

  /// Statements between it and those queries, e.g. `now` in
  /// `now = @First(totals.rows)`.
  final List<String> via;

  /// `$variables` it, or a statement it reads, uses.
  final List<String> state;

  /// By prop, named as in the library.
  final Map<String, PropSources> props;
}

/// Where a program's data comes from. (Upstream `ProgramSources`.)
class ProgramSources {
  const ProgramSources({required this.components, required this.formulas});

  /// Every component the program renders, by id: a statement's name,
  /// or `name.n` inside it.
  final Map<String, ComponentSources> components;

  /// The text of each statement in a `via`, e.g.
  /// `now: "@First(totals.rows)"`.
  final Map<String, String> formulas;
}

/// Where a program's data comes from, for a "where did this come
/// from" view: each component and prop's queries, the statements in
/// between and the `$variables` read. A component written only in a
/// query's arguments is listed though it does not render. A Mutation
/// or an action is not a source. Component ids are positions in this
/// parse, not stable keys. Null when [result] is not one the parser
/// returned, or has no statements yet.
///
/// A port of `@openuidev/lang-core` 1.2.0
/// `parser/data-sources.ts` (`dataSources`), static core only: the
/// live layer (upstream `useDataSources`, which adds each query's
/// tool name and arguments, loading state and result, and each
/// `$variable`'s value) is not part of this API.
ProgramSources? dataSources(ParseResult result) {
  final cached = _sourcesCache[result];
  if (cached != null) return cached;
  final program = parsedProgramOf(result);
  if (program == null) return null;
  final built =
      _DataSourcesBuilder(program.statements, program.library).build();
  if (built != null) _sourcesCache[result] = built;
  return built;
}

// Results are cached per parse result, like upstream's WeakMap cache.
final Expando<ProgramSources> _sourcesCache = Expando('dataSources');

/// What a walk found, and whether it leads to a query.
/// (Upstream `Found`.)
class _Found {
  final Set<String> queries = {};
  final Set<String> via = {};
  final Set<String> state = {};
  final Set<String> components = {};
  bool leads = false;
}

/// What an `@Each` loop binds: the list it iterates, and the bindings
/// outside the loop. (Upstream `Bindings` entry.)
class _Binding {
  const _Binding(this.list, this.outer);
  final Expr list;
  final Map<String, _Binding> outer;
}

/// The name an `@Each` binds: `"r"` or `r`. (Upstream `boundName`.)
String? _boundName(Expr arg) {
  if (arg is RefExpr) return arg.name;
  if (arg is LiteralExpr && arg.value is String) return arg.value as String;
  return null;
}

/// Child expressions of [e], in source order, for generic walks.
List<Expr> _childrenOf(Expr e) {
  if (e is CallExpr) return e.args;
  if (e is AtCallExpr) return e.args;
  if (e is ActionListExpr) return e.items;
  if (e is TernaryExpr) return [e.cond, e.thenExpr, e.elseExpr];
  if (e is BinaryExpr) return [e.left, e.right];
  if (e is UnaryExpr) return [e.expr];
  if (e is ListExpr) return e.items;
  if (e is ObjectExpr) return [for (final entry in e.entries) entry.value];
  if (e is FieldAccessExpr) return [e.base];
  if (e is IndexExpr) return [e.base, e.index];
  if (e is QueryExpr) return e.args;
  return const [];
}

/// Every node in [e]'s tree, pre-order.
void _forEachNode(Expr e, void Function(Expr) f) {
  f(e);
  for (final child in _childrenOf(e)) {
    _forEachNode(child, f);
  }
}

class _DataSourcesBuilder {
  _DataSourcesBuilder(this._statements, this._library)
      : _stateNames = _collectStateNames(_statements),
        _orphaned = _computeOrphaned(_statements, _library);

  final Map<String, Expr> _statements;
  final OpenUILibrary _library;

  /// `$variables` referenced anywhere in the program. Upstream
  /// auto-declares every `$var` a program references, so any
  /// `$variable` a walk meets counts as state.
  final Set<String> _stateNames;

  /// Value statements not reachable from the root (see
  /// [_computeOrphaned]); their components are not listed.
  final Set<String> _orphaned;

  // What a statement reads, walked once per parse; null while it is
  // walked, so a cycle stops.
  final Map<String, _Found?> _reached = {};
  final Map<String, ComponentSources> _components = {};

  static Set<String> _collectStateNames(Map<String, Expr> statements) {
    final names = <String>{};
    for (final expr in statements.values) {
      _forEachNode(expr, (node) {
        if (node is VarExpr) names.add(node.name);
      });
    }
    return names;
  }

  /// Value statements not reachable from the root. Upstream computes
  /// this during materialization: a statement is reached when a
  /// reference to it is touched, so reachability here is a static
  /// breadth-first walk from the entry statement over the references
  /// materialization would touch (see [_reachableRefs]): an `@Each`
  /// binding name, an unknown component's arguments, and a
  /// component's arguments past its parameter count do not reach.
  /// References from a Query's or Mutation's arguments and from a
  /// `$variable` default also reach, because upstream materializes
  /// those with the same context. The entry is `root`, else the first
  /// value statement calling the library root component, as in
  /// upstream's entry rule (the one-shot parser's runtime fallback
  /// may pick a later candidate when the first fails to render; the
  /// static walk uses the first caller).
  static Set<String> _computeOrphaned(
      Map<String, Expr> statements, OpenUILibrary library) {
    String? entry;
    final rootExpr = statements['root'];
    if (rootExpr != null && rootExpr is! QueryExpr) {
      entry = 'root';
    } else {
      for (final stmt in statements.entries) {
        if (stmt.key.startsWith(r'$') || stmt.value is QueryExpr) continue;
        if (stmt.value is CallExpr &&
            (stmt.value as CallExpr).name == library.root) {
          entry = stmt.key;
          break;
        }
      }
    }
    if (entry == null) return <String>{};
    final reachable = <String>{};
    final queue = <String>[entry];
    for (final stmt in statements.entries) {
      if (stmt.value is QueryExpr || stmt.key.startsWith(r'$')) {
        queue.add(stmt.key);
      }
    }
    while (queue.isNotEmpty) {
      final name = queue.removeLast();
      if (!reachable.add(name)) continue;
      final expr = statements[name];
      if (expr == null) continue;
      final refs = <String>{};
      _reachableRefs(expr, <String>{}, library, refs);
      queue.addAll(refs);
    }
    return {
      for (final stmt in statements.entries)
        if (stmt.key != entry &&
            !stmt.key.startsWith(r'$') &&
            stmt.value is! QueryExpr &&
            !reachable.contains(stmt.key))
          stmt.key,
    };
  }

  /// References a materialization-style walk touches: what upstream's
  /// `resolveRef` would delete from `unreached`. An `@Each` binding
  /// name does not touch the statement of the same name, a bare
  /// builtin name touches the statement of that name (upstream parses
  /// it as a reference), an unknown component's arguments are never
  /// touched, and a component only touches its first `def.params`
  /// arguments. Query and Mutation arguments and `$variable`
  /// defaults do touch, because upstream materializes those with the
  /// same context.
  static void _reachableRefs(
      Expr e, Set<String> scope, OpenUILibrary library, Set<String> out) {
    if (e is AtCallExpr && e.name == 'Each' && e.args.length >= 3) {
      final name = _boundName(e.args[1]);
      final inner = name == null ? scope : {...scope, name};
      for (var i = 0; i < e.args.length; i++) {
        if (i == 1) continue;
        _reachableRefs(e.args[i], i == 0 ? scope : inner, library, out);
      }
      return;
    }
    if (e is RefExpr) {
      if (!scope.contains(e.name)) out.add(e.name);
      return;
    }
    if (e is CallExpr) {
      if (builtinFunctionNames.contains(e.name) ||
          builtinActionNames.contains(e.name)) {
        // A bare builtin name is a reference upstream, not a call.
        if (!scope.contains(e.name)) out.add(e.name);
        return;
      }
      if (library.functionsByName.containsKey(e.name)) {
        for (final arg in e.args) {
          _reachableRefs(arg, scope, library, out);
        }
        return;
      }
      if (library.actionsByName.containsKey(e.name)) return;
      final def = library.byName[e.name];
      if (def == null) return; // Unknown component: never materialized.
      final count = def.props.length;
      for (var i = 0; i < count && i < e.args.length; i++) {
        _reachableRefs(e.args[i], scope, library, out);
      }
      return;
    }
    for (final child in _childrenOf(e)) {
      _reachableRefs(child, scope, library, out);
    }
  }

  ProgramSources? build() {
    try {
      // Each component call once, with the names the `@Each` loops
      // around it bind.
      for (final stmt in _statements.entries) {
        if (!_orphaned.contains(stmt.key) && stmt.value is! QueryExpr) {
          _visit(stmt.value, const <String, _Binding>{});
        }
      }
      // `card = other` renders `other`'s component under the name
      // `card`.
      for (final stmt in _statements.entries) {
        final target = _resolve(stmt.key);
        if (!_orphaned.contains(stmt.key) &&
            !identical(target, stmt.value) &&
            target is CallExpr &&
            target.componentId != null) {
          final existing = _components[target.componentId!];
          if (existing != null) _components[stmt.key] = existing;
        }
      }
      // A component also shows what the components in its props read,
      // e.g. a table its columns.
      final deep = <ComponentSources>{};
      void gather(ComponentSources entry) {
        if (!deep.add(entry)) return;
        for (final child in entry.props.values.expand((p) => p.components)) {
          final inner = _components[child];
          if (inner == null) continue;
          gather(inner);
          _mergeLists(entry.queries, inner.queries);
          _mergeLists(entry.via, inner.via);
          _mergeLists(entry.state, inner.state);
        }
      }

      for (final entry in _components.values) {
        gather(entry);
      }
      final formulas = <String, String>{};
      for (final entry in _components.values) {
        for (final name in entry.via) {
          formulas.putIfAbsent(name, () => serializeExpr(_statements[name]!));
        }
      }
      return ProgramSources(components: _components, formulas: formulas);
    } on StackOverflowError {
      // A program too deeply nested to walk.
      return null;
    }
  }

  static void _mergeLists(List<String> into, List<String> from) {
    for (final item in from) {
      if (!into.contains(item)) into.add(item);
    }
  }

  /// A call to a library component: not a built-in or library
  /// function or action, and not a reserved call. (Upstream
  /// `isComponent`: a Comp node without `fn` whose name is not in
  /// the call registry. A bare `CallExpr` is never a function call
  /// in this AST — `@`-calls are [AtCallExpr] — so no `fn` check is
  /// needed here.)
  bool _isComponent(CallExpr e) =>
      !builtinFunctionNames.contains(e.name) &&
      !builtinActionNames.contains(e.name) &&
      !_library.functionsByName.containsKey(e.name) &&
      !_library.actionsByName.containsKey(e.name);

  /// Whether [e] is an action call: `Action([...])`, an `@`-step, or
  /// a bare call to a library step name. Upstream's parser rejects a
  /// bare step call, so upstream never sees the third form; this port
  /// treats it as an action anyway, so its arguments are never read
  /// as data sources (a `Set` writes state, it does not read it).
  /// Bare built-in step names never reach here: [_walk] reads those
  /// as references first, as upstream parses them.
  bool _isAction(Expr e) {
    if (e is ActionListExpr) return true;
    if (e is AtCallExpr) return _isActionName(e.name);
    if (e is CallExpr) return _isActionName(e.name);
    return false;
  }

  bool _isActionName(String name) =>
      builtinActionNames.contains(name) ||
      _library.actionsByName.containsKey(name);

  /// Whether [e] is a lazy `@Each` loop: the only lazy function.
  /// (Upstream `isLoop`: a function call with `lazy` and at least
  /// three arguments. This AST has no `lazy` marker — `Each` is the
  /// only builtin with one — and a bare `Each(...)` is a reference
  /// in upstream, so only the `@`-form counts here.)
  bool _isLoop(AtCallExpr e) => e.name == 'Each' && e.args.length >= 3;

  /// A statement's value through aliases (`card = other`).
  Expr? _resolve(String name) {
    var target = _statements[name];
    final seen = <String>{name};
    while (target is RefExpr && !seen.contains(target.name)) {
      seen.add(target.name);
      target = _statements[target.name];
    }
    return target;
  }

  /// Whether a statement is a component call, or an alias of one.
  bool _renders(String name) {
    final target = _resolve(name);
    return target is CallExpr && _isComponent(target);
  }

  // What a statement reads, walked once per parse; null while it is
  // walked, so a cycle stops.
  _Found _follow(String name) {
    if (_reached.containsKey(name)) return _reached[name] ?? _Found();
    _reached[name] = null;
    final out = _Found();
    final target = _statements[name];
    if (target is QueryExpr && !target.isMutation) {
      out.queries.add(name);
      for (var i = 0; i < 2 && i < target.args.length; i++) {
        _walk(target.args[i], <String>{}, const <String, _Binding>{}, out);
      }
      out.leads = true;
    } else if (target != null && !(target is QueryExpr && target.isMutation)) {
      // Another statement: a step of the formula, unless it only
      // lists components.
      final leads = _walk(target, <String>{}, const <String, _Binding>{}, out);
      if (leads || out.components.isEmpty) out.via.add(name);
    }
    _reached[name] = out;
    return out;
  }

  // Into [out]; whether it leads to a query. `scope` holds names an
  // `@Each` binds, which shadow statements of the same name. A
  // component call is a child: listed, not read through.
  bool _walk(
      Expr e, Set<String> scope, Map<String, _Binding> binds, _Found out) {
    if (e is CallExpr &&
        (builtinFunctionNames.contains(e.name) ||
            builtinActionNames.contains(e.name))) {
      // Upstream parses a bare builtin name as a reference, not a
      // call (builtins require the @-prefix); follow it like one.
      return _walk(RefExpr(e.name), scope, binds, out);
    }
    if (_isAction(e)) return out.leads;
    if (e is CallExpr && _isComponent(e)) {
      if (e.componentId != null) out.components.add(e.componentId!);
      return out.leads;
    }
    if (e is AtCallExpr && _isLoop(e)) {
      final name = _boundName(e.args[1]);
      final inner = name == null ? scope : {...scope, name};
      // The list is read outside the loop, so its own name does not
      // shadow it.
      for (var i = 0; i < e.args.length; i++) {
        if (i == 1) continue;
        _walk(e.args[i], i == 0 ? scope : inner, binds, out);
      }
      return out.leads;
    }
    if (e is VarExpr) {
      if (_stateNames.contains(e.name)) out.state.add(e.name);
      return out.leads;
    }
    if (e is RefExpr) {
      if (scope.contains(e.name)) return out.leads;
      // A component statement, or an alias of one, renders under the
      // name written here.
      if (!binds.containsKey(e.name) && _renders(e.name)) {
        out.components.add(e.name);
        return out.leads;
      }
      final binding = binds[e.name];
      if (binding != null) {
        _walk(binding.list, <String>{}, binding.outer, out);
        return out.leads;
      }
      final from = _follow(e.name);
      _mergeInto(out, from);
      if (from.leads) out.leads = true;
      return out.leads;
    }
    for (final child in _childrenOf(e)) {
      _walk(child, scope, binds, out);
    }
    return out.leads;
  }

  static void _mergeInto(_Found out, _Found from) {
    out.queries.addAll(from.queries);
    out.via.addAll(from.via);
    out.state.addAll(from.state);
    out.components.addAll(from.components);
  }

  // What an argument reads, and the components written in it.
  Map<String, List<String>> _collect(Expr from, Map<String, _Binding> bound) {
    final out = _Found();
    _walk(from, <String>{}, bound, out);
    return {
      'queries': out.queries.toList(),
      'via': out.via.toList(),
      'state': out.state.toList(),
      'components': out.components.toList(),
    };
  }

  void _add(CallExpr node, String id, Map<String, _Binding> bound) {
    // Positional arguments map to props in the library's order.
    final def = _library.byName[node.name];
    final names = def?.props.map((p) => p.name).toList() ?? const <String>[];
    final props = <String, PropSources>{};
    for (var i = 0; i < names.length; i++) {
      if (i >= node.args.length) break;
      final arg = node.args[i];
      final found = _collect(arg, bound);
      props[names[i]] = PropSources(
        queries: found['queries']!,
        via: found['via']!,
        state: found['state']!,
        components: found['components']!,
        expr: serializeExpr(arg),
      );
    }
    List<String> union(List<String> Function(PropSources) pick) {
      final seen = <String>{};
      for (final prop in props.values) {
        seen.addAll(pick(prop));
      }
      return seen.toList();
    }

    _components[id] = ComponentSources(
      queries: union((p) => p.queries),
      via: union((p) => p.via),
      state: union((p) => p.state),
      props: props,
    );
  }

  // Each component call once, with the names the `@Each` loops around
  // it bind.
  void _visit(Expr e, Map<String, _Binding> bound) {
    if (e is CallExpr &&
        (builtinFunctionNames.contains(e.name) ||
            builtinActionNames.contains(e.name))) {
      // A bare builtin name is a reference upstream, not a call; its
      // arguments never enter an expression.
      return;
    }
    if (e is AtCallExpr && _isLoop(e)) {
      final name = _boundName(e.args[1]);
      final inner = name == null
          ? bound
          : (Map.of(bound)..[name] = _Binding(e.args[0], bound));
      for (var i = 0; i < e.args.length; i++) {
        if (i == 1) continue;
        _visit(e.args[i], i == 0 ? bound : inner);
      }
      return;
    }
    if (e is CallExpr && _isComponent(e) && e.componentId != null) {
      try {
        _add(e, e.componentId!, bound);
      } on StackOverflowError {
        // A chain of statements too long to walk: leave this
        // component out.
      }
    }
    for (final child in _childrenOf(e)) {
      _visit(child, bound);
    }
  }
}
