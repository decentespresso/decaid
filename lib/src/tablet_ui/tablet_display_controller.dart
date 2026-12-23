import 'dart:async';

import 'package:flutter/foundation.dart';

enum TabletDisplayMode {
  photoFrame('photo_frame'),
  home('home'),
  live('live'),
  summary('summary'),
  panel('panel');

  final String wireName;
  const TabletDisplayMode(this.wireName);
}

enum TabletDisplayCommand { enterPhotoFrame, wakeFromPhotoFrame }

class TabletDisplayController extends ChangeNotifier {
  final StreamController<TabletDisplayCommand> _commands =
      StreamController.broadcast();
  TabletDisplayMode _mode = TabletDisplayMode.home;
  bool _attached = false;

  Stream<TabletDisplayCommand> get commands => _commands.stream;

  TabletDisplayMode get mode => _mode;

  bool get isAttached => _attached;

  String get modeName => _attached ? _mode.wireName : 'inactive';

  void enterPhotoFrame() => _send(TabletDisplayCommand.enterPhotoFrame);

  void wakeFromPhotoFrame() => _send(TabletDisplayCommand.wakeFromPhotoFrame);

  void attach({TabletDisplayMode? initialMode}) {
    if (initialMode != null) {
      _mode = initialMode;
    }
    _attached = true;
    notifyListeners();
  }

  void detach() {
    _attached = false;
    notifyListeners();
  }

  void reportMode(TabletDisplayMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
  }

  void _send(TabletDisplayCommand command) {
    if (!_commands.isClosed) _commands.add(command);
  }

  @override
  void dispose() {
    _commands.close();
    super.dispose();
  }
}
