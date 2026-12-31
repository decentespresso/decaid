import 'package:flutter/foundation.dart';

@immutable
class TastePoint {
  static const extrasKey = 'taste';
  static const double _neutral = 0.2;
  static const double _strongly = 0.5;

  /// -1 is sour, 1 is bitter.
  final double balance;

  /// -1 is watery, 1 is strong.
  final double strength;

  TastePoint({required double balance, required double strength})
    : balance = _rounded(balance),
      strength = _rounded(strength);

  static double _rounded(double value) =>
      (value.clamp(-1.0, 1.0) * 100).roundToDouble() / 100;

  static TastePoint? fromExtras(Map<String, dynamic>? extras) {
    final stored = extras?[extrasKey];
    if (stored is! Map) return null;
    final balance = stored['balance'];
    final strength = stored['strength'];
    if (balance is! num || strength is! num) return null;
    if (!balance.isFinite || !strength.isFinite) return null;
    return TastePoint(
      balance: balance.toDouble(),
      strength: strength.toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {'balance': balance, 'strength': strength};

  List<String> get descriptionParts => [
    ?_describe(balance, 'sour', 'bitter'),
    ?_describe(strength, 'watery', 'strong'),
  ];

  String get description {
    final parts = descriptionParts;
    return parts.isEmpty ? 'balanced' : parts.join(' and ');
  }

  String get advice {
    if (balance < -_neutral) return 'Next time, grind a little finer.';
    if (balance > _neutral) return 'Next time, grind a little coarser.';
    if (strength > _neutral) {
      return 'Next time, let a little more into the cup.';
    }
    if (strength < -_neutral) return 'Next time, stop a little earlier.';
    return 'Keep everything the same.';
  }

  static String? _describe(double value, String low, String high) {
    final amount = value.abs();
    if (amount <= _neutral) return null;
    return '${amount < _strongly ? 'a bit' : 'very'} ${value < 0 ? low : high}';
  }

  @override
  bool operator ==(Object other) =>
      other is TastePoint &&
      other.balance == balance &&
      other.strength == strength;

  @override
  int get hashCode => Object.hash(balance, strength);
}
