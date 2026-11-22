import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../shared/source_selector.dart';

/// Settings opens directly in management mode; the sheet starts in selection.
class SourceManagementPage extends StatelessWidget {
  const SourceManagementPage({super.key, this.openRestricted = false});

  final bool openRestricted;

  static Future<void> show(
    BuildContext context, {
    bool closeSheet = false,
    bool openRestricted = false,
  }) {
    final navigator = Navigator.of(context);
    if (closeSheet) navigator.pop();
    return navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => SourceManagementPage(openRestricted: openRestricted),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = buildSourceTheme(Theme.of(context));
    return Theme(
      data: theme,
      child: Scaffold(
        backgroundColor: theme.extension<AppPalette>()!.background,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SourcePanel(isPage: true, openRestricted: openRestricted),
            ),
          ),
        ),
      ),
    );
  }
}
