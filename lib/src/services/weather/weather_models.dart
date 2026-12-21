enum WeatherUnit {
  fahrenheit('fahrenheit', 'mph'),
  celsius('celsius', 'kmh');

  final String apiName;
  final String windSpeedApiName;
  const WeatherUnit(this.apiName, this.windSpeedApiName);

  String get symbol => this == WeatherUnit.fahrenheit ? '°F' : '°C';

  String get windSpeedLabel => this == WeatherUnit.fahrenheit ? 'mph' : 'km/h';

  static WeatherUnit fromName(String? name) => WeatherUnit.values.firstWhere(
    (unit) => unit.name == name,
    orElse: () => WeatherUnit.fahrenheit,
  );
}

enum WeatherIcon { sun, moon, partlyCloudy, cloud, fog, rain, snow, storm }

extension WeatherIconKey on WeatherIcon {
  String get key => switch (this) {
    WeatherIcon.partlyCloudy => 'partly_cloudy',
    _ => name,
  };
}

class WeatherCondition {
  final String label;
  final WeatherIcon icon;

  const WeatherCondition(this.label, this.icon);

  String get iconKey => icon.key;

  static WeatherCondition fromCode(int code, {bool isDay = true}) {
    final clearIcon = isDay ? WeatherIcon.sun : WeatherIcon.moon;
    return switch (code) {
      0 => WeatherCondition('Clear', clearIcon),
      1 => WeatherCondition('Mostly clear', clearIcon),
      2 => const WeatherCondition('Partly cloudy', WeatherIcon.partlyCloudy),
      3 => const WeatherCondition('Overcast', WeatherIcon.cloud),
      45 || 48 => const WeatherCondition('Fog', WeatherIcon.fog),
      51 || 53 || 55 => const WeatherCondition('Drizzle', WeatherIcon.rain),
      56 || 57 => const WeatherCondition('Freezing drizzle', WeatherIcon.rain),
      61 => const WeatherCondition('Light rain', WeatherIcon.rain),
      63 => const WeatherCondition('Rain', WeatherIcon.rain),
      65 => const WeatherCondition('Heavy rain', WeatherIcon.rain),
      66 || 67 => const WeatherCondition('Freezing rain', WeatherIcon.rain),
      71 => const WeatherCondition('Light snow', WeatherIcon.snow),
      73 => const WeatherCondition('Snow', WeatherIcon.snow),
      75 => const WeatherCondition('Heavy snow', WeatherIcon.snow),
      77 => const WeatherCondition('Snow grains', WeatherIcon.snow),
      80 => const WeatherCondition('Light showers', WeatherIcon.rain),
      81 => const WeatherCondition('Showers', WeatherIcon.rain),
      82 => const WeatherCondition('Heavy showers', WeatherIcon.rain),
      85 || 86 => const WeatherCondition('Snow showers', WeatherIcon.snow),
      95 => const WeatherCondition('Thunderstorm', WeatherIcon.storm),
      96 ||
      99 => const WeatherCondition('Thunderstorm with hail', WeatherIcon.storm),
      _ => const WeatherCondition('Unknown', WeatherIcon.cloud),
    };
  }
}

class WeatherLocation {
  final String name;
  final String? admin1;
  final String? country;
  final double latitude;
  final double longitude;

  const WeatherLocation({
    required this.name,
    required this.latitude,
    required this.longitude,
    this.admin1,
    this.country,
  });

  String get displayName => [name, admin1, country]
      .whereType<String>()
      .where((part) {
        return part.isNotEmpty;
      })
      .join(', ');

  factory WeatherLocation.fromJson(Map<String, dynamic> json) =>
      WeatherLocation(
        name: json['name'] as String,
        admin1: json['admin1'] as String?,
        country: json['country'] as String?,
        latitude: (json['latitude'] as num).toDouble(),
        longitude: (json['longitude'] as num).toDouble(),
      );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (admin1 != null) 'admin1': admin1,
    if (country != null) 'country': country,
    'latitude': latitude,
    'longitude': longitude,
  };

  @override
  bool operator ==(Object other) =>
      other is WeatherLocation &&
      other.name == name &&
      other.admin1 == admin1 &&
      other.country == country &&
      other.latitude == latitude &&
      other.longitude == longitude;

  @override
  int get hashCode => Object.hash(name, admin1, country, latitude, longitude);
}

class HourlyForecast {
  final DateTime time;
  final double temperature;
  final int weatherCode;
  final int? precipitationProbability;

  const HourlyForecast({
    required this.time,
    required this.temperature,
    required this.weatherCode,
    this.precipitationProbability,
  });

  WeatherCondition get condition => WeatherCondition.fromCode(weatherCode);

  factory HourlyForecast.fromJson(Map<String, dynamic> json) => HourlyForecast(
    time: DateTime.parse(json['time'] as String),
    temperature: (json['temperature'] as num).toDouble(),
    weatherCode: json['weatherCode'] as int,
    precipitationProbability: json['precipitationProbability'] as int?,
  );

  Map<String, dynamic> toJson() => {
    'time': time.toIso8601String(),
    'temperature': temperature,
    'weatherCode': weatherCode,
    if (precipitationProbability != null)
      'precipitationProbability': precipitationProbability,
  };
}

class DailyForecast {
  final DateTime date;
  final double high;
  final double low;
  final int weatherCode;
  final DateTime? sunrise;
  final DateTime? sunset;

  const DailyForecast({
    required this.date,
    required this.high,
    required this.low,
    required this.weatherCode,
    this.sunrise,
    this.sunset,
  });

  WeatherCondition get condition => WeatherCondition.fromCode(weatherCode);

  factory DailyForecast.fromJson(Map<String, dynamic> json) => DailyForecast(
    date: DateTime.parse(json['date'] as String),
    high: (json['high'] as num).toDouble(),
    low: (json['low'] as num).toDouble(),
    weatherCode: json['weatherCode'] as int,
    sunrise: _parseOptionalDate(json['sunrise']),
    sunset: _parseOptionalDate(json['sunset']),
  );

  Map<String, dynamic> toJson() => {
    'date': date.toIso8601String(),
    'high': high,
    'low': low,
    'weatherCode': weatherCode,
    if (sunrise != null) 'sunrise': sunrise!.toIso8601String(),
    if (sunset != null) 'sunset': sunset!.toIso8601String(),
  };
}

class WeatherSnapshot {
  final DateTime fetchedAt;
  final WeatherLocation location;
  final WeatherUnit unit;
  final double temperature;
  final double feelsLike;
  final int weatherCode;
  final bool isDay;
  final int humidityPercent;
  final double windSpeed;
  final List<HourlyForecast> hourlyForecast;
  final List<DailyForecast> dailyForecast;

  WeatherSnapshot({
    required this.fetchedAt,
    required this.location,
    required this.unit,
    required this.temperature,
    required this.feelsLike,
    required this.weatherCode,
    required this.isDay,
    required this.humidityPercent,
    required this.windSpeed,
    List<HourlyForecast> hourlyForecast = const [],
    List<DailyForecast> dailyForecast = const [],
  }) : hourlyForecast = List.unmodifiable(hourlyForecast),
       dailyForecast = List.unmodifiable(dailyForecast);

  WeatherCondition get condition =>
      WeatherCondition.fromCode(weatherCode, isDay: isDay);

  String get conditionLabel => condition.label;

  String get iconKey => condition.iconKey;

  factory WeatherSnapshot.fromJson(Map<String, dynamic> json) =>
      WeatherSnapshot(
        fetchedAt: DateTime.parse(json['fetchedAt'] as String),
        location: WeatherLocation.fromJson(
          json['location'] as Map<String, dynamic>,
        ),
        unit: WeatherUnit.fromName(json['unit'] as String?),
        temperature: (json['temperature'] as num).toDouble(),
        feelsLike: (json['feelsLike'] as num).toDouble(),
        weatherCode: json['weatherCode'] as int,
        isDay: json['isDay'] as bool,
        humidityPercent: json['humidityPercent'] as int,
        windSpeed: (json['windSpeed'] as num).toDouble(),
        hourlyForecast: [
          for (final item in (json['hourlyForecast'] as List? ?? const []))
            HourlyForecast.fromJson(item as Map<String, dynamic>),
        ],
        dailyForecast: [
          for (final item in (json['dailyForecast'] as List? ?? const []))
            DailyForecast.fromJson(item as Map<String, dynamic>),
        ],
      );

  Map<String, dynamic> toJson() => {
    'fetchedAt': fetchedAt.toIso8601String(),
    'location': location.toJson(),
    'unit': unit.name,
    'temperature': temperature,
    'feelsLike': feelsLike,
    'weatherCode': weatherCode,
    'conditionLabel': conditionLabel,
    'iconKey': iconKey,
    'isDay': isDay,
    'humidityPercent': humidityPercent,
    'windSpeed': windSpeed,
    'hourlyForecast': hourlyForecast.map((h) => h.toJson()).toList(),
    'dailyForecast': dailyForecast.map((d) => d.toJson()).toList(),
  };

  Map<String, dynamic> toSummaryJson() => {
    'location': location.displayName,
    'fetchedAt': fetchedAt.toIso8601String(),
    'unit': unit.name,
    'temperature': temperature,
    'feelsLike': feelsLike,
    'conditionLabel': conditionLabel,
    'iconKey': iconKey,
    'humidityPercent': humidityPercent,
    'windSpeed': windSpeed,
    'windSpeedUnit': unit.windSpeedLabel,
    'forecast': [
      for (final day in dailyForecast)
        {
          'date': day.date.toIso8601String().substring(0, 10),
          'high': day.high,
          'low': day.low,
          'conditionLabel': day.condition.label,
        },
    ],
  };
}

DateTime? _parseOptionalDate(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;
