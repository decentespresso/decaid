import 'dart:convert';
import 'dart:io';

const _beanCatalog = [
  ('Banibeans', 'Ethiopia Yirgacheffe'),
  ('Square Mile', 'Red Brick'),
  ('Onyx', 'Monarch'),
  ('Tim Wendelboe', 'Kenya Gatomboya'),
  ('Coffee Collective', 'Daterra'),
  ('La Cabra', 'Halo Beriti'),
  ('Sey', 'Gesha Village'),
  ('Prodigal', 'Buncha'),
  ('Manhattan', 'Pink Bourbon'),
  ('April', 'Guji'),
  ('Dak', 'Milky Cake'),
  ('Colonna', 'Foundation'),
];

const _grinderCatalog = ['Niche Zero', 'Lagom P64', 'EG-1'];

class SyntheticShotMeta {
  final String beanBrand;
  final String beanType;
  final String roastDate;
  final String grinderModel;

  const SyntheticShotMeta({
    required this.beanBrand,
    required this.beanType,
    required this.roastDate,
    required this.grinderModel,
  });

  factory SyntheticShotMeta.forIndex(int index) {
    final (brand, type) = _beanCatalog[index % _beanCatalog.length];
    final roastMonth = 1 + (index ~/ 50) % 12;
    return SyntheticShotMeta(
      beanBrand: brand,
      beanType: type,
      roastDate: '2024-${roastMonth.toString().padLeft(2, '0')}-01',
      grinderModel: _grinderCatalog[index % _grinderCatalog.length],
    );
  }

  static const benchmark = SyntheticShotMeta(
    beanBrand: 'Benchmark',
    beanType: 'Benchmark Blend',
    roastDate: '2024-03-01',
    grinderModel: 'Bench Grinder',
  );
}

String syntheticLegacyShot(
  int clock, {
  required int sampleCount,
  SyntheticShotMeta meta = SyntheticShotMeta.benchmark,
}) {
  final series = List.generate(
    sampleCount,
    (i) => (i * 0.137).toStringAsFixed(3),
  ).join(' ');
  final elapsed = List.generate(
    sampleCount,
    (i) => (i * 0.1).toStringAsFixed(3),
  ).join(' ');
  final stateChange = List.generate(
    sampleCount,
    (i) => i < sampleCount ~/ 3 ? '10000000.0' : '-10000000.0',
  ).join(' ');

  return [
    'clock $clock',
    'espresso_elapsed {$elapsed}',
    'espresso_pressure {$series}',
    'espresso_flow {$series}',
    'espresso_flow_weight {$series}',
    'espresso_weight {$series}',
    'espresso_temperature_basket {$series}',
    'espresso_temperature_mix {$series}',
    'espresso_temperature_goal {$series}',
    'espresso_pressure_goal {$series}',
    'espresso_flow_goal {$series}',
    'espresso_water_dispensed {$series}',
    'espresso_state_change {$stateChange}',
    _legacyProfileBlock.trimRight(),
    'settings {',
    '\tbean_brand {${meta.beanBrand}}',
    '\tbean_type {${meta.beanType}}',
    '\troast_date {${meta.roastDate}}',
    '\tgrinder_model {${meta.grinderModel}}',
    '\tdrink_weight {36.0}',
    '\tprofile_title {Benchmark}',
    '}',
  ].join('\n');
}

String syntheticV2Shot(
  int clock, {
  required int sampleCount,
  SyntheticShotMeta? meta,
}) {
  final json = jsonDecode(_v2Template) as Map<String, dynamic>;
  final series = List.generate(sampleCount, (i) => i * 0.137);
  json['clock'] = clock;
  json['elapsed'] = List.generate(sampleCount, (i) => i * 0.1);
  json['pressure'] = {'pressure': series, 'goal': series};
  json['flow'] = {'flow': series, 'goal': series, 'by_weight': series};
  json['temperature'] = {'basket': series, 'mix': series, 'goal': series};
  json['totals'] = {'weight': series, 'water_dispensed': series};
  json['state_change'] = List.generate(
    sampleCount,
    (i) => i < sampleCount ~/ 3 ? 10000000.0 : -10000000.0,
  );
  if (meta != null) {
    final jsonMeta = json['meta'] as Map<String, dynamic>;
    jsonMeta['bean'] = {
      ...jsonMeta['bean'] as Map<String, dynamic>,
      'brand': meta.beanBrand,
      'type': meta.beanType,
      'roast_date': meta.roastDate,
    };
    jsonMeta['grinder'] = {
      ...jsonMeta['grinder'] as Map<String, dynamic>,
      'model': meta.grinderModel,
    };
  }
  return jsonEncode(json);
}

Future<int> writeSyntheticHistory(
  Directory root, {
  required int shotCount,
  required int sampleCount,
  int firstClock = 1699432544,
}) async {
  final legacyDir = await Directory('${root.path}/history').create();
  final v2Dir = await Directory('${root.path}/history_v2').create();
  var bytes = 0;
  for (var i = 0; i < shotCount; i++) {
    final clock = firstClock + i * 3600;
    final meta = SyntheticShotMeta.forIndex(i);
    final basename = _de1appBasename(clock);
    final legacy = syntheticLegacyShot(
      clock,
      sampleCount: sampleCount,
      meta: meta,
    );
    final v2 = syntheticV2Shot(clock, sampleCount: sampleCount, meta: meta);
    await File('${legacyDir.path}/$basename.shot').writeAsString(legacy);
    await File('${v2Dir.path}/$basename.json').writeAsString(v2);
    bytes += legacy.length + v2.length;
  }
  return bytes;
}

String _de1appBasename(int clock) {
  final t = DateTime.fromMillisecondsSinceEpoch(clock * 1000, isUtc: true);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}T'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

final String _legacyProfileBlock = () {
  final profile = File('test/fixtures/de1app/legacy_with_profile.shot')
      .readAsStringSync();
  return profile.substring(
    profile.indexOf('profile {'),
    profile.indexOf('settings {'),
  );
}();

final String _v2Template = File(
  'test/fixtures/de1app/history_v2/20240315T143022.json',
).readAsStringSync();
