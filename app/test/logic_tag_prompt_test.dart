// The tag prompt behind "Why is it off?" on a device card: recent tags per
// device, suggestions from the device's tag list.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/share/gateway_devices.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:plc_dashboard/widgets/logic_tag_prompt.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _target = GatewayTarget.manual(host: '10.0.0.5', port: 5000);
final _other = GatewayTarget.manual(host: '10.0.0.6', port: 5000);
final _session = GatewaySession(token: 'tok', role: 'operator');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('matchLogicTags', () {
    const names = [
      'Conveyor_Running',
      'Gate_Conveyor_Cmd',
      'conveyor_fault',
      'Cycle_Step',
    ];

    test('prefix matches first, then the rest, ignoring case', () {
      expect(matchLogicTags(names, 'conv'), [
        'Conveyor_Running',
        'conveyor_fault',
        'Gate_Conveyor_Cmd',
      ]);
    });

    test('nothing typed, nothing offered; an exact match is not repeated', () {
      expect(matchLogicTags(names, ''), isEmpty);
      expect(matchLogicTags(names, '  '), isEmpty);
      expect(matchLogicTags(names, 'cycle_step'), isEmpty);
    });

    test('is capped', () {
      final many = [for (var i = 0; i < 40; i++) 'Tag_$i'];
      expect(matchLogicTags(many, 'tag'), hasLength(6));
      expect(matchLogicTags(many, 'tag', limit: 3), hasLength(3));
    });
  });

  group('LogicTagStore', () {
    test('newest first, no duplicates, five at most, per device', () async {
      final store = LogicTagStore();
      expect(await store.recent(_target.serviceKey), isEmpty);
      for (final tag in ['A', 'B', 'C', 'D', 'E', 'F', 'C']) {
        await store.remember(_target.serviceKey, tag);
      }
      expect(await store.recent(_target.serviceKey), ['C', 'F', 'E', 'D', 'B']);
      expect(await store.recent(_other.serviceKey), isEmpty);
    });

    test('survives a garbled value', () async {
      SharedPreferences.setMockInitialValues({'lk.logic.tags.v1': '{oops'});
      final store = LogicTagStore();
      expect(await store.recent(_target.serviceKey), isEmpty);
      await store.remember(_target.serviceKey, 'A');
      expect(await store.recent(_target.serviceKey), ['A']);
    });
  });

  group('the prompt', () {
    Future<void> open(
      WidgetTester tester, {
      required Future<List<String>> Function(String, int, String) loadTags,
      required void Function(String?) onResult,
    }) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async => onResult(
                    await showLogicTagPrompt(
                      context,
                      _target,
                      _session,
                      loadTags: loadTags,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('typing offers the device tags; picking one remembers it', (
      tester,
    ) async {
      String? picked = 'unset';
      String? askedToken;
      await open(
        tester,
        loadTags: (host, port, token) async {
          askedToken = token;
          return ['Conveyor_Running', 'Cycle_Step', 'Gate_Extend_Cmd'];
        },
        onResult: (tag) => picked = tag,
      );
      expect(askedToken, 'tok');
      expect(find.text('Why is it off?'), findsOneWidget);
      expect(find.byKey(const ValueKey('suggest:Cycle_Step')), findsNothing);

      await tester.enterText(find.byType(TextField), 'con');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('suggest:Conveyor_Running')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('suggest:Cycle_Step')), findsNothing);
      expect(
        find.byKey(const ValueKey('suggest:Gate_Extend_Cmd')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('suggest:Conveyor_Running')));
      await tester.pumpAndSettle();
      expect(picked, 'Conveyor_Running');
      expect(await LogicTagStore().recent(_target.serviceKey), [
        'Conveyor_Running',
      ]);
    });

    testWidgets('any typed name works, even with no tag list on the device', (
      tester,
    ) async {
      String? picked = 'unset';
      await open(
        tester,
        loadTags: (host, port, token) async => throw GatewayException('x'),
        onResult: (tag) => picked = tag,
      );
      await tester.enterText(find.byType(TextField), '  Recipes[2].Fill_Time ');
      await tester.tap(find.text('Explain'));
      await tester.pumpAndSettle();
      expect(picked, 'Recipes[2].Fill_Time');
    });

    testWidgets('an empty tag is refused, not sent', (tester) async {
      String? picked = 'unset';
      await open(
        tester,
        loadTags: (host, port, token) async => const [],
        onResult: (tag) => picked = tag,
      );
      await tester.tap(find.text('Explain'));
      await tester.pump();
      expect(find.text('Enter the name of a tag.'), findsOneWidget);
      expect(picked, 'unset');
    });

    testWidgets('recent tags come back as one-tap chips', (tester) async {
      SharedPreferences.setMockInitialValues({
        'lk.logic.tags.v1': '{"${_target.serviceKey}":["Gate_Extend_Cmd","B"]}',
      });
      String? picked = 'unset';
      await open(
        tester,
        loadTags: (host, port, token) async => const [],
        onResult: (tag) => picked = tag,
      );
      expect(find.text('RECENT'), findsOneWidget);
      expect(find.byKey(const ValueKey('recent:B')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('recent:Gate_Extend_Cmd')));
      await tester.pumpAndSettle();
      expect(picked, 'Gate_Extend_Cmd');
      expect(await LogicTagStore().recent(_target.serviceKey), [
        'Gate_Extend_Cmd',
        'B',
      ]);
    });

    testWidgets('dismissing returns nothing', (tester) async {
      String? picked = 'unset';
      await open(
        tester,
        loadTags: (host, port, token) async => const [],
        onResult: (tag) => picked = tag,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(picked, isNull);
      expect(await LogicTagStore().recent(_target.serviceKey), isEmpty);
    });
  });
}
