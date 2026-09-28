import 'dart:convert';

/// One adjustable dimension of the Apple TV hero carousel. Fractions are of the
/// screen; point and pixel values are at a 1080-tall screen and scale with it.
enum HeroLayoutField {
  wordmarkWidth('Wordmark width', fraction: true, step: 0.005, min: 0.1, max: 0.6, fallback: 0.275),
  wordmarkHeight('Wordmark height', fraction: true, step: 0.005, min: 0.05, max: 0.4, fallback: 0.165),
  kickerSize('Kicker size', step: 1, min: 10, max: 40, fallback: 18),
  synopsisSize('Synopsis size', step: 1, min: 12, max: 48, fallback: 24),
  synopsisLines('Synopsis lines', step: 1, min: 1, max: 5, fallback: 3),
  blockTop('Block top', step: 4, min: 0, max: 400, fallback: 80),
  blockWidth('Block width', fraction: true, step: 0.01, min: 0.2, max: 0.9, fallback: 0.47),
  dotsBottom('Dots from bottom', step: 4, min: 0, max: 400, fallback: 110);

  const HeroLayoutField(
    this.label, {
    this.fraction = false,
    required this.step,
    required this.min,
    required this.max,
    required this.fallback,
  });

  final String label;
  final bool fraction;
  final double step;
  final double min;
  final double max;
  final double fallback;

  double clamp(double value) => value.clamp(min, max).toDouble();

  String format(double value) => fraction ? '${(value * 100).toStringAsFixed(1)}%' : value.round().toString();
}

class HeroLayout {
  const HeroLayout._(this._values);

  static const defaults = HeroLayout._({});

  final Map<HeroLayoutField, double> _values;

  double operator [](HeroLayoutField field) => _values[field] ?? field.fallback;

  HeroLayout adjust(HeroLayoutField field, int direction) => set(field, this[field] + field.step * direction);

  HeroLayout set(HeroLayoutField field, double value) => HeroLayout._({..._values, field: field.clamp(value)});

  HeroLayout reset(HeroLayoutField field) => HeroLayout._({..._values}..remove(field));

  String encode() => jsonEncode({for (final entry in _values.entries) entry.key.name: entry.value});

  static HeroLayout decode(String? json) {
    if (json == null || json.isEmpty) return defaults;
    final Object? raw;
    try {
      raw = jsonDecode(json);
    } on FormatException {
      return defaults;
    }
    if (raw is! Map) return defaults;
    return HeroLayout._({
      for (final field in HeroLayoutField.values)
        if (raw[field.name] case final num value) field: field.clamp(value.toDouble()),
    });
  }

  @override
  bool operator ==(Object other) =>
      other is HeroLayout && HeroLayoutField.values.every((field) => this[field] == other[field]);

  @override
  int get hashCode => Object.hashAll([for (final field in HeroLayoutField.values) this[field]]);

  @override
  String toString() =>
      'HeroLayout(${[for (final f in HeroLayoutField.values) '${f.name}: ${f.format(this[f])}'].join(', ')})';
}
