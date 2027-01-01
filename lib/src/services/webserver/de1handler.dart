part of '../webserver_service.dart';

class De1Handler {
  final SettingsController _settingsController;
  final De1Controller _controller;
  final ScaleController _scaleController;
  final WorkflowController _workflowController;
  final Set<String> _bengleSettingsGroups;
  final String _scaleRuntimeIdentity = const Uuid().v4();
  final log = Logger("De1WebHandler");

  De1Handler({
    required this._controller,
    required this._settingsController,
    required this._scaleController,
    required this._workflowController,
    String bengleCoalescedSettings = const String.fromEnvironment(
      'bengleCoalescedSettings',
      defaultValue: 'fanTank,flush,heater',
    ),
  }) : _bengleSettingsGroups = Set.unmodifiable(
         bengleCoalescedSettings
             .split(',')
             .map((group) => group.trim())
             .where(
               (group) => const {'fanTank', 'flush', 'heater'}.contains(group),
             ),
       );

  void addRoutes(RouterPlus app) {
    app.get('/api/v1/machine/info', _infoHandler);
    app.get('/api/v1/machine/state', _stateHandler);
    app.get('/api/v1/scale/connections', _scaleConnectionsHandler);
    app.put('/api/v1/machine/state/<newState>', _requestStateHandler);
    app.post('/api/v1/machine/profile', _profileHandler);
    app.options('/api/v1/machine/profile', (Request r) {
      return Response.ok(
        '',
        headers: {
          'Access-Control-Allow-Origin': '*',
          'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
          'Access-Control-Allow-Headers':
              'Origin, Content-Type, Accept, Authorization',
        },
      );
    });
    app.post('/api/v1/machine/shotSettings', _shotSettingsHandler);

    app.get('/api/v1/machine/capabilities', (Request _) async {
      return withDe1((de1) async {
        final caps = <String>[];
        if (de1 is BengleInterface) {
          caps.addAll([
            'cupWarmer',
            'integratedScale',
            'stopAtWeight',
            'ledStrip',
            'scaleCalibration',
            'preheat',
            'wakeSchedule',
          ]);
          final purge = de1 is PistonPurgeCapability
              ? de1 as PistonPurgeCapability
              : null;
          if (purge != null && purge.pistonPurgeSupported) {
            caps.add('pistonPurge');
          }
        }
        return jsonOk({'capabilities': caps});
      });
    });

    app.get('/api/v1/machine/pistonPurge', _pistonPurgeStatusHandler);

    app.get('/api/v1/machine/cupWarmer', (Request _) async {
      return withDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'cupWarmer');
        if (gate != null) return gate;
        final bengle = de1 as BengleInterface;
        final t = await bengle.getCupWarmerTemperature();
        return jsonOk({
          'temperature': t.toInt(),
          'enabled': await bengle.getCupWarmerEnabled(),
          'currentTemperature': await bengle.getCupWarmerCurrentTemperature(),
        });
      });
    });

    app.put('/api/v1/machine/cupWarmer', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'invalid JSON body'});
      }
      final hasTemperature = json.containsKey('temperature');
      final hasEnabled = json.containsKey('enabled');
      if (!hasTemperature && !hasEnabled) {
        return jsonBadRequest({'error': 'temperature and/or enabled required'});
      }
      if (hasTemperature) {
        final temperature = json['temperature'];
        if (temperature is! num ||
            !temperature.isFinite ||
            temperature < 0 ||
            temperature > 80 ||
            temperature != temperature.truncate()) {
          return jsonBadRequest({
            'error': 'temperature must be a whole degree from 0 to 80',
          });
        }
      }
      if (hasEnabled && json['enabled'] is! bool) {
        return jsonBadRequest({'error': 'enabled must be a boolean'});
      }
      final temperature = hasTemperature
          ? (json['temperature'] as num).toDouble()
          : null;
      final enabled = hasEnabled ? json['enabled'] as bool : null;
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'cupWarmer');
        if (gate != null) return gate;
        final bengle = de1 as BengleInterface;
        if (temperature != null) {
          await bengle.setCupWarmerTemperature(temperature);
        }
        if (enabled != null) {
          await bengle.setCupWarmerEnabled(enabled);
        } else if (temperature != null) {
          await bengle.setCupWarmerEnabled(true);
        }
        return jsonOk({'status': 'accepted'});
      });
    });

    app.get('/api/v1/machine/cupWarmer/preheat', (Request _) async {
      return withDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'cupWarmer/preheat');
        if (gate != null) return gate;
        final state = await (de1 as BengleInterface).getCupWarmerPreheatState();
        return jsonOk(state.toJson());
      });
    });

    app.put('/api/v1/machine/cupWarmer/preheat', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'invalid JSON body'});
      }
      final hasEnabled = json.containsKey('enabled');
      final hasLead = json.containsKey('leadMinutes');
      if (!hasEnabled && !hasLead) {
        return jsonBadRequest({'error': 'enabled and/or leadMinutes required'});
      }
      if (hasEnabled && json['enabled'] is! bool) {
        return jsonBadRequest({'error': 'enabled must be a boolean'});
      }
      if (hasLead) {
        final lead = json['leadMinutes'];
        if (lead is! num ||
            !lead.isFinite ||
            lead != lead.truncate() ||
            lead < 0 ||
            lead > 120) {
          return jsonBadRequest({
            'error': 'leadMinutes must be a whole minute from 0 to 120',
          });
        }
      }
      final enabled = hasEnabled ? json['enabled'] as bool : null;
      final lead = hasLead ? (json['leadMinutes'] as num).toInt() : null;
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'cupWarmer/preheat');
        if (gate != null) return gate;
        final bengle = de1 as BengleInterface;
        final current = await bengle.getCupWarmerPreheatState();
        await bengle.setCupWarmerPreheat(
          enabled: enabled ?? current.enabled,
          leadMinutes: lead ?? current.leadMinutes,
        );
        return jsonOk({'status': 'accepted'});
      });
    });

    app.get(
      '/ws/v1/machine/snapshot',
      admittedWebSocketHandler(_handleSnapshot),
    );
    app.get(
      '/ws/v1/machine/shotSettings',
      admittedWebSocketHandler(_handleShotSettings),
    );
    app.get(
      '/ws/v1/machine/waterLevels',
      admittedWebSocketHandler(_handleWaterLevels),
    );
    app.get('/ws/v1/machine/raw', admittedWebSocketHandler(_handleRawSocket));
    app.get(
      '/ws/v1/machine/shotState',
      admittedWebSocketHandler(_handleShotState),
    );

    app.get('/api/v1/machine/ledStrip', (Request _) async {
      return withDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'ledStrip');
        if (gate != null) return gate;
        final state = await (de1 as BengleInterface).getLedStripState();
        if (state == null) {
          return jsonServiceUnavailable({
            'error':
                'ledStrip state unavailable (hydration failed or not '
                'yet complete)',
          });
        }
        return jsonOk(state.toJson());
      });
    });

    app.put('/api/v1/machine/ledStrip', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'invalid JSON body'});
      }
      final state = LedStripState.fromJson(json as Map<String, dynamic>);
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'ledStrip');
        if (gate != null) return gate;
        await (de1 as BengleInterface).setLedStrip(state);
        final stored = await de1.getLedStripState();
        return jsonOk(stored?.toJson() ?? {'status': 'accepted'});
      });
    });

    app.post('/api/v1/machine/ledStrip/preview', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'invalid JSON body'});
      }
      final map = json as Map<String, dynamic>;
      if (!map.containsKey('frontStrip') && !map.containsKey('backStrip')) {
        return jsonBadRequest({
          'error': 'name at least one of frontStrip or backStrip',
        });
      }
      for (final field in ['frontStrip', 'backStrip']) {
        if (!map.containsKey(field)) continue;
        final value = map[field];
        if (value is! String ||
            value.length != 12 ||
            !RegExp(r'^[0-9a-fA-F]{12}$').hasMatch(value)) {
          return jsonBadRequest({
            'error': '$field must be exactly 12 hexadecimal characters',
          });
        }
      }
      final front = map.containsKey('frontStrip')
          ? Color16.fromJson(map['frontStrip'])
          : null;
      final back = map.containsKey('backStrip')
          ? Color16.fromJson(map['backStrip'])
          : null;
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'ledStrip');
        if (gate != null) return gate;
        await (de1 as BengleInterface).previewLedStrip(
          front: front,
          back: back,
        );
        return jsonAccepted();
      });
    });

    app.post('/api/v1/machine/ledStrip/preview/clear', (Request _) async {
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'ledStrip');
        if (gate != null) return gate;
        try {
          await (de1 as BengleInterface).clearLedStripPreview();
        } on LedStripStateUnavailableException catch (e) {
          return jsonServiceUnavailable({'error': e.message});
        }
        return jsonAccepted();
      });
    });

    app.post('/api/v1/machine/ledStrip/commit', (Request _) async {
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'ledStrip');
        if (gate != null) return gate;
        await (de1 as BengleInterface).commitLedStrip();
        return jsonAccepted();
      });
    });

    app.post('/api/v1/machine/ledStrip/reset', (Request _) async {
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'ledStrip');
        if (gate != null) return gate;
        final state = await (de1 as BengleInterface).resetLedStrip();
        if (state == null) {
          return jsonServiceUnavailable({
            'error': 'ledStrip state unavailable (firmware read failed)',
          });
        }
        return jsonOk(state.toJson());
      });
    });

    app.get('/api/v1/machine/scaleCalibration', (Request _) async {
      return withDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'scaleCalibration');
        if (gate != null) return gate;
        final state = await (de1 as BengleInterface).getScaleCalibrationState();
        return jsonOk(state.toJson());
      });
    });

    app.put('/api/v1/machine/scaleCalibration', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map || json['command'] == null) {
        return jsonBadRequest({'error': 'command required'});
      }
      final ScaleCalibrationCommand command;
      switch (json['command']) {
        case 'abort':
          command = ScaleCalibrationCommand.abort;
        case 'zero':
          command = ScaleCalibrationCommand.zero;
        case 'latch':
          command = ScaleCalibrationCommand.latch;
        default:
          return jsonBadRequest({
            'error': 'command must be one of abort, zero, latch',
          });
      }
      double? weightGrams;
      if (command == ScaleCalibrationCommand.latch) {
        final weight = json['weightGrams'];
        if (weight is! num || !weight.isFinite) {
          return jsonBadRequest({'error': 'weightGrams required for latch'});
        }
        weightGrams = weight.toDouble();
        if (weightGrams < 1 || weightGrams > 10000) {
          return jsonBadRequest({
            'error': 'weightGrams must be 1..10000 grams',
          });
        }
      }
      return withQueuedDe1((de1) async {
        final gate = _bengleFirmwareGate(de1, 'scaleCalibration');
        if (gate != null) return gate;
        final bengle = de1 as BengleInterface;
        final accepted = await bengle.startScaleCalibration(
          command,
          weightGrams: weightGrams,
        );
        final state = await bengle.getScaleCalibrationState();
        if (accepted) {
          return jsonAccepted({'status': 'accepted', 'state': state.toJson()});
        }
        return jsonConflict({
          'status': 'rejected',
          'reason': 'machine busy or shot in progress',
          'state': state.toJson(),
        });
      });
    });

    app.get('/api/v1/machine/waterLevels', (Request _) async {
      return withDe1((de1) async {
        final levels = await _latestWaterLevels(de1);
        return jsonOk(levels.toJson());
      });
    });

    app.post('/api/v1/machine/waterLevels', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'Request body must be a JSON object'});
      }
      final refillLevel = json['refillLevel'] == null
          ? null
          : (json['refillLevel'] as num).toInt();
      return _mapDe1WriteErrors(() async {
        await _controller.updateRefillLevel(refillLevel);
        return jsonAccepted();
      });
    });

    app.post('/api/v1/machine/settings', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map<String, dynamic>) {
        return jsonBadRequest({'error': 'Request body must be a JSON object'});
      }
      log.info("have: $json");
      final usb = json['usb'] == null ? null : json['usb'] == 'enable';
      final fan = json['fan'] == null ? null : parseInt(json['fan']);
      final flushTemp = json['flushTemp'] == null
          ? null
          : parseDouble(json['flushTemp']);
      final flushFlow = json['flushFlow'] == null
          ? null
          : parseDouble(json['flushFlow']);
      final flushTimeout = json['flushTimeout'] == null
          ? null
          : parseDouble(json['flushTimeout']);
      final hotWaterFlow = json['hotWaterFlow'] == null
          ? null
          : parseDouble(json['hotWaterFlow']);
      final steamFlow = json['steamFlow'] == null
          ? null
          : parseDouble(json['steamFlow']);
      final tankTemp = json['tankTemp'] == null
          ? null
          : parseInt(json['tankTemp']);
      final steamPurgeMode = json['steamPurgeMode'] == null
          ? null
          : parseInt(json['steamPurgeMode']);

      return _mapDe1WriteErrors(() async {
        await _controller.updateMachineSettings(
          usb: usb,
          fan: fan,
          flushTemp: flushTemp,
          flushFlow: flushFlow,
          flushTimeout: flushTimeout,
          hotWaterFlow: hotWaterFlow,
          steamFlow: steamFlow,
          tankTemp: tankTemp,
          steamPurgeMode: steamPurgeMode,
        );
        return jsonAccepted();
      });
    });

    app.get('/api/v1/machine/settings', () async {
      return withDe1((de1) async {
        final settings = await _machineSettingsSnapshot(de1);
        var json = <String, dynamic>{};
        json['fan'] = settings.fanThreshold;
        json['usb'] = settings.usbChargerMode;
        json['flushTemp'] = settings.flushTemperature;
        json['flushTimeout'] = settings.flushTimeout;
        json['flushFlow'] = settings.flushFlow;
        json['hotWaterFlow'] = settings.hotWaterFlow;
        json['steamFlow'] = settings.steamFlow;
        json['tankTemp'] = settings.tankTempThreshold;
        json['steamPurgeMode'] = settings.steamPurgeMode;
        return jsonOk(json);
      });
    });

    app.post('/api/v1/machine/settings/advanced', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map<String, dynamic>) {
        return jsonBadRequest({'error': 'Request body must be a JSON object'});
      }
      final heaterPh1Flow = json['heaterPh1Flow'] == null
          ? null
          : parseDouble(json['heaterPh1Flow']);
      final heaterPh2Flow = json['heaterPh2Flow'] == null
          ? null
          : parseDouble(json['heaterPh2Flow']);
      final heaterIdleTemp = json['heaterIdleTemp'] == null
          ? null
          : parseDouble(json['heaterIdleTemp']);
      final heaterPh2Timeout = json['heaterPh2Timeout'] == null
          ? null
          : parseDouble(json['heaterPh2Timeout']);
      final heaterVoltage = json['heaterVoltage'] == null
          ? null
          : De1HeaterVoltage.fromInt(parseInt(json['heaterVoltage']));
      final refillKitRaw = json['refillKitSetting'] == null
          ? null
          : parseInt(json['refillKitSetting']);
      if (refillKitRaw != null &&
          !De1RefillKitSettings.values.any((e) => e.hex == refillKitRaw)) {
        return jsonBadRequest({
          'error':
              'refillKitSetting must be 0 (force off), 1 (force on) '
              'or 2 (auto)',
        });
      }
      final refillKitSetting = refillKitRaw == null
          ? null
          : De1RefillKitSettings.fromInt(refillKitRaw);

      return _mapDe1WriteErrors(() async {
        await _controller.updateAdvancedMachineSettings(
          heaterPh1Flow: heaterPh1Flow,
          heaterPh2Flow: heaterPh2Flow,
          heaterIdleTemp: heaterIdleTemp,
          heaterPh2Timeout: heaterPh2Timeout,
          heaterVoltage: heaterVoltage,
          refillKitSetting: refillKitSetting,
        );
        return jsonAccepted();
      });
    });

    app.get('/api/v1/machine/settings/advanced', () async {
      return withDe1((de1) async {
        final settings = await _advancedMachineSettingsSnapshot(de1);
        var json = <String, dynamic>{};
        json['heaterPh1Flow'] = settings.heaterPhase1Flow;
        json['heaterPh2Flow'] = settings.heaterPhase2Flow;
        json['heaterIdleTemp'] = settings.heaterIdleTemp;
        json['heaterPh2Timeout'] = settings.heaterPhase2Timeout;
        json['heaterVoltage'] = (await de1.getHeaterVoltage()).voltage;
        json['refillKitSetting'] = (await de1.getRefillKitSettings()).hex;
        return jsonOk(json);
      });
    });

    app.get('/api/v1/machine/calibration', () async {
      return withDe1((de1) async {
        var json = <String, dynamic>{};
        json['flowMultiplier'] = await de1.getFlowEstimation();
        return jsonOk(json);
      });
    });

    app.post('/api/v1/machine/calibration', (Request r) async {
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'Request body must be a JSON object'});
      }
      final flowMultiplier = json['flowMultiplier'] == null
          ? null
          : parseDouble(json['flowMultiplier']);
      return _mapDe1WriteErrors(() async {
        await _controller.updateMachineCalibration(flowMultiplier);
        return jsonAccepted();
      });
    });

    app.get('/api/v1/machine/calibration/<target>', (
      Request r,
      String target,
    ) async {
      final calTarget = _parseCalibrationTarget(target);
      if (calTarget == null) {
        return jsonBadRequest({'error': 'Unknown calibration target: $target'});
      }
      final sourceParam = r.url.queryParameters['source'] ?? 'current';
      final source = De1CalibrationSource.values
          .where((s) => s.name == sourceParam)
          .firstOrNull;
      if (source == null) {
        return jsonBadRequest({
          'error': 'Unknown calibration source: $sourceParam',
        });
      }
      return withDe1((de1) async {
        final calibration = await de1.readCalibration(
          calTarget,
          source: source,
        );
        return jsonOk({
          'target': calibration.target.name,
          'source': source.name,
          'de1ReportedValue': calibration.de1ReportedValue,
          'measuredValue': calibration.measuredValue,
        });
      });
    });

    app.put('/api/v1/machine/calibration/<target>', (
      Request r,
      String target,
    ) async {
      final calTarget = _parseCalibrationTarget(target);
      if (calTarget == null) {
        return jsonBadRequest({'error': 'Unknown calibration target: $target'});
      }
      final dynamic json;
      try {
        json = jsonDecode(
          await readBoundedRequestBodyString(
            r,
            maxBytes: smallRequestBodyBytes,
            timeout: smallRequestBodyTimeout,
          ),
        );
      } on RequestBodyReadException {
        rethrow;
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      if (json is! Map) {
        return jsonBadRequest({'error': 'Request body must be a JSON object'});
      }
      final reported = json['de1ReportedValue'];
      final measured = json['measuredValue'];
      if (reported is! num || !reported.isFinite) {
        return jsonBadRequest({
          'error': 'de1ReportedValue must be a finite number',
        });
      }
      if (measured is! num || !measured.isFinite) {
        return jsonBadRequest({
          'error': 'measuredValue must be a finite number',
        });
      }
      final outOfRange =
          reported < De1CalibrationCodec.minValue ||
          reported >= De1CalibrationCodec.maxValueExclusive ||
          measured < De1CalibrationCodec.minValue ||
          measured >= De1CalibrationCodec.maxValueExclusive;
      if (outOfRange) {
        return jsonBadRequest({
          'error':
              'calibration values must be within the signed Q16.16 '
              'range -32768..32767.9999',
        });
      }
      return withQueuedDe1((de1) async {
        try {
          await de1.writeCalibration(
            De1Calibration(
              target: calTarget,
              de1ReportedValue: reported.toDouble(),
              measuredValue: measured.toDouble(),
            ),
          );
        } on ArgumentError catch (e) {
          return jsonBadRequest({'error': e.toString()});
        }
        return jsonAccepted();
      });
    });

    app.delete('/api/v1/machine/settings/reset', (Request r) async {
      return _mapDe1WriteErrors(() async {
        await _controller.runDeviceWrite(
          (device) => _controller.applySettingsDefaults(device),
        );
        return jsonAccepted();
      });
    });
  }

  De1CalibrationTarget? _parseCalibrationTarget(String target) =>
      De1CalibrationTarget.values.where((t) => t.name == target).firstOrNull;

  Future<Response> _pistonPurgeStatusHandler(Request request) {
    return _withPistonPurgeErrors(() async {
      final de1 = _controller.connectedDe1();
      final capability = de1 is PistonPurgeCapability
          ? de1 as PistonPurgeCapability
          : null;
      if (capability == null || !capability.pistonPurgeSupported) {
        return jsonNotFound({'error': 'pistonPurge not supported'});
      }
      final status = await capability.readPistonPurgeStatus();
      if (!identical(_controller.connectedDe1OrNull, de1)) {
        return jsonError({
          'error': 'machine changed during pistonPurge status read',
        });
      }
      return jsonOk(status.toJson());
    });
  }

  Future<Response> _requestPistonPurgeStartHandler() {
    return _withPistonPurgeErrors(() async {
      final de1 = _controller.connectedDe1();
      final capability = de1 is PistonPurgeCapability
          ? de1 as PistonPurgeCapability
          : null;
      if (capability == null || !capability.pistonPurgeSupported) {
        return jsonNotFound({'error': 'pistonPurge not supported'});
      }
      await _controller.requestMachineState(MachineState.pistonPurge);
      return jsonOk(null);
    });
  }

  Future<Response> _withPistonPurgeErrors(
    Future<Response> Function() call,
  ) async {
    try {
      return await call();
    } on RequestBodyReadException {
      rethrow;
    } on PistonPurgeUnsupportedException {
      return jsonNotFound({'error': 'pistonPurge not supported'});
    } on PistonPurgeStateConflictException catch (e) {
      return jsonConflict({'error': e.toString()});
    } on PistonPurgeStartPendingException catch (e) {
      return jsonConflict({'error': e.toString()});
    } on PistonPurgeStartCancelledException catch (e) {
      return jsonConflict({'error': e.toString()});
    } on SerialGuardedWriteQueueFullException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine write queue is full',
        'message': '$e',
      });
    } on De1WriteQueueFullException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine write queue is full',
        'message': '$e',
      });
    } on De1WriteSupersededException catch (e) {
      return jsonConflict({
        'error': 'Machine write was superseded',
        'message': '$e',
      });
    } on MachineReplacementTimeoutException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine unavailable',
        'message': '$e',
      });
    } on PistonPurgeStatusUnavailableException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on PistonPurgeCommandTimeoutException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on PistonPurgeProtocolException catch (e) {
      return jsonError({'error': e.toString()});
    } on PistonPurgeSessionChangedException catch (e) {
      return jsonError({'error': e.toString()});
    } on EndpointUnavailableException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on BleTimeoutException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on MmrTimeoutException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on TimeoutException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on DeviceOperationAdmissionException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine operation refused',
        'message': '$e',
      });
    } on DeviceNotConnectedException catch (e) {
      return jsonError({'error': e.toString()});
    } catch (e) {
      return jsonError({'error': e.toString()});
    }
  }

  Future<Response> withDe1(Future<Response> Function(De1Interface) call) {
    return _mapDe1WriteErrors(() async {
      final de1 = _controller.connectedDe1();
      return call(de1);
    });
  }

  Future<Response> _mapDe1WriteErrors(Future<Response> Function() call) async {
    try {
      return await call();
    } on RequestBodyReadException {
      rethrow;
    } on De1WriteQueueFullException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine write queue is full',
        'message': '$e',
      });
    } on De1WriteSupersededException catch (e) {
      return jsonConflict({
        'error': 'Machine write was superseded',
        'message': '$e',
      });
    } on MachineReplacementTimeoutException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine unavailable',
        'message': '$e',
      });
    } on EndpointUnavailableException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on BleTimeoutException catch (e) {
      return jsonGatewayTimeout({'error': e.toString()});
    } on DeviceNotConnectedException catch (e) {
      return jsonError({'error': e.toString()});
    } on DeviceOperationAdmissionException catch (e) {
      return jsonServiceUnavailable({
        'error': 'Machine operation refused',
        'message': '$e',
      });
    } catch (e, st) {
      return jsonError({'error': e.toString(), 'st': st.toString()});
    }
  }

  Future<De1MachineSettings> _machineSettingsSnapshot(De1Interface de1) {
    if (de1 is UnifiedDe1) {
      if (de1 is! BengleInterface) {
        return de1.getCoalescedMachineSettings();
      }
      final fanTank = _bengleSettingsGroups.contains('fanTank');
      final flush = _bengleSettingsGroups.contains('flush');
      if (fanTank || flush) {
        return de1.getCoalescedMachineSettings(fanTank: fanTank, flush: flush);
      }
    }
    return de1.getMachineSettingsSnapshot();
  }

  Future<De1AdvancedMachineSettings> _advancedMachineSettingsSnapshot(
    De1Interface de1,
  ) {
    if (de1 is UnifiedDe1) {
      if (de1 is! BengleInterface) {
        return de1.getCoalescedAdvancedMachineSettings();
      }
      if (_bengleSettingsGroups.contains('heater')) {
        return de1.getCoalescedAdvancedMachineSettings(heater: true);
      }
    }
    return de1.getAdvancedMachineSettingsSnapshot();
  }

  static const _waterLevelsTimeout = Duration(seconds: 4);

  Future<De1WaterLevels> _latestWaterLevels(De1Interface de1) async {
    try {
      return await de1.waterLevels
          .timeout(
            _waterLevelsTimeout,
            onTimeout: (sink) => sink.addError(
              const EndpointUnavailableException(
                'waterLevels',
                _waterLevelsTimeout,
              ),
            ),
          )
          .first;
    } on StateError {
      throw const DeviceNotConnectedException.machine();
    }
  }

  Response? _bengleFirmwareGate(De1Interface de1, String feature) {
    if (de1 is! BengleInterface) {
      return jsonNotFound({'error': '$feature not supported'});
    }
    return null;
  }

  Future<Response> withQueuedDe1(
    Future<Response> Function(De1Interface device) call,
  ) {
    return _mapDe1WriteErrors(() => _controller.runDeviceWrite(call));
  }

  void _withDe1Ws(
    WebSocketChannel socket,
    StreamSubscription<dynamic> Function(De1Interface de1) attach, {
    FutureOr<void> Function(De1Interface de1, dynamic message)? onMessage,
  }) {
    final initial = _controller.connectedDe1OrNull;

    De1Interface? attached;
    StreamSubscription<dynamic>? payloadSub;
    StreamSubscription<dynamic>? de1Sub;

    void detach() {
      final sub = payloadSub;
      payloadSub = null;
      attached = null;
      sub?.cancel();
    }

    if (initial != null) {
      attached = initial;
      payloadSub = attach(initial);
    }

    de1Sub = _controller.de1.listen(
      (de1) {
        if (de1 == null) {
          if (attached != null) {
            log.info(
              'machine disconnected — detaching socket until it returns',
            );
            detach();
          }
          return;
        }
        if (identical(de1, attached)) return;
        log.info('binding socket to ${de1.name} (${de1.deviceId})');
        detach();
        attached = de1;
        payloadSub = attach(de1);
      },
      onDone: () {
        detach();
        socket.sink.close();
      },
      onError: (Object e, StackTrace st) {
        log.severe('controller stream error', e, st);
        detach();
        socket.sink.close();
      },
    );

    socket.stream.listen(
      (message) {
        final de1 = attached;
        if (onMessage == null) return;
        if (de1 == null) {
          socket.sink.add(jsonEncode({'error': 'No machine connected'}));
          return;
        }
        final callback = onMessage;
        unawaited(
          Future.sync(() => callback(de1, message)).catchError((error, stack) {
            log.warning('Raw machine command failed', error, stack);
            socket.sink.add(jsonEncode({'error': error.toString()}));
          }),
        );
      },
      onDone: () {
        de1Sub?.cancel();
        de1Sub = null;
        detach();
      },
      onError: (Object e, StackTrace st) {
        de1Sub?.cancel();
        de1Sub = null;
        detach();
      },
    );
  }

  Future<Response> _infoHandler(Request request) async {
    return withDe1((De1Interface de1) async {
      return jsonOk(de1.machineInfo.toJson());
    });
  }

  Future<Response> _scaleConnectionsHandler(Request request) async {
    return jsonOk({
      'primary': _scaleConnectionProjection(
        role: 'primary',
        generation: _scaleController.connectionGeneration,
        state: _scaleController.currentConnectionState,
        scale: _connectedBrewingScaleOrNull(),
      ),
    });
  }

  Scale? _connectedBrewingScaleOrNull() {
    try {
      if (_scaleController.currentConnectionState !=
          device.ConnectionState.connected) {
        return null;
      }
      return _scaleController.connectedScale();
    } catch (_) {}
    return null;
  }

  Map<String, String>? _scaleConnectionProjection({
    required String role,
    required int generation,
    required device.ConnectionState state,
    required Scale? scale,
  }) {
    if (state != device.ConnectionState.connected || scale == null) return null;
    final connectionId = _scaleConnectionId(role, generation, scale);
    if (connectionId == null) return null;
    return {
      'deviceId': scale.deviceId,
      'connectionId': connectionId,
      'selectionId': _scaleSelectionId(role, generation),
    };
  }

  String _scaleSelectionId(String role, int generation) =>
      '$_scaleRuntimeIdentity:$role:$generation';

  String? _scaleConnectionId(String role, int generation, Scale scale) {
    if (scale.implementation == DeviceImplementation.plugin) {
      if (scale is! PluginProtocolDevice) return null;
      return (scale as PluginProtocolDevice).connectionId;
    }
    return 'native:$_scaleRuntimeIdentity:$role:$generation';
  }

  Future<Response> _stateHandler(Request request) async {
    return withDe1((De1Interface de1) async {
      final generation = _controller.guardedConnectionGeneration;
      final snapshot = await de1.currentSnapshot.first;
      if (generation != _controller.guardedConnectionGeneration ||
          !identical(de1, _controller.connectedDe1OrNull)) {
        return jsonConflict({'error': 'Machine changed while reading state'});
      }
      return jsonOk({
        ...snapshot.toJson(includeUnknownPumpPurgeRequired: true),
        'deviceId': de1.deviceId,
        'connectionGeneration': generation,
      });
    });
  }

  Future<Response> _requestStateHandler(
    Request request,
    String newState,
  ) async {
    return _mapDe1WriteErrors(() async {
      final requestState = MachineState.values.byName(newState);
      final body = await readBoundedRequestBodyString(
        request,
        maxBytes: smallRequestBodyBytes,
        timeout: smallRequestBodyTimeout,
      );
      final guarded = body.trim().isEmpty
          ? null
          : _parseGuardedAction(body, requestState);
      if (guarded is _GuardedActionParseFailure) {
        return jsonBadRequest({'error': guarded.message});
      }
      if (guarded is _GuardedActionParseSuccess) {
        return _guardedRequestState(requestState, guarded.action);
      }
      if (requestState == MachineState.pistonPurge) {
        return _requestPistonPurgeStartHandler();
      }
      return withDe1((_) => _legacyRequestState(requestState));
    });
  }

  Future<Response> _guardedRequestState(
    MachineState requestState,
    GuardedMachineAction action,
  ) async {
    if (requestState == MachineState.espresso &&
        _settingsController.gatewayMode == GatewayMode.full) {
      return _guardedActionRejected('full_gateway');
    }
    final stoppingActiveShot =
        requestState == MachineState.idle &&
        _controller.currentShotState.state != ShotState.idle;
    final accepted = await _controller.requestGuardedMachineState(
      action,
      sourceStillValid: () => _sourceStillValid(action.sourceScale),
      startStillAllowed: () =>
          _settingsController.gatewayMode != GatewayMode.full,
    );
    if (!accepted) return _guardedActionRejected('stale_precondition');
    if (stoppingActiveShot) {
      _controller.recordStopIntent(ShotDecisionReason.apiStop);
    }
    return jsonOk(null);
  }

  Future<Response> _legacyRequestState(MachineState requestState) async {
    final blockOnNoScale = _settingsController.blockOnNoScale;
    final scaleConnected =
        _scaleController.currentConnectionState ==
        device.ConnectionState.connected;
    final isCleaningProfile =
        _workflowController.currentWorkflow.profile.beverageType ==
        BeverageType.cleaning;
    log.fine(
      "Received request to change state to $requestState while scale connected: $scaleConnected, blockOnNoScale: $blockOnNoScale, cleaningProfile: $isCleaningProfile",
    );
    if (requestState == MachineState.espresso &&
        blockOnNoScale &&
        !scaleConnected &&
        !isCleaningProfile) {
      log.warning(
        "Blocking espresso request because no scale detected and blockOnNoScale is enabled",
      );
      return jsonBadRequest({
        'details': 'No scale detected, blocking espresso request',
        'type': 'block_no_scale',
      });
    }
    final stoppingActiveShot =
        requestState == MachineState.idle &&
        _controller.currentShotState.state != ShotState.idle;
    await _controller.requestMachineState(requestState);
    if (stoppingActiveShot) {
      _controller.recordStopIntent(ShotDecisionReason.apiStop);
    }
    return jsonOk(null);
  }

  _GuardedActionParseResult? _parseGuardedAction(
    String body,
    MachineState targetState,
  ) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return const _GuardedActionParseFailure('Invalid JSON body');
    }
    if (decoded is! Map || !decoded.containsKey('guarded')) return null;
    final guardedFlag = decoded['guarded'];
    if (guardedFlag is! bool) {
      return const _GuardedActionParseFailure('Invalid guarded flag');
    }
    if (!guardedFlag) return null;
    final expectedMachineId = decoded['expectedMachineId'];
    final expectedMachineGeneration = decoded['expectedMachineGeneration'];
    final expectedState = decoded['expectedState'];
    final requireInactiveGhc = decoded['requireInactiveGhc'];
    final source = decoded['sourceScale'];
    if (expectedMachineId is! String ||
        expectedMachineId.isEmpty ||
        expectedMachineGeneration is! int ||
        expectedMachineGeneration < 0 ||
        expectedState is! String ||
        requireInactiveGhc is! bool ||
        source is! Map) {
      return const _GuardedActionParseFailure('Invalid guarded action');
    }
    final role = source['role'];
    final deviceId = source['deviceId'];
    final connectionId = source['connectionId'];
    final selectionId = source['selectionId'];
    if ((role != 'primary' && role != 'dosing') ||
        deviceId is! String ||
        deviceId.isEmpty ||
        connectionId is! String ||
        connectionId.isEmpty ||
        selectionId is! String ||
        selectionId.isEmpty) {
      return const _GuardedActionParseFailure('Invalid sourceScale');
    }
    final expected = MachineState.values.where(
      (state) => state.name == expectedState,
    );
    if (expected.length != 1 ||
        (expected.single != MachineState.espresso &&
            expected.single != MachineState.idle)) {
      return const _GuardedActionParseFailure('Invalid machine state guard');
    }
    if ((targetState == MachineState.espresso &&
            expected.single != MachineState.idle) ||
        (targetState == MachineState.idle &&
            expected.single != MachineState.espresso)) {
      return const _GuardedActionParseFailure(
        'Guarded machine state transition is not allowed',
      );
    }
    if ((targetState == MachineState.espresso && requireInactiveGhc != true) ||
        (targetState == MachineState.idle && requireInactiveGhc != false) ||
        (targetState != MachineState.espresso &&
            targetState != MachineState.idle)) {
      return const _GuardedActionParseFailure('Invalid GHC guard');
    }
    return _GuardedActionParseSuccess(
      GuardedMachineAction(
        targetState: targetState,
        expectedMachineId: expectedMachineId,
        expectedMachineGeneration: expectedMachineGeneration,
        expectedState: expected.single,
        requireInactiveGhc: requireInactiveGhc,
        sourceScale: GuardedScaleSource(
          role: role,
          deviceId: deviceId,
          connectionId: connectionId,
          selectionId: selectionId,
        ),
      ),
    );
  }

  bool _sourceStillValid(GuardedScaleSource source) {
    try {
      if (source.role != 'primary') return false;
      final controller = _scaleController;
      if (controller.currentConnectionState !=
              device.ConnectionState.connected ||
          controller.lastConnectedDeviceId != source.deviceId) {
        return false;
      }
      if (source.selectionId !=
          _scaleSelectionId(source.role, controller.connectionGeneration)) {
        return false;
      }
      final scale = controller.connectedScale();
      final connectionId = _scaleConnectionId(
        source.role,
        controller.connectionGeneration,
        scale,
      );
      if (connectionId == null || connectionId != source.connectionId) {
        return false;
      }
    } catch (_) {
      return false;
    }
    return true;
  }

  Response _guardedActionRejected(String reason) => jsonConflict({
    'error': 'Guarded machine action rejected',
    'type': 'guarded_action_rejected',
    'reason': reason,
  });

  Future<Response> _profileHandler(Request request) async {
    return withDe1((_) async {
      final payload = await readBoundedRequestBodyString(
        request,
        maxBytes: largeRequestBodyBytes,
        timeout: largeRequestBodyTimeout,
      );

      Map<String, dynamic> json;
      try {
        json = jsonDecode(payload);
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      Profile profile = Profile.fromJson(json);
      await _controller.runDeviceWrite((device) => device.setProfile(profile));
      return jsonOk(null);
    });
  }

  Future<Response> _shotSettingsHandler(Request request) async {
    return withDe1((_) async {
      final payload = await readBoundedRequestBodyString(
        request,
        maxBytes: largeRequestBodyBytes,
      );

      Map<String, dynamic> json;
      try {
        json = jsonDecode(payload);
      } catch (e) {
        return jsonBadRequest({'error': 'Invalid JSON body'});
      }
      De1ShotSettings settings = De1ShotSettings.fromJson(json);
      await _controller.runDeviceWrite(
        (device) => device.updateShotSettings(settings),
      );
      return jsonOk(null);
    });
  }

  Future<void> _handleShotState(
    WebSocketChannel socket,
    String? protocol,
  ) async {
    log.fine("handling shotState websocket connection");
    var sub = _controller.shotState.listen((event) {
      try {
        socket.sink.add(jsonEncode(event.toJson()));
      } catch (e, st) {
        log.severe("failed to send shotState event: ", e, st);
      }
    });
    socket.stream.listen(
      (e) {},
      onDone: () => sub.cancel(),
      onError: (e, st) => sub.cancel(),
    );
  }

  Future<void> _handleSnapshot(
    WebSocketChannel socket,
    String? protocol,
  ) async {
    log.fine("handling websocket connection");
    _withDe1Ws(socket, (de1) {
      return de1.currentSnapshot.listen((snapshot) {
        try {
          var json = jsonEncode(
            snapshot.toJson(includeUnknownPumpPurgeRequired: true),
          );
          socket.sink.add(json);
        } catch (e, st) {
          log.severe("failed to send: ", e, st);
        }
      });
    });
  }

  Future<void> _handleShotSettings(
    WebSocketChannel socket,
    String? protocol,
  ) async {
    log.fine('handling shot settings connection');
    _withDe1Ws(socket, (de1) {
      return de1.shotSettings.listen((data) {
        try {
          var json = jsonEncode(data.toJson());
          socket.sink.add(json);
        } catch (e, st) {
          log.severe("failed to send: ", e, st);
        }
      });
    });
  }

  Future<void> _handleWaterLevels(
    WebSocketChannel socket,
    String? protocol,
  ) async {
    log.fine('handling water levels connection');
    _withDe1Ws(socket, (de1) {
      return de1.waterLevels.listen((data) {
        try {
          var json = jsonEncode(data.toJson());
          socket.sink.add(json);
        } catch (e, st) {
          log.severe("failed to send water levels", e, st);
        }
      });
    });
  }

  Future<void> _handleRawSocket(
    WebSocketChannel socket,
    String? protocol,
  ) async {
    _withDe1Ws(
      socket,
      (de1) {
        return de1.rawOutStream.listen((data) {
          try {
            var json = jsonEncode(data.toJson());
            socket.sink.add(json);
          } catch (e) {
            log.severe("Failed to send raw: ", e);
          }
        });
      },
      onMessage: (_, event) async {
        final json = jsonDecode(event.toString());
        final message = De1RawMessage.fromJson(json);
        await _controller.sendRawMessage(message);
      },
    );
  }
}

sealed class _GuardedActionParseResult {
  const _GuardedActionParseResult();
}

final class _GuardedActionParseFailure extends _GuardedActionParseResult {
  const _GuardedActionParseFailure(this.message);

  final String message;
}

final class _GuardedActionParseSuccess extends _GuardedActionParseResult {
  const _GuardedActionParseSuccess(this.action);

  final GuardedMachineAction action;
}
