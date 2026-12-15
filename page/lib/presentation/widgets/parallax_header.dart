import "dart:ui";

import "package:flutter/material.dart";
import "package:url_launcher/url_launcher.dart";

import "../../core/state/app_scope.dart";
import "../../core/theme/my_themes.dart";
import "../../l10n/app_localizations.dart";

class ParallaxHeader extends StatelessWidget {
  const ParallaxHeader({
    super.key,
    required this.active,
    required this.navigate,
  });

  final String active;
  final ValueChanged<String> navigate;

  Future<void> _openGithub() async {
    final uri = Uri.parse("https://github.com/wilsonborba/parallax");
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final accent = isDark ? MyThemes.brandLime : MyThemes.brandPurple;
    final l10n = AppLocalizations.of(context)!;
    final controller = AppScope.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compact = width < 700;
    final showBrandName = width >= 360 && (width >= 480 || textScale <= 1.3);
    final showUtilityLabels = !compact && textScale <= 1.3;
    final tabs = <String, String>{
      'home': l10n.navHome,
      'quest': 'Meta Quest',
      'features': l10n.navFeatures,
      'architecture': l10n.navArchitecture,
      'setup': l10n.navGetStarted,
      'protocol': l10n.navProtocol,
      'roadmap': l10n.navRoadmap,
      'community': l10n.navCommunity,
      'download': l10n.navDownload,
    };

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: (isDark ? const Color(0xFF10110E) : const Color(0xFFF7F7F5))
                .withValues(alpha: 0.90),
            border: Border(
              bottom: BorderSide(
                color: isDark
                    ? const Color(0xFF262626)
                    : const Color(0xFFE5E7EB),
              ),
            ),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: width < 600 ? 16 : 32,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 64),
                      child: Row(
                        children: [
                          Expanded(
                            flex: compact ? 3 : 1,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Tooltip(
                                message: l10n.navBrand,
                                child: InkWell(
                                  onTap: () => navigate('home'),
                                  borderRadius: BorderRadius.circular(8),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 48,
                                      minWidth: 48,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Image.asset(
                                          'assets/img/logo.png',
                                          width: 26,
                                          height: 26,
                                        ),
                                        if (showBrandName) ...[
                                          const SizedBox(width: 10),
                                          Text(
                                            l10n.navBrand,
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                  letterSpacing: 1.2,
                                                ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (compact)
                            Expanded(
                              flex: 2,
                              child: PopupMenuButton<String>(
                                key: const ValueKey('page-menu'),
                                tooltip: '${l10n.navPages}: ${tabs[active]}',
                                initialValue: active,
                                onSelected: (value) {
                                  if (value.startsWith('lang:')) {
                                    final lang = value.substring(5);
                                    controller.setLocale(
                                      lang == 'pt'
                                          ? const Locale('pt', 'BR')
                                          : Locale(lang),
                                    );
                                  } else if (value == 'theme') {
                                    controller.toggleThemeMode();
                                  } else if (value == 'github') {
                                    _openGithub();
                                  } else {
                                    navigate(value);
                                  }
                                },
                                itemBuilder: (_) => [
                                  for (final entry in tabs.entries)
                                    CheckedPopupMenuItem(
                                      value: entry.key,
                                      checked: active == entry.key,
                                      child: Text(entry.value),
                                    ),
                                  const PopupMenuDivider(),
                                  _languageItem(
                                    'lang:en',
                                    'English (EN)',
                                    controller.locale.languageCode == 'en',
                                  ),
                                  _languageItem(
                                    'lang:pt',
                                    'Português (PT-BR)',
                                    controller.locale.languageCode == 'pt',
                                  ),
                                  _languageItem(
                                    'lang:th',
                                    'ไทย (TH)',
                                    controller.locale.languageCode == 'th',
                                  ),
                                  PopupMenuItem(
                                    value: 'theme',
                                    child: Text(
                                      isDark
                                          ? l10n.navThemeLight
                                          : l10n.navThemeDark,
                                    ),
                                  ),
                                  const PopupMenuItem(
                                    value: 'github',
                                    child: Text('GitHub'),
                                  ),
                                ],
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: 48,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          tabs[active]!,
                                          textAlign: TextAlign.end,
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                                color: accent,
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Icon(Icons.menu, color: colors.onSurface),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else ...[
                            PopupMenuButton<String>(
                              tooltip:
                                  '${l10n.navLanguage} (${controller.locale.languageCode.toUpperCase()})',
                              icon: const Icon(Icons.translate_outlined),
                              onSelected: (lang) {
                                controller.setLocale(
                                  lang == 'pt'
                                      ? const Locale('pt', 'BR')
                                      : Locale(lang),
                                );
                              },
                              itemBuilder: (context) => [
                                _languageItem(
                                  'en',
                                  'English (EN)',
                                  controller.locale.languageCode == 'en',
                                ),
                                _languageItem(
                                  'pt',
                                  'Português (PT-BR)',
                                  controller.locale.languageCode == 'pt',
                                ),
                                _languageItem(
                                  'th',
                                  'ไทย (TH)',
                                  controller.locale.languageCode == 'th',
                                ),
                              ],
                            ),
                            IconButton(
                              icon: Icon(
                                isDark
                                    ? Icons.light_mode_outlined
                                    : Icons.dark_mode_outlined,
                              ),
                              tooltip: isDark
                                  ? l10n.navThemeLight
                                  : l10n.navThemeDark,
                              onPressed: controller.toggleThemeMode,
                            ),
                            if (showUtilityLabels)
                              TextButton.icon(
                                onPressed: _openGithub,
                                icon: const Icon(Icons.code_outlined),
                                label: const Text('GitHub'),
                              )
                            else
                              IconButton(
                                onPressed: _openGithub,
                                tooltip: 'GitHub',
                                icon: const Icon(Icons.code_outlined),
                              ),
                          ],
                        ],
                      ),
                    ),
                    if (!compact)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Wrap(
                          children: [
                            for (final entry in tabs.entries)
                              Semantics(
                                selected: active == entry.key,
                                child: TextButton(
                                  key: ValueKey('nav-${entry.key}'),
                                  onPressed: () => navigate(entry.key),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    foregroundColor: active == entry.key
                                        ? accent
                                        : colors.onSurface,
                                    backgroundColor: active == entry.key
                                        ? accent.withValues(alpha: 0.12)
                                        : null,
                                  ),
                                  child: Text(
                                    entry.value,
                                    style: TextStyle(
                                      fontWeight: active == entry.key
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _languageItem(
    String value,
    String label,
    bool selected,
  ) {
    return CheckedPopupMenuItem<String>(
      value: value,
      checked: selected,
      child: Text(label),
    );
  }
}
