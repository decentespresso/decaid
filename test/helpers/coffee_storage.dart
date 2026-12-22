import 'package:reaprime/src/models/data/bean.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:rxdart/rxdart.dart';

class FakeBeanStorage implements BeanStorageService {
  final _beans = BehaviorSubject<List<Bean>>.seeded(const []);
  final batches = <BeanBatch>[];
  bool failBatches = false;

  List<Bean> get beans => _beans.value;

  void seed(Bean bean, [List<BeanBatch> withBatches = const []]) {
    batches.addAll(withBatches);
    _beans.add([...beans, bean]);
  }

  List<Bean> _active(List<Bean> all) =>
      all.where((bean) => !bean.archived).toList();

  @override
  Stream<List<Bean>> watchAllBeans({bool includeArchived = false}) =>
      _beans.stream.map(_active);

  @override
  Future<List<BeanBatch>> getAllBatches({bool includeArchived = false}) async =>
      batches.where((batch) => !batch.archived).toList();

  @override
  Future<BeanBatch?> getBatchById(String id) async =>
      batches.where((batch) => batch.id == id).firstOrNull;

  @override
  Future<void> insertBean(Bean bean) async => _beans.add([...beans, bean]);

  @override
  Future<void> insertBatch(BeanBatch batch) async {
    if (failBatches) throw StateError('batch rejected');
    batches.add(batch);
  }

  @override
  Future<void> deleteBean(String id) async =>
      _beans.add(beans.where((bean) => bean.id != id).toList());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeGrinderStorage implements GrinderStorageService {
  final List<Grinder> grinders;

  FakeGrinderStorage([this.grinders = const []]);

  @override
  Stream<List<Grinder>> watchAllGrinders({bool includeArchived = false}) =>
      Stream.value(grinders);

  @override
  Future<Grinder?> getGrinderById(String id) async =>
      grinders.where((grinder) => grinder.id == id).firstOrNull;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Bean testBean(
  String id, {
  String roaster = 'Onyx',
  String name = 'Monarch',
  bool archived = false,
}) => Bean(
  id: id,
  roaster: roaster,
  name: name,
  archived: archived,
  createdAt: DateTime(2026, 11),
  updatedAt: DateTime(2026, 11),
);

BeanBatch testBatch(
  String id, {
  required String beanId,
  DateTime? roastDate,
  bool frozen = false,
  bool archived = false,
}) => BeanBatch(
  id: id,
  beanId: beanId,
  roastDate: roastDate,
  frozen: frozen,
  archived: archived,
  createdAt: DateTime(2026, 11),
  updatedAt: DateTime(2026, 11),
);
