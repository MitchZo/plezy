import '../media/media_item.dart';
import 'channel_schedule.dart';
import 'program_title.dart';
import 'seasons.dart';
import 'virtual_channel.dart';

extension GuideControls on VirtualChannel {
  // Apply after resolving cached pools so editing one channel cannot affect another.
  List<MediaItem> visiblePrograms(List<MediaItem> items) {
    if (hiddenPrograms.isEmpty) return items;
    return items.where((item) {
      if (hiddenPrograms.containsKey('item:${leaveOutKey(item)}')) return false;
      final show = showKeyOf(item);
      return show == null || !hiddenPrograms.containsKey('show:$show');
    }).toList();
  }

  VirtualChannel hideProgram(MediaItem item, {bool wholeShow = false}) {
    final show = showKeyOf(item);
    if (wholeShow && show == null) return this;
    final key = wholeShow ? 'show:$show' : 'item:${leaveOutKey(item)}';
    final label = wholeShow ? item.grandparentTitle! : programTitle(item);
    return copyWith(hiddenPrograms: {...hiddenPrograms, key: label});
  }

  VirtualChannel restoreProgram(String key) => copyWith(hiddenPrograms: {...hiddenPrograms}..remove(key));

  VirtualChannel skipAiring(ScheduledProgram program, DateTime now) {
    if (!program.end.isAfter(now)) return this;
    final resume = program.start.isAfter(now) ? program.start : now;
    // Retain recent decisions while a saved rotation can still replay them.
    final cutoff = now.subtract(const Duration(days: 60)).millisecondsSinceEpoch;
    return copyWith(
      skippedAirings: {
        for (final e in skippedAirings.entries)
          if (e.value >= cutoff) e.key: e.value,
        program.airingKey: resume.millisecondsSinceEpoch,
      },
    );
  }
}
