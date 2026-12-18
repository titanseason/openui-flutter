import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart';

void main() {
  final library = openUIStandardLibrary();

  testWidgets('Query loads through toolProvider, then renders data',
      (tester) async {
    final completer = Completer<Object?>();
    Future<Object?> provider(String tool, Map<String, Object?> params) =>
        completer.future;
    await tester.pumpWidget(
      MaterialApp(
        home: OpenUIRenderer(
          library: library,
          response: '''
root = Stack([count])
count = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {"status": "open"})
''',
          toolProvider: provider,
        ),
      ),
    );
    await tester.pump();
    // Still loading: the count text is a skeleton, not "2".
    expect(find.text('2'), findsNothing);
    completer.complete({
      'rows': [
        {'status': 'open'},
        {'status': 'open'},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('@Run on a Mutation calls the tool, then refetches Queries',
      (tester) async {
    var queryCalls = 0;
    var mutationCalls = 0;
    final events = <ActionEvent>[];
    Future<Object?> provider(String tool, Map<String, Object?> params) async {
      if (tool == 'list_tickets') {
        queryCalls++;
        return {
          'rows': [1]
        };
      }
      if (tool == 'retry') {
        mutationCalls++;
        return {'ok': true};
      }
      return null;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: OpenUIRenderer(
          library: library,
          response: '''
root = Stack([count, btn])
count = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {}, {"rows": []})
btn = Button("重试", Action([@Run(retry)]))
retry = Mutation("retry", {})
''',
          toolProvider: provider,
          onAction: events.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(queryCalls, 1);
    expect(find.text('1'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(mutationCalls, 1);
    expect(queryCalls, 2);
    expect(events.map((e) => e.type), contains('mutationResult'));
  });

  testWidgets('@Run on a Query refetches only that Query', (tester) async {
    var queryCalls = 0;
    Future<Object?> provider(String tool, Map<String, Object?> params) async {
      queryCalls++;
      return {
        'rows': [1, 2]
      };
    }

    await tester.pumpWidget(
      MaterialApp(
        home: OpenUIRenderer(
          library: library,
          response: '''
root = Stack([count, btn])
count = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {}, {"rows": []})
btn = Button("刷新", Action([@Run(tickets)]))
''',
          toolProvider: provider,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(queryCalls, 1);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(queryCalls, 2);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('a failed Query calls onToolError', (tester) async {
    String? failedTool;
    Future<Object?> provider(String tool, Map<String, Object?> params) async =>
        throw StateError('boom');
    await tester.pumpWidget(
      MaterialApp(
        home: OpenUIRenderer(
          library: library,
          response: '''
root = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {})
''',
          toolProvider: provider,
          onToolError: (tool, error) => failedTool = tool,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(failedTool, 'list_tickets');
  });

  test('getQueryCall returns the call a Query was last evaluated with',
      () async {
    final completer = Completer<Object?>();
    Future<Object?> provider(String tool, Map<String, Object?> params) =>
        completer.future;
    final controller =
        OpenUIController(library: library, toolProvider: provider);
    controller.push('''
root = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {"status": "open"})
''');
    controller.finish();
    // Recorded at schedule time, before the fetch completes.
    final call = controller.getQueryCall('tickets');
    expect(call, isNotNull);
    expect(call!.tool, 'list_tickets');
    expect(call.params, {'status': 'open'});
    completer.complete({'rows': []});
    await Future<void>.delayed(Duration.zero);
    expect(controller.getQueryCall('tickets')!.params, {'status': 'open'});
    controller.dispose();
  });

  test('getQueryCall returns null for an unknown or non-Query statement', () {
    // No tool provider: evaluation still records the call, as upstream
    // does (its QueryManager records on evaluation, not on fetch).
    final controller = OpenUIController(library: library);
    controller.push('''
root = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {"status": "open"})
''');
    controller.finish();
    expect(controller.getQueryCall('tickets')!.tool, 'list_tickets');
    expect(controller.getQueryCall('nope'), isNull);
    expect(controller.getQueryCall('root'), isNull);
    controller.dispose();
  });

  test('getQueryCall updates when a Query is re-evaluated with new arguments',
      () async {
    Future<Object?> provider(String tool, Map<String, Object?> params) async =>
        {'rows': []};
    final controller =
        OpenUIController(library: library, toolProvider: provider);
    controller.push(r'''
$city = "Tokyo"
root = TextContent("" + @Count(weather.rows))
weather = Query("get_weather", {"city": $city}, {"rows": []})
''');
    controller.finish();
    await Future<void>.delayed(Duration.zero);
    expect(controller.getQueryCall('weather')!.params['city'], 'Tokyo');
    controller.setFormValue('city', 'Osaka');
    expect(controller.getQueryCall('weather')!.params['city'], 'Osaka');
    controller.dispose();
  });

  test('getQueryCall keeps the call after a failed fetch', () async {
    Future<Object?> provider(String tool, Map<String, Object?> params) async =>
        throw StateError('boom');
    final controller =
        OpenUIController(library: library, toolProvider: provider);
    controller.push('''
root = TextContent("" + @Count(tickets.rows))
tickets = Query("list_tickets", {"status": "open"})
''');
    controller.finish();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final call = controller.getQueryCall('tickets');
    expect(call, isNotNull);
    expect(call!.tool, 'list_tickets');
    expect(call.params, {'status': 'open'});
    controller.dispose();
  });

  test('getQueryCall returns null after a Query is redefined away', () async {
    Future<Object?> provider(String tool, Map<String, Object?> params) async =>
        {'rows': []};
    final controller =
        OpenUIController(library: library, toolProvider: provider);
    controller.push('''
root = TextContent("" + @Count(q.rows))
q = Query("get_q", {})
''');
    controller.finish();
    await Future<void>.delayed(Duration.zero);
    expect(controller.getQueryCall('q')?.tool, 'get_q');
    controller.push('q = TextContent("now plain")\n');
    controller.finish();
    expect(controller.parseCurrent().queries.map((r) => r.statementName),
        isNot(contains('q')));
    expect(controller.getQueryCall('q'), isNull);
    controller.dispose();
  });

  test('getQueryCall keeps other calls after a Run refetch of one query',
      () async {
    Future<Object?> provider(String tool, Map<String, Object?> params) async =>
        {'rows': []};
    final controller =
        OpenUIController(library: library, toolProvider: provider);
    controller.push('''
root = TextContent("" + @Count(a.rows) + @Count(b.rows))
a = Query("get_a", {})
b = Query("get_b", {})
''');
    controller.finish();
    await Future<void>.delayed(Duration.zero);
    await controller.runAction(const ActionValue('Run', ['a']));
    await Future<void>.delayed(Duration.zero);
    expect(controller.getQueryCall('a')?.tool, 'get_a');
    expect(controller.getQueryCall('b')?.tool, 'get_b');
    controller.dispose();
  });

  testWidgets('streaming disables Button', (tester) async {
    var actions = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: OpenUIRenderer(
          library: library,
          response: 'root = Button("点我", Action([@ToAssistant("hi")]))',
          isStreaming: true,
          onAction: (_) => actions++,
        ),
      ),
    );
    await tester.tap(find.text('点我'));
    await tester.pump();
    expect(actions, 0);
  });
}
