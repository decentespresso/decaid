import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';

const int shotHistoryPageSize = 40;
const double _wellRated = 8;

typedef ShotQuery = ({
  String? search,
  double? minEnjoyment,
  String? profileTitle,
  String? beanBatchId,
  String? coffeeName,
  String? coffeeRoaster,
});

const ShotQuery everyShot = (
  search: null,
  minEnjoyment: null,
  profileTitle: null,
  beanBatchId: null,
  coffeeName: null,
  coffeeRoaster: null,
);

enum ShotFilter {
  all('All'),
  rated('Rated 8+'),
  recipe('This recipe'),
  coffee('This coffee');

  final String label;
  const ShotFilter(this.label);
}

String? _filled(String? text) {
  final trimmed = text?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

bool hasCoffee(Workflow workflow) {
  final context = workflow.context;
  return _filled(context?.coffeeName) != null ||
      _filled(context?.beanBatchId) != null;
}

ShotQuery shotQuery({
  required String search,
  required ShotFilter filter,
  required Workflow workflow,
}) {
  final context = workflow.context;
  final byCoffee = filter == ShotFilter.coffee;
  final named = _filled(context?.coffeeName) != null;
  return (
    search: _filled(search),
    minEnjoyment: filter == ShotFilter.rated ? _wellRated : null,
    profileTitle: filter == ShotFilter.recipe ? workflow.profile.title : null,
    beanBatchId: byCoffee && !named ? context?.beanBatchId : null,
    coffeeName: byCoffee && named ? context?.coffeeName : null,
    coffeeRoaster: byCoffee && named ? context?.coffeeRoaster : null,
  );
}

Future<List<ShotRecord>> loadShotPage(
  StorageService storage, {
  required int offset,
  int limit = shotHistoryPageSize,
  ShotQuery query = everyShot,
}) {
  final Object store = storage;
  final load = store is PaginatedShotMetaStorage
      ? store.getShotsPaginatedMeta
      : storage.getShotsPaginated;
  return load(
    limit: limit,
    offset: offset,
    search: query.search,
    minEnjoyment: query.minEnjoyment,
    profileTitle: query.profileTitle,
    beanBatchId: query.beanBatchId,
    coffeeName: query.coffeeName,
    coffeeRoaster: query.coffeeRoaster,
  );
}

Future<ShotRecord?> previousShotWithSameRecipe(
  StorageService storage,
  ShotRecord shot,
) async {
  final query = (
    search: null,
    minEnjoyment: null,
    profileTitle: shot.workflow.profile.title,
    beanBatchId: null,
    coffeeName: null,
    coffeeRoaster: null,
  );
  var passed = false;
  for (var offset = 0; ; offset += shotHistoryPageSize) {
    final page = await loadShotPage(storage, offset: offset, query: query);
    if (page.isEmpty) return null;
    for (final candidate in page) {
      if (passed) return candidate;
      passed = candidate.id == shot.id;
    }
  }
}
