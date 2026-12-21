import 'package:reaprime/src/services/mcp/mcp_models.dart';
import 'package:reaprime/src/services/mcp/mcp_tool_registry.dart';

enum DecaidMachineAction {
  wake('wake'),
  sleep('sleep'),
  espresso('espresso'),
  steam('steam'),
  hotWater('hot_water'),
  flush('flush'),
  stop('stop'),
  skipStep('skip_step');

  final String wireName;
  const DecaidMachineAction(this.wireName);

  static DecaidMachineAction? fromWire(Object? value) =>
      values.where((action) => action.wireName == value).firstOrNull;
}

enum DecaidDisplayAction {
  photoFrame('photo_frame'),
  wake('wake'),
  nextPhoto('next_photo'),
  setTheme('set_theme');

  final String wireName;
  const DecaidDisplayAction(this.wireName);

  static DecaidDisplayAction? fromWire(Object? value) =>
      values.where((action) => action.wireName == value).firstOrNull;
}

enum DecaidDisplayTheme {
  current('current'),
  whiteGlass('white_glass'),
  darkGlass('dark_glass'),
  frosted('frosted'),
  auto('auto');

  final String wireName;
  const DecaidDisplayTheme(this.wireName);

  static DecaidDisplayTheme? fromWire(Object? value) =>
      values.where((theme) => theme.wireName == value).firstOrNull;
}

typedef DecaidJsonLoader = Future<Map<String, dynamic>> Function();
typedef DecaidOptionalJsonLoader = Future<Map<String, dynamic>?> Function();
typedef DecaidJsonListLoader = Future<List<Map<String, dynamic>>> Function();

class DecaidMcpBindings {
  final DecaidJsonLoader? getMachineStatus;
  final Future<void> Function(DecaidMachineAction action)? controlMachine;
  final Future<void> Function(double grams)? setTargetYield;
  final Future<List<Map<String, dynamic>>> Function({
    String? query,
    required int limit,
  })?
  listProfiles;
  final Future<Map<String, dynamic>?> Function({
    String? profileId,
    String? title,
  })?
  selectProfile;
  final Future<List<Map<String, dynamic>>> Function(int limit)? listRecentShots;
  final Future<Map<String, dynamic>?> Function(String shotId)? getShotDetails;
  final DecaidOptionalJsonLoader? getWeather;
  final Future<void> Function(
    DecaidDisplayAction action,
    DecaidDisplayTheme? theme,
  )?
  controlDisplay;
  final DecaidJsonListLoader? getWakeSchedules;
  final DecaidJsonLoader? getWorkflow;

  const DecaidMcpBindings({
    this.getMachineStatus,
    this.controlMachine,
    this.setTargetYield,
    this.listProfiles,
    this.selectProfile,
    this.listRecentShots,
    this.getShotDetails,
    this.getWeather,
    this.controlDisplay,
    this.getWakeSchedules,
    this.getWorkflow,
  });
}

const double minTargetYieldGrams = 5;
const double maxTargetYieldGrams = 250;
const int defaultProfileListLimit = 20;
const int maxProfileListLimit = 100;
const int defaultRecentShotLimit = 10;
const int maxRecentShotLimit = 50;

void registerDefaultDecaidMcpTools({
  required McpToolRegistry tools,
  McpResourceRegistry? resources,
  required DecaidMcpBindings bindings,
}) {
  tools.registerAll(buildDecaidMcpTools(bindings));
  if (resources != null) {
    for (final resource in buildDecaidMcpResources(bindings)) {
      resources.register(resource);
    }
  }
}

List<McpToolDefinition> buildDecaidMcpTools(DecaidMcpBindings b) => [
  if (b.getMachineStatus case final load?) _machineStatusTool(load),
  if (b.controlMachine case final control?) _controlMachineTool(control),
  if (b.setTargetYield case final setYield?) _setTargetYieldTool(setYield),
  if (b.listProfiles case final list?) _listProfilesTool(list),
  if (b.selectProfile case final select?) _selectProfileTool(select),
  if (b.listRecentShots case final list?) _listRecentShotsTool(list),
  if (b.getShotDetails case final load?) _shotDetailsTool(load),
  if (b.getWeather case final load?) _weatherTool(load),
  if (b.controlDisplay case final control?) _controlDisplayTool(control),
  if (b.getWakeSchedules case final load?) _wakeSchedulesTool(load),
];

List<McpResourceDefinition> buildDecaidMcpResources(DecaidMcpBindings b) => [
  if (b.getMachineStatus case final load?)
    McpResourceDefinition(
      uri: 'decaid://status',
      name: 'Machine status',
      description: 'Live espresso machine, scale and display status.',
      read: load,
    ),
  if (b.getWorkflow case final load?)
    McpResourceDefinition(
      uri: 'decaid://workflow',
      name: 'Active workflow',
      description: 'The active workflow: profile, dose, yield and settings.',
      read: load,
    ),
  if (b.getWeather case final load?)
    McpResourceDefinition(
      uri: 'decaid://weather',
      name: 'Weather',
      description: 'Current weather snapshot and forecast for the home hub.',
      read: load,
    ),
];

Map<String, dynamic> _objectSchema(
  Map<String, dynamic> properties, {
  List<String> required = const [],
}) => {
  'type': 'object',
  'properties': properties,
  if (required.isNotEmpty) 'required': required,
  'additionalProperties': false,
};

McpToolDefinition _machineStatusTool(DecaidJsonLoader load) =>
    McpToolDefinition(
      name: 'get_machine_status',
      description:
          'Read the espresso machine state and substate, temperatures, '
          'pressure, flow, water level, active recipe and yield, scale status '
          'and display mode.',
      inputSchema: _objectSchema({}),
      handler: (_) => load(),
      summarize: (_, result) => result is Map && result['state'] != null
          ? 'Status: ${result['state']}'
          : 'Read machine status',
    );

McpToolDefinition _controlMachineTool(
  Future<void> Function(DecaidMachineAction) control,
) => McpToolDefinition(
  name: 'control_machine',
  description:
      'Change the espresso machine state: wake, sleep, start espresso, '
      'steam, hot water or flush, stop the current operation, or skip to the '
      'next shot step.',
  inputSchema: _objectSchema(
    {
      'action': {
        'type': 'string',
        'enum': DecaidMachineAction.values.map((a) => a.wireName).toList(),
      },
    },
    required: ['action'],
  ),
  handler: (args) async {
    final action = DecaidMachineAction.fromWire(args['action']);
    if (action == null) {
      throw McpToolException(
        'action must be one of '
        '${DecaidMachineAction.values.map((a) => a.wireName).join(', ')}',
      );
    }
    await control(action);
    return {'ok': true, 'action': action.wireName};
  },
  summarize: (args, _) => 'Machine: ${args['action']}',
);

McpToolDefinition _setTargetYieldTool(Future<void> Function(double) setYield) =>
    McpToolDefinition(
      name: 'set_target_yield',
      description:
          'Set the target beverage yield in grams for the active workflow '
          '(5 to 250 g).',
      inputSchema: _objectSchema(
        {
          'grams': {
            'type': 'number',
            'minimum': minTargetYieldGrams,
            'maximum': maxTargetYieldGrams,
          },
        },
        required: ['grams'],
      ),
      handler: (args) async {
        final grams = _readFiniteNumber(args, 'grams');
        if (grams == null ||
            grams < minTargetYieldGrams ||
            grams > maxTargetYieldGrams) {
          throw const McpToolException(
            'grams must be a number between 5 and 250',
          );
        }
        await setYield(grams);
        return {'ok': true, 'targetYield': grams};
      },
      summarize: (args, _) => 'Target yield ${args['grams']} g',
    );

McpToolDefinition _listProfilesTool(
  Future<List<Map<String, dynamic>>> Function({
    String? query,
    required int limit,
  })
  list,
) => McpToolDefinition(
  name: 'list_profiles',
  description:
      'List available brewing profiles, optionally filtered by a '
      'case-insensitive title query.',
  inputSchema: _objectSchema({
    'query': {'type': 'string'},
    'limit': {
      'type': 'integer',
      'minimum': 1,
      'maximum': maxProfileListLimit,
      'default': defaultProfileListLimit,
    },
  }),
  handler: (args) async {
    final query = _readOptionalString(args, 'query');
    final limit = _readLimit(
      args,
      fallback: defaultProfileListLimit,
      max: maxProfileListLimit,
    );
    final profiles = await list(query: query, limit: limit);
    return {'profiles': profiles.take(limit).toList()};
  },
  summarize: (args, result) =>
      'Listed ${_countOf(result, 'profiles')} profiles',
);

McpToolDefinition _selectProfileTool(
  Future<Map<String, dynamic>?> Function({String? profileId, String? title})
  select,
) => McpToolDefinition(
  name: 'select_profile',
  description:
      'Make a profile the active workflow profile, by profileId or by exact '
      'title (case-insensitive).',
  inputSchema: _objectSchema({
    'profileId': {'type': 'string'},
    'title': {'type': 'string'},
  }),
  handler: (args) async {
    final profileId = _readOptionalString(args, 'profileId');
    final title = _readOptionalString(args, 'title');
    if (profileId == null && title == null) {
      throw const McpToolException('Provide profileId or title');
    }
    final selected = await select(profileId: profileId, title: title);
    if (selected == null) {
      throw McpToolException('No profile matches ${profileId ?? title}');
    }
    return {'ok': true, 'profile': selected};
  },
  summarize: (args, result) {
    final profile = result is Map ? result['profile'] : null;
    final title = profile is Map ? profile['title'] : null;
    return 'Selected ${title ?? args['profileId'] ?? args['title']}';
  },
);

McpToolDefinition _listRecentShotsTool(
  Future<List<Map<String, dynamic>>> Function(int) list,
) => McpToolDefinition(
  name: 'list_recent_shots',
  description: 'List the most recent espresso shots, newest first.',
  inputSchema: _objectSchema({
    'limit': {
      'type': 'integer',
      'minimum': 1,
      'maximum': maxRecentShotLimit,
      'default': defaultRecentShotLimit,
    },
  }),
  handler: (args) async {
    final limit = _readLimit(
      args,
      fallback: defaultRecentShotLimit,
      max: maxRecentShotLimit,
    );
    final shots = await list(limit);
    return {'shots': shots.take(limit).toList()};
  },
  summarize: (_, result) => 'Listed ${_countOf(result, 'shots')} shots',
);

McpToolDefinition _shotDetailsTool(
  Future<Map<String, dynamic>?> Function(String) load,
) => McpToolDefinition(
  name: 'get_shot_details',
  description: 'Read details for one recorded shot by shotId.',
  inputSchema: _objectSchema(
    {
      'shotId': {'type': 'string'},
    },
    required: ['shotId'],
  ),
  handler: (args) async {
    final shotId = _readOptionalString(args, 'shotId');
    if (shotId == null) throw const McpToolException('shotId is required');
    final shot = await load(shotId);
    if (shot == null) throw McpToolException('Shot not found: $shotId');
    return shot;
  },
  summarize: (args, _) => 'Shot ${args['shotId']}',
);

McpToolDefinition _weatherTool(DecaidOptionalJsonLoader load) =>
    McpToolDefinition(
      name: 'get_weather',
      description:
          'Read the current weather snapshot and short forecast for the '
          'configured home location.',
      inputSchema: _objectSchema({}),
      handler: (_) async {
        final weather = await load();
        if (weather == null) {
          throw const McpToolException('Weather is not configured yet');
        }
        return weather;
      },
      summarize: (_, result) =>
          result is Map && result['conditionLabel'] != null
          ? 'Weather: ${result['conditionLabel']}'
          : 'Read weather',
    );

McpToolDefinition _controlDisplayTool(
  Future<void> Function(DecaidDisplayAction, DecaidDisplayTheme?) control,
) => McpToolDefinition(
  name: 'control_display',
  description:
      'Control the tablet display: show the photo frame, wake the screen, '
      'advance to the next photo, or set the theme.',
  inputSchema: _objectSchema(
    {
      'action': {
        'type': 'string',
        'enum': DecaidDisplayAction.values.map((a) => a.wireName).toList(),
      },
      'theme': {
        'type': 'string',
        'enum': DecaidDisplayTheme.values.map((t) => t.wireName).toList(),
      },
    },
    required: ['action'],
  ),
  handler: (args) async {
    final action = DecaidDisplayAction.fromWire(args['action']);
    if (action == null) {
      throw McpToolException(
        'action must be one of '
        '${DecaidDisplayAction.values.map((a) => a.wireName).join(', ')}',
      );
    }
    final rawTheme = args['theme'];
    final theme = DecaidDisplayTheme.fromWire(rawTheme);
    if (rawTheme != null && theme == null) {
      throw McpToolException(
        'theme must be one of '
        '${DecaidDisplayTheme.values.map((t) => t.wireName).join(', ')}',
      );
    }
    if (action == DecaidDisplayAction.setTheme && theme == null) {
      throw const McpToolException('set_theme requires a theme');
    }
    await control(action, theme);
    return {
      'ok': true,
      'action': action.wireName,
      if (theme != null) 'theme': theme.wireName,
    };
  },
  summarize: (args, _) => args['theme'] == null
      ? 'Display: ${args['action']}'
      : 'Display: ${args['action']} ${args['theme']}',
);

McpToolDefinition _wakeSchedulesTool(DecaidJsonListLoader load) =>
    McpToolDefinition(
      name: 'get_wake_schedules',
      description: 'List the configured machine wake schedules.',
      inputSchema: _objectSchema({}),
      handler: (_) async => {'schedules': await load()},
      summarize: (_, result) =>
          'Listed ${_countOf(result, 'schedules')} wake schedules',
    );

double? _readFiniteNumber(Map<String, dynamic> args, String key) {
  final value = args[key];
  if (value is! num || !value.isFinite) return null;
  return value.toDouble();
}

String? _readOptionalString(Map<String, dynamic> args, String key) {
  final value = args[key];
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int _readLimit(
  Map<String, dynamic> args, {
  required int fallback,
  required int max,
}) {
  final value = args['limit'];
  final parsed = value is num
      ? value.toInt()
      : value is String
      ? int.tryParse(value)
      : null;
  if (parsed == null) return fallback;
  return parsed.clamp(1, max);
}

int _countOf(Object? result, String key) {
  if (result is! Map) return 0;
  final list = result[key];
  return list is List ? list.length : 0;
}
