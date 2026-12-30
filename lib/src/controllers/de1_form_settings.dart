class HotWaterFormSettings {
  int targetTemperature;
  double flow;
  int volume;
  int duration;

  HotWaterFormSettings({
    required this.targetTemperature,
    required this.flow,
    required this.volume,
    required this.duration,
  });

  HotWaterFormSettings copyWith({
    int? targetTemperature,
    double? flow,
    int? volume,
    int? duration,
  }) {
    return HotWaterFormSettings(
      targetTemperature: targetTemperature ?? this.targetTemperature,
      flow: flow ?? this.flow,
      volume: volume ?? this.volume,
      duration: duration ?? this.duration,
    );
  }
}

class SteamFormSettings {
  bool steamEnabled;
  int targetTemp;
  int targetDuration;
  double targetFlow;

  SteamFormSettings({
    required this.steamEnabled,
    required this.targetTemp,
    required this.targetDuration,
    required this.targetFlow,
  });
}
