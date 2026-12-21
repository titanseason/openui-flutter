import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

// Kept on package:flutter/material.dart for Flutter < 3.47
// compatibility (SDK floor 3.27.4); material_ui needs 3.47+.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'controller.dart';
import '../charts/charts.dart';
import '../widgets/extra_widgets.dart';
import '../core/lang.dart';
import '../widgets/primitives.dart';
import '../core/registry.dart';
import 'theme.dart';

/// Resolves an icon prop that may be a string name (this port's
/// shorthand) or an Icon node (React's Icon ref, whose name and
/// category fallback both apply). Anything else yields null.
IconData? _iconFromProp(Object? value) {
  if (value is String) return iconByName(value);
  if (value is ElementNode && value.component == 'Icon') {
    return iconByName(value.stringOf('name'),
        value.props['category'] is String ? value.stringOf('category') : null);
  }
  return null;
}

/// Builds one built-in component. [ctx] is the renderer's facade: it
/// exposes exactly what a built-in builder may touch (theme, form
/// state, dispatch, child rendering, shared layout helpers), so a
/// builder never reaches into the renderer's private fields directly.
/// Custom registry builders keep their own, narrower signature.
typedef BuiltinBuilder = Widget Function(
    BuildContext context, ElementNode node, RendererContext ctx);

/// Facade over the renderer state handed to built-in builders. The
/// state class implements it by delegating to its private members;
/// a builder can be unit-tested against a fake of this interface
/// without a renderer.
abstract class RendererContext {
  OpenUIThemeData get theme;
  ChartColors get chartColors;
  bool get isStreaming;
  Object? stateValue(String key);
  bool stateHas(String key);
  void setValue(String key, Object? value);
  void markTouched(String key);
  bool isTouched(String key);
  bool hasCustomBuilder(String component);
  Future<void> dispatch(Object? action);
  Widget buildNode(ElementNode node);
  Widget flexLayout(ElementNode node, List<Widget> children);
  Widget cardBlock(ElementNode node);
  Widget cardItemCard(List<Widget> children);
  Widget bgCardItem(ElementNode node, Widget content);
  Widget numberedListTile(ElementNode item, int index);
  Widget trendWidget(Object? trend);
  List<String> strings(Object? value);
  List<ElementNode> seriesNodes(Object? value);
  ({List<String> labels, List<double?> values}) sliceData(ElementNode node);
  List<ElementNode> datasetNodes(Object? value);
  List<Map<String, Object?>> mapList(Object? value);
  List<double> numbers(Object? value);
}

class OpenUIRenderer extends StatefulWidget {
  const OpenUIRenderer({
    super.key,
    required this.library,
    this.response,
    this.isStreaming = false,
    this.onAction,
    this.onStateUpdate,
    this.initialState = const {},
    this.toolProvider,
    this.onToolError,
    this.registry,
    this.controller,
    this.onParseResult,
    this.onError,
  });
  final OpenUILibrary library;
  final String? response;
  final bool isStreaming;
  final void Function(ActionEvent)? onAction;
  final void Function(Map<String, Object?>)? onStateUpdate;

  /// Initial form state, read once at mount; later changes to the
  /// map passed here are ignored (standard initial* semantics).
  /// In controller mode the controller owns state and this is
  /// ignored. To reset after mount, dispatch a Reset action or
  /// rebuild with a new widget key.
  final Map<String, Object?> initialState;
  final OpenUIToolProvider? toolProvider;
  final void Function(String tool, Object error)? onToolError;

  /// Custom component builders. Lookup order: this registry first,
  /// then the controller/library registry, then the built-in
  /// builders. Note: an explicitly passed registry (even an empty
  /// one) shadows the controller/library registry — components
  /// found in neither fall back to the built-in builders, never
  /// to the library registry. Pass null (the default) to use the
  /// library registry.
  final ComponentRegistry? registry;

  /// Fired once with a parse's errors when streaming ends (or once
  /// for a non-streaming parse), never per frame during streaming.
  final void Function(List<OpenUIError>)? onParseResult;

  /// Fired at the same point as [onParseResult], once per
  /// non-warning error in that parse.
  final void Function(OpenUIError)? onError;

  /// Controller mode: when supplied, the controller wins over
  /// [response], [onAction], [onStateUpdate], [toolProvider] and
  /// [initialState] — the renderer displays the controller's parsed
  /// result and delegates form changes and actions to it. The old
  /// parameters keep working on their own, unchanged.
  final OpenUIController? controller;

  @override
  State<OpenUIRenderer> createState() => _OpenUIRendererState();
}

class _OpenUIRendererState extends State<OpenUIRenderer>
    implements RendererContext {
  late Map<String, Object?> _state;
  // Fields the user has genuinely interacted with (first edit or
  // blur), for FormControl validation. Key presence in state alone
  // is not touch: initialState, Set actions and query defaults all
  // put keys in state without interaction.
  final Set<String> _touchedFields = {};
  final Map<String, Object?> _queryData = {};
  final Map<String, String> _queryParams = {};
  final Map<String, String> _fetchingParams = {};
  final Map<String, String> _failedParams = {};
  final Map<String, Object> _queryErrors = {};
  final List<QueryRequest> _pendingFetches = [];
  var _fetchScheduled = false;
  var _lastQueries = <QueryRequest>[];
  var _lastMutations = <MutationRequest>[];
  // Parse-callback bookkeeping: callbacks are scheduled post-frame
  // (never fired during build), once per parse result, and never
  // while streaming — only when streaming ends.
  var _seenStreaming = false;
  var _parseCallbackScheduled = false;
  ParseResult? _parseCallbackPending;
  String? _parseCallbackKey;

  // Incremental parsing for standalone mode: the State owns one
  // parser per library content, so a growing response is parsed
  // incrementally across builds instead of fully re-parsed on every
  // build. The fingerprint covers names, not function implementations;
  // a host swapping implementations under the same names should
  // rebuild with a new widget key.
  IncrementalOpenUIParser? _incrementalParser;
  String _incrementalFingerprint = '';

  // Subtree memoization: _buildNode results cached by node identity.
  // The incremental parser returns the same ElementNode objects for
  // unchanged statements, so a rebuild after a streaming push (or a
  // form edit elsewhere) reuses the identical Widget for every pure
  // subtree — and Flutter's element update short-circuits identical
  // widgets without rebuilding below them. A subtree is cached only
  // when its build read no form state and ran no custom registry
  // builder (a host builder may close over mutable state). Theme and
  // streaming changes clear the cache; Query results arrive as new
  // nodes, so they miss naturally. Bounded: the cache clears at 1000
  // entries, so a long session cannot grow it without limit.
  // Host contract: never mutate a state or query value in place
  // (e.g. editing a list obtained from state). Change detection
  // compares by identity, so an in-place edit is invisible to the
  // cache and the UI goes stale; always assign a new object.
  final Map<ElementNode, Widget> _buildCache = {};
  var _stateReads = 0;
  var _customBuilderUsed = false;
  OpenUIColorScheme? _lastThemeColors;
  double _lastThemeCardRadius = -1;
  List<Color>? _lastThemePalette;
  WidgetBuilder? _lastThemeSkeletonBuilder;
  Widget Function(BuildContext context, OpenUIError error)?
      _lastThemeErrorBuilder;
  var _lastStreaming = false;

  String _libraryFingerprint(OpenUILibrary library) {
    return [
      library.root,
      ...library.components.map((c) => c.name),
      ...library.functions.map((f) => f.name),
      ...library.actions.map((a) => a.name)
    ].join('|');
  }

  /// Element-wise palette equality: lists have no value equality,
  /// and identical() would clear the cache whenever a host rebuilds
  /// an equal palette from a new list object.
  bool _paletteEquals(List<Color>? a, List<Color>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _maybeFireParseCallbacks(ParseResult result, bool streaming) {
    if (widget.onParseResult == null && widget.onError == null) return;
    if (streaming) {
      _seenStreaming = true;
      return;
    }
    final key =
        '${result.root?.statementId}|${result.root?.component}|${result.errors.map((e) => '${e.code}:${e.message}').join(',')}';
    if (_seenStreaming) {
      // Streaming just ended: fire even if the key matches a
      // previous parse, because this is a new completion.
      _seenStreaming = false;
    } else if (key == _parseCallbackKey) {
      return;
    }
    _parseCallbackKey = key;
    _parseCallbackPending = result;
    if (_parseCallbackScheduled) return;
    _parseCallbackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _parseCallbackScheduled = false;
      final pending = _parseCallbackPending;
      _parseCallbackPending = null;
      if (!mounted || pending == null) return;
      widget.onParseResult?.call(pending.errors);
      for (final e in pending.errors) {
        if (!e.warning) widget.onError?.call(e);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _state = Map.of(widget.initialState);
    widget.controller?.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant OpenUIRenderer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onControllerChanged);
      widget.controller?.addListener(_onControllerChanged);
      // A new controller parses with its own parser and state.
      _buildCache.clear();
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  bool get _controllerMode => widget.controller != null;
  bool get _effectiveStreaming =>
      _controllerMode ? widget.controller!.isStreaming : widget.isStreaming;
  OpenUIThemeData get _theme =>
      widget.controller?.effectiveTheme ?? OpenUIThemeData.light();

  /// Chart chrome from the theme: axis text from textMuted, grid
  /// from grid, borders from border.
  ChartColors get _chartColors => ChartColors(
      axisText: _theme.colors.textMuted,
      grid: _theme.colors.grid,
      border: _theme.colors.border);

  // RendererContext: built-in builders run through this facade,
  // never through the state's private fields directly.
  @override
  OpenUIThemeData get theme => _theme;
  @override
  ChartColors get chartColors => _chartColors;
  @override
  bool get isStreaming => _effectiveStreaming;
  @override
  Object? stateValue(String key) => _stateValue(key);
  @override
  bool stateHas(String key) => _stateHas(key);
  @override
  void setValue(String key, Object? value) => _setValue(key, value);
  @override
  void markTouched(String key) {
    // A newly touched field can gain a live error (e.g. blurring an
    // empty required field), so rebuild on the first touch. Edits
    // already rebuild through _setValue; re-touching is a no-op.
    if (_touchedFields.add(key) && mounted) setState(() {});
  }

  @override
  bool isTouched(String key) => _touchedFields.contains(key);

  /// Clears the touched flags for every key a Reset action removes.
  /// State and touched must stay in step: a reset form must not show
  /// errors until the user interacts again. Accepts a single action
  /// or a list of them (the shape Button actions arrive in).
  void _clearTouchedForReset(Object? action) {
    if (action is ActionValue) {
      if (action.name == 'Reset') {
        for (final a in action.args) {
          if (a is String) _touchedFields.remove(a);
        }
      }
    } else if (action is List) {
      for (final a in action) {
        _clearTouchedForReset(a);
      }
    }
  }

  @override
  bool hasCustomBuilder(String component) =>
      _effectiveRegistry?.lookup(component) != null;
  @override
  Future<void> dispatch(Object? action) => _dispatch(action);
  @override
  Widget buildNode(ElementNode node) => _buildNode(node);
  @override
  Widget flexLayout(ElementNode node, List<Widget> children) =>
      _flexLayout(node, children);
  @override
  Widget cardBlock(ElementNode node) => _cardBlock(node);
  @override
  Widget cardItemCard(List<Widget> children) => _cardItemCard(children);
  @override
  Widget bgCardItem(ElementNode node, Widget content) =>
      _bgCardItem(node, content);
  @override
  Widget numberedListTile(ElementNode item, int index) =>
      _numberedListTile(item, index);
  @override
  Widget trendWidget(Object? trend) => _trendWidget(trend);
  @override
  List<String> strings(Object? value) => _strings(value);
  @override
  List<ElementNode> seriesNodes(Object? value) => _seriesNodes(value);
  @override
  ({List<String> labels, List<double?> values}) sliceData(ElementNode node) =>
      _sliceData(node);
  @override
  List<ElementNode> datasetNodes(Object? value) => _datasetNodes(value);
  @override
  List<Map<String, Object?>> mapList(Object? value) => _mapList(value);
  @override
  List<double> numbers(Object? value) => _numbers(value);
  ComponentRegistry? get _effectiveRegistry =>
      widget.registry ??
      widget.controller?.registry ??
      // In controller mode the controller's library is the parsed one;
      // fall back to the widget's library otherwise.
      (widget.controller?.library ?? widget.library).registry;

  /// Form-state access that reads the controller in controller mode
  /// and the local map otherwise, so every bound widget (Input,
  /// Select, Chips, groups, DatePicker, Slider) works in both modes
  /// without duplicating its build code.
  Object? _stateValue(String key) {
    // Counts as a state read for memoization: a subtree that read
    // form state during build is never cached (see _buildNode).
    // Reads go through the controller's direct accessors, not the
    // copying formState getter, so a build over a large form does
    // not copy the whole map on every read.
    _stateReads++;
    return _controllerMode ? widget.controller!.formValue(key) : _state[key];
  }

  bool _stateHas(String key) {
    _stateReads++;
    return _controllerMode
        ? widget.controller!.hasFormValue(key)
        : _state.containsKey(key);
  }

  void _setValue(String key, Object? value) {
    // Every setValue call originates from a widget interaction
    // (onChanged handlers, Save Changes): it is the real-touch
    // signal for FormControl validation, unlike mere key presence
    // in state (initialState, Set actions, query defaults), which
    // never passes through here.
    _touchedFields.add(key);
    if (_controllerMode) {
      widget.controller!.setFormValue(key, value);
    } else {
      _updateState(key, value);
    }
  }

  void _updateState(String key, Object? value) {
    setState(() => _state[key] = value);
    widget.onStateUpdate?.call(Map.of(_state));
  }

  String _paramsKey(Map<String, Object?> params) {
    final keys = params.keys.toList()..sort();
    return keys.map((k) => '$k=${params[k]}').join('&');
  }

  void _scheduleFetches(List<QueryRequest> requests) {
    final provider = widget.toolProvider;
    if (provider == null) return;
    var added = false;
    for (final req in requests) {
      final key = _paramsKey(req.params);
      if (_queryData.containsKey(req.statementName) &&
          _queryParams[req.statementName] == key) {
        continue;
      }
      if (_fetchingParams[req.statementName] == key) continue;
      // A failed fetch is not retried on every build; only an explicit
      // @Run refetch (which clears _failedParams) retries it.
      if (_failedParams[req.statementName] == key) continue;
      if (_pendingFetches.any((p) =>
          p.statementName == req.statementName &&
          _paramsKey(p.params) == key)) {
        continue;
      }
      _pendingFetches.add(req);
      added = true;
    }
    if (!added || _fetchScheduled) return;
    _fetchScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchScheduled = false;
      final toFetch = List.of(_pendingFetches);
      _pendingFetches.clear();
      for (final req in toFetch) {
        unawaited(_fetchQuery(req));
      }
    });
  }

  Future<void> _fetchQuery(QueryRequest req) async {
    final provider = widget.toolProvider;
    if (provider == null) return;
    final key = _paramsKey(req.params);
    _fetchingParams[req.statementName] = key;
    try {
      final result = await provider(req.tool, req.params);
      if (!mounted) return;
      setState(() {
        _queryData[req.statementName] = result;
        _queryParams[req.statementName] = key;
        _queryErrors.remove(req.statementName);
        _failedParams.remove(req.statementName);
        _fetchingParams.remove(req.statementName);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fetchingParams.remove(req.statementName);
        _failedParams[req.statementName] = key;
        _queryErrors[req.statementName] = e;
      });
      widget.onToolError?.call(req.tool, e);
    }
  }

  void _refetchAllQueries() {
    final current = List.of(_lastQueries);
    for (final req in current) {
      _queryData.remove(req.statementName);
      _queryParams.remove(req.statementName);
      _failedParams.remove(req.statementName);
      _queryErrors.remove(req.statementName);
    }
    if (mounted) setState(() {});
    _scheduleFetches(current);
  }

  Future<void> _dispatch(Object? action) async {
    if (_controllerMode) {
      // The controller clears only its own state on Reset, so clear
      // the matching touched flags here before delegating; otherwise
      // a required-field error reappears right after Reset with no
      // new interaction (same fix as the renderer-mode Reset branch
      // in _dispatchSingle below).
      setState(() => _clearTouchedForReset(action));
      await widget.controller!.runAction(action);
      return;
    }
    if (action is List) {
      for (final a in action) {
        final ok = await _dispatchSingle(a);
        if (!ok) break; // a failed mutation stops the rest, per spec
      }
      return;
    }
    await _dispatchSingle(action);
  }

  /// Returns false only when a mutation failed (which stops an action list).
  Future<bool> _dispatchSingle(Object? action) async {
    if (action is! ActionValue) return true;
    switch (action.name) {
      case 'Set':
        if (action.args.isNotEmpty && action.args.first is String) {
          _updateState(action.args.first as String,
              action.args.length > 1 ? action.args[1] : null);
        }
        widget.onAction?.call(ActionEvent('set', action.args, Map.of(_state)));
        return true;
      case 'Reset':
        setState(() {
          for (final a in action.args) {
            if (a is String) {
              _state.remove(a);
              _touchedFields.remove(a);
            }
          }
        });
        widget.onStateUpdate?.call(Map.of(_state));
        widget.onAction
            ?.call(ActionEvent('reset', action.args, Map.of(_state)));
        return true;
      case 'Run':
        if (action.args.isEmpty || action.args.first is! String) return true;
        final ref = action.args.first as String;
        MutationRequest? mutation;
        for (final m in _lastMutations) {
          if (m.statementName == ref) mutation = m;
        }
        if (mutation != null) {
          final provider = widget.toolProvider;
          widget.onAction
              ?.call(ActionEvent('run', action.args, Map.of(_state)));
          if (provider == null) return true;
          try {
            final result = await provider(mutation.tool, mutation.params);
            widget.onAction?.call(ActionEvent(
                'mutationResult', [mutation.tool, result], Map.of(_state)));
            _refetchAllQueries();
            return true;
          } catch (e) {
            widget.onToolError?.call(mutation.tool, e);
            widget.onAction?.call(ActionEvent(
                'mutationError', [mutation.tool, '$e'], Map.of(_state)));
            return false;
          }
        }
        QueryRequest? query;
        for (final q in _lastQueries) {
          if (q.statementName == ref) query = q;
        }
        if (query != null) {
          _queryData.remove(query.statementName);
          _queryParams.remove(query.statementName);
          _failedParams.remove(query.statementName);
          _queryErrors.remove(query.statementName);
          _scheduleFetches([query]);
          // Rebuild immediately so the query shows its loading
          // state instead of stale data until the fetch completes.
          if (mounted) setState(() {});
          widget.onAction
              ?.call(ActionEvent('run', action.args, Map.of(_state)));
          return true;
        }
        widget.onAction?.call(ActionEvent('run', action.args, Map.of(_state)));
        return true;
      case 'ToAssistant':
        widget.onAction
            ?.call(ActionEvent('toAssistant', action.args, Map.of(_state)));
        return true;
      case 'OpenUrl':
        widget.onAction
            ?.call(ActionEvent('openUrl', action.args, Map.of(_state)));
        return true;
      default:
        widget.onAction
            ?.call(ActionEvent(action.name, action.args, Map.of(_state)));
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    ParseResult result;
    bool streaming;
    if (_controllerMode) {
      // parseCurrent re-parses with the controller's form state and
      // Query data and schedules fetches; it does not notify, so
      // calling it during build is safe (fetch completion notifies).
      result = widget.controller!.parseCurrent();
      streaming = widget.controller!.isStreaming;
    } else {
      final fingerprint = _libraryFingerprint(widget.library);
      if (_incrementalParser == null ||
          fingerprint != _incrementalFingerprint) {
        _incrementalParser = IncrementalOpenUIParser(widget.library);
        _incrementalFingerprint = fingerprint;
        // A new parser means all-new node identities; drop the cache
        // rather than leaking entries that can never hit again.
        _buildCache.clear();
      }
      result = _incrementalParser!.parse(
        widget.response ?? '',
        state: _state,
        queryData: _queryData,
        streaming: widget.isStreaming,
        failedQueries: _failedParams.keys.toSet(),
      );
      _lastQueries = result.queries;
      _lastMutations = result.mutations;
      _scheduleFetches(result.queries);
      streaming = widget.isStreaming;
    }
    _maybeFireParseCallbacks(result, streaming);
    final root = result.root;
    if (root == null) {
      if (streaming) {
        return _theme.skeletonBuilder != null
            ? _theme.skeletonBuilder!(context)
            : const _Skeleton();
      }
      if (_theme.errorBuilder != null) {
        return _theme.errorBuilder!(
            context, const OpenUIError('no-root', '暂无可显示的界面'));
      }
      return const Text('暂无可显示的界面');
    }
    // Memoization invalidation, before any _buildNode call: theme
    // colors, palette and radius are compared by value, so a host
    // rebuilding an equal theme from new objects does not clear
    // the cache; the builder callbacks have no value equality and
    // are still compared by identity. Streaming flags flip when
    // streaming ends.
    final theme = _theme;
    if (theme.colors != _lastThemeColors ||
        theme.cardRadius != _lastThemeCardRadius ||
        !_paletteEquals(theme.chartPalette, _lastThemePalette) ||
        !identical(theme.skeletonBuilder, _lastThemeSkeletonBuilder) ||
        !identical(theme.errorBuilder, _lastThemeErrorBuilder) ||
        _lastStreaming != streaming) {
      _buildCache.clear();
      _lastThemeColors = theme.colors;
      _lastThemeCardRadius = theme.cardRadius;
      _lastThemePalette = theme.chartPalette;
      _lastThemeSkeletonBuilder = theme.skeletonBuilder;
      _lastThemeErrorBuilder = theme.errorBuilder;
      _lastStreaming = streaming;
    }
    // Material ancestor: several components (ListTile, Chip, TextField,
    // CheckboxListTile, SwitchListTile) require one, and a host may place
    // the renderer under MaterialApp without a Scaffold.
    return Material(child: _buildNode(root));
  }

  Widget _buildNode(ElementNode node) {
    final cached = _buildCache[node];
    if (cached != null) return cached;
    final readsBefore = _stateReads;
    final customBefore = _customBuilderUsed;
    final built = _buildNodeInner(node);
    // A read anywhere inside (including a descendant) poisons the
    // whole subtree: the next build re-runs it and re-checks.
    if (_stateReads == readsBefore && _customBuilderUsed == customBefore) {
      if (_buildCache.length >= 1000) _buildCache.clear();
      _buildCache[node] = built;
    }
    return built;
  }

  Widget _buildNodeInner(ElementNode node) {
    // Lookup order: explicit registry first, controller/library
    // registry second (see _effectiveRegistry), the built-in
    // map third, empty last (never a crash).
    final builder = _effectiveRegistry?.lookup(node.component);
    if (builder != null) {
      // A subtree that ran a custom builder is never cached, since
      // the builder may close over host state; its pure built-in
      // children can still be cached via their own _buildNode calls.
      _customBuilderUsed = true;
      return builder(context, node, _buildNode);
    }
    // Built-in components are the default registry: a map lookup
    // by name. Unknown names (parent-only nodes like Col, Series,
    // Slice, and the item types) render empty, never a crash.
    return _builtinBuilders[node.component]?.call(context, node, this) ??
        const SizedBox.shrink();
  }

  // ---- Composite card helpers ----

  Widget _cardItemCard(List<Widget> children) {
    return Card(
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_theme.cardRadius)),
      margin: const EdgeInsets.all(4),
      child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children)),
    );
  }

  /// Gap for card blocks: a number is logical pixels, a string uses the
  /// React gap scale, absent gap defaults to 12 (React's
  /// --openui-small/medium-card-gap, i.e. space-m).
  double _cardGap(ElementNode node) {
    final gap = node.props['gap'];
    if (gap is num) return gap.toDouble();
    if (gap is String) return _gapValue(gap);
    return 12;
  }

  Widget _cardBlock(ElementNode node) {
    // SnippetCardBlock is grid-only in React; the mapper records a
    // type-mismatch for a carousel layout and falls back to grid.
    final layout = node.stringOf('layout', 'grid');
    final effectiveLayout =
        node.component == 'SnippetCardBlock' && layout == 'carousel'
            ? 'grid'
            : layout;
    final gap = _cardGap(node);
    final items = [for (final c in node.nodesOf('items')) _buildNode(c)];
    final Widget content;
    if (effectiveLayout == 'carousel') {
      content = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final w in items)
            Padding(
                padding: EdgeInsets.only(right: gap),
                child: SizedBox(width: 280, child: w))
        ]),
      );
    } else {
      content = _cardGrid(items, gap, node.props['responsive'] != false);
    }
    final Widget block = Padding(
        padding: const EdgeInsets.symmetric(vertical: 6), child: content);
    if (node.props['action'] != null) {
      return InkWell(
          onTap: () => _dispatch(node.props['action']), child: block);
    }
    return block;
  }

  /// React's card-block grid (CardBlockLayout + small/medium scss).
  /// Responsive (the default) uses container breakpoints: 1 column
  /// under 30rem (480), 2 under 48rem (768), rows above that.
  /// Non-responsive always uses rows. Rows hold at most 3 cards,
  /// balanced so the grid never ends with a lonely single card.
  /// Carousel items are 280 wide (React's 17.5rem); the grid's
  /// unbounded-width fallback keeps the old 280-wide Wrap.
  Widget _cardGrid(List<Widget> items, double gap, bool responsive) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!width.isFinite) {
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (final w in items) SizedBox(width: 280, child: w)
          ]);
        }
        if (responsive && width < 480) {
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (final w in items) SizedBox(width: width, child: w)
          ]);
        }
        if (responsive && width < 768) {
          final colWidth = (width - gap) / 2;
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (final w in items) SizedBox(width: colWidth, child: w)
          ]);
        }
        final rows = _rowConfiguration(items.length, 3);
        final rowWidgets = <Widget>[];
        var index = 0;
        for (final count in rows) {
          final rowItems = items.sublist(index, index + count);
          index += count;
          rowWidgets.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < rowItems.length; i++) ...[
                  if (i > 0) SizedBox(width: gap),
                  Expanded(child: rowItems[i]),
                ],
              ],
            ),
          );
        }
        final spaced = <Widget>[];
        for (var i = 0; i < rowWidgets.length; i++) {
          if (i > 0) spaced.add(SizedBox(height: gap));
          spaced.add(rowWidgets[i]);
        }
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: spaced);
      },
    );
  }

  /// Port of React's smallCardBlockUtils.getRowConfiguration: splits
  /// n items into rows of at most maxPerRow, avoiding a lonely single
  /// card in the last row when possible.
  List<int> _rowConfiguration(int n, int maxPerRow) {
    if (n <= 0) return [];
    if (n == 1) return [1];
    if (maxPerRow == 2) {
      final fullRows = n ~/ 2;
      final result = List<int>.filled(fullRows, 2, growable: true);
      if (n % 2 == 1) result.add(1);
      return result;
    }
    if (n % 3 == 0) return List<int>.filled(n ~/ 3, 3);
    if (n % 3 == 2) {
      final threes = n ~/ 3;
      final result = List<int>.filled(threes, 3, growable: true);
      result.insert((result.length / 2).ceil(), 2);
      return result;
    }
    final threes = (n - 4) ~/ 3;
    return [...List<int>.filled(threes, 3), 2, 2];
  }

  /// Card item with an optional gray background or background image.
  /// With a bg image the content sits on a translucent white scrim so
  /// text stays readable; bgImageAlt (when given) is the image's
  /// semantic label, as React's img alt.
  Widget _bgCardItem(ElementNode node, Widget content) {
    final bgImage =
        node.props['bgImageSrc'] is String ? node.stringOf('bgImageSrc') : null;
    final bgAlt =
        node.props['bgImageAlt'] is String ? node.stringOf('bgImageAlt') : null;
    final gray = node.stringOf('bgColor') == 'gray';
    if (bgImage == null) {
      return Card(
        color: gray ? Colors.grey.shade200 : null,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_theme.cardRadius)),
        margin: const EdgeInsets.all(4),
        child: Padding(padding: const EdgeInsets.all(12), child: content),
      );
    }
    final image = Image.network(bgImage,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => const SizedBox.shrink());
    return Card(
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_theme.cardRadius)),
      margin: const EdgeInsets.all(4),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
              child: bgAlt != null
                  ? Semantics(label: bgAlt, child: image)
                  : image),
          Container(
              color: Colors.white.withValues(alpha: 0.75),
              padding: const EdgeInsets.all(12),
              child: content),
        ],
      ),
    );
  }

  List<String> _strings(Object? v) {
    if (v is List) return v.map((e) => '$e').toList();
    return const [];
  }

  /// React's PieChart.ts buildSliceData fallback: when `values` is
  /// absent and `labels` holds Slice nodes, each Slice contributes
  /// its category and value. This runs before _strings, which would
  /// otherwise stringify the nodes. Applies to Pie, Radial and
  /// SingleStackedBar charts alike.
  ({List<String> labels, List<double?> values}) _sliceData(ElementNode node) {
    // A Query NULL stays null instead of becoming 0 (React #1772:
    // `toChartNumber`); a slice with no value is missing.
    final values = _numbersNullable(node.props['values']);
    if (values.isNotEmpty) {
      return (labels: _strings(node.props['labels']), values: values);
    }
    final slices = [
      for (final n in node.nodesOf('labels'))
        if (n.component == 'Slice') n
    ];
    if (slices.isEmpty) {
      return (labels: _strings(node.props['labels']), values: values);
    }
    return (
      labels: [for (final s in slices) s.stringOf('category')],
      values: [for (final s in slices) toChartNumber(s.props['value'])],
    );
  }

  /// Normalizes chart series data for the chart widgets, which
  /// only know ElementNodes. Series nodes pass through; plain
  /// {category, values} objects (React's SeriesSchema) become
  /// synthetic Series nodes with the same props. Nested lists (e.g.
  /// @Each results, which the _nodes prop type used to flatten) are
  /// flattened here instead, since these props are now _any.
  List<ElementNode> _seriesNodes(Object? value) {
    final out = <ElementNode>[];
    void add(Object? item) {
      if (item is List) {
        for (final e in item) {
          add(e);
        }
      } else if (item is ElementNode) {
        out.add(item);
      } else if (item is Map &&
          item['category'] is String &&
          item['values'] is List) {
        out.add(ElementNode(
            'Series',
            {
              'category': item['category'] as String,
              // Missing values stay in place (null), so positions
              // still line up with the categories (React #1772);
              // _seriesValues converts them downstream.
              'values': List.of(item['values'] as List),
            },
            ''));
      }
    }

    add(value);
    return out;
  }

  /// Same idea for scatter points: Point nodes pass through, plain
  /// {x, y, z?} objects (React's PointSchema) become synthetic Point
  /// nodes.
  List<ElementNode> _pointNodes(Object? value) {
    final out = <ElementNode>[];
    void add(Object? item) {
      if (item is List) {
        for (final e in item) {
          add(e);
        }
      } else if (item is ElementNode) {
        out.add(item);
      } else if (item is Map &&
          item.containsKey('x') &&
          item.containsKey('y')) {
        // The keys exist but the coordinates may be missing or
        // non-numeric: the point stays in place and
        // computeScatterLayout leaves it out (React #1772), so
        // onTap still reports the input index.
        final props = <String, Object?>{'x': item['x'], 'y': item['y']};
        if (item.containsKey('z')) props['z'] = item['z'];
        out.add(ElementNode('Point', props, ''));
      }
    }

    add(value);
    return out;
  }

  /// Scatter datasets normalized to ScatterSeries nodes. Both nodes
  /// and plain {name, points} objects (React's ScatterSeriesSchema)
  /// are rebuilt, so map points inside a node dataset are normalized
  /// too; the name falls back to `label` for old programs.
  List<ElementNode> _datasetNodes(Object? value) {
    final out = <ElementNode>[];
    void add(Object? item) {
      if (item is List) {
        for (final e in item) {
          add(e);
        }
      } else if (item is ElementNode) {
        final name = item.props['name'] is String
            ? item.stringOf('name')
            : (item.props['label'] is String ? item.stringOf('label') : '');
        out.add(ElementNode('ScatterSeries',
            {'name': name, 'points': _pointNodes(item.props['points'])}, ''));
      } else if (item is Map) {
        final name = item['name'] is String
            ? item['name'] as String
            : (item['label'] is String ? item['label'] as String : '');
        out.add(ElementNode('ScatterSeries',
            {'name': name, 'points': _pointNodes(item['points'])}, ''));
      }
    }

    add(value);
    return out;
  }

  /// Object props arrive as `Map<dynamic, dynamic>` from the Lang
  /// evaluator; normalize keys to strings for column/row objects.
  Map<String, Object?> _stringMap(Object? v) {
    if (v is Map) {
      return Map<String, Object?>.fromEntries(
          v.entries.map((e) => MapEntry('${e.key}', e.value)));
    }
    return const {};
  }

  List<Map<String, Object?>> _mapList(Object? v) {
    if (v is List) {
      return [
        for (final e in v)
          if (e is Map) _stringMap(e)
      ];
    }
    return const [];
  }

  List<double> _numbers(Object? v) {
    if (v is List) return v.map(_toNum).toList();
    return const [];
  }

  /// Chart values as numbers, null where missing (React's
  /// `toChartNumber`, #1772): a Query NULL stays null instead of
  /// becoming 0. Only chart data goes through this; [_numbers]
  /// keeps the old coerce-to-0 shape for sliders and other props.
  List<double?> _numbersNullable(Object? v) {
    if (v is List) return v.map(toChartNumber).toList();
    return const [];
  }

  /// React's `toNumber` for chart/slider values: numbers as-is,
  /// numeric strings parsed (unparsable -> 0), booleans as 1/0,
  /// everything else (including null) as 0. Never throws, so a
  /// dirty query result cannot crash the subtree: the old
  /// `as num?` cast threw on String elements.
  double _toNum(Object? e) {
    if (e is num) return e.toDouble();
    if (e is String) return double.tryParse(e.trim()) ?? 0;
    if (e is bool) return e ? 1 : 0;
    return 0;
  }

  // ---- Flex layout (Stack / Card) ----
  // Gap values follow React's --openui-space scale (none 0, xs 6,
  // s 8, m 12, l 18, xl 24, 2xl 36). When gap is absent, React's
  // renderers fall back to "m" (12).
  double _gapValue(String? gap) => switch (gap) {
        'none' => 0,
        'xs' => 6,
        's' => 8,
        'm' => 12,
        'l' => 18,
        'xl' => 24,
        '2xl' => 36,
        _ => 0,
      };

  Widget _flexLayout(ElementNode node, List<Widget> children) {
    final direction = node.stringOf('direction', 'column');
    // Absent gap falls back to "m" (12), as in React's renderers.
    final gap =
        node.props['gap'] is String ? _gapValue(node.stringOf('gap')) : 12.0;
    final alignName = node.props['align'] is String
        ? node.stringOf('align')
        : (direction == 'row' ? 'start' : 'stretch');
    final crossAxis = switch (alignName) {
      'start' => CrossAxisAlignment.start,
      'center' => CrossAxisAlignment.center,
      'end' => CrossAxisAlignment.end,
      'baseline' => CrossAxisAlignment.baseline,
      _ => CrossAxisAlignment.stretch,
    };
    final mainAxis = switch (node.stringOf('justify', 'start')) {
      'center' => MainAxisAlignment.center,
      'end' => MainAxisAlignment.end,
      'between' => MainAxisAlignment.spaceBetween,
      'around' => MainAxisAlignment.spaceAround,
      'evenly' => MainAxisAlignment.spaceEvenly,
      _ => MainAxisAlignment.start,
    };
    final textBaseline = crossAxis == CrossAxisAlignment.baseline
        ? TextBaseline.alphabetic
        : null;
    if (node.props['wrap'] == true) {
      final wrapAlignment = switch (node.stringOf('justify', 'start')) {
        'center' => WrapAlignment.center,
        'end' => WrapAlignment.end,
        'between' => WrapAlignment.spaceBetween,
        'around' => WrapAlignment.spaceAround,
        'evenly' => WrapAlignment.spaceEvenly,
        _ => WrapAlignment.start,
      };
      return Wrap(
        direction: direction == 'row' ? Axis.horizontal : Axis.vertical,
        spacing: gap,
        runSpacing: gap,
        alignment: wrapAlignment,
        children: children,
      );
    }
    final spaced = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        spaced.add(
            direction == 'row' ? SizedBox(width: gap) : SizedBox(height: gap));
      }
      spaced.add(children[i]);
    }
    if (direction == 'row') {
      return Row(
          mainAxisAlignment: mainAxis,
          crossAxisAlignment: crossAxis,
          textBaseline: textBaseline,
          children: spaced);
    }
    return Column(
        mainAxisAlignment: mainAxis,
        crossAxisAlignment: crossAxis,
        textBaseline: textBaseline,
        children: spaced);
  }

  // ---- Metric trend ----
  // trend is a {direction: up/down, value: number} map.
  Widget _trendWidget(Object? trend) {
    if (trend is! Map) return const SizedBox.shrink();
    final up = trend['direction'] == 'up';
    final value = trend['value'];
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Text('${up ? '▲' : '▼'}${value ?? ''}',
          style: TextStyle(color: up ? Colors.green : Colors.red)),
    );
  }

  // ---- Numbered list tile (ListBlock variant=number) ----
  Widget _numberedListTile(ElementNode item, int index) {
    return ListTile(
      leading: CircleAvatar(
          radius: 12,
          child: Text('$index', style: const TextStyle(fontSize: 12))),
      title: Text(item.stringOf('title')),
      subtitle: item.props['subtitle'] is String
          ? Text(item.stringOf('subtitle'))
          : null,
      trailing: item.props['actionLabel'] is String
          ? TextButton(
              onPressed: _effectiveStreaming
                  ? null
                  : () => _dispatch(item.props['action']),
              child: Text(item.stringOf('actionLabel')))
          : null,
      onTap:
          item.props['action'] != null && item.props['actionLabel'] is! String
              ? () => _dispatch(item.props['action'])
              : null,
    );
  }
}

/// The default registry: every built-in component, by name.
/// The custom registry in _buildNodeInner is consulted first,
/// so a host builder with the same name overrides the built-in.
final Map<String, BuiltinBuilder> _builtinBuilders = {
  '__Skeleton': _buildSkeleton,
  '__QueryError': _buildQueryError,
  'Stack': _buildStack,
  'Card': _buildCard,
  'CardHeader': _buildCardHeader,
  'TextContent': _buildTextContent,
  'MarkDownRenderer': _buildMarkDownRenderer,
  'Callout': _buildCallout,
  'Image': _buildImage,
  'Table': _buildTable,
  'BarChart': _buildBarChart,
  'LineChart': _buildLineChart,
  'PieChart': _buildPieChart,
  'Form': _buildForm,
  'Input': _buildInput,
  'Select': _buildSelect,
  'Button': _buildButton,
  'Chips': _buildChips,
  'Tabs': _buildTabs,
  'TabItem': _buildTabItem,
  'Accordion': _buildAccordion,
  'AccordionItem': _buildAccordionItem,
  'Steps': _buildSteps,
  'StepsItem': _buildStepsItem,
  'Carousel': _buildCarousel,
  'Separator': _buildSeparator,
  'Modal': _buildModal,
  'Text': _buildText,
  'BoldText': _buildText,
  'TextCallout': _buildTextCallout,
  'ImageBlock': _buildImageBlock,
  'ImageGallery': _buildImageGallery,
  'ImageText': _buildImageText,
  'ImageTextLarge': _buildImageTextLarge,
  'IconText': _buildIconText,
  'CodeBlock': _buildCodeBlock,
  'InlineHeader': _buildInlineHeader,
  'Icon': _buildIcon,
  'EditableTable': _buildEditableTable,
  'AreaChart': _buildAreaChart,
  'RadarChart': _buildRadarChart,
  'HorizontalBarChart': _buildHorizontalBarChart,
  'RadialChart': _buildRadialChart,
  'SingleStackedBarChart': _buildSingleStackedBarChart,
  'ScatterChart': _buildScatterChart,
  'TagBlock': _buildTagBlock,
  'Tag': _buildTag,
  'EntityList': _buildEntityList,
  'MetricIndicatorInline': _buildMetricIndicatorInline,
  'MetricIndicatorWithStrikethrough': _buildMetricIndicatorWithStrikethrough,
  'FormControl': _buildFormControl,
  'Label': _buildLabel,
  'TextArea': _buildTextArea,
  'DatePicker': _buildDatePicker,
  'Slider': _buildSlider,
  'CheckBoxGroup': _buildCheckBoxGroup,
  'SwitchGroup': _buildSwitchGroup,
  'RadioGroup': _buildRadioGroup,
  'OptionCards': _buildOptionCards,
  'Buttons': _buildButtons,
  'IconButton': _buildIconButton,
  'ListBlock': _buildListBlock,
  'ListItem': _buildListItem,
  'SnippetCardBlock': _buildCardBlock,
  'OverviewCardBlock': _buildCardBlock,
  'ContextCardBlock': _buildCardBlock,
  'CompositeCardBlock': _buildCardBlock,
  'VisualCardBlock': _buildCardBlock,
  'SnippetCardItem': _buildSnippetCardItem,
  'OverviewCardItem': _buildOverviewCardItem,
  'ContextCardItem': _buildContextCardItem,
  'CompositeCardItem': _buildCompositeCardItem,
  'VisualCardItem': _buildVisualCardItem,
};

Widget _buildSkeleton(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return ctx.theme.skeletonBuilder != null
      ? ctx.theme.skeletonBuilder!(context)
      : const _Skeleton();
}

Widget _buildQueryError(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // A Query failed and has no data and no initial value. The
  // tool call itself still reports through onToolError (old
  // mode) / the controller's onError stream exactly once per
  // failed fetch; this is only the view.
  final tool = node.stringOf('tool');
  if (ctx.theme.errorBuilder != null) {
    return ctx.theme.errorBuilder!(
        context, OpenUIError('tool-error', '数据加载失败：$tool'));
  }
  return Text('数据加载失败：$tool');
}

Widget _buildStack(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return ctx.flexLayout(
      node, [for (final c in node.nodesOf('children')) ctx.buildNode(c)]);
}

Widget _buildCard(BuildContext context, ElementNode node, RendererContext ctx) {
  // Variant/flex only: the card carries no sources.
  final cardBody = ctx.flexLayout(
      node, [for (final c in node.nodesOf('children')) ctx.buildNode(c)]);
  return switch (node.stringOf('variant', 'card')) {
    'clear' => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6), child: cardBody),
    'sunk' => Card(
        color: Colors.grey.shade100,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ctx.theme.cardRadius)),
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: Padding(padding: const EdgeInsets.all(12), child: cardBody),
      ),
    _ => Card(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ctx.theme.cardRadius)),
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: Padding(padding: const EdgeInsets.all(12), child: cardBody),
      ),
  };
}

Widget _buildCardHeader(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // Both props are optional now; an empty header renders nothing.
  if (node.props['title'] is! String && node.props['subtitle'] is! String) {
    return const SizedBox.shrink();
  }
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (node.props['title'] is String)
          Text(node.stringOf('title'),
              style:
                  const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        if (node.props['subtitle'] is String)
          Text(node.stringOf('subtitle'),
              style: const TextStyle(color: Colors.grey)),
      ],
    ),
  );
}

Widget _buildTextContent(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final size = node.stringOf('size', 'default');
  final style = switch (size) {
    'small' => const TextStyle(fontSize: 13, color: Colors.grey),
    'large' => const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
    'small-heavy' => const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
    'large-heavy' => const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
    _ => const TextStyle(fontSize: 15),
  };
  final textContent = node.stringOf('text');
  return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text(textContent, style: style));
}

Widget _buildMarkDownRenderer(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final body = _MarkdownWidget(text: node.stringOf('textMarkdown'));
  return switch (node.stringOf('variant', 'clear')) {
    'card' => Card(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ctx.theme.cardRadius)),
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: Padding(padding: const EdgeInsets.all(12), child: body),
      ),
    'sunk' => Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(12),
        color: Colors.grey.shade100,
        child: body),
    _ => body,
  };
}

Widget _buildCallout(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // visible == false renders nothing; absent means visible.
  if (node.props['visible'] == false) return const SizedBox.shrink();
  final calloutColor = switch (node.stringOf('variant')) {
    'warning' => ctx.theme.colors.warning,
    'error' => ctx.theme.colors.danger,
    'success' => ctx.theme.colors.success,
    'neutral' => ctx.theme.colors.textMuted,
    _ => ctx.theme.colors.info,
  };
  return Container(
    margin: const EdgeInsets.symmetric(vertical: 6),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: calloutColor.withValues(alpha: 0.08),
      border: Border(left: BorderSide(color: calloutColor, width: 4)),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(node.stringOf('title'),
            style: const TextStyle(fontWeight: FontWeight.bold)),
        Text(node.stringOf('description')),
      ],
    ),
  );
}

Widget _buildImage(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final src = node.props['src'] is String ? node.stringOf('src') : null;
  // src is optional now; without it the required alt text is shown.
  if (src == null) {
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(node.stringOf('alt')));
  }
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        src,
        height: 180,
        width: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => Container(
          height: 120,
          color: Colors.grey.shade200,
          alignment: Alignment.center,
          child: Text(node.stringOf('alt', '图片加载失败')),
        ),
      ),
    ),
  );
}

/// React's `asArray` for Table column data: null renders as no
/// rows, a list renders as-is, and a scalar renders as a single
/// row instead of being dropped.
List<Object?> _asArray(Object? data) {
  if (data == null) return const [];
  if (data is List) return data;
  return [data];
}

Widget _buildTable(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final cols = node.nodesOf('columns');
  if (cols.isEmpty) return const SizedBox.shrink();
  // A failed Query inside the columns used to degrade to an
  // empty column (an __QueryError node has no label/values).
  // Surface the error instead, consistently with the
  // __QueryError view for direct dependents: the theme error
  // builder when supplied, else the same failure text.
  ElementNode? failedCol;
  for (final c in cols) {
    if (c.component == '__QueryError') {
      failedCol = c;
      break;
    }
  }
  if (failedCol != null) {
    final tool = failedCol.stringOf('tool');
    if (ctx.theme.errorBuilder != null) {
      return ctx.theme.errorBuilder!(
          context, OpenUIError('tool-error', '数据加载失败：$tool'));
    }
    return Text('数据加载失败：$tool');
  }
  // A loading Query inside the columns becomes a __Skeleton
  // placeholder node; render a table-shaped skeleton instead
  // of an empty DataTable. (A Col with genuinely empty values
  // is not a skeleton and still renders a normal table.)
  if (cols.any((c) => c.component == '__Skeleton')) {
    return const TableSkeleton();
  }
  final rows = cols.map((c) => _asArray(c.props['data'])).toList();
  final rowCount = rows.fold<int>(0, (m, r) => math.max(m, r.length));
  return SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: DataTable(
      columns: [
        for (final c in cols) DataColumn(label: Text(c.stringOf('label')))
      ],
      rows: [
        for (var r = 0; r < rowCount; r++)
          DataRow(cells: [
            for (var ci = 0; ci < cols.length; ci++)
              DataCell(Text(ci < rows.length && r < rows[ci].length
                  ? '${rows[ci][r]}'
                  : ''))
          ]),
      ],
    ),
  );
}

/// BarChart stackGroups prop (React #1956): an object mapping
/// series category to a stack id. Non-object values and
/// non-string ids are dropped; an empty result reads as absent.
Map<String, String>? _stackGroupsOf(Object? value) {
  if (value is! Map) return null;
  final out = <String, String>{};
  for (final e in value.entries) {
    if (e.key is String && e.value is String) {
      out[e.key as String] = e.value as String;
    }
  }
  return out.isEmpty ? null : out;
}

Widget _buildBarChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return _ChartWidget(
      kind: _ChartKind.bar,
      categories: ctx.strings(node.props['labels']),
      series: ctx.seriesNodes(node.props['series']),
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors,
      stacked: node.stringOf('variant') == 'stacked',
      stackGroups: _stackGroupsOf(node.props['stackGroups']),
      xLabel: node.props['xLabel'] is String ? node.stringOf('xLabel') : null,
      yLabel: node.props['yLabel'] is String ? node.stringOf('yLabel') : null,
      height: node.props['height'] is num
          ? (node.props['height'] as num).toDouble()
          : null,
      density: node.stringOf('density', 'default'),
      condensed: node.props['condensed'] is bool
          ? node.props['condensed'] as bool
          : false,
      tickVariant: node.props['tickVariant'] is String
          ? node.stringOf('tickVariant')
          : null);
}

Widget _buildLineChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return _ChartWidget(
      kind: _ChartKind.line,
      categories: ctx.strings(node.props['labels']),
      series: ctx.seriesNodes(node.props['series']),
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors,
      curve: node.stringOf('variant', 'natural'),
      xLabel: node.props['xLabel'] is String ? node.stringOf('xLabel') : null,
      yLabel: node.props['yLabel'] is String ? node.stringOf('yLabel') : null,
      height: node.props['height'] is num
          ? (node.props['height'] as num).toDouble()
          : null,
      density: node.stringOf('density', 'default'),
      condensed: node.props['condensed'] is bool
          ? node.props['condensed'] as bool
          : false,
      tickVariant: node.props['tickVariant'] is String
          ? node.stringOf('tickVariant')
          : null);
}

Widget _buildPieChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final pie = ctx.sliceData(node);
  return _PieWidget(
      labels: pie.labels,
      values: pie.values,
      variant: node.stringOf('variant', 'pie'),
      appearance: node.stringOf('appearance', 'circular'),
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors);
}

Widget _buildForm(BuildContext context, ElementNode node, RendererContext ctx) {
  // Fields render in order, then the Buttons node. `name` is the
  // form identifier and renders nothing by itself.
  final formButtons = node.nodeOf('buttons');
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final c in node.nodesOf('fields')) ctx.buildNode(c),
      if (formButtons != null) ctx.buildNode(formButtons)
    ],
  );
}

/// A text field whose displayed text follows the external [value]:
/// unlike TextFormField(initialValue:), which reads its initial
/// value once, this widget syncs its controller whenever [value]
/// changes (external state edits, Set/Reset actions, host state).
/// User typing is never clobbered: syncing only assigns when the
/// controller text differs, so keystrokes (which echo back through
/// onChanged with the same text) keep focus and cursor. Never use
/// a ValueKey(value) here: it would rebuild on every keystroke
/// and drop focus.
class _SyncedTextField extends StatefulWidget {
  const _SyncedTextField({
    required this.value,
    this.enabled = true,
    this.obscureText = false,
    this.keyboardType,
    this.maxLines = 1,
    this.readOnly = false,
    this.decoration,
    this.onChanged,
    this.onTap,
    this.onBlur,
  });
  final String value;
  final bool enabled;
  final bool obscureText;
  final TextInputType? keyboardType;
  final int maxLines;
  final bool readOnly;
  final InputDecoration? decoration;
  final void Function(String)? onChanged;
  final VoidCallback? onTap;
  final VoidCallback? onBlur;
  @override
  State<_SyncedTextField> createState() => _SyncedTextFieldState();
}

class _SyncedTextFieldState extends State<_SyncedTextField> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _focusNode = FocusNode();
    _focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus) widget.onBlur?.call();
  }

  @override
  void didUpdateWidget(covariant _SyncedTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _controller,
      focusNode: _focusNode,
      enabled: widget.enabled,
      obscureText: widget.obscureText,
      keyboardType: widget.keyboardType,
      maxLines: widget.maxLines,
      readOnly: widget.readOnly,
      decoration: widget.decoration,
      onChanged: widget.onChanged,
      onTap: widget.onTap,
    );
  }
}

Widget _buildInput(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // State key is `name`; the old `label`/`bind` props are gone
  // (the label belongs on FormControl now).
  final inputKey = node.stringOf('name');
  final initial = ctx.stateHas(inputKey)
      ? '${ctx.stateValue(inputKey)}'
      : (node.props['value'] == null ? '' : '${node.props['value']}');
  final inputType = node.stringOf('type', 'text');
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: _SyncedTextField(
      value: initial,
      enabled: !ctx.isStreaming,
      obscureText: inputType == 'password',
      keyboardType: switch (inputType) {
        'email' => TextInputType.emailAddress,
        'number' => TextInputType.number,
        'url' => TextInputType.url,
        _ => TextInputType.text,
      },
      decoration: InputDecoration(
        hintText: node.props['placeholder'] is String
            ? node.stringOf('placeholder')
            : null,
        border: const OutlineInputBorder(),
      ),
      onChanged: (v) => ctx.setValue(inputKey, v),
      onBlur: () => ctx.markTouched(inputKey),
    ),
  );
}

Widget _buildSelect(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final selectKey = node.stringOf('name');
  return _SelectWidget(
    items: node.nodesOf('items'),
    stateKey: selectKey,
    stateValue: ctx.stateHas(selectKey)
        ? ctx.stateValue(selectKey)
        : node.props['value'],
    placeholder: node.props['placeholder'] is String
        ? node.stringOf('placeholder')
        : null,
    size: node.stringOf('size', 'medium'),
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

Widget _buildButton(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final destructive = node.stringOf('type', 'normal') == 'destructive';
  final buttonFontSize = switch (node.stringOf('size', 'medium')) {
    'extra-small' => 12.0,
    'small' => 13.0,
    'large' => 17.0,
    _ => 15.0,
  };
  final buttonPadding = switch (node.stringOf('size', 'medium')) {
    'extra-small' => const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    'small' => const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    'large' => const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
    _ => const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
  };
  final buttonLabel =
      Text(node.stringOf('label'), style: TextStyle(fontSize: buttonFontSize));
  final onPressed =
      ctx.isStreaming ? null : () => ctx.dispatch(node.props['action']);
  final button = switch (node.stringOf('variant', 'primary')) {
    'secondary' => OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
            padding: buttonPadding,
            foregroundColor: destructive ? Colors.red : null,
            side: destructive ? const BorderSide(color: Colors.red) : null),
        child: buttonLabel,
      ),
    'tertiary' => TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
            padding: buttonPadding,
            foregroundColor: destructive ? Colors.red : null),
        child: buttonLabel,
      ),
    _ => ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
            padding: buttonPadding,
            foregroundColor: destructive ? Colors.white : null,
            backgroundColor: destructive ? Colors.red : null),
        child: buttonLabel,
      ),
  };
  return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6), child: button);
}

Widget _buildChips(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final chipsKey = node.stringOf('name');
  return _ChipsWidget(
    items: node.nodesOf('items'),
    stateKey: chipsKey,
    stateValue: ctx.stateHas(chipsKey)
        ? ctx.stateValue(chipsKey)
        : node.props['defaultValue'],
    type: node.stringOf('type', 'multiple'),
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

Widget _buildTabs(BuildContext context, ElementNode node, RendererContext ctx) {
  return _TabsWidget(
      items: node.nodesOf('items'),
      buildNode: ctx.buildNode,
      isStreaming: ctx.isStreaming);
}

Widget _buildTabItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [for (final c in node.nodesOf('content')) ctx.buildNode(c)],
  );
}

// ---- Layout (remaining) ----
Widget _buildAccordion(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return _AccordionWidget(
      items: node.nodesOf('items'), buildNode: ctx.buildNode);
}

Widget _buildAccordionItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // A lone item outside an Accordion keeps the old independent-tile
  // behaviour; items inside an Accordion are rendered by
  // _AccordionWidget, which owns the shared open state.
  return _accordionItemTile(node, ctx.buildNode);
}

/// One accordion panel, rendered the same way whether it stands alone
/// or inside an [_AccordionWidget]: an ExpansionTile whose header is
/// the trigger and whose children are the item's content nodes.
Widget _accordionItemTile(
  ElementNode item,
  Widget Function(ElementNode) buildNode, {
  Key? key,
  bool initiallyExpanded = false,
  ValueChanged<bool>? onExpansionChanged,
}) {
  return ExpansionTile(
    key: key,
    initiallyExpanded: initiallyExpanded,
    onExpansionChanged: onExpansionChanged,
    title: Text(item.stringOf('trigger')),
    children: [for (final c in item.nodesOf('content')) buildNode(c)],
  );
}

// ---------------- Accordion ----------------
//
// React 0.18.10 (PR #862, issue #861): the accordion owns one shared
// open item instead of letting every panel expand independently.
// The open item is tracked by index, not by value, so a panel stays
// open while its value is still streaming in.

class _AccordionWidget extends StatefulWidget {
  const _AccordionWidget({required this.items, required this.buildNode});
  final List<ElementNode> items;
  final Widget Function(ElementNode) buildNode;
  @override
  State<_AccordionWidget> createState() => _AccordionWidgetState();
}

class _AccordionWidgetState extends State<_AccordionWidget> {
  // Null until the first render pass, mirroring React's prevItemCount
  // ref: a mount with every item present opens the first item, while
  // a later pass with more items opens the newest one.
  int? _prevItemCount;
  var _autoOpenIndex = -1;
  int? _openIndex;
  var _userHasInteracted = false;

  @override
  Widget build(BuildContext context) {
    // Ref-style updates during render, mirroring React: the first
    // pass opens the first item; a later pass with more items opens
    // the newest one. The updates are idempotent for identical
    // items, and a user tap disables auto-open from then on.
    if (!_userHasInteracted) {
      if (_prevItemCount == null) {
        if (widget.items.isNotEmpty) _autoOpenIndex = 0;
      } else if (widget.items.length > _prevItemCount!) {
        _autoOpenIndex = widget.items.length - 1;
      }
      _openIndex = (_autoOpenIndex >= 0 && _autoOpenIndex < widget.items.length)
          ? _autoOpenIndex
          : null;
    }
    _prevItemCount = widget.items.length;
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        for (var i = 0; i < widget.items.length; i++)
          // The key carries the open state, so a panel remounts (and
          // takes the new initiallyExpanded) when its open state
          // changes; the key is index-based, not value-based, so a
          // panel whose value is still streaming in keeps its state.
          _accordionItemTile(
            widget.items[i],
            widget.buildNode,
            key: ValueKey(
                'accordion-item-$i-${i == _openIndex ? 'open' : 'closed'}'),
            initiallyExpanded: i == _openIndex,
            onExpansionChanged: (expanded) {
              setState(() {
                _userHasInteracted = true;
                _openIndex = expanded ? i : null;
              });
            },
          ),
      ],
    );
  }
}

Widget _buildSteps(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < node.nodesOf('items').length; i++)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(
              radius: 12,
              child: Text('${i + 1}', style: const TextStyle(fontSize: 12))),
          const SizedBox(width: 8),
          Expanded(child: ctx.buildNode(node.nodesOf('items')[i]))
        ])
    ],
  );
}

Widget _buildStepsItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(node.stringOf('title'),
          style: const TextStyle(fontWeight: FontWeight.bold)),
      Text(node.stringOf('details'))
    ],
  );
}

Widget _buildCarousel(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // children is a list of slides; each slide is a list of nodes
  // (a bare node is leniently treated as a one-node slide).
  final slides = <List<ElementNode>>[];
  if (node.props['children'] is List) {
    for (final slide in (node.props['children'] as List)) {
      if (slide is List) {
        slides.add([
          for (final n in slide)
            if (n is ElementNode) n
        ]);
      } else if (slide is ElementNode) {
        slides.add([slide]);
      }
    }
  }
  if (slides.isEmpty) return const SizedBox.shrink();
  final sunk = node.stringOf('variant', 'card') == 'sunk';
  // PageView.builder: slide widgets are built on demand for the
  // pages the viewport asks for, instead of all slides up front
  // on every build (the previous PageView children list).
  return SizedBox(
    height: 220,
    child: PageView.builder(
      itemCount: slides.length,
      itemBuilder: (context, index) {
        final slide = slides[index];
        return Container(
          color: sunk ? Colors.grey.shade100 : null,
          child: SingleChildScrollView(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final c in slide) ctx.buildNode(c)]),
          ),
        );
      },
    ),
  );
}

Widget _buildSeparator(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // decorative separators are hidden from assistive tech, as
  // React's aria-hidden decorative separators.
  final Widget divider = node.stringOf('orientation', 'horizontal') ==
          'vertical'
      ? Center(
          child: Container(width: 1, height: 24, color: Colors.grey.shade300))
      : const Divider(height: 24);
  if (node.props['decorative'] == true) return ExcludeSemantics(child: divider);
  return divider;
}

Widget _buildModal(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // A real overlay dialog: the node itself renders nothing
  // inline; _ModalWidget shows the dialog once on first build
  // and never re-opens it after close for this render. When
  // the node leaves the tree its state is disposed, so a
  // Modal that re-enters the tree opens again. open == false
  // renders nothing and never opens the dialog.
  return _ModalWidget(
      node: node,
      buildNode: ctx.buildNode,
      open: node.props['open'] != false,
      size: node.stringOf('size', 'md'));
}

// ---- Content (remaining) ----
Widget _buildText(BuildContext context, ElementNode node, RendererContext ctx) {
  // value-first is a documented deviation from schema order
  // (see library.dart). variant number vs text is semantic
  // only in this port: no distinct styling. subtextVariant is
  // accepted but likewise has no distinct styling.
  final textBold = node.component == 'BoldText';
  final textSize = switch (node.stringOf('size', 'sm')) {
    'xs' => 11.0,
    'md' => 15.0,
    'lg' => 18.0,
    _ => 13.0,
  };
  final mainText = Text(node.stringOf('value'),
      style: TextStyle(
          fontSize: textSize, fontWeight: textBold ? FontWeight.bold : null));
  if (node.props['subtext'] is! String) {
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2), child: mainText);
  }
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        mainText,
        Text(node.stringOf('subtext'),
            style: TextStyle(fontSize: textSize - 1, color: Colors.grey))
      ],
    ),
  );
}

Widget _buildTextCallout(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final textCalloutColor = switch (node.stringOf('variant', 'neutral')) {
    'info' => Colors.blue,
    'warning' => Colors.orange,
    'success' => Colors.green,
    'danger' => Colors.red,
    _ => Colors.grey,
  };
  if (node.props['title'] is! String && node.props['description'] is! String) {
    return const SizedBox.shrink();
  }
  return Container(
    margin: const EdgeInsets.symmetric(vertical: 6),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: textCalloutColor.withValues(alpha: 0.08),
      border: Border(left: BorderSide(color: textCalloutColor, width: 4)),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (node.props['title'] is String)
          Text(node.stringOf('title'),
              style: const TextStyle(fontWeight: FontWeight.bold)),
        if (node.props['description'] is String)
          Text(node.stringOf('description')),
      ],
    ),
  );
}

Widget _buildImageBlock(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.network(node.stringOf('src'),
              height: 180,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => Container(
                  height: 120,
                  color: Colors.grey.shade200,
                  alignment: Alignment.center,
                  child: const Text('图片加载失败')))),
      if (node.props['alt'] is String)
        Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(node.stringOf('alt'),
                style: const TextStyle(color: Colors.grey, fontSize: 13))),
    ],
  );
}

Widget _buildImageGallery(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // Entries are {src, alt?, details?} maps; plain URL strings
  // are leniently accepted as src-only entries.
  final galleryEntries = <({String src, String? alt, String? details})>[];
  if (node.props['images'] is List) {
    for (final e in (node.props['images'] as List)) {
      if (e is Map && e['src'] is String) {
        galleryEntries.add((
          src: e['src'] as String,
          alt: e['alt'] is String ? e['alt'] as String : null,
          details: e['details'] is String ? e['details'] as String : null
        ));
      } else if (e is String) {
        galleryEntries.add((src: e, alt: null, details: null));
      }
    }
  }
  return SizedBox(
    height: 170,
    child: ListView(
      scrollDirection: Axis.horizontal,
      children: [
        for (final entry in galleryEntries)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(entry.src,
                      width: 200,
                      height: 140,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => Container(
                          width: 200,
                          height: 140,
                          color: Colors.grey.shade200,
                          alignment: Alignment.center,
                          child: Text(entry.alt ?? '图片加载失败',
                              style: const TextStyle(fontSize: 12)))),
                ),
                if (entry.details != null)
                  SizedBox(
                      width: 200,
                      child: Text(entry.details!,
                          style: const TextStyle(
                              color: Colors.grey, fontSize: 12))),
              ],
            ),
          ),
      ],
    ),
  );
}

Widget _buildImageText(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final imageTextSize = node.props['imageSize'] is num
      ? (node.props['imageSize'] as num).toDouble()
      : 80.0;
  final imageTextImage = ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Image.network(node.stringOf('src'),
        width: imageTextSize,
        height: imageTextSize,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => Container(
            width: imageTextSize,
            height: imageTextSize,
            color: Colors.grey.shade200,
            alignment: Alignment.center,
            child: Text(
                node.props['alt'] is String ? node.stringOf('alt') : '图片加载失败',
                style: const TextStyle(fontSize: 12)))),
  );
  final imageTextBody = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(node.stringOf('title'),
          style: TextStyle(
              fontWeight: node.props['bold'] == true ? FontWeight.bold : null)),
      if (node.props['subtitle'] is String)
        Text(node.stringOf('subtitle'),
            style: const TextStyle(color: Colors.grey)),
    ],
  );
  if (node.stringOf('layout', 'horizontal') == 'vertical') {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [imageTextImage, const SizedBox(height: 6), imageTextBody]);
  }
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      imageTextImage,
      const SizedBox(width: 8),
      Expanded(child: imageTextBody)
    ],
  );
}

Widget _buildImageTextLarge(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.network(node.stringOf('src'),
              height: 200,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => Container(
                  height: 120,
                  color: Colors.grey.shade200,
                  alignment: Alignment.center,
                  child: Text(
                      node.props['alt'] is String
                          ? node.stringOf('alt')
                          : '图片加载失败',
                      style: const TextStyle(fontSize: 12))))),
      const SizedBox(height: 6),
      Text(node.stringOf('title'),
          style: TextStyle(
              fontWeight: node.props['bold'] == true ? FontWeight.bold : null)),
      if (node.props['subtitle'] is String)
        Text(node.stringOf('subtitle'),
            style: const TextStyle(color: Colors.grey)),
    ],
  );
}

Widget _buildIconText(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // icon is an Icon node (React Icon ref) or a string name.
  final iconTextData = _iconFromProp(node.props['icon']) ?? Icons.circle;
  final iconSize = switch (node.stringOf('iconSize', 'm')) {
    'xs' => 12.0,
    's' => 16.0,
    'l' => 24.0,
    'xl' => 28.0,
    'sm' => 16.0,
    'md' => 20.0,
    'lg' => 24.0,
    _ => 20.0,
  };
  final iconVariant = node.stringOf('iconVariant', 'neutral');
  final iconColor = switch (iconVariant) {
    'info' => Colors.blue,
    'success' => Colors.green,
    'warning' => Colors.orange,
    'danger' => Colors.red,
    'neutral' => Colors.grey.shade700,
    _ => Colors.grey.shade700,
  };
  final iconWidget = switch (iconVariant) {
    'inverted' => Container(
        decoration:
            const BoxDecoration(color: Colors.black87, shape: BoxShape.circle),
        padding: const EdgeInsets.all(4),
        child: Icon(iconTextData, size: iconSize, color: Colors.white)),
    'filled' => Container(
        decoration: BoxDecoration(color: iconColor, shape: BoxShape.circle),
        padding: const EdgeInsets.all(4),
        child: Icon(iconTextData, size: iconSize, color: Colors.white)),
    'soft' => Container(
        decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.12), shape: BoxShape.circle),
        padding: const EdgeInsets.all(4),
        child: Icon(iconTextData, size: iconSize, color: iconColor)),
    _ => Icon(iconTextData, size: iconSize, color: iconColor),
  };
  final iconTextBody = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(node.stringOf('title'),
          style: TextStyle(
              fontWeight: node.props['bold'] == true ? FontWeight.bold : null)),
      if (node.props['subtitle'] is String)
        Text(node.stringOf('subtitle'),
            style: const TextStyle(color: Colors.grey)),
    ],
  );
  if (node.stringOf('layout', 'horizontal') == 'vertical') {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [iconWidget, const SizedBox(height: 6), iconTextBody]);
  }
  return Row(children: [
    iconWidget,
    const SizedBox(width: 6),
    Expanded(child: iconTextBody)
  ]);
}

Widget _buildCodeBlock(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // Plain text by decision (no highlighting); language is shown
  // as a caption above the code.
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(node.stringOf('language'),
          style: const TextStyle(color: Colors.grey, fontSize: 12)),
      Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(10),
        color: Colors.grey.shade100,
        child: Text(node.stringOf('codeString'),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
      ),
    ],
  );
}

Widget _buildInlineHeader(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(node.stringOf('heading'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        if (node.props['description'] is String)
          Text(node.stringOf('description'),
              style: const TextStyle(color: Colors.grey, fontSize: 13)),
      ],
    ),
  );
}

Widget _buildIcon(BuildContext context, ElementNode node, RendererContext ctx) {
  // category picks the fallback icon when the name does not
  // resolve, as in React's categoryFallbacks.
  return Icon(iconByName(node.stringOf('name'),
      node.props['category'] is String ? node.stringOf('category') : null));
}

// ---- Data (remaining) ----
/// Table column widths accept numbers or numeric strings ("120");
/// anything else falls back to 120 instead of throwing.
double _tableColumnWidth(Object? raw) {
  if (raw is num) {
    final w = raw.toDouble();
    return w.isFinite ? w : 120.0;
  }
  if (raw is String) {
    // double.tryParse accepts 'NaN'/'Infinity', which would break
    // layout; treat non-finite results as an absent width.
    final parsed = double.tryParse(raw.trim());
    if (parsed != null && parsed.isFinite) return parsed;
    return 120.0;
  }
  return 120.0;
}

Widget _buildEditableTable(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // React shape: name/columns objects/data rows. Cell edits
  // write immediately to form state under
  // "<namespace>:<rowId>:<columnKey>" (namespace = name, or the
  // statement id when name is empty); "Save Changes" assembles
  // the full edited rows and writes them under `name` (skipped
  // when name is empty, since there is no key to submit under).
  final tableName = node.stringOf('name');
  final namespace = tableName.isEmpty ? node.statementId : tableName;
  final columns = ctx.mapList(node.props['columns']);
  final dataRows = ctx.mapList(node.props['data']);
  Object? cellValue(int r, int ci) {
    final key =
        '$namespace:${dataRows[r]['id'] ?? '$r'}:${columns[ci]['key'] ?? 'default'}';
    if (ctx.stateHas(key)) return ctx.stateValue(key);
    final values = dataRows[r]['values'];
    if (values is List && ci < values.length) return values[ci];
    return null;
  }

  Widget cellEditor(BuildContext context, int r, int ci) {
    final column = columns[ci];
    final key =
        '$namespace:${dataRows[r]['id'] ?? '$r'}:${column['key'] ?? 'default'}';
    final current = cellValue(r, ci);
    final width = _tableColumnWidth(column['width']);
    final type = '${column['type'] ?? 'text'}';
    Widget field;
    switch (type) {
      case 'select':
        final options = ctx.mapList(column['options']);
        final currentValue = current;
        // The FormField variant's value parameter is deprecated, so
        // the selection follows external changes via initialValue
        // plus a key on the effective selection: a key change
        // rebuilds the field state, which re-reads initialValue.
        // (A key is safe here: a dropdown holds no text cursor,
        // unlike the text cells, where ValueKey would drop focus.
        // The cell key is part of the ValueKey so two select cells
        // in one row never collide.)
        final effective = options.any((o) => o['value'] == currentValue)
            ? currentValue
            : null;
        field = DropdownButtonFormField<Object?>(
          key: ValueKey('$key:$effective'),
          initialValue: effective,
          decoration: const InputDecoration(border: InputBorder.none),
          items: [
            for (final o in options)
              DropdownMenuItem<Object?>(
                  value: o['value'],
                  child: Text('${o['label'] ?? o['value'] ?? ''}'))
          ],
          onChanged: (v) => ctx.setValue(key, v),
        );
      case 'date-single':
        final initial = current == null ? '' : '$current';
        field = _SyncedTextField(
          value: initial,
          readOnly: true,
          decoration: const InputDecoration(border: InputBorder.none),
          onTap: () async {
            final parsed = DateTime.tryParse(initial);
            final picked = await showDatePicker(
                context: context,
                initialDate: parsed ?? DateTime.now(),
                firstDate: DateTime(1900),
                lastDate: DateTime(2100));
            if (picked != null) {
              ctx.setValue(key,
                  '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}');
            }
          },
        );
      case 'number':
        field = _SyncedTextField(
          value: current == null ? '' : '$current',
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(border: InputBorder.none),
          onChanged: (v) =>
              ctx.setValue(key, int.tryParse(v) ?? double.tryParse(v) ?? v),
        );
      case 'url':
        field = _SyncedTextField(
          value: current == null ? '' : '$current',
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(border: InputBorder.none),
          onChanged: (v) => ctx.setValue(key, v),
        );
      default:
        field = _SyncedTextField(
          value: current == null ? '' : '$current',
          decoration: const InputDecoration(border: InputBorder.none),
          onChanged: (v) => ctx.setValue(key, v),
        );
    }
    return SizedBox(width: width, child: field);
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (columns.isNotEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columns: [
              for (final c in columns)
                DataColumn(label: Text('${c['header'] ?? ''}'))
            ],
            rows: [
              for (var r = 0; r < dataRows.length; r++)
                DataRow(cells: [
                  for (var ci = 0; ci < columns.length; ci++)
                    DataCell(Builder(
                        builder: (context) => cellEditor(context, r, ci)))
                ]),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Align(
          alignment: Alignment.centerRight,
          child: ElevatedButton(
            onPressed: ctx.isStreaming
                ? null
                : () {
                    if (tableName.isEmpty) return;
                    final rows = [
                      for (var r = 0; r < dataRows.length; r++)
                        {
                          'id': dataRows[r]['id'] ?? '$r',
                          'values': [
                            for (var ci = 0; ci < columns.length; ci++)
                              cellValue(r, ci)
                          ],
                        },
                    ];
                    ctx.setValue(tableName, rows);
                  },
            child: const Text('Save Changes'),
          ),
        ),
      ),
    ],
  );
}

Widget _buildAreaChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return _ChartWidget(
      kind: _ChartKind.area,
      categories: ctx.strings(node.props['labels']),
      series: ctx.seriesNodes(node.props['series']),
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors,
      curve: node.stringOf('variant', 'natural'),
      xLabel: node.props['xLabel'] is String ? node.stringOf('xLabel') : null,
      yLabel: node.props['yLabel'] is String ? node.stringOf('yLabel') : null,
      height: node.props['height'] is num
          ? (node.props['height'] as num).toDouble()
          : null,
      density: node.stringOf('density', 'default'),
      condensed: node.props['condensed'] is bool
          ? node.props['condensed'] as bool
          : false,
      tickVariant: node.props['tickVariant'] is String
          ? node.stringOf('tickVariant')
          : null);
}

Widget _buildRadarChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return RadarChartWidget(
      categories: ctx.strings(node.props['labels']),
      series: ctx.seriesNodes(node.props['series']),
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors);
}

Widget _buildHorizontalBarChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return _ChartWidget(
      kind: _ChartKind.hbar,
      categories: ctx.strings(node.props['labels']),
      series: ctx.seriesNodes(node.props['series']),
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors,
      stacked: node.stringOf('variant') == 'stacked',
      xLabel: node.props['xLabel'] is String ? node.stringOf('xLabel') : null,
      yLabel: node.props['yLabel'] is String ? node.stringOf('yLabel') : null);
}

Widget _buildRadialChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final radial = ctx.sliceData(node);
  return RadialChartWidget(
      labels: radial.labels,
      values: radial.values,
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors);
}

Widget _buildSingleStackedBarChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final stacked = ctx.sliceData(node);
  return SingleStackedBarWidget(
      labels: stacked.labels,
      values: stacked.values,
      palette: ctx.theme.chartPalette,
      colors: ctx.chartColors);
}

Widget _buildScatterChart(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return _LabeledChart(
    xLabel: node.props['xLabel'] is String ? node.stringOf('xLabel') : null,
    yLabel: node.props['yLabel'] is String ? node.stringOf('yLabel') : null,
    colors: ctx.chartColors,
    child: ScatterChartWidget(
        series: ctx.datasetNodes(node.props['datasets']),
        palette: ctx.theme.chartPalette,
        colors: ctx.chartColors),
  );
}

Widget _buildTagBlock(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final tagSize = switch (node.stringOf('size', 'md')) {
    'sm' => 11.0,
    'lg' => 15.0,
    _ => 13.0,
  };
  return Wrap(spacing: 8, children: [
    for (final tag in ctx.strings(node.props['tags']))
      Chip(label: Text(tag, style: TextStyle(fontSize: tagSize)))
  ]);
}

Widget _buildTag(BuildContext context, ElementNode node, RendererContext ctx) {
  // icon is an Icon node (React Icon ref) or a string name.
  final tagColor = switch (node.stringOf('variant', 'neutral')) {
    'info' => Colors.blue.shade100,
    'success' => Colors.green.shade100,
    'warning' => Colors.orange.shade100,
    'danger' => Colors.red.shade100,
    _ => Colors.grey.shade200,
  };
  final tagFontSize = switch (node.stringOf('size', 'md')) {
    'sm' => 11.0,
    'lg' => 15.0,
    _ => 13.0,
  };
  return Chip(
    label: Text(node.stringOf('text'), style: TextStyle(fontSize: tagFontSize)),
    avatar: _iconFromProp(node.props['icon']) != null
        ? Icon(_iconFromProp(node.props['icon'])!, size: 18)
        : null,
    backgroundColor: tagColor,
  );
}

Widget _buildEntityList(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // rows are {left, right, rightVariant?} maps; rightVariant
  // 'number' renders the trailing value in tabular figures, as
  // in React. header/footer are row objects.
  final entityDense = node.stringOf('size', 'default') == 'small';
  Widget entityRow(Map map, {bool bold = false}) {
    // rightVariant styles only the trailing value, as in React;
    // the left title never gets tabular figures.
    final isNumber = map['rightVariant'] == 'number';
    final titleStyle =
        bold ? const TextStyle(fontWeight: FontWeight.bold) : null;
    final trailingStyle = (bold || isNumber)
        ? TextStyle(
            fontWeight: bold ? FontWeight.bold : null,
            fontFeatures:
                isNumber ? const [FontFeature.tabularFigures()] : null,
          )
        : null;
    return ListTile(
      dense: entityDense,
      leading: const CircleAvatar(child: Icon(Icons.person, size: 18)),
      title: Text(map['left'] is String ? map['left'] as String : '',
          style: titleStyle),
      trailing: Text(
          map['right'] is String
              ? map['right'] as String
              : (map['right'] == null ? '' : '${map['right']}'),
          style: trailingStyle),
    );
  }

  final entityChildren = <Widget>[];
  if (node.props['header'] is Map) {
    entityChildren.add(entityRow(node.props['header'] as Map, bold: true));
    entityChildren.add(const Divider(height: 1));
  }
  if (node.props['rows'] is List) {
    for (final row in (node.props['rows'] as List)) {
      if (row is Map) entityChildren.add(entityRow(row));
    }
  }
  if (node.props['footer'] is Map) {
    entityChildren.add(const Divider(height: 1));
    entityChildren.add(entityRow(node.props['footer'] as Map, bold: true));
  }
  return Column(children: entityChildren);
}

Widget _buildMetricIndicatorInline(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [
      Text('${node.props['value']}',
          style: const TextStyle(fontWeight: FontWeight.bold)),
      if (node.props['subtext'] is String)
        Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Text(node.stringOf('subtext'),
                style: const TextStyle(color: Colors.grey))),
      ctx.trendWidget(node.props['trend'])
    ]),
  );
}

Widget _buildMetricIndicatorWithStrikethrough(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [
      if (node.props['previousValue'] is String)
        Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(node.stringOf('previousValue'),
                style: const TextStyle(
                    decoration: TextDecoration.lineThrough,
                    color: Colors.grey))),
      Text('${node.props['value']}',
          style: const TextStyle(fontWeight: FontWeight.bold)),
      if (node.props['subtext'] is String)
        Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Text(node.stringOf('subtext'),
                style: const TextStyle(color: Colors.grey))),
      ctx.trendWidget(node.props['trend'])
    ]),
  );
}

// ---- Form (remaining) ----
Widget _buildFormControl(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // The mapper does not enforce the input union: any node is
  // accepted as `input`. Rules are validated live with
  // validateRules, but only for touched fields: a field counts
  // as touched when the user first edits it or moves focus away
  // (tracked explicitly via markTouched), never merely because
  // its name key exists in form state — initialState, Set
  // actions and query defaults all put keys in state without any
  // user interaction, so untouched fields never show an error.
  // There is no submit gate; hosts can call validateRules
  // directly for submit-time validation.
  final inputNode = node.nodeOf('input');
  final inputRules = inputNode?.props['rules'];
  final requiredMark =
      inputRules is Map && inputRules['required'] == true ? ' *' : '';
  String? validationError;
  if (inputNode != null && inputRules is Map) {
    final inputName = inputNode.stringOf('name');
    // Touched alone gates the error: an absent value validates as
    // null, so a required field blurred without typing still
    // reports (a stateHas gate would hide exactly that case).
    if (inputName.isNotEmpty && ctx.isTouched(inputName)) {
      validationError = validateRules(inputRules, ctx.stateValue(inputName));
    }
  }
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${node.stringOf('label')}$requiredMark',
            style: const TextStyle(fontWeight: FontWeight.bold)),
        if (inputNode != null) ctx.buildNode(inputNode),
        if (validationError != null)
          Text(validationError,
              style: const TextStyle(color: Colors.red, fontSize: 13)),
        if (node.props['hint'] is String)
          Text(node.stringOf('hint'),
              style: const TextStyle(color: Colors.grey, fontSize: 13))
      ],
    ),
  );
}

Widget _buildLabel(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text(node.stringOf('text'),
          style: const TextStyle(fontWeight: FontWeight.bold)));
}

Widget _buildTextArea(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final areaKey = node.stringOf('name');
  final initial = ctx.stateHas(areaKey)
      ? '${ctx.stateValue(areaKey)}'
      : (node.props['value'] == null ? '' : '${node.props['value']}');
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: _SyncedTextField(
      value: initial,
      maxLines:
          node.props['rows'] is num ? (node.props['rows'] as num).toInt() : 4,
      enabled: !ctx.isStreaming,
      decoration: InputDecoration(
          hintText: node.props['placeholder'] is String
              ? node.stringOf('placeholder')
              : null,
          border: const OutlineInputBorder()),
      onChanged: (v) => ctx.setValue(areaKey, v),
      onBlur: () => ctx.markTouched(areaKey),
    ),
  );
}

Widget _buildDatePicker(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // mode range uses showDateRangePicker and stores a
  // {from, to} map of yyyy-MM-dd strings, mirroring React's
  // DateRange {from, to} value shape.
  final dateKey = node.stringOf('name');
  if (node.stringOf('mode', 'single') == 'range') {
    final raw =
        ctx.stateHas(dateKey) ? ctx.stateValue(dateKey) : node.props['value'];
    return DateRangeField(
      stateKey: dateKey,
      value: raw is Map ? raw : null,
      enabled: !ctx.isStreaming,
      onChanged: (k, v) {
        if (k != null) ctx.setValue(k, v);
      },
    );
  }
  final value = ctx.stateHas(dateKey)
      ? '${ctx.stateValue(dateKey)}'
      : (node.props['value'] is String ? node.stringOf('value') : null);
  return DatePickerField(
    stateKey: dateKey,
    value: value,
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

Widget _buildSlider(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // Value is an array of numbers; single-thumb use takes the
  // first element, and writes back a one-element array.
  final sliderKey = node.stringOf('name');
  final sliderNumbers = ctx.numbers(ctx.stateHas(sliderKey)
      ? ctx.stateValue(sliderKey)
      : (node.props['value'] ?? node.props['defaultValue']));
  final sliderMin =
      node.props['min'] is num ? (node.props['min'] as num).toDouble() : 0.0;
  final sliderMax =
      node.props['max'] is num ? (node.props['max'] as num).toDouble() : 100.0;
  final sliderStep =
      node.props['step'] is num ? (node.props['step'] as num).toDouble() : null;
  return SliderField(
    label: node.props['label'] is String ? node.stringOf('label') : null,
    stateKey: sliderKey,
    value: sliderNumbers.isNotEmpty ? sliderNumbers.first : sliderMin,
    min: sliderMin,
    max: sliderMax,
    divisions: node.stringOf('variant') == 'discrete' &&
            sliderStep != null &&
            sliderStep > 0
        ? ((sliderMax - sliderMin) / sliderStep).round().clamp(1, 1000000)
        : null,
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, [v]);
    },
  );
}

Widget _buildCheckBoxGroup(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final checkKey = node.stringOf('name');
  return MultiSelectGroupWidget(
    items: node.nodesOf('items'),
    stateKey: checkKey,
    stateValue: ctx.stateHas(checkKey) ? ctx.stateValue(checkKey) : null,
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

Widget _buildSwitchGroup(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final switchKey = node.stringOf('name');
  return SwitchGroupWidget(
    items: node.nodesOf('items'),
    stateKey: switchKey,
    stateValue: ctx.stateHas(switchKey) ? ctx.stateValue(switchKey) : null,
    variant: node.stringOf('variant', 'clear'),
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

Widget _buildRadioGroup(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final radioKey = node.stringOf('name');
  return SingleSelectGroupWidget(
    items: node.nodesOf('items'),
    stateKey: radioKey,
    stateValue: ctx.stateHas(radioKey)
        ? ctx.stateValue(radioKey)
        : node.props['defaultValue'],
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

Widget _buildOptionCards(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final cardsKey = node.stringOf('name');
  return SingleSelectGroupWidget(
    items: node.nodesOf('items'),
    stateKey: cardsKey,
    stateValue: ctx.stateHas(cardsKey)
        ? ctx.stateValue(cardsKey)
        : node.props['defaultValue'],
    multi: node.stringOf('type', 'single') == 'multiple',
    asCards: true,
    buildNode: ctx.buildNode,
    enabled: !ctx.isStreaming,
    onChanged: (k, v) {
      if (k != null) ctx.setValue(k, v);
    },
  );
}

// ---- Actions (remaining) ----
Widget _buildButtons(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final buttons = [for (final c in node.nodesOf('buttons')) ctx.buildNode(c)];
  if (node.stringOf('direction', 'row') == 'column') {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: buttons);
  }
  return Wrap(spacing: 8, children: buttons);
}

Widget _buildIconButton(
    BuildContext context, ElementNode node, RendererContext ctx) {
  // icon is an Icon node (React Icon ref) or a string name;
  // name is used as the tooltip.
  final iconButtonSize = switch (node.stringOf('size', 'medium')) {
    'extra-small' => 16.0,
    'small' => 20.0,
    'large' => 28.0,
    _ => 24.0,
  };
  final iconButtonColor = switch (node.stringOf('variant', 'secondary')) {
    'primary' => Colors.blue,
    'tertiary' => null,
    _ => Colors.grey.shade700,
  };
  return Tooltip(
    message: node.stringOf('name'),
    child: IconButton(
      icon: Icon(_iconFromProp(node.props['icon']) ?? Icons.circle,
          size: iconButtonSize),
      color: iconButtonColor,
      style: node.stringOf('shape', 'circle') == 'square'
          ? IconButton.styleFrom(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4)))
          : null,
      onPressed:
          ctx.isStreaming ? null : () => ctx.dispatch(node.props['action']),
    ),
  );
}

// ---- Dialogue (remaining) ----
Widget _buildListBlock(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final listItems = node.nodesOf('items');
  Widget listBody;
  if (node.stringOf('variant', '') == 'number') {
    // Numbered leading is a ListBlock-level concern, but a host
    // ListItem builder still wins when one is registered: only
    // fall back to the numbered tile when no custom builder exists.
    final useCustom = ctx.hasCustomBuilder('ListItem');
    listBody = Column(
      children: [
        for (var i = 0; i < listItems.length; i++)
          useCustom
              ? ctx.buildNode(listItems[i])
              : ctx.numberedListTile(listItems[i], i + 1),
      ],
    );
  } else {
    listBody = Column(children: [for (final c in listItems) ctx.buildNode(c)]);
  }
  if (node.stringOf('size', 'default') == 'small') {
    listBody = ListTileTheme(
        data: const ListTileThemeData(dense: true), child: listBody);
  }
  return listBody;
}

Widget _buildListItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final listImage = node.props['image'];
  Widget? listLeading;
  if (listImage is Map && listImage['src'] is String) {
    final alt =
        listImage['alt'] is String ? listImage['alt'] as String : '图片加载失败';
    listLeading = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(listImage['src'] as String,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) => Container(
              width: 48,
              height: 48,
              color: Colors.grey.shade200,
              alignment: Alignment.center,
              child: Text(alt, style: const TextStyle(fontSize: 10)))),
    );
  }
  return ListTile(
    leading: listLeading ?? const Text('•'),
    title: Text(node.stringOf('title')),
    subtitle: node.props['subtitle'] is String
        ? Text(node.stringOf('subtitle'))
        : null,
    trailing: node.props['actionLabel'] is String
        ? TextButton(
            onPressed: ctx.isStreaming
                ? null
                : () => ctx.dispatch(node.props['action']),
            child: Text(node.stringOf('actionLabel')))
        : null,
    onTap: node.props['action'] != null && node.props['actionLabel'] is! String
        ? () => ctx.dispatch(node.props['action'])
        : null,
  );
}

// ---- Composite cards ----
// Blocks share items/layout/responsive/action/gap (React 0.18.1
// schemas); `responsive` switches the grid between container
// breakpoints (see _cardGrid).
Widget _buildCardBlock(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return ctx.cardBlock(node);
}

Widget _buildSnippetCardItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final lhs = node.nodeOf('lhs');
  final rhs = node.nodeOf('rhs');
  return ctx.cardItemCard([
    if (lhs != null) ctx.buildNode(lhs),
    if (rhs != null) ctx.buildNode(rhs)
  ]);
}

Widget _buildOverviewCardItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final top = node.nodeOf('top');
  final bottom = node.nodeOf('bottom');
  return ctx.cardItemCard([
    if (top != null) ctx.buildNode(top),
    if (bottom != null) ctx.buildNode(bottom)
  ]);
}

Widget _buildContextCardItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  return ctx.bgCardItem(
    node,
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (node.props['title'] is String)
          Text(node.stringOf('title'),
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        if (node.nodeOf('title') != null) ctx.buildNode(node.nodeOf('title')!),
        if (node.props['body'] is String)
          Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(node.stringOf('body'))),
      ],
    ),
  );
}

Widget _buildCompositeCardItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final header = node.nodeOf('header');
  final footer = node.props['footer'];
  final price = footer is Map ? footer['price'] : null;
  final button = footer is Map ? footer['button'] : null;
  return ctx.cardItemCard([
    if (header != null) ctx.buildNode(header),
    for (final c in node.nodesOf('body')) ctx.buildNode(c),
    if (price is ElementNode || button is ElementNode)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(children: [
          if (price is ElementNode) Expanded(child: ctx.buildNode(price)),
          if (button is ElementNode) ctx.buildNode(button)
        ]),
      ),
  ]);
}

Widget _buildVisualCardItem(
    BuildContext context, ElementNode node, RendererContext ctx) {
  final body = node.nodeOf('body');
  final tag = node.nodeOf('tag');
  return ctx.bgCardItem(
    node,
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (body != null) ctx.buildNode(body),
        if (tag != null)
          Padding(
              padding: const EdgeInsets.only(top: 6), child: ctx.buildNode(tag))
      ],
    ),
  );
}

/// Axis labels for charts: yLabel above, xLabel below, both small
/// and muted. The color comes from the chart theme (axisText), not
/// a hardcoded grey, so labels stay readable on dark themes.
class _LabeledChart extends StatelessWidget {
  const _LabeledChart(
      {required this.child,
      this.xLabel,
      this.yLabel,
      this.colors = const ChartColors()});
  final Widget child;
  final String? xLabel;
  final String? yLabel;
  final ChartColors colors;
  @override
  Widget build(BuildContext context) {
    if (xLabel == null && yLabel == null) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (yLabel != null)
          Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(yLabel!,
                  style: TextStyle(color: colors.axisText, fontSize: 12))),
        child,
        if (xLabel != null)
          Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Center(
                  child: Text(xLabel!,
                      style: TextStyle(color: colors.axisText, fontSize: 12)))),
      ],
    );
  }
}

/// A Modal node renders nothing inline and shows its content as a
/// real overlay dialog once, on first build. The dialog is shown
/// from a post-frame callback (never during build); the shown and
/// dismissed flags live in this widget's state, so they reset when
/// the Modal node leaves the tree and this state is disposed, or
/// when a different Modal statement takes the same position (see
/// didUpdateWidget), and a closed dialog never re-opens on a later
/// rebuild of the same statement.
class _ModalWidget extends StatefulWidget {
  const _ModalWidget(
      {required this.node,
      required this.buildNode,
      this.open = true,
      this.size = 'md'});
  final ElementNode node;
  final Widget Function(ElementNode) buildNode;
  final bool open;
  final String size;
  @override
  State<_ModalWidget> createState() => _ModalWidgetState();
}

class _ModalWidgetState extends State<_ModalWidget> {
  var _dialogShown = false;
  var _dismissed = false;
  var _showScheduled = false;
  var _reopenAfterClose = false;
  // Bumping this rebuilds only the open dialog's content from the
  // current node, so streaming updates and state changes inside
  // an open dialog show up without closing and reopening it.
  final _contentVersion = ValueNotifier<int>(0);
  // A bump scheduled but not yet delivered: didUpdateWidget runs
  // during the parent build, and notifying the dialog route's
  // listener synchronously would mark it dirty mid-build.
  var _contentBumpScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleShow();
  }

  @override
  void dispose() {
    _contentVersion.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _ModalWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The brief's guard is keyed by statement, not by widget instance:
    // Flutter reuses this stateful element by position, so a different
    // Modal statement at the same position must not inherit the first
    // statement's dismissed flag. Note: node identity alone is not a
    // key — every re-parse creates new ElementNode objects, so
    // identical() would reset on every rebuild and re-open a closed
    // dialog; statementId is the stable per-statement key.
    if (widget.node.statementId != oldWidget.node.statementId) {
      if (_dialogShown) {
        // The old dialog is still open; do not stack a second one on
        // top. Clear the dismissed flag and re-open once it closes.
        _reopenAfterClose = true;
        _dismissed = false;
      } else {
        _dismissed = false;
        _dialogShown = false;
        _showScheduled = false;
      }
    }
    // open flipping false -> true re-arms a previously closed dialog.
    if (widget.open && !oldWidget.open) {
      _dismissed = false;
      _dialogShown = false;
      _showScheduled = false;
    }
    // Live dialog content: the dialog route was built once, so
    // without this a state change or streaming update inside an
    // open dialog would never show. Rebuilding is cheap and
    // stateful descendants keep their state by position, so no
    // fingerprinting is needed. Statement changes keep the
    // existing close-and-reopen behavior above and are excluded
    // here to avoid morphing one statement's dialog into another.
    // The bump is deferred to post-frame: didUpdateWidget runs
    // during the parent build, and notifying the route's listener
    // synchronously would mark it dirty mid-build.
    if (_dialogShown &&
        widget.node.statementId == oldWidget.node.statementId &&
        !_contentBumpScheduled) {
      _contentBumpScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _contentBumpScheduled = false;
        if (mounted && _dialogShown) _contentVersion.value++;
      });
    }
    _scheduleShow();
  }

  void _scheduleShow() {
    if (!widget.open || _dismissed || _dialogShown || _showScheduled) return;
    _showScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showScheduled = false;
      if (!mounted || _dismissed || _dialogShown) return;
      _dialogShown = true;
      final dialogWidth = switch (widget.size) {
        'sm' => 280.0,
        'lg' => 520.0,
        _ => 400.0,
      };
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: widget.node.props['title'] is String
              ? Text(widget.node.stringOf('title'))
              : null,
          content: SizedBox(
            width: dialogWidth,
            child: SingleChildScrollView(
              child: ValueListenableBuilder<int>(
                valueListenable: _contentVersion,
                builder: (context, _, __) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final c in widget.node.nodesOf('children'))
                        widget.buildNode(c)
                    ],
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('关闭'))
          ],
        ),
      ).then((_) {
        if (_reopenAfterClose) {
          _reopenAfterClose = false;
          _dialogShown = false;
          _dismissed = false;
          _scheduleShow();
        } else {
          if (mounted) setState(() => _dismissed = true);
          _dialogShown = false;
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _Skeleton extends StatelessWidget {
  const _Skeleton();
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < 3; i++)
          Container(
            height: 16,
            margin: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(8)),
          ),
      ],
    );
  }
}

// ---------------- Markdown (flutter_markdown_plus) ----------------
// MarkDownRenderer now uses the flutter_markdown_plus package (full
// Markdown: headings, lists, tables, links, code blocks, inline code,
// bold/italic, blockquotes, etc.) instead of the previous hand-written
// subset. MarkdownBody sizes to its content, so it fits inside the
// renderer's Column without its own scroll view.

class _MarkdownWidget extends StatelessWidget {
  const _MarkdownWidget({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) {
    return MarkdownBody(data: text);
  }
}

// ---------------- Select / Chips ----------------

class _SelectWidget extends StatelessWidget {
  const _SelectWidget(
      {required this.items,
      required this.stateKey,
      required this.stateValue,
      this.placeholder,
      this.size = 'medium',
      required this.onChanged,
      this.enabled = true});
  final List<ElementNode> items;
  final String? stateKey;
  final Object? stateValue;
  final String? placeholder;
  final String size;
  final bool enabled;
  final void Function(String?, Object?) onChanged;
  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    // No selection yet shows the placeholder rather than pre-selecting
    // the first item; React defaults the placeholder to "Select...".
    final values = items.map((o) => o.props['value']).toList();
    final current =
        stateValue != null && values.contains(stateValue) ? stateValue : null;
    final fontSize = switch (size) {
      'small' => 13.0,
      'large' => 17.0,
      _ => 15.0,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DropdownButtonFormField<Object>(
        initialValue: current,
        style: TextStyle(fontSize: fontSize),
        decoration: InputDecoration(
            hintText: placeholder ?? 'Select...',
            border: const OutlineInputBorder()),
        items: [
          for (final o in items)
            DropdownMenuItem(
                value: o.props['value'], child: Text(o.stringOf('label')))
        ],
        onChanged: enabled ? (v) => onChanged(stateKey, v) : null,
      ),
    );
  }
}

class _ChipsWidget extends StatefulWidget {
  const _ChipsWidget(
      {required this.items,
      required this.stateKey,
      required this.stateValue,
      this.type = 'multiple',
      required this.onChanged,
      this.enabled = true});
  final List<ElementNode> items;
  final String? stateKey;
  final Object? stateValue;
  // single | multiple (React default multiple).
  final String type;
  final bool enabled;
  final void Function(String?, Object?) onChanged;
  @override
  State<_ChipsWidget> createState() => _ChipsWidgetState();
}

class _ChipsWidgetState extends State<_ChipsWidget> {
  Object? _local;
  final _localSet = <Object?>{};
  @override
  Widget build(BuildContext context) {
    final multi = widget.type == 'multiple';
    final selectedSingle = multi ? null : (widget.stateValue ?? _local);
    final selectedSet = multi
        ? (widget.stateValue is List
            ? (widget.stateValue as List).toSet()
            : widget.stateValue != null
                ? {widget.stateValue}
                : _localSet)
        : const <Object?>{};
    return Wrap(
      spacing: 8,
      children: [
        for (final item in widget.items)
          ChoiceChip(
            label: Text(item.stringOf('label')),
            // icon is an Icon node (React Icon ref) or a string name.
            avatar: _iconFromProp(item.props['icon']) != null
                ? Icon(_iconFromProp(item.props['icon'])!, size: 18)
                : null,
            selected: multi
                ? selectedSet.contains(item.props['value'])
                : selectedSingle == item.props['value'],
            onSelected: (widget.enabled && item.props['disabled'] != true)
                ? (v) {
                    final value = item.props['value'];
                    if (widget.stateKey != null) {
                      if (multi) {
                        final next = Set.of(selectedSet);
                        if (v) {
                          next.add(value);
                        } else {
                          next.remove(value);
                        }
                        widget.onChanged(widget.stateKey, next.toList());
                      } else if (v) {
                        widget.onChanged(widget.stateKey, value);
                      }
                    } else {
                      setState(() {
                        if (multi) {
                          if (v) {
                            _localSet.add(value);
                          } else {
                            _localSet.remove(value);
                          }
                        } else if (v) {
                          _local = value;
                        }
                      });
                    }
                  }
                : null,
          ),
      ],
    );
  }
}

// ---------------- Tabs ----------------
//
// React 0.18.10 (PR #820, issue #819): while the model streams, the
// tabs follow the tab whose content is growing; once streaming ends,
// content growth (e.g. a Query resolving inside another tab) no
// longer switches tabs, and a user tap overrides auto-follow.

/// Stable serialization of a value, used to measure a tab's content
/// size the way React measures JSON.stringify(content).length: the
/// size grows as the model streams more content into the tab.
String _serializeValue(Object? value) {
  if (value == null) return 'null';
  if (value is String) return jsonEncode(value);
  if (value is num || value is bool) return value.toString();
  if (value is ElementNode) {
    final keys = value.props.keys.toList()..sort();
    final props = keys
        .map((k) => '${jsonEncode(k)}:${_serializeValue(value.props[k])}')
        .join(',');
    return '{"component":${jsonEncode(value.component)},"props":{$props}}';
  }
  if (value is ActionValue) {
    return 'Action(${jsonEncode(value.name)},[${value.args.map(_serializeValue).join(',')}])';
  }
  if (value is QueryFailed) return 'QueryFailed(${jsonEncode(value.tool)})';
  if (value is QueryLoading) return 'QueryLoading';
  if (value is List) return '[${value.map(_serializeValue).join(',')}]';
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${_serializeValue(value[k])}').join(',')}}';
  }
  return jsonEncode(value.toString());
}

class _TabsWidget extends StatefulWidget {
  const _TabsWidget(
      {required this.items,
      required this.buildNode,
      required this.isStreaming});
  final List<ElementNode> items;
  final Widget Function(ElementNode) buildNode;
  final bool isStreaming;
  @override
  State<_TabsWidget> createState() => _TabsWidgetState();
}

class _TabsWidgetState extends State<_TabsWidget>
    with TickerProviderStateMixin {
  // TickerProviderStateMixin (not the single-ticker variant): the
  // TabController is recreated whenever the tab count changes, and a
  // SingleTickerProviderStateMixin only ever hands out one ticker.
  TabController? _controller;
  // Per-tab content sizes from the previous update pass. Seeded at
  // mount (React's first effect pass), so a mount — or a stream that
  // delivers every tab in one chunk — never follows, it just shows
  // the first tab.
  late Map<String, int> _prevContentSizes;
  var _userHasInteracted = false;
  var _applyingFollow = false;
  var _lastSeenIndex = 0;

  static String _tabKey(ElementNode item, int index) {
    final value = item.stringOf('value');
    return value.isNotEmpty ? value : 'index:$index';
  }

  static Map<String, int> _contentSizes(List<ElementNode> items) {
    final sizes = <String, int>{};
    for (var i = 0; i < items.length; i++) {
      sizes[_tabKey(items[i], i)] =
          _serializeValue(items[i].nodesOf('content')).length;
    }
    return sizes;
  }

  @override
  void initState() {
    super.initState();
    _prevContentSizes = _contentSizes(widget.items);
    _controller = TabController(length: widget.items.length, vsync: this);
    _controller!.addListener(_onControllerChanged);
  }

  /// A swipe in the TabBarView (or any index change this widget did
  /// not make itself) is a user selection: stop auto-following after
  /// it. Tab taps mark the interaction directly in TabBar.onTap.
  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null) return;
    if (!_applyingFollow && controller.index != _lastSeenIndex) {
      _userHasInteracted = true;
      _lastSeenIndex = controller.index;
    }
  }

  @override
  void didUpdateWidget(covariant _TabsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Compare each tab's content size against the previous pass; the
    // last tab whose content grew is the candidate. Follow it only
    // while streaming, and never after the user picked a tab.
    final sizes = _contentSizes(widget.items);
    int? followIndex;
    if (!_userHasInteracted && widget.isStreaming) {
      for (var i = widget.items.length - 1; i >= 0; i--) {
        final key = _tabKey(widget.items[i], i);
        if ((sizes[key] ?? 0) > (_prevContentSizes[key] ?? 0)) {
          followIndex = i;
          break;
        }
      }
    }
    _prevContentSizes = sizes;
    final prev = _controller?.index ?? 0;
    if (oldWidget.items.length != widget.items.length) {
      final initialIndex =
          followIndex ?? (prev < widget.items.length ? prev : 0);
      _controller?.dispose();
      _controller = TabController(
          length: widget.items.length, vsync: this, initialIndex: initialIndex);
      _controller!.addListener(_onControllerChanged);
      _lastSeenIndex = initialIndex;
    } else if (followIndex != null && followIndex != _controller?.index) {
      // A direct index set, not an animation: the follow is
      // synchronous (and the listener guard above keeps it from
      // looking like a user selection).
      _applyingFollow = true;
      _controller!.index = followIndex;
      _applyingFollow = false;
      _lastSeenIndex = followIndex;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final controller = _controller!;
    return Column(
      children: [
        TabBar(
          controller: controller,
          isScrollable: true,
          onTap: (_) => _userHasInteracted = true,
          tabs: [
            for (final item in widget.items) Tab(text: item.stringOf('trigger'))
          ],
        ),
        SizedBox(
          height: 300,
          child: TabBarView(
            controller: controller,
            children: [
              for (final item in widget.items)
                SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final c in item.nodesOf('content'))
                        widget.buildNode(c)
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------- Charts (self-drawn, no external deps) ----------------

enum _ChartKind { bar, line, area, hbar }

const _palette = [
  Colors.blue,
  Colors.green,
  Colors.orange,
  Colors.purple,
  Colors.teal,
  Colors.red
];

class _ChartWidget extends StatelessWidget {
  const _ChartWidget(
      {required this.kind,
      required this.categories,
      required this.series,
      this.palette = _palette,
      this.stacked = false,
      this.stackGroups,
      this.curve,
      this.xLabel,
      this.yLabel,
      this.height,
      this.density = 'default',
      this.condensed = false,
      this.tickVariant,
      this.colors = const ChartColors()});
  final _ChartKind kind;
  final List<String> categories;
  final List<ElementNode> series;
  final List<Color> palette;
  final ChartColors colors;
  final bool stacked;
  final Map<String, String>? stackGroups;
  final String? curve;
  final String? xLabel;
  final String? yLabel;
  final double? height;
  final String density;
  final bool condensed;
  final String? tickVariant;
  @override
  Widget build(BuildContext context) {
    final Widget chart;
    switch (kind) {
      case _ChartKind.bar:
        chart = BarChartWidget(
            categories: categories,
            series: series,
            palette: palette,
            stacked: stacked,
            stackGroups: stackGroups,
            height: height ?? 220,
            density: density,
            condensed: condensed,
            tickVariant: tickVariant,
            colors: colors);
      case _ChartKind.hbar:
        chart = BarChartWidget(
            categories: categories,
            series: series,
            palette: palette,
            horizontal: true,
            stacked: stacked,
            height: height ?? 220,
            colors: colors);
      case _ChartKind.line:
        chart = LineChartWidget(
            categories: categories,
            series: series,
            palette: palette,
            curved: curve == 'natural',
            step: curve == 'step',
            height: height ?? 220,
            density: density,
            condensed: condensed,
            tickVariant: tickVariant,
            colors: colors);
      case _ChartKind.area:
        chart = LineChartWidget(
            categories: categories,
            series: series,
            palette: palette,
            area: true,
            curved: curve == 'natural',
            step: curve == 'step',
            height: height ?? 220,
            density: density,
            condensed: condensed,
            tickVariant: tickVariant,
            colors: colors);
    }
    return _LabeledChart(
        xLabel: xLabel, yLabel: yLabel, colors: colors, child: chart);
  }
}

class _PieWidget extends StatelessWidget {
  const _PieWidget(
      {required this.labels,
      required this.values,
      this.variant = 'pie',
      this.appearance = 'circular',
      this.palette = _palette,
      this.colors = const ChartColors()});
  final List<String> labels;
  final List<double?> values;
  final String variant;
  final String appearance;
  final List<Color> palette;
  final ChartColors colors;
  @override
  Widget build(BuildContext context) => PieChartWidget(
      labels: labels,
      values: values,
      variant: variant,
      appearance: appearance,
      palette: palette,
      colors: colors);
}
