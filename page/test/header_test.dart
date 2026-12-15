import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:page/core/state/app_scope.dart';
import 'package:page/l10n/app_localizations.dart';
import 'package:page/presentation/widgets/parallax_header.dart';
import 'package:shared_preferences/shared_preferences.dart';

const routes = [
  'home',
  'quest',
  'features',
  'architecture',
  'setup',
  'protocol',
  'roadmap',
  'community',
  'download',
];

Future<void> pumpHeader(
  WidgetTester tester, {
  required Size size,
  required Locale locale,
  required double scale,
  required ValueChanged<String> navigate,
  String active = 'architecture',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  SharedPreferences.setMockInitialValues({});
  final controller = AppController(await SharedPreferences.getInstance());
  await controller.setLocale(locale);
  await tester.pumpWidget(
    AppScope(
      controller: controller,
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Column(
            children: [
              ParallaxHeader(active: active, navigate: navigate),
              const Expanded(child: SizedBox.expand(key: ValueKey('content'))),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  tearDown(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher.clearAllTestValues();
  });

  testWidgets(
    'header fits and leaves room for content across sizes and languages',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final size in [
        const Size(320, 640),
        const Size(375, 812),
        const Size(600, 960),
        const Size(768, 1024),
        const Size(1024, 768),
        const Size(1440, 900),
        const Size(1920, 1080),
      ]) {
        for (final locale in [
          const Locale('en'),
          const Locale('pt', 'BR'),
          const Locale('th'),
        ]) {
          for (final scale in [1.0, 2.0]) {
            await pumpHeader(
              tester,
              size: size,
              locale: locale,
              scale: scale,
              navigate: (_) {},
            );
            expect(
              tester.takeException(),
              isNull,
              reason: '$size $locale scale $scale',
            );
            final header = tester.getRect(find.byType(ParallaxHeader));
            final content = tester.getRect(
              find.byKey(const ValueKey('content')),
            );
            expect(header.bottom, lessThanOrEqualTo(content.top));
            expect(
              content.height,
              greaterThan(0),
              reason: '$size $locale scale $scale',
            );
            expect(
              find.byKey(const ValueKey('page-menu')),
              size.width < 700 ? findsOneWidget : findsNothing,
            );
            if (size.width >= 700) {
              for (final route in routes) {
                expect(find.byKey(ValueKey('nav-$route')), findsOneWidget);
              }
            }
          }
        }
      }
    },
  );

  testWidgets('desktop exposes every route and its selected state', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final navigated = <String>[];
    await pumpHeader(
      tester,
      size: const Size(1440, 900),
      locale: const Locale('en'),
      scale: 1,
      navigate: navigated.add,
    );
    expect(find.byIcon(Icons.menu), findsNothing);
    for (final route in routes) {
      final button = find.byKey(ValueKey('nav-$route'));
      final semantics = tester.widget<Semantics>(
        find.ancestor(of: button, matching: find.byType(Semantics)).first,
      );
      expect(semantics.properties.selected, route == 'architecture');
      await tester.tap(button);
    }
    expect(navigated, routes);
  });

  testWidgets('phone menu offers all routes and opens from the keyboard', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final navigated = <String>[];
    await pumpHeader(
      tester,
      size: const Size(375, 812),
      locale: const Locale('en'),
      scale: 1,
      navigate: navigated.add,
    );
    final menu = find.byKey(const ValueKey('page-menu'));
    expect(find.textContaining('Architecture'), findsOneWidget);
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focusNodes = tester.widgetList<Focus>(
        find.descendant(of: menu, matching: find.byType(Focus)),
      );
      if (focusNodes.any((focus) => focus.focusNode?.hasFocus == true)) break;
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final items = tester.widgetList<CheckedPopupMenuItem<String>>(
      find.byType(CheckedPopupMenuItem<String>),
    );
    expect(items.map((item) => item.value).where(routes.contains), routes);
    expect(
      items.map((item) => item.value),
      containsAll(['lang:en', 'lang:pt', 'lang:th']),
    );
    expect(
      items.singleWhere((item) => item.value == 'architecture').checked,
      isTrue,
    );
    final roadmap = find.byWidgetPredicate(
      (widget) =>
          widget is CheckedPopupMenuItem<String> && widget.value == 'roadmap',
    );
    await tester.ensureVisible(roadmap);
    await tester.tap(roadmap);
    await tester.pumpAndSettle();
    expect(navigated, ['roadmap']);
  });
}
