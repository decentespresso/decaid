import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_scaffold.dart';
import 'package:reaprime/src/onboarding_feature/widgets/startup_discovery_recovery.dart';
import 'package:reaprime/src/services/app_startup_coordinator.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_controller.dart';
import '../onboarding_progress.dart';

OnboardingController createStartupOnboardingController({
  required List<OnboardingStep> steps,
  required AppStartupCoordinator startupCoordinator,
  OnboardingProgressStore? progressStore,
  OnboardingCompletionHandler? onComplete,
  OnboardingReadinessGate? readinessGate,
}) {
  return OnboardingController(
    onStepEntered: _startupStepEntryHook(startupCoordinator),
    progressStore: progressStore,
    onCompleteHandler: onComplete,
    readinessGate: readinessGate ?? _startupReadinessGate(startupCoordinator),
    steps: steps
        .map(
          (step) => _needsStartupBoundary(step)
              ? _guardStartupStep(step, startupCoordinator)
              : step,
        )
        .toList(),
  );
}

bool _needsStartupBoundary(OnboardingStep step) =>
    step.readiness.contains(OnboardingReadiness.appStartup) ||
    const {'import', 'scan'}.contains(step.id);

OnboardingReadinessGate _startupReadinessGate(
  AppStartupCoordinator coordinator,
) => (readiness) async {
  switch (readiness) {
    case OnboardingReadiness.appStartup:
      final status = coordinator.status;
      return status == AppStartupStatus.ready ||
          status == AppStartupStatus.degraded;
  }
};

StepEntryHook _startupStepEntryHook(AppStartupCoordinator coordinator) {
  return (step) {
    if (step.id != 'initialization' && !_needsStartupBoundary(step)) return;
    unawaited(
      coordinator.ensureInitialized().catchError((
        Object error,
        StackTrace stack,
      ) {
        Logger('InitializationStep')
            .warning('Startup failed at onboarding boundary', error, stack);
      }),
    );
  };
}

OnboardingStep _guardStartupStep(
  OnboardingStep step,
  AppStartupCoordinator coordinator,
) {
  return step.copyWith(
    builder: (controller) => _InitializationStepView(
      key: ValueKey('startup-${step.id}'),
      stepId: step.id,
      startupCoordinator: coordinator,
      readyBuilder: (_) => step.builder(controller),
    ),
  );
}

OnboardingStep createInitializationStep({
  required AppStartupCoordinator startupCoordinator,
}) {
  final coordinator = startupCoordinator;
  return OnboardingStep(
    id: 'initialization',
    shouldShow: () async => true,
    builder: (controller) => _InitializationStepView(
      key: const ValueKey('initialization'),
      stepId: 'initialization',
      onboardingController: controller,
      startupCoordinator: coordinator,
    ),
  );
}

class _InitializationStepView extends StatefulWidget {
  final String? stepId;
  final OnboardingController? onboardingController;
  final AppStartupCoordinator startupCoordinator;
  final WidgetBuilder? readyBuilder;

  const _InitializationStepView({
    super.key,
    this.stepId,
    this.onboardingController,
    required this.startupCoordinator,
    this.readyBuilder,
  });

  @override
  State<_InitializationStepView> createState() =>
      _InitializationStepViewState();
}

class _InitializationStepViewState extends State<_InitializationStepView> {
  late Future<void> _initFuture;
  late final StepVisit? _visit;
  bool _advanced = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _visit = widget.onboardingController?.currentVisit;
    _initFuture = widget.startupCoordinator.ensureInitialized();
    unawaited(_observeInitialization(_initFuture));
  }

  Future<void> _observeInitialization(Future<void> future) async {
    try {
      await future;
      if (!mounted || _advanced) return;
      if (widget.readyBuilder != null) {
        setState(() => _ready = true);
        return;
      }
      final visit = _visit;
      final stepId = widget.stepId;
      final controller = widget.onboardingController!;
      if (visit == null || stepId == null) return;
      if (controller.currentStepId != stepId) return;
      if (!controller.isCurrentVisit(visit)) return;
      _advanced = true;
      controller.advance(visit: visit);
    } catch (_) {
      if (mounted) setState(() {});
    }
  }

  void _retry() {
    setState(() {
      _initFuture = widget.startupCoordinator.retry();
    });
    unawaited(_observeInitialization(_initFuture));
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) {
      return StartupDiscoveryRecovery(
        startupCoordinator: widget.startupCoordinator,
        child: widget.readyBuilder!(context),
      );
    }
    return OnboardingScaffold(
      semanticsLabel: context.l10n.startingDecaid,
      body: [
        FutureBuilder<void>(
          future: _initFuture,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Column(
                spacing: 16,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(context.l10n.error(snapshot.error!)),
                  ),
                  TextButton(
                    onPressed: _retry,
                    child: Text(context.l10n.retry),
                  ),
                ],
              );
            }
            return Column(
              spacing: 16,
              children: [
                SizedBox(
                  width: 200,
                  child: Semantics(
                    label: context.l10n.startingDecaid,
                    child: ShadProgress(),
                  ),
                ),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    context.l10n.decaidIsStarting,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
