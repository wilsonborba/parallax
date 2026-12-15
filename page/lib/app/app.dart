import "package:flutter/material.dart";
import "package:go_router/go_router.dart";

import "../core/state/app_scope.dart";
import "../core/theme/my_themes.dart";
import "../data/repositories/local_landing_repository.dart";
import "../domain/usecases/get_landing_data.dart";
import "../l10n/app_localizations.dart";
import "../presentation/pages/landing_page.dart";
import "../presentation/viewmodels/landing_view_model.dart";

class ParallaxApp extends StatefulWidget {
  const ParallaxApp({super.key, required this.controller});

  final AppController controller;

  @override
  State<ParallaxApp> createState() => _ParallaxAppState();
}

class _ParallaxAppState extends State<ParallaxApp> {
  final model = LandingViewModel(GetLandingData(LocalLandingRepository()));
  late final router = GoRouter(routes: [
    GoRoute(path: '/', redirect: (_, _) => '/v1/home'),
    GoRoute(path: '/v1', redirect: (_, _) => '/v1/home'),
    GoRoute(path: '/v1/downloads', redirect: (_, _) => '/v1/download'),
    for (final tab in LandingTab.values)
      GoRoute(path: '/v1/${tab.name}', builder: (context, _) =>
        LandingPage(key: ValueKey(tab), viewModel: model, tab: tab,
          navigate: (next) => context.go('/v1/${next.name}'))),
  ]);

  @override
  void dispose() {
    router.dispose();
    model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AppScope(
      controller: controller,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return MaterialApp.router(
            routerConfig: router,
            title: "Parallax",
            debugShowCheckedModeBanner: false,
            theme: MyThemes.light(),
            darkTheme: MyThemes.dark(),
            themeMode: controller.themeMode,
            locale: controller.locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          );
        },
      ),
    );
  }
}
