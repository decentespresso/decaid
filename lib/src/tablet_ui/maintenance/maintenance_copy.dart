import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:flutter/widgets.dart';
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/models/device/machine.dart';

class MaintenanceCopy {
  final String title;
  final String detail;
  final String activeLabel;
  final IconData icon;
  final List<String> steps;
  final String afterwards;
  final bool needsConfirmation;

  const MaintenanceCopy({
    required this.title,
    required this.detail,
    required this.activeLabel,
    required this.icon,
    required this.steps,
    required this.afterwards,
    this.needsConfirmation = false,
  });

  static MaintenanceCopy of(MaintenanceAction action) => switch (action) {
    MaintenanceAction.backflush => const MaintenanceCopy(
      title: 'Backflush with detergent',
      detail: 'Blind basket · about 2 min',
      activeLabel: 'Backflushing',
      icon: LucideIcons.sparkles,
      steps: [
        'Put a blind basket in the portafilter',
        'Add 3 g (half a teaspoon) of espresso machine detergent',
        'Lock the portafilter into the group head',
      ],
      afterwards:
          'Remove the portafilter and flush until the water runs clear. '
          'Then run it once more without detergent.',
    ),
    MaintenanceAction.clean => const MaintenanceCopy(
      title: 'Clean cycle',
      detail: 'Group and steam path',
      activeLabel: 'Cleaning',
      icon: LucideIcons.droplets,
      steps: [
        'Remove the portafilter',
        'Point the steam wand into the drip tray',
        'Check that the tank has water',
      ],
      afterwards: 'Empty the drip tray before the next coffee.',
    ),
    MaintenanceAction.steamRinse => const MaintenanceCopy(
      title: 'Steam wand rinse',
      detail: 'Clears milk from the wand',
      activeLabel: 'Rinsing the wand',
      icon: LucideIcons.waves,
      steps: ['Point the steam wand into the drip tray or a jug'],
      afterwards: 'Wipe the steam wand.',
    ),
    MaintenanceAction.descale => const MaintenanceCopy(
      title: 'Descale',
      detail: 'Citric acid · read the steps first',
      activeLabel: 'Descaling',
      icon: LucideIcons.flaskConical,
      needsConfirmation: true,
      steps: [
        'Remove the drip tray and its cover',
        'Mix 1.5 litres of hot water with 300 g of citric acid powder',
        'Let it cool to room temperature, then pour it into the tank',
        'Fit a blind basket and lower the steam wand',
        'Push the tank back and replace the tray without its cover',
      ],
      afterwards:
          'Rinse the tank, fill it with fresh water and flush the group head, '
          'hot water and steam until no acid is left.',
    ),
    MaintenanceAction.transport => const MaintenanceCopy(
      title: 'Empty for transport',
      detail: 'Removes the water from the machine',
      activeLabel: 'Emptying',
      icon: LucideIcons.package,
      needsConfirmation: true,
      steps: [
        'Remove the portafilter',
        'Make room to pull the water tank forward',
        'Be ready to pull it forward as soon as the machine starts',
      ],
      afterwards:
          'When no more water comes out, switch the machine off. Refill the '
          'tank before you use it again.',
    ),
  };
}

String maintenanceBlockText(MaintenanceBlock block) => switch (block) {
  MaintenanceBlock.disconnected => 'Connect your machine first',
  MaintenanceBlock.identifying => 'Checking the machine',
  MaintenanceBlock.asleep => 'Wake the machine first',
  MaintenanceBlock.busy => 'Wait until the machine is ready',
  MaintenanceBlock.firmwareUpdate =>
    'Wait until the firmware update is finished',
};

String maintenanceProblemText(MaintenanceProblem problem) => switch (problem) {
  MaintenanceProblem.noResponse => 'The machine did not respond. Try again.',
  MaintenanceProblem.profileNotLoaded =>
    'The cleaning profile could not be loaded. Nothing was started.',
  MaintenanceProblem.needsWater =>
    'The machine ran out of water. Fill the tank and start again.',
  MaintenanceProblem.machineError =>
    'The machine reported an error. Check it before you try again.',
  MaintenanceProblem.connectionLost =>
    'The connection was lost during the run. Check the machine before the '
        'next coffee.',
};

const String connectionLostText =
    'Connection lost. The machine may still be running. Check it before '
    'touching the group.';
const String groupHeadText = 'Press Espresso on the group head to begin.';
const String notStartedText =
    'The machine has not started. If a light is showing on the group head, '
    'press it.';
const String pullTankText =
    'Pull the water tank forward now. Wait until no more water comes out.';

String maintenanceStage(MaintenanceRun run) => switch (run.phase) {
  MaintenancePhase.loading => 'Loading',
  MaintenancePhase.requested => run.startsAtGroupHead ? 'Ready' : 'Starting',
  MaintenancePhase.notStarted => 'Not started',
  MaintenancePhase.disconnected => 'Disconnected',
  MaintenancePhase.finishing => 'Finishing',
  MaintenancePhase.running => switch (run.substate) {
    MachineSubstate.preparingForShot => 'Heating',
    MachineSubstate.cleaningStart => 'Getting ready',
    MachineSubstate.cleaningGroup => 'Group head',
    MachineSubstate.cleanSoaking => 'Soaking',
    MachineSubstate.cleaningSteam => 'Steam path',
    _ => MaintenanceCopy.of(run.action).activeLabel,
  },
  MaintenancePhase.done => 'Done',
  MaintenancePhase.stopped => 'Stopped',
  MaintenancePhase.failed => 'Not finished',
};
