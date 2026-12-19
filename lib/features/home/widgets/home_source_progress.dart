import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../controllers/home_source_recovery.dart';

/// Mounted in the root overlay so the app's bottom tabs are blocked too.
class HomeSourceProgress extends StatelessWidget {
  const HomeSourceProgress({
    super.key,
    required this.reason,
    required this.recovery,
    required this.onCancel,
  });

  final String reason;
  final HomeSourceRecovery recovery;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const ModalBarrier(dismissible: false, color: Color(0xAB000000)),
      SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Material(
                color: context.appColors.elevated,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ListenableBuilder(
                    listenable: recovery,
                    builder: (context, _) {
                      final probing =
                          recovery.step == HomeRecoveryStep.candidates;
                      return Semantics(
                        liveRegion: true,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              reason,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            Text(switch (recovery.step) {
                              HomeRecoveryStep.recheck => '正在重新检查当前来源…',
                              HomeRecoveryStep.nextPage => '正在加载当前来源的下一页…',
                              HomeRecoveryStep.candidates => '正在自动查询可用来源…',
                            }, textAlign: TextAlign.center),
                            const SizedBox(height: 24),
                            LinearProgressIndicator(
                              value: probing && recovery.total > 0
                                  ? recovery.completed / recovery.total
                                  : null,
                              minHeight: 6,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            if (probing) ...[
                              const SizedBox(height: 10),
                              Text(
                                '已完成 ${recovery.completed} / ${recovery.total} · 第 ${recovery.batch} 批',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: context.appColors.secondary,
                                ),
                              ),
                            ],
                            const SizedBox(height: 20),
                            OutlinedButton(
                              onPressed: onCancel,
                              child: const Text('取消探测'),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}
