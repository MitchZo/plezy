/// Where the time goes when a channel starts a program, for the log: each
/// stage from the button press (or the program before ending) to the first
/// frame and playback starting, so slow starts can be pinned on a stage.
library;

/// Times one program start. [mark] notes when a stage ends; [summary] lists
/// each stage's own time, then the total.
class ChannelStartTiming {
  ChannelStartTiming(this.label);

  /// What is starting, e.g. "104 Sitcoms".
  String label;

  final Stopwatch _clock = Stopwatch()..start();
  final List<(String, int)> _marks = [];

  /// Note that [stage] just ended. A stage noted twice keeps its first time.
  void mark(String stage) {
    if (has(stage)) return;
    _marks.add((stage, _clock.elapsedMilliseconds));
  }

  bool has(String stage) => _marks.any((m) => m.$1 == stage);

  int get elapsedMs => _clock.elapsedMilliseconds;

  /// "Channel start · 104 Sitcoms: schedule 12 ms · server 640 ms · … ·
  /// total 4,700 ms · transcoding". Stages are listed in the order they
  /// ended, each with the time since the one before.
  String summary({String? note}) {
    var previous = 0;
    final parts = <String>[];
    for (final (stage, at) in _marks) {
      parts.add('$stage ${_ms(at - previous)}');
      previous = at;
    }
    final total = _marks.isEmpty ? elapsedMs : _marks.last.$2;
    return [
      'Channel start · $label: ${parts.join(' · ')}',
      'total ${_ms(total)}',
      ?note,
    ].join(' · ');
  }

  static String _ms(int ms) {
    final digits = ms.abs().toString();
    final grouped = digits.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
    return '${ms < 0 ? '-' : ''}$grouped ms';
  }
}
