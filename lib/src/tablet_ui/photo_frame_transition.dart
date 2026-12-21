import 'package:reaprime/src/settings/settings_service.dart';

enum PhotoFrameTransition {
  all(
    'all',
    'All',
    'Cycles through every transition',
    Duration(milliseconds: 900),
  ),
  crossfade(
    'crossfade',
    'Crossfade',
    'Blends softly into the next photo',
    Duration(milliseconds: 900),
  ),
  kenBurns(
    'kenBurns',
    'Ken Burns',
    'Slow pan and zoom on every photo',
    Duration(milliseconds: 900),
  ),
  dipToBlack(
    'dipToBlack',
    'Dip to Black',
    'Fades out to black, then in',
    Duration(milliseconds: 1100),
  ),
  smoothSlide(
    'smoothSlide',
    'Smooth Slide',
    'Glides the next photo in from the side',
    Duration(milliseconds: 850),
  ),
  zoomDissolve(
    'zoomDissolve',
    'Zoom Dissolve',
    'Dissolves through a gentle zoom',
    Duration(milliseconds: 900),
  ),
  cardCover(
    'cardCover',
    'Card Cover',
    'Slides the next photo over the last',
    Duration(milliseconds: 750),
  );

  final String storageKey;
  final String label;
  final String shortDescription;
  final Duration duration;

  const PhotoFrameTransition(
    this.storageKey,
    this.label,
    this.shortDescription,
    this.duration,
  );

  static const List<PhotoFrameTransition> cycle = [
    crossfade,
    kenBurns,
    dipToBlack,
    smoothSlide,
    zoomDissolve,
    cardCover,
  ];

  bool get cycles => this == all;

  PhotoFrameTransition styleForSwap(int swapIndex) =>
      cycles ? cycle[swapIndex % cycle.length] : this;

  static PhotoFrameTransition fromStorageKey(String key) => values.firstWhere(
    (transition) => transition.storageKey == key,
    orElse: () => values.firstWhere(
      (transition) => transition.storageKey == defaultPhotoFrameTransition,
    ),
  );
}
