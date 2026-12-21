class DeviceWatchFilter {
  final String? namePrefix;
  final String? preferredDeviceId;

  const DeviceWatchFilter({this.namePrefix, this.preferredDeviceId});

  @override
  String toString() =>
      'DeviceWatchFilter(namePrefix: $namePrefix, '
      'preferredDeviceId: $preferredDeviceId)';
}
