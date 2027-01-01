part of '../webserver_service.dart';

class SettingsHandler {
  final SettingsController _controller;
  final WebUIService _webUIService;
  final WebUIStorage _webUIStorage;
  final BatteryController? _batteryController;
  final DeviceScanner? _deviceScanner;

  SettingsHandler({
    required this._controller,
    required WebUIService service,
    required this._webUIStorage,
    this._batteryController,
    this._deviceScanner,
  }) : _webUIService = service;

  void addRoutes(RouterPlus app) {
    app.get('/api/v1/settings', () async {
      log.info("handling settings");
      final gatewayMode = _controller.gatewayMode.name;
      final webPath = _webUIService.serverPath();
      final logLevel = _controller.logLevel;
      final weightFlowMultiplier = _controller.weightFlowMultiplier;
      final volumeFlowMultiplier = _controller.volumeFlowMultiplier;
      final hotWaterFlowMultiplier = _controller.hotWaterFlowMultiplier;
      final scalePowerMode = _controller.scalePowerMode.name;
      final blockOnNoScale = _controller.blockOnNoScale;
      final blockTareDuringShot = _controller.blockTareDuringShot;
      final stopHotWaterAtWeight = _controller.stopHotWaterAtWeight;
      final preferredMachineId = _controller.preferredMachineId;
      final savedScalePreference = _controller.preferredScaleId;
      final preferredScaleId = savedScalePreference == usbHdsScalePreference
          ? _deviceScanner?.devices
                    .whereType<Scale>()
                    .where(
                      (scale) =>
                          matchesScalePreference(scale, savedScalePreference),
                    )
                    .singleOrNull
                    ?.deviceId ??
                savedScalePreference
          : savedScalePreference;
      final preferredGrinderDeviceId = _controller.preferredGrinderDeviceId;
      final defaultSkinId = _controller.defaultSkinId;
      final automaticUpdateCheck = _controller.automaticUpdateCheck;
      final result = <String, dynamic>{
        'gatewayMode': gatewayMode,
        'webUiPath': webPath,
        'logLevel': logLevel,
        'weightFlowMultiplier': weightFlowMultiplier,
        'volumeFlowMultiplier': volumeFlowMultiplier,
        'hotWaterFlowMultiplier': hotWaterFlowMultiplier,
        'scalePowerMode': scalePowerMode,
        'blockOnNoScale': blockOnNoScale,
        'blockTareDuringShot': blockTareDuringShot,
        'stopHotWaterAtWeight': stopHotWaterAtWeight,
        'preferredMachineId': preferredMachineId,
        'preferredScaleId': preferredScaleId,
        'preferredGrinderDeviceId': preferredGrinderDeviceId,
        'defaultSkinId': defaultSkinId,
        'automaticUpdateCheck': automaticUpdateCheck,
        allowedHostNamesSetting: _controller.allowedHostNames,
        'chargingMode': _controller.chargingMode.name,
        'nightModeEnabled': _controller.nightModeEnabled,
        'nightModeSleepTime': _controller.nightModeSleepTime,
        'nightModeMorningTime': _controller.nightModeMorningTime,
        'lowBatteryBrightnessLimit': _controller.lowBatteryBrightnessLimit,
        'keepAwake': _controller.keepAwake,
        'keepServiceRunning': _controller.keepServiceRunning,
        'simulatedDevices': _controller.simulatedDevices
            .map((e) => e.name)
            .toList(),
        'themeMode': _controller.themeMode.name,
        'language': _controller.language.tag,
      };
      if (_batteryController?.currentChargingState != null) {
        result['chargingState'] = _batteryController!.currentChargingState!
            .toJson();
      }
      return result;
    });
    app.post('/api/v1/settings', (Request request) async {
      final payload = await readBoundedRequestBodyString(
        request,
        maxBytes: largeRequestBodyBytes,
      );
      Map<String, dynamic> json = jsonDecode(payload);
      final changesSkin =
          json.containsKey('webUiPath') ||
          (json.containsKey('defaultSkinId') &&
              json['defaultSkinId'] != _controller.defaultSkinId);
      final enablesAutomaticUpdates =
          json['automaticUpdateCheck'] == true &&
          !_controller.automaticUpdateCheck;
      if (changesSkin || enablesAutomaticUpdates) {
        final denial = await requireExtensionManagement(
          request,
          action: 'POST /api/v1/settings extension settings',
        );
        if (denial != null) return denial;
      }
      List<String>? allowedHostNames;
      if (json.containsKey(allowedHostNamesSetting)) {
        final value = json[allowedHostNamesSetting];
        final names = value is List && value.length <= maxAllowedHostNames
            ? [
                for (final name in value)
                  name is String ? normalizeHostName(name) : null,
              ]
            : const [null];
        if (names.contains(null)) {
          return jsonBadRequest({
            'message':
                '$allowedHostNamesSetting must be a list of at most '
                '$maxAllowedHostNames DNS host names',
          });
        }
        allowedHostNames = {...names.nonNulls}.toList();
        if (!const ListEquality<String>().equals(
          allowedHostNames,
          _controller.allowedHostNames,
        )) {
          final denial = await requireExtensionManagement(
            request,
            action: 'POST /api/v1/settings $allowedHostNamesSetting',
          );
          if (denial != null) return denial;
        }
      }
      if (json.containsKey('gatewayMode')) {
        final GatewayMode? gatewayMode = GatewayModeFromString.fromString(
          json['gatewayMode'],
        );
        if (gatewayMode == null) {
          return jsonBadRequest({
            'message': '${json["gatewayMode"]} is not a gateway mode',
          });
        }
        await _controller.updateGatewayMode(gatewayMode);
      }
      if (json.containsKey('webUiPath')) {
        final webUiPath = json['webUiPath'].toString();
        final _ = File.fromUri(Uri.file(webUiPath));
        await _webUIService.serveFolderAtPath(webUiPath);
      }
      if (json.containsKey('logLevel')) {
        await _controller.updateLogLevel(json['logLevel']);
      }
      if (json.containsKey('weightFlowMultiplier')) {
        final value = json['weightFlowMultiplier'];
        if (value is num) {
          await _controller.setWeightFlowMultiplier(value.toDouble());
        } else {
          return jsonBadRequest({
            'message': 'weightFlowMultiplier must be a number',
          });
        }
      }
      if (json.containsKey('volumeFlowMultiplier')) {
        final value = json['volumeFlowMultiplier'];
        if (value is num) {
          await _controller.setVolumeFlowMultiplier(value.toDouble());
        } else {
          return jsonBadRequest({
            'message': 'volumeFlowMultiplier must be a number',
          });
        }
      }
      if (json.containsKey('hotWaterFlowMultiplier')) {
        final value = json['hotWaterFlowMultiplier'];
        if (value is num) {
          await _controller.setHotWaterFlowMultiplier(value.toDouble());
        } else {
          return jsonBadRequest({
            'message': 'hotWaterFlowMultiplier must be a number',
          });
        }
      }
      if (json.containsKey('scalePowerMode')) {
        final ScalePowerMode? mode = ScalePowerModeFromString.fromString(
          json['scalePowerMode'],
        );
        if (mode == null) {
          return jsonBadRequest({
            'message':
                '${json["scalePowerMode"]} is not a valid scale power mode',
          });
        }
        await _controller.setScalePowerMode(mode);
      }
      if (json.containsKey('blockOnNoScale')) {
        final value = json['blockOnNoScale'];
        if (value is bool) {
          await _controller.setBlockOnNoScale(value);
        } else {
          return jsonBadRequest({
            'message': 'blockOnNoScale must be a boolean',
          });
        }
      }
      if (json.containsKey('blockTareDuringShot')) {
        final value = json['blockTareDuringShot'];
        if (value is bool) {
          await _controller.setBlockTareDuringShot(value);
        } else {
          return jsonBadRequest({
            'message': 'blockTareDuringShot must be a boolean',
          });
        }
      }
      if (json.containsKey('stopHotWaterAtWeight')) {
        final value = json['stopHotWaterAtWeight'];
        if (value is bool) {
          await _controller.setStopHotWaterAtWeight(value);
        } else {
          return jsonBadRequest({
            'message': 'stopHotWaterAtWeight must be a boolean',
          });
        }
      }
      if (json.containsKey('preferredMachineId')) {
        final value = json['preferredMachineId'];
        if (value == null || value is String) {
          await _controller.setPreferredMachineId(value);
        } else {
          return jsonBadRequest({
            'message': 'preferredMachineId must be a string or null',
          });
        }
      }
      if (json.containsKey('preferredScaleId')) {
        final value = json['preferredScaleId'];
        if (value == null || value is String) {
          final scale = _deviceScanner?.devices
              .whereType<Scale>()
              .where((scale) => scale.deviceId == value)
              .firstOrNull;
          final preferenceId = scale == null ? value : scalePreferenceId(scale);
          if (preferenceId != null && isEphemeralDeviceIdentity(preferenceId)) {
            return jsonBadRequest({
              'message':
                  'Session-only scale ID is not a durable preference. '
                  'Select a discovered USB HDS or use usb-hds:any.',
            });
          }
          await _controller.setPreferredScaleId(preferenceId);
        } else {
          return jsonBadRequest({
            'message': 'preferredScaleId must be a string or null',
          });
        }
      }
      if (json.containsKey('preferredGrinderDeviceId')) {
        final value = json['preferredGrinderDeviceId'];
        if (value == null || value is String) {
          await _controller.setPreferredGrinderDeviceId(value);
        } else {
          return jsonBadRequest({
            'message': 'preferredGrinderDeviceId must be a string or null',
          });
        }
      }
      if (json.containsKey('defaultSkinId') &&
          await mayManageExtensions(request)) {
        final value = json['defaultSkinId'];
        if (value is String) {
          try {
            await _webUIStorage.setDefaultSkin(value);
          } catch (e) {
            return jsonBadRequest({
              'message': 'Invalid skin ID: ${e.toString()}',
            });
          }
        } else {
          return jsonBadRequest({'message': 'defaultSkinId must be a string'});
        }
      }
      if (json.containsKey('automaticUpdateCheck')) {
        final value = json['automaticUpdateCheck'];
        if (value is bool) {
          if (!value || await mayManageExtensions(request)) {
            await _controller.setAutomaticUpdateCheck(value);
          }
        } else {
          return jsonBadRequest({
            'message': 'automaticUpdateCheck must be a boolean',
          });
        }
      }
      if (allowedHostNames != null && await mayManageExtensions(request)) {
        await _controller.setAllowedHostNames(allowedHostNames);
      }
      if (json.containsKey('chargingMode')) {
        final mode = ChargingModeFromString.fromString(json['chargingMode']);
        if (mode == null) {
          return jsonBadRequest({
            'message': '${json["chargingMode"]} is not a valid charging mode',
          });
        }
        await _controller.setChargingMode(mode);
      }
      if (json.containsKey('nightModeEnabled')) {
        final value = json['nightModeEnabled'];
        if (value is bool) {
          await _controller.setNightModeEnabled(value);
        } else {
          return jsonBadRequest({
            'message': 'nightModeEnabled must be a boolean',
          });
        }
      }
      if (json.containsKey('nightModeSleepTime')) {
        final value = json['nightModeSleepTime'];
        if (value is int && value >= 0 && value < 1440) {
          await _controller.setNightModeSleepTime(value);
        } else {
          return jsonBadRequest({
            'message': 'nightModeSleepTime must be an integer 0-1439',
          });
        }
      }
      if (json.containsKey('nightModeMorningTime')) {
        final value = json['nightModeMorningTime'];
        if (value is int && value >= 0 && value < 1440) {
          await _controller.setNightModeMorningTime(value);
        } else {
          return jsonBadRequest({
            'message': 'nightModeMorningTime must be an integer 0-1439',
          });
        }
      }
      if (json.containsKey('lowBatteryBrightnessLimit')) {
        final value = json['lowBatteryBrightnessLimit'];
        if (value is bool) {
          await _controller.setLowBatteryBrightnessLimit(value);
        } else {
          return jsonBadRequest({
            'message': 'lowBatteryBrightnessLimit must be a boolean',
          });
        }
      }
      if (json.containsKey('keepAwake')) {
        final value = json['keepAwake'];
        if (value is bool) {
          await _controller.setKeepAwake(value);
        } else {
          return jsonBadRequest({'message': 'keepAwake must be a boolean'});
        }
      }
      if (json.containsKey('keepServiceRunning')) {
        final value = json['keepServiceRunning'];
        if (value is bool) {
          await _controller.setKeepServiceRunning(value);
        } else {
          return jsonBadRequest({
            'message': 'keepServiceRunning must be a boolean',
          });
        }
      }
      if (json.containsKey('simulatedDevices')) {
        final value = json['simulatedDevices'];
        if (value is! List) {
          return jsonBadRequest({'message': 'simulatedDevices must be a list'});
        }
        final devices = <SimulatedDevicesTypes>{};
        for (final item in value) {
          if (item is! String) {
            return jsonBadRequest({
              'message': 'Invalid simulated device type: $item',
            });
          }
          final type = SimulatedDevicesTypesFromString.fromString(item);
          if (type == null) {
            return jsonBadRequest({
              'message': 'Invalid simulated device type: $item',
            });
          }
          devices.add(type);
        }
        await _controller.setSimulatedDevices(devices);
      }
      if (json.containsKey('themeMode')) {
        final value = json['themeMode'];
        if (value is! String) {
          return jsonBadRequest({'message': 'themeMode must be a string'});
        }
        final mode = ThemeMode.values.where((e) => e.name == value).firstOrNull;
        if (mode == null) {
          return jsonBadRequest({
            'message':
                'Invalid theme mode: $value. Valid values: system, light, dark',
          });
        }
        await _controller.updateThemeMode(mode);
      }
      if (json.containsKey('language')) {
        final value = json['language'];
        final language = value is String ? AppLanguage.fromTag(value) : null;
        if (language == null) {
          return jsonBadRequest({
            'message':
                'Invalid language: $value. Valid values: '
                '${AppLanguage.values.map((e) => e.tag).join(', ')}',
          });
        }
        await _controller.updateLanguage(language);
      }
      return jsonOk(null);
    });

    app.get('/ws/v1/logs', _handleLogsRequest);
  }

  Future<Response> _handleLogsRequest(Request req) async {
    return admittedWebSocketHandler((
      WebSocketChannel socket,
      String? protocol,
    ) {
      StreamSubscription? sub;
      sub = Logger.root.onRecord.listen((logRecord) {
        socket.sink.add(
          jsonEncode({
            'level': logRecord.level.name,
            'timestamp': logRecord.time.toIso8601String(),
            'name': logRecord.loggerName,
            'message': logRecord.message,
          }),
        );
      });
      socket.stream.listen(
        (msg) {},
        onDone: () {
          sub?.cancel();
        },
        onError: (e, _) {
          sub?.cancel();
        },
      );
    })(req);
  }
}
