import 'dart:math';

/// Exponential backoff with jitter:
/// `delay = min(base * 2^(attempt-1), max) + random(0..jitter * delay)`.
class BackoffPolicy {
  BackoffPolicy({
    this.base = const Duration(seconds: 2),
    this.max = const Duration(minutes: 5),
    this.jitter = 0.2,
    Random? random,
  }) : _random = random ?? Random();

  final Duration base;
  final Duration max;

  /// Fraction of the delay added randomly (0 disables jitter).
  final double jitter;
  final Random _random;

  /// Delay before attempt number [attempt] + 1 (attempt counted from 1).
  Duration delayFor(int attempt) {
    final exponent = (attempt - 1).clamp(0, 30);
    final raw = base.inMilliseconds * pow(2, exponent);
    final capped = min(raw, max.inMilliseconds.toDouble()).toInt();
    final extra = jitter <= 0
        ? 0
        : (_random.nextDouble() * jitter * capped).round();
    return Duration(milliseconds: capped + extra);
  }
}
