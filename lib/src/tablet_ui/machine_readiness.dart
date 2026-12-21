import 'package:flutter/foundation.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';

enum LiveMode {
  espresso('Espresso', 'Espresso'),
  steam('Steam', 'Steaming'),
  hotWater('Hot water', 'Hot water'),
  flush('Flush', 'Flushing');

  final String label;
  final String activeLabel;
  const LiveMode(this.label, this.activeLabel);

  String get story => switch (this) {
    LiveMode.espresso => '',
    LiveMode.steam => 'Heating and texturing milk',
    LiveMode.hotWater => 'Filling your cup',
    LiveMode.flush => 'Rinsing the group head',
  };

  MachineState get machineState => switch (this) {
    LiveMode.espresso => MachineState.espresso,
    LiveMode.steam => MachineState.steam,
    LiveMode.hotWater => MachineState.hotWater,
    LiveMode.flush => MachineState.flush,
  };
}

LiveMode? liveModeFor(MachineState state) => switch (state) {
  MachineState.espresso => LiveMode.espresso,
  MachineState.steam => LiveMode.steam,
  MachineState.hotWater => LiveMode.hotWater,
  MachineState.flush => LiveMode.flush,
  _ => null,
};

enum BrewPhase {
  soaking('Soaking', 'Wetting the grounds evenly'),
  pouring('Pouring', 'Espresso is flowing into your cup'),
  finishing('Finishing', 'Easing the pressure to finish');

  final String label;
  final String story;
  const BrewPhase(this.label, this.story);
}

BrewPhase brewPhaseFor(MachineSubstate substate) => switch (substate) {
  MachineSubstate.pouring => BrewPhase.pouring,
  MachineSubstate.pouringDone => BrewPhase.finishing,
  _ => BrewPhase.soaking,
};

enum MachineReadinessKind {
  disconnected,
  sleeping,
  warmingUp,
  refillWater,
  ready,
  busy,
  attention,
}

@immutable
class MachineReadiness {
  final MachineReadinessKind kind;
  final String label;

  const MachineReadiness(this.kind, this.label);

  static const disconnected = MachineReadiness(
    MachineReadinessKind.disconnected,
    'Machine not connected',
  );

  bool get isReady => kind == MachineReadinessKind.ready;

  static MachineReadiness resolve({
    required String? machineName,
    required MachineSnapshot? snapshot,
    De1WaterLevels? waterLevels,
  }) {
    if (machineName == null) return disconnected;
    final state = snapshot?.state.state;
    if (state == null) {
      return MachineReadiness(
        MachineReadinessKind.busy,
        '$machineName · Connecting',
      );
    }
    if (state == MachineState.needsWater || _needsRefill(waterLevels)) {
      return const MachineReadiness(
        MachineReadinessKind.refillWater,
        'Refill water',
      );
    }
    return switch (state) {
      MachineState.sleeping => const MachineReadiness(
        MachineReadinessKind.sleeping,
        'Sleeping',
      ),
      MachineState.heating || MachineState.preheating || MachineState.booting =>
        const MachineReadiness(MachineReadinessKind.warmingUp, 'Warming up'),
      MachineState.idle || MachineState.schedIdle => MachineReadiness(
        MachineReadinessKind.ready,
        '$machineName Ready · ${snapshot!.groupTemperature.round()}°C',
      ),
      MachineState.error => const MachineReadiness(
        MachineReadinessKind.attention,
        'Needs attention',
      ),
      _ => MachineReadiness(
        MachineReadinessKind.busy,
        liveModeFor(state)?.activeLabel ?? 'Busy',
      ),
    };
  }

  static bool _needsRefill(De1WaterLevels? levels) =>
      levels != null &&
      levels.refillLevel > 0 &&
      levels.currentLevel <= levels.refillLevel;

  @override
  bool operator ==(Object other) =>
      other is MachineReadiness && other.kind == kind && other.label == label;

  @override
  int get hashCode => Object.hash(kind, label);
}
