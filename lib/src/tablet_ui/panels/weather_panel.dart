import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

class WeatherPanel extends StatelessWidget {
  final WeatherService? weatherService;
  final VoidCallback onBack;

  const WeatherPanel({
    super.key,
    required this.weatherService,
    required this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    final service = weatherService;
    return DialPanelScaffold(
      key: const Key('weather-panel'),
      title: 'Weather',
      onBack: onBack,
      trailing: service == null ? null : WeatherUnitToggle(service: service),
      child: service == null
          ? const _Unavailable()
          : ListenableBuilder(
              listenable: service,
              builder: (context, _) => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _Conditions(service: service)),
                  const SizedBox(width: 26),
                  SizedBox(
                    width: 300,
                    child: WeatherLocationSearch(service: service),
                  ),
                ],
              ),
            ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable();

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Center(
      child: Text(
        'Weather is not available on this device.',
        style: TextStyle(color: theme.muted, fontSize: 18),
      ),
    );
  }
}

class _Conditions extends StatelessWidget {
  final WeatherService service;

  const _Conditions({required this.service});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final snapshot = service.snapshot;
    if (snapshot == null) {
      final message = !service.hasLocation
          ? 'Search for your city to see live weather.'
          : service.isRefreshing
          ? 'Loading the forecast...'
          : (service.lastError ?? 'Forecast not available yet.');
      return Center(
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: theme.muted, fontSize: 19),
        ),
      );
    }
    final today = snapshot.dailyForecast.firstOrNull;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                weatherIconData(snapshot.condition.icon),
                size: 72,
                color: theme.mark,
              ),
              const SizedBox(width: 18),
              Text(
                formatTemperature(snapshot.temperature),
                key: const Key('weather-current-temp'),
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 84,
                  height: 1,
                  fontWeight: FontWeight.w400,
                  letterSpacing: -4,
                  fontFeatures: tabularFigures,
                ),
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      snapshot.conditionLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.foreground,
                        fontSize: 23,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (today != null)
                      Text(
                        'H ${formatTemperature(today.high)}   L ${formatTemperature(today.low)}',
                        style: TextStyle(color: theme.muted, fontSize: 17),
                      ),
                    Text(
                      snapshot.location.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: theme.muted, fontSize: 15),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              _StatChip(
                label: 'Feels like',
                value: formatTemperature(snapshot.feelsLike),
              ),
              _StatChip(
                label: 'Humidity',
                value: '${snapshot.humidityPercent}%',
              ),
              _StatChip(
                label: 'Wind',
                value:
                    '${snapshot.windSpeed.round()} ${snapshot.unit.windSpeedLabel}',
              ),
            ],
          ),
          const SizedBox(height: 18),
          const DialCaption('Next 24 hours'),
          const SizedBox(height: 8),
          SizedBox(
            height: 96,
            child: ListView.separated(
              key: const Key('weather-hourly'),
              scrollDirection: Axis.horizontal,
              itemCount: snapshot.hourlyForecast.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) => _HourTile(
                hour: snapshot.hourlyForecast[index],
                first: index == 0,
              ),
            ),
          ),
          const SizedBox(height: 16),
          const DialCaption('5-day forecast'),
          const SizedBox(height: 8),
          Row(
            key: const Key('weather-daily'),
            children: [
              for (final day in snapshot.dailyForecast.take(5))
                Expanded(child: _DayTile(day: day)),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final String value;

  const _StatChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Expanded(
      child: Container(
        margin: const EdgeInsets.only(right: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: theme.soft,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: theme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.muted, fontSize: 13),
            ),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HourTile extends StatelessWidget {
  final HourlyForecast hour;
  final bool first;

  const _HourTile({required this.hour, required this.first});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final label = first
        ? 'Now'
        : formatClockWithMeridiem(
            hour.time,
            use24Hour: use24HourClock(context),
          );
    return Container(
      width: 70,
      decoration: BoxDecoration(
        color: theme.soft,
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(color: theme.muted, fontSize: 13),
            ),
          ),
          Icon(
            weatherIconData(hour.condition.icon),
            size: 22,
            color: theme.mark,
          ),
          Text(
            formatTemperature(hour.temperature),
            style: TextStyle(
              color: theme.foreground,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _DayTile extends StatelessWidget {
  final DailyForecast day;

  const _DayTile({required this.day});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Container(
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: theme.soft,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Text(
            formatShortWeekday(day.date),
            style: TextStyle(color: theme.muted, fontSize: 14),
          ),
          const SizedBox(height: 4),
          Icon(
            weatherIconData(day.condition.icon),
            size: 24,
            color: theme.mark,
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '${formatTemperature(day.high)} / ${formatTemperature(day.low)}',
              style: TextStyle(
                color: theme.foreground,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class WeatherUnitToggle extends StatelessWidget {
  final WeatherService service;

  const WeatherUnitToggle({super.key, required this.service});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final unit in WeatherUnit.values)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: _UnitButton(
                key: Key('weather-unit-${unit.name}'),
                label: unit.symbol,
                selected: service.unit == unit,
                onTap: () => service.setUnit(unit),
              ),
            ),
        ],
      ),
    );
  }
}

class _UnitButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _UnitButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Material(
      color: selected ? theme.accent : theme.soft,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Container(
          width: 64,
          height: 44,
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: selected ? theme.accentInk : theme.foreground,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class WeatherLocationSearch extends StatefulWidget {
  final WeatherService service;

  const WeatherLocationSearch({super.key, required this.service});

  @override
  State<WeatherLocationSearch> createState() => _WeatherLocationSearchState();
}

class _WeatherLocationSearchState extends State<WeatherLocationSearch> {
  final TextEditingController _query = TextEditingController();
  List<WeatherLocation> _results = const [];
  bool _searching = false;
  String? _error;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final text = _query.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final results = await widget.service.searchLocations(text);
      if (!mounted) return;
      setState(() {
        _results = results;
        if (results.isEmpty) _error = 'No places match "$text".';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Search failed. Check the network connection.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _choose(WeatherLocation location) async {
    setState(() {
      _results = const [];
      _query.clear();
    });
    await widget.service.setLocation(location);
  }

  Future<void> _useCurrentLocation() async {
    setState(() {
      _results = const [];
      _error = null;
    });
    final found = await widget.service.useCurrentLocation();
    if (!mounted || found) return;
    setState(() => _error = 'Could not detect your location. Search instead.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final location = widget.service.location;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          location == null ? 'No location set' : location.displayName,
          key: const Key('weather-location-name'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.foreground,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        ListenableBuilder(
          listenable: widget.service,
          builder: (context, _) {
            final detecting = widget.service.isDetectingLocation;
            return Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('weather-use-current-location'),
                style: TextButton.styleFrom(foregroundColor: theme.mark),
                onPressed: detecting ? null : _useCurrentLocation,
                icon: const Icon(LucideIcons.locateFixed, size: 18),
                label: Text(
                  detecting ? 'Locating…' : 'Use current location',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('weather-search-field'),
          controller: _query,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          style: TextStyle(color: theme.foreground, fontSize: 17),
          cursorColor: theme.mark,
          decoration: InputDecoration(
            hintText: 'Search city',
            hintStyle: TextStyle(color: theme.muted),
            filled: true,
            fillColor: theme.soft,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(18),
              borderSide: BorderSide(color: theme.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(18),
              borderSide: BorderSide(color: theme.border),
            ),
            suffixIcon: IconButton(
              key: const Key('weather-search-button'),
              onPressed: _searching ? null : _search,
              icon: _searching
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.mark,
                      ),
                    )
                  : Icon(LucideIcons.search, color: theme.foreground),
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _error!,
              style: TextStyle(color: theme.danger, fontSize: 14),
            ),
          ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(
            children: [
              for (final result in _results)
                DialSelectableTile(
                  title: result.name,
                  subtitle: result.displayName,
                  selected: result == location,
                  onTap: () => _choose(result),
                  trailing: Icon(LucideIcons.mapPin, color: theme.muted),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
