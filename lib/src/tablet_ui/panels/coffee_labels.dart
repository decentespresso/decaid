import 'package:reaprime/src/models/data/bean.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';

String? _joined(List<String?> parts, String separator) {
  final filled = [
    for (final part in parts)
      if (part != null && part.trim().isNotEmpty) part.trim(),
  ];
  return filled.isEmpty ? null : filled.join(separator);
}

String? coffeeLabel(WorkflowContext? context) =>
    _joined([context?.coffeeRoaster, context?.coffeeName], ' ');

String? coffeeAndGrindLine(WorkflowContext? context) {
  final grind = _joined([context?.grinderSetting], '');
  return _joined([
    coffeeLabel(context),
    if (grind != null) 'grind $grind',
  ], ' · ');
}

String? roastAge(DateTime? roastDate, DateTime now) {
  if (roastDate == null) return null;
  final roasted = DateTime.utc(roastDate.year, roastDate.month, roastDate.day);
  final days = DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(roasted).inDays;
  return switch (days) {
    < 0 => null,
    0 => 'roasted today',
    1 => '1 day old',
    _ => '$days days old',
  };
}

String? batchState(BeanBatch? batch, DateTime now) {
  if (batch == null) return null;
  return batch.frozen ? 'frozen' : roastAge(batch.roastDate, now);
}

List<BeanBatch> newestFirst(Iterable<BeanBatch> batches) {
  DateTime freshness(BeanBatch batch) => batch.roastDate ?? batch.createdAt;
  return batches.toList()..sort((a, b) => freshness(b).compareTo(freshness(a)));
}
