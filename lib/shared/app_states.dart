import 'package:flutter/material.dart';
import '../app/theme.dart';

class AppLoadingView extends StatelessWidget {
  const AppLoadingView({super.key, this.label = '正在加载…'});
  final String label;
  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircularProgressIndicator(),
        SizedBox(height: 12),
        Text(label, style: TextStyle(color: context.appColors.secondary)),
      ],
    ),
  );
}

class AppEmptyView extends StatelessWidget {
  const AppEmptyView({
    super.key,
    required this.message,
    this.icon = Icons.video_library_outlined,
    this.title,
    this.actionLabel,
    this.onAction,
    this.alignment = Alignment.center,
  });
  final String message;
  final IconData icon;
  final String? title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => _StateContent(
    icon: icon,
    title: title,
    message: message,
    action: actionLabel,
    onTap: onAction,
    alignment: alignment,
  );
}

class AppErrorView extends StatelessWidget {
  const AppErrorView({
    super.key,
    required this.message,
    required this.onRetry,
    this.retryLabel = '重试',
    this.secondaryLabel,
    this.secondaryAction,
  });
  final String message;
  final VoidCallback onRetry;
  final String retryLabel;
  final String? secondaryLabel;
  final VoidCallback? secondaryAction;
  @override
  Widget build(BuildContext context) => _StateContent(
    icon: Icons.wifi_off_rounded,
    message: message,
    action: retryLabel,
    onTap: onRetry,
    secondaryAction: secondaryLabel,
    onSecondaryTap: secondaryAction,
  );
}

class _StateContent extends StatelessWidget {
  const _StateContent({
    required this.icon,
    required this.message,
    this.action,
    this.onTap,
    this.secondaryAction,
    this.onSecondaryTap,
    this.title,
    this.alignment = Alignment.center,
  });
  final IconData icon;
  final String message;
  final String? title;
  final Alignment alignment;
  final String? action;
  final VoidCallback? onTap;
  final String? secondaryAction;
  final VoidCallback? onSecondaryTap;
  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: SingleChildScrollView(
      padding: EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: context.appColors.tertiary),
          SizedBox(height: 12),
          if (title case final title?) ...[
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
          ],
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.appColors.secondary, height: 1.5),
          ),
          if (action != null) ...[
            SizedBox(height: 8),
            TextButton(onPressed: onTap, child: Text(action!)),
          ],
          if (secondaryAction != null)
            TextButton(
              onPressed: onSecondaryTap,
              child: Text(
                secondaryAction!,
                style: TextStyle(color: context.appColors.secondary),
              ),
            ),
        ],
      ),
    ),
  );
}
