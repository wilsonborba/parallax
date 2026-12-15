import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:flutter/services.dart";
import "package:page/app/app.dart";
import "package:page/core/state/app_scope.dart";
import "package:page/presentation/pages/landing_page.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  testWidgets("ParallaxApp renders smoke test", (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = AppController(prefs);

    await tester.pumpWidget(ParallaxApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text("PARALLAX"), findsWidgets);
  });

  testWidgets("versioned routes follow navigation and browser history", (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController(await SharedPreferences.getInstance());
    await tester.pumpWidget(ParallaxApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 200));

    Future<void> showRoute(String path) async {
      final message = const JSONMethodCodec().encodeMethodCall(
        MethodCall('pushRouteInformation', {'location': path}),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation', message, (_) {},
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    expect(tester.widget<LandingPage>(find.byType(LandingPage)).tab, LandingTab.home);
    for (final tab in LandingTab.values) {
      await showRoute('/v1/${tab.name}');
      expect(tester.widget<LandingPage>(find.byType(LandingPage)).tab, tab);
    }

    // Browser back/forward sends route information as well as direct links.
    await showRoute('/v1/quest');
    expect(tester.widget<LandingPage>(find.byType(LandingPage)).tab, LandingTab.quest);
    await showRoute('/v1/downloads');
    expect(tester.widget<LandingPage>(find.byType(LandingPage)).tab, LandingTab.download);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pump();
    for (final file in ['parallax-quest.apk', 'parallax-host_0.3.0_amd64.deb', 'parallax-macos-experimental-arm64.tar.gz']) {
      final link = find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.link == true &&
        widget.properties.linkUrl?.path.endsWith('/$file') == true,
      );
      expect(link, findsOneWidget);
      final button = tester.widget<FilledButton>(find.descendant(of: link, matching: find.byType(FilledButton)));
      expect(button.onPressed, isNotNull);
    }
  });
}
