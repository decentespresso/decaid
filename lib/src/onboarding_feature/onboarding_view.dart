import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'onboarding_controller.dart';
import 'onboarding_system_ui.dart';

class OnboardingView extends StatefulWidget {
  final OnboardingController controller;
  final VoidCallback? onComplete;
  final OnboardingSystemUi? systemUi;

  const OnboardingView({
    super.key,
    required this.controller,
    this.onComplete,
    this.systemUi,
  });

  static const routeName = '/onboarding';

  static const backButtonKey = Key('onboarding-back');

  static const retryButtonKey = Key('onboarding-retry');

  @override
  State<OnboardingView> createState() => _OnboardingViewState();
}

class _OnboardingViewState extends State<OnboardingView>
    with WidgetsBindingObserver {
  late StreamSubscription<dynamic> _stepSub;
  late StreamSubscription<dynamic> _completeSub;
  late StreamSubscription<dynamic> _stateSub;
  late OnboardingSystemUi _systemUi;
  OnboardingSystemUiLease? _lease;
  ModalRoute<dynamic>? _route;
  bool _restoreQueued = false;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _systemUi = widget.systemUi ?? OnboardingSystemUi();
    WidgetsBinding.instance.addObserver(this);
    if (!widget.controller.isCompleted) {
      _lease = _systemUi.begin();
    }
    _stepSub = widget.controller.currentStepStream.listen((_) {
      if (mounted) {
        setState(() {
          _initialized = true;
        });
      }
    });
    _completeSub = widget.controller.completedStream.listen((_) {
      _releaseSystemUi();
      if (mounted) {
        setState(() {});
      }
      widget.onComplete?.call();
    });
    _stateSub = widget.controller.stateStream.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachRoute(ModalRoute.of(context));
    _systemUi.setForeground(ModalRoute.isCurrentOf(context) ?? true);
    _systemUi.setKeyboardVisible(View.of(context).viewInsets.bottom > 0);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _systemUi.setLifecycleState(state);
  }

  @override
  void didChangeMetrics() {
    _systemUi.setKeyboardVisible(View.of(context).viewInsets.bottom > 0);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detachRoute();
    _stepSub.cancel();
    _completeSub.cancel();
    _stateSub.cancel();
    _releaseSystemUi();
    _systemUi.dispose();
    super.dispose();
  }

  void _attachRoute(ModalRoute<dynamic>? route) {
    if (route == _route) return;
    _detachRoute();
    _route = route;
    route?.animation?.addStatusListener(_onRouteAnimationStatus);
    route?.secondaryAnimation?.addStatusListener(_onCoverAnimationStatus);
  }

  void _detachRoute() {
    final route = _route;
    if (route == null) return;
    route.animation?.removeStatusListener(_onRouteAnimationStatus);
    route.secondaryAnimation?.removeStatusListener(_onCoverAnimationStatus);
    _route = null;
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _queueRestore();
  }

  void _onCoverAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _queueRestore();
  }

  void _queueRestore() {
    if (_restoreQueued) return;
    _restoreQueued = true;
    final lease = _lease;
    final route = _route;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreQueued = false;
      if (!mounted || lease == null || !identical(_lease, lease)) return;
      if (!identical(_route, route) || route?.isCurrent != true) return;
      if (widget.controller.isCompleted) return;
      _systemUi.reapply();
    });
  }

  void _releaseSystemUi() {
    final lease = _lease;
    _lease = null;
    _systemUi.end(lease);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (controller.hasRecoverableError) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {},
        child: Scaffold(body: Center(child: _Recovery(controller))),
      );
    }
    if (controller.isCompleted) {
      return const PopScope(canPop: false, child: Scaffold());
    }
    if (!_initialized) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {},
        child: const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (controller.canGoBack) controller.back();
      },
      child: Stack(
        children: [
          Positioned.fill(child: controller.currentStep.builder(controller)),
          if (controller.canGoBack)
            Positioned(
              top: 0,
              left: 0,
              child: SafeArea(child: _Back(controller)),
            ),
        ],
      ),
    );
  }
}

class _Back extends StatelessWidget {
  const _Back(this.controller);

  final OnboardingController controller;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    return Padding(
      padding: const EdgeInsets.all(4),
      child: AccessibleButton(
        key: OnboardingView.backButtonKey,
        label: context.l10n.back,
        onTap: controller.back,
        child: ShadButton.ghost(
          onPressed: controller.back,
          leading: const Icon(LucideIcons.arrowLeft, size: 16),
          child: Text(context.l10n.back, style: theme.textTheme.small),
        ),
      ),
    );
  }
}

class _Recovery extends StatelessWidget {
  const _Recovery(this.controller);

  final OnboardingController controller;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              context.l10n.setupCouldNotContinueTryAgain,
              style: theme.textTheme.p,
              textAlign: TextAlign.center,
            ),
          ),
          AccessibleButton(
            key: OnboardingView.retryButtonKey,
            label: context.l10n.retry,
            onTap: controller.retry,
            child: ShadButton(
              onPressed: controller.retry,
              child: Text(context.l10n.retry),
            ),
          ),
        ],
      ),
    );
  }
}
