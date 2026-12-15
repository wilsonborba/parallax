import "dart:ui";

import "package:flutter/material.dart";
import "package:url_launcher/url_launcher.dart";

import "../../core/state/app_scope.dart";
import "../../core/theme/my_themes.dart";
import "../../l10n/app_localizations.dart";
import "neon_button.dart";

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
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final controller = AppScope.of(context);

    final screenWidth = MediaQuery.of(context).size.width;
    final tabs = {
      'home': l10n!.navHome, 'quest': 'Meta Quest', 'features': l10n.navFeatures,
      'architecture': l10n.navArchitecture, 'setup': l10n.navGetStarted,
      'protocol': l10n.navProtocol, 'roadmap': l10n.navRoadmap,
      'community': l10n.communityTitle, 'download': l10n.navDownload,
    };
    final showGithubBtn = screenWidth >= 640;

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: (isDark ? const Color(0xFF10110E) : const Color(0xFFF7F7F5))
                .withValues(alpha: 0.90),
            border: Border(
              bottom: BorderSide(
                color: isDark ? const Color(0xFF262626) : const Color(0xFFE5E7EB),
                width: 1,
              ),
            ),
          ),
          child: Row(
            children: [
              // ── Logo & Brand ─────────────────────────────────────
              InkWell(
                onTap: () => navigate("home"),
                borderRadius: BorderRadius.circular(8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.asset(
                      "assets/img/logo.png",
                      width: 26,
                      height: 26,
                      fit: BoxFit.contain,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      l10n.navBrand,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ],
                ),
              ),

              if (screenWidth >= 1100)
                for (final name in ['home', 'quest', 'features', 'setup'])
                  TextButton(
                    onPressed: () => navigate(name),
                    style: TextButton.styleFrom(
                      foregroundColor: active == name
                          ? (isDark ? MyThemes.brandLime : MyThemes.brandPurple)
                          : colorScheme.onSurface),
                    child: Text(tabs[name]!)),
              Expanded(child: Align(alignment: Alignment.centerLeft, child:
                PopupMenuButton<String>(
                  tooltip: l10n.navPages,
                  initialValue: active,
                  onSelected: navigate,
                  itemBuilder: (_) => [for (final entry in tabs.entries)
                    CheckedPopupMenuItem(value: entry.key, checked: active == entry.key, child: Text(entry.value))],
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (screenWidth >= 480) Flexible(child: Text(tabs[active]!, overflow: TextOverflow.ellipsis)),
                      const Icon(Icons.menu),
                    ])),
                ),
              )),
              if (screenWidth >= 800 && active != 'download')
                TextButton.icon(onPressed: () => navigate('download'), icon: const Icon(Icons.download_outlined), label: Text(l10n.navDownload)),
              // ── Right Controls ────────────────────────────────────
              // Language Selector
              PopupMenuButton<String>(
                tooltip: l10n.navLanguage,
                icon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.translate_outlined,
                      size: 18,
                      color: colorScheme.onSurface,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      controller.locale.languageCode.toUpperCase(),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: isDark ? const Color(0xFF333333) : const Color(0xFFE5E7EB),
                  ),
                ),
                color: isDark ? const Color(0xFF191A16) : Colors.white,
                elevation: 8,
                onSelected: (lang) {
                  if (lang == "en") {
                    controller.setLocale(const Locale("en"));
                  } else if (lang == "pt") {
                    controller.setLocale(const Locale("pt", "BR"));
                  } else if (lang == "th") {
                    controller.setLocale(const Locale("th"));
                  }
                },
                itemBuilder: (context) => [
                  _buildPopupItem("en", "English (EN)", controller.locale.languageCode == "en", theme, isDark),
                  _buildPopupItem("pt", "Português (PT-BR)", controller.locale.languageCode == "pt", theme, isDark),
                  _buildPopupItem("th", "ไทย (TH)", controller.locale.languageCode == "th", theme, isDark),
                ],
              ),

              // Theme Toggle
              IconButton(
                icon: Icon(
                  isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                  size: 20,
                  color: colorScheme.onSurface,
                ),
                tooltip: isDark
                    ? l10n.navThemeLight
                    : l10n.navThemeDark,
                onPressed: () => controller.toggleThemeMode(),
              ),

              if (showGithubBtn) ...[
                const SizedBox(width: 8),
                NeonButton(
                  label: "GitHub",
                  isPrimary: false,
                  icon: const Icon(Icons.code_outlined, size: 16),
                  onPressed: _openGithub,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _buildPopupItem(
    String value,
    String label,
    bool isSelected,
    ThemeData theme,
    bool isDark,
  ) {
    final accent = isDark ? MyThemes.brandLime : MyThemes.brandPurple;
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                color: isSelected ? accent : null,
              ),
            ),
          ),
          if (isSelected)
            Icon(Icons.check, size: 16, color: accent),
        ],
      ),
    );
  }
}
