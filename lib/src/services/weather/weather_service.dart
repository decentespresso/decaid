import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate, HttpException, HttpHeaders;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/weather/weather_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

export 'package:reaprime/src/services/weather/weather_models.dart';

const String weatherLocationPrefKey = 'weather.location';
const String weatherUnitPrefKey = 'weather.unit';
const String weatherSnapshotPrefKey = 'weather.snapshot';
const Duration defaultWeatherRefreshInterval = Duration(minutes: 15);
const int weatherHourlyForecastHours = 24;
final Uri geoJsLocationEndpoint = Uri.parse(
  'https://get.geojs.io/v1/ip/geo.json',
);
final Uri ipWhoIsLocationEndpoint = Uri.parse('https://ipwho.is/');

class WeatherException implements Exception {
  final String message;

  const WeatherException(this.message);

  @override
  String toString() => 'WeatherException: $message';
}

class WeatherService extends ChangeNotifier {
  static const String geocodingHost = 'geocoding-api.open-meteo.com';
  static const String forecastHost = 'api.open-meteo.com';

  final SharedPreferences _preferences;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _clock;
  final Duration refreshInterval;
  final Duration requestTimeout;
  final Duration geolocationTimeout;
  final Logger _log = Logger('WeatherService');

  WeatherLocation? _location;
  WeatherUnit _unit = WeatherUnit.fahrenheit;
  WeatherSnapshot? _snapshot;
  String? _lastError;
  Timer? _refreshTimer;
  Future<void>? _inflightRefresh;
  bool _detectingLocation = false;
  Duration? _clockSkew;
  int? _utcOffsetSeconds;
  String? _timezone;
  bool _disposed = false;

  WeatherService({
    required this._preferences,
    http.Client? client,
    DateTime Function()? clock,
    this.refreshInterval = defaultWeatherRefreshInterval,
    this.requestTimeout = const Duration(seconds: 15),
    this.geolocationTimeout = const Duration(seconds: 5),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _clock = clock ?? DateTime.now;

  WeatherLocation? get location => _location;
  WeatherUnit get unit => _unit;
  WeatherSnapshot? get snapshot => _snapshot;
  String? get lastError => _lastError;
  bool get isRefreshing => _inflightRefresh != null;
  bool get hasLocation => _location != null;
  bool get isDetectingLocation => _detectingLocation;
  Duration? get clockSkew => _clockSkew;
  int? get utcOffsetSeconds => _utcOffsetSeconds;
  String? get timezone => _timezone;
  bool get hasInternetTime => _clockSkew != null || _utcOffsetSeconds != null;

  DateTime currentLocalTime() {
    final device = _clock();
    final skew = _clockSkew ?? Duration.zero;
    final offset = _utcOffsetSeconds;
    if (offset == null) return device.add(skew);
    final wall = device.toUtc().add(skew).add(Duration(seconds: offset));
    return DateTime(
      wall.year,
      wall.month,
      wall.day,
      wall.hour,
      wall.minute,
      wall.second,
      wall.millisecond,
    );
  }

  Map<String, dynamic>? mcpSummary() => _snapshot?.toSummaryJson();

  Future<void> initialize() async {
    _loadPreferences();
    _notify();
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(refreshInterval, (_) {
      unawaited(refresh());
    });
    if (_location == null) {
      await _adoptDetectedLocation(onlyIfUnset: true);
    } else if (_needsRefresh()) {
      unawaited(refresh());
    }
  }

  Future<bool> useCurrentLocation() =>
      _adoptDetectedLocation(onlyIfUnset: false);

  Future<WeatherLocation?> detectLocationFromIp() async {
    for (final endpoint in [geoJsLocationEndpoint, ipWhoIsLocationEndpoint]) {
      try {
        final location = await _detectFrom(endpoint);
        if (location != null) return location;
      } catch (error) {
        _log.info(
          'IP location lookup via ${endpoint.host} failed: '
          '${describeWeatherError(error)}',
        );
      }
    }
    return null;
  }

  Future<bool> _adoptDetectedLocation({required bool onlyIfUnset}) async {
    if (_disposed || _detectingLocation) return false;
    _detectingLocation = true;
    _notify();
    try {
      final detected = await detectLocationFromIp();
      if (_disposed || detected == null) {
        if (!onlyIfUnset && !_disposed) {
          _lastError = 'Could not detect your location';
        }
        return false;
      }
      if (onlyIfUnset && _location != null) return false;
      await setLocation(detected);
      return true;
    } finally {
      _detectingLocation = false;
      _notify();
    }
  }

  Future<WeatherLocation?> _detectFrom(Uri endpoint) async {
    final response = await _client.get(endpoint).timeout(geolocationTimeout);
    if (response.statusCode != 200) {
      throw WeatherException(
        'Location lookup returned HTTP ${response.statusCode}',
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;
    final parsed = parseIpGeolocation(decoded);
    if (parsed == null) return null;
    _recordServerDate(response);
    if (parsed.timezone != null) _timezone = parsed.timezone;
    return parsed.location;
  }

  Future<void> refresh() {
    final inflight = _inflightRefresh;
    if (inflight != null) return inflight;
    final location = _location;
    if (location == null || _disposed) return Future.value();
    final future = _refreshFor(location, _unit).whenComplete(() {
      _inflightRefresh = null;
      _notify();
    });
    _inflightRefresh = future;
    _notify();
    return future;
  }

  Future<List<WeatherLocation>> searchLocations(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final uri = Uri.https(geocodingHost, '/v1/search', {
      'name': trimmed,
      'count': '6',
      'language': 'en',
      'format': 'json',
    });
    final json = await _getJson(uri);
    final results = json['results'];
    if (results is! List) return const [];
    return [
      for (final item in results.whereType<Map<String, dynamic>>())
        if (item['name'] is String &&
            item['latitude'] is num &&
            item['longitude'] is num)
          WeatherLocation.fromJson(item),
    ];
  }

  Future<void> setLocation(WeatherLocation location) async {
    if (_location == location && _snapshot != null) return;
    if (_location != location) _utcOffsetSeconds = null;
    _location = location;
    _snapshot = null;
    _lastError = null;
    await _preferences.setString(
      weatherLocationPrefKey,
      jsonEncode(location.toJson()),
    );
    await _preferences.remove(weatherSnapshotPrefKey);
    _notify();
    await _refreshAfterSettingsChange();
  }

  Future<void> setUnit(WeatherUnit unit) async {
    if (_unit == unit) return;
    _unit = unit;
    await _preferences.setString(weatherUnitPrefKey, unit.name);
    _notify();
    await _refreshAfterSettingsChange();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (_ownsClient) _client.close();
    super.dispose();
  }

  Future<void> _refreshAfterSettingsChange() async {
    final inflight = _inflightRefresh;
    if (inflight != null) await inflight;
    await refresh();
  }

  void _loadPreferences() {
    _unit = WeatherUnit.fromName(_preferences.getString(weatherUnitPrefKey));
    _location = _decodeOrNull(
      _preferences.getString(weatherLocationPrefKey),
      WeatherLocation.fromJson,
    );
    final cached = _decodeOrNull(
      _preferences.getString(weatherSnapshotPrefKey),
      WeatherSnapshot.fromJson,
    );
    _snapshot = cached != null && cached.location == _location ? cached : null;
  }

  T? _decodeOrNull<T>(
    String? raw,
    T Function(Map<String, dynamic> json) fromJson,
  ) {
    if (raw == null) return null;
    try {
      return fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (error) {
      _log.warning('Discarding unreadable cached weather data', error);
      return null;
    }
  }

  bool _needsRefresh() {
    final snapshot = _snapshot;
    if (_location == null) return false;
    if (snapshot == null || snapshot.unit != _unit) return true;
    return _clock().difference(snapshot.fetchedAt) >= refreshInterval;
  }

  Future<void> _refreshFor(WeatherLocation location, WeatherUnit unit) async {
    try {
      final (snapshot, forecast) = await _fetchForecast(location, unit);
      if (_disposed || location != _location || unit != _unit) return;
      _recordForecastTimezone(forecast);
      _snapshot = snapshot;
      _lastError = null;
      await _preferences.setString(
        weatherSnapshotPrefKey,
        jsonEncode(snapshot.toJson()),
      );
    } catch (error) {
      final message = describeWeatherError(error);
      _log.warning('Weather refresh failed: $message');
      if (!_disposed) _lastError = message;
    }
  }

  Future<WeatherSnapshot> fetchSnapshot(
    WeatherLocation location,
    WeatherUnit unit,
  ) async => (await _fetchForecast(location, unit)).$1;

  Future<(WeatherSnapshot, Map<String, dynamic>)> _fetchForecast(
    WeatherLocation location,
    WeatherUnit unit,
  ) async {
    final uri = Uri.https(forecastHost, '/v1/forecast', {
      'latitude': '${location.latitude}',
      'longitude': '${location.longitude}',
      'current':
          'temperature_2m,apparent_temperature,weather_code,wind_speed_10m,'
          'relative_humidity_2m,is_day',
      'hourly': 'temperature_2m,weather_code,precipitation_probability',
      'daily':
          'temperature_2m_max,temperature_2m_min,weather_code,sunrise,sunset',
      'temperature_unit': unit.apiName,
      'wind_speed_unit': unit.windSpeedApiName,
      'forecast_days': '5',
      'timezone': 'auto',
    });
    final json = await _getJson(uri);
    final snapshot = parseForecast(
      json,
      location: location,
      unit: unit,
      fetchedAt: _clock(),
    );
    return (snapshot, json);
  }

  void _recordForecastTimezone(Map<String, dynamic> forecast) {
    final offset = forecast['utc_offset_seconds'];
    if (offset is num) _utcOffsetSeconds = offset.toInt();
    final timezone = forecast['timezone'];
    if (timezone is String && timezone.isNotEmpty) _timezone = timezone;
  }

  void _recordServerDate(http.Response response) {
    final header = response.headers[HttpHeaders.dateHeader];
    if (header == null) return;
    try {
      final serverUtc = HttpDate.parse(header);
      _clockSkew = serverUtc.difference(_clock().toUtc());
    } on FormatException catch (error) {
      _log.fine('Ignoring unreadable Date header', error);
    } on HttpException catch (error) {
      _log.fine('Ignoring unreadable Date header', error);
    }
  }

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final response = await _client.get(uri).timeout(requestTimeout);
    if (response.statusCode != 200) {
      throw WeatherException('Open-Meteo returned HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const WeatherException('Unexpected Open-Meteo response');
    }
    _recordServerDate(response);
    return decoded;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

({WeatherLocation location, String? timezone})? parseIpGeolocation(
  Map<String, dynamic> json,
) {
  if (json['success'] == false) return null;
  final latitude = _coordinate(json['latitude']);
  final longitude = _coordinate(json['longitude']);
  if (latitude == null || longitude == null) return null;
  final city = _nonEmpty(json['city']);
  final region = _nonEmpty(json['region']);
  final country = _nonEmpty(json['country']);
  final name = city ?? region ?? country;
  if (name == null) return null;
  final rawTimezone = json['timezone'];
  final timezone = rawTimezone is Map ? rawTimezone['id'] : rawTimezone;
  return (
    location: WeatherLocation(
      name: name,
      admin1: city == null ? null : region,
      country: name == country ? null : country,
      latitude: latitude,
      longitude: longitude,
    ),
    timezone: _nonEmpty(timezone),
  );
}

double? _coordinate(Object? value) => switch (value) {
  num() => value.toDouble(),
  String() => double.tryParse(value.trim()),
  _ => null,
};

String? _nonEmpty(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

WeatherSnapshot parseForecast(
  Map<String, dynamic> json, {
  required WeatherLocation location,
  required WeatherUnit unit,
  required DateTime fetchedAt,
}) {
  final current = json['current'];
  if (current is! Map<String, dynamic>) {
    throw const WeatherException('Forecast is missing current conditions');
  }
  final currentTime = DateTime.tryParse('${current['time']}') ?? fetchedAt;
  return WeatherSnapshot(
    fetchedAt: fetchedAt,
    location: location,
    unit: unit,
    temperature: _num(current['temperature_2m']),
    feelsLike: _num(
      current['apparent_temperature'] ?? current['temperature_2m'],
    ),
    weatherCode: _num(current['weather_code']).toInt(),
    isDay: current['is_day'] != 0,
    humidityPercent: _num(current['relative_humidity_2m']).round(),
    windSpeed: _num(current['wind_speed_10m']),
    hourlyForecast: _parseHourly(json['hourly'], currentTime),
    dailyForecast: _parseDaily(json['daily']),
  );
}

List<HourlyForecast> _parseHourly(Object? hourly, DateTime from) {
  if (hourly is! Map<String, dynamic>) return const [];
  final times = hourly['time'] as List? ?? const [];
  final temps = hourly['temperature_2m'] as List? ?? const [];
  final codes = hourly['weather_code'] as List? ?? const [];
  final precip = hourly['precipitation_probability'] as List? ?? const [];
  final startOfHour = DateTime(from.year, from.month, from.day, from.hour);
  final result = <HourlyForecast>[];
  for (var i = 0; i < times.length && i < temps.length; i++) {
    final time = DateTime.tryParse('${times[i]}');
    if (time == null || time.isBefore(startOfHour) || temps[i] == null) {
      continue;
    }
    result.add(
      HourlyForecast(
        time: time,
        temperature: _num(temps[i]),
        weatherCode: i < codes.length ? _num(codes[i]).toInt() : 0,
        precipitationProbability: i < precip.length && precip[i] is num
            ? (precip[i] as num).round()
            : null,
      ),
    );
    if (result.length == weatherHourlyForecastHours) break;
  }
  return result;
}

List<DailyForecast> _parseDaily(Object? daily) {
  if (daily is! Map<String, dynamic>) return const [];
  final dates = daily['time'] as List? ?? const [];
  final highs = daily['temperature_2m_max'] as List? ?? const [];
  final lows = daily['temperature_2m_min'] as List? ?? const [];
  final codes = daily['weather_code'] as List? ?? const [];
  final sunrises = daily['sunrise'] as List? ?? const [];
  final sunsets = daily['sunset'] as List? ?? const [];
  return [
    for (var i = 0; i < dates.length; i++)
      if (DateTime.tryParse('${dates[i]}') case final date?
          when i < highs.length &&
              i < lows.length &&
              highs[i] != null &&
              lows[i] != null)
        DailyForecast(
          date: date,
          high: _num(highs[i]),
          low: _num(lows[i]),
          weatherCode: i < codes.length ? _num(codes[i]).toInt() : 0,
          sunrise: i < sunrises.length
              ? DateTime.tryParse('${sunrises[i]}')
              : null,
          sunset: i < sunsets.length
              ? DateTime.tryParse('${sunsets[i]}')
              : null,
        ),
  ];
}

double _num(Object? value) {
  if (value is num) return value.toDouble();
  throw WeatherException('Expected a number but got $value');
}

String describeWeatherError(Object error) => switch (error) {
  WeatherException(:final message) => message,
  TimeoutException() => 'Weather request timed out',
  http.ClientException() => 'Weather service unreachable',
  FormatException() => 'Unreadable weather response',
  _ => 'Weather refresh failed',
};
