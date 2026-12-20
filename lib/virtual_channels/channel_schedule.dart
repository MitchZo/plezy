/// The playout engine for virtual channels: decides what airs when.
///
/// A channel's schedule is generated forward in time from a small saved
/// [PlayoutState]: where the schedule has got to, which items each rotation
/// still has to air this cycle, and which block (if any) is on air. The same
/// state and lineups always produce the same programs, so the guide and what
/// actually plays agree.
///
/// Guarantees:
/// - **No repeats within a cycle.** Every item of a pool airs once before any
///   item of that pool airs again, even when items are added or removed
///   mid-cycle (new items join the current cycle; removed ones are skipped).
/// - **Time slots continue where they stopped.** Each slot has its own
///   rotation, so a weekly cartoon slot picks up next week with the next
///   episode, and its last episode always plays to the end.
/// - **Nothing is cut or skipped by a block.** The lineup pauses while a
///   block airs and resumes with its next item. Before a block, the lineup
///   only starts items that end by the block's start (give or take
///   [ChannelPlayout.lateStartGrace], which delays the block instead). A
///   shuffled pool airs a not-yet-aired item that fits; if none fits, the
///   channel is off air until the block begins.
/// - **Channels keep airing while the TV is off**, like broadcast TV: turn
///   back on and you land on whatever is on now, with everything since
///   counted as aired. Only after [ChannelPlayout.maxIdle] (two months) does
///   a channel restart at the current time instead, with its rotations
///   intact, starting after the program that was on last.
/// - **Programs on a grid start on the mark, never cut.** With
///   [ChannelPlayout.programStarts] on the hour or half hour, a program runs
///   to its end and the time to the next mark is a break: filler clips that
///   fit, then off air (the player's countdown) for the rest.
/// - **Commercial breaks stay inside the grid.** With
///   [ChannelPlayout.commercialBreaks], an episode with trusted break marks
///   airs in parts: at each mark one whole clip airs, if one fits in what the
///   slot has spare, and whatever is left over stays at the end. Short
///   programs share a half hour, with one clip between them.
library;

import 'virtual_channel.dart';

/// One playable item.
class ScheduleEntry {
  const ScheduleEntry({required this.key, required this.duration, this.title});

  /// Stable identity, e.g. the item's global key (`serverId:itemId`).
  final String key;
  final Duration duration;
  final String? title;

  @override
  String toString() => 'ScheduleEntry($key, $duration)';
}

/// An ordered set of entries plus how they rotate.
class Lineup {
  Lineup(List<ScheduleEntry> entries, {this.order = PoolOrder.shuffle})
    : entries = List.unmodifiable(_dedupe(entries.where((e) => e.duration > Duration.zero)));

  final List<ScheduleEntry> entries;
  final PoolOrder order;

  late final Map<String, ScheduleEntry> byKey = {for (final e in entries) e.key: e};

  bool get isEmpty => entries.isEmpty;

  static List<ScheduleEntry> _dedupe(Iterable<ScheduleEntry> entries) {
    final seen = <String>{};
    return [
      for (final e in entries)
        if (seen.add(e.key)) e,
    ];
  }
}

/// Which part of the channel a program comes from. A [filler] is a short
/// clip airing in a break between programs: it plays like any program but
/// is left out of the listings.
enum ProgramSource { lineup, marathon, timeSlot, filler }

/// One airing of an entry.
class ScheduledProgram {
  const ScheduledProgram({
    required this.entry,
    required this.start,
    required this.end,
    required this.source,
    this.entryOffset = Duration.zero,
    this.blockId,
    this.continues = false,
  });

  /// A part of the item that stops at a commercial break: the item continues
  /// (from [itemEnd]) in a later program.
  final bool continues;

  /// Position inside the item where this airing stops.
  Duration get itemEnd => entryOffset + end.difference(start);

  String get airingKey => '${start.millisecondsSinceEpoch}:${entry.key}';

  final ScheduleEntry entry;
  final DateTime start;
  final DateTime end;

  /// How far into the item playback is at [start]: non-zero only when the
  /// channel was joined partway through a marathon movie.
  final Duration entryOffset;

  final ProgramSource source;

  /// The block's id, for marathon and time-slot programs.
  final String? blockId;

  /// Position inside the item at [time].
  Duration offsetAt(DateTime time) => entryOffset + time.difference(start);

  /// A break clip rather than a program of the channel's own.
  bool get isFiller => source == ProgramSource.filler;

  bool airsAt(DateTime time) => !time.isBefore(start) && time.isBefore(end);

  @override
  String toString() => 'ScheduledProgram(${entry.key}, $start → $end, +$entryOffset, $source)';
}

/// A block with its resolved content.
class PlayoutBlock {
  /// A marathon: [entries] play in order, start to finish.
  PlayoutBlock.marathon({required this.id, required this.recurrence, required List<ScheduleEntry> entries})
    : entries = List.unmodifiable(entries.where((e) => e.duration > Duration.zero)),
      lineup = null,
      slotLength = null;

  /// A time slot: [lineup] fills a window of [slotLength].
  PlayoutBlock.timeSlot({
    required this.id,
    required this.recurrence,
    required Lineup this.lineup,
    required Duration this.slotLength,
  }) : entries = const [];

  final String id;
  final Recurrence recurrence;

  /// Marathon content; empty for a time slot.
  final List<ScheduleEntry> entries;

  /// Time-slot content; null for a marathon.
  final Lineup? lineup;

  /// Time-slot window; null for a marathon.
  final Duration? slotLength;

  bool get isMarathon => lineup == null;

  bool get isEmpty => isMarathon ? entries.isEmpty : lineup!.isEmpty || slotLength! <= Duration.zero;

  /// How long an airing is expected to last (a slot's last episode may run
  /// a little longer).
  Duration get expectedLength =>
      isMarathon ? entries.fold(Duration.zero, (sum, e) => sum + e.duration) : slotLength!;
}

/// Progress of one pool through its current cycle.
///
/// Saved compactly: what has aired this cycle as short fingerprints rather
/// than item keys, and how the current shuffle was drawn rather than the
/// shuffle itself (it is drawn again identically when loaded). A 500-item
/// pool saves in a few KB instead of tens.
class RotationState {
  RotationState({
    this.cycle = 0,
    this.lastKey,
    Iterable<String>? aired,
    this.drawnAt = 0,
    this.drawnAtStart = false,
    this.avoid,
    this.remaining,
  }) : aired = {...?aired};

  /// Completed cycles so far.
  int cycle;

  /// The item taken most recently.
  String? lastKey;

  /// Fingerprints ([itemFingerprint]) of the items aired this cycle, in the
  /// order they aired.
  final Set<String> aired;

  /// How many of [aired] had aired when the current shuffle was drawn.
  int drawnAt;

  /// The current shuffle was drawn at the start of the cycle, which keeps
  /// [avoid] (the previous cycle's last item) from airing first.
  bool drawnAtStart;
  String? avoid;

  /// Shuffle order still to air this cycle (unused for ordered pools). Not
  /// saved: null until drawn again from the above.
  List<String>? remaining;

  bool hasAired(String key) => aired.contains(itemFingerprint(key));

  RotationState copy() => RotationState(
    cycle: cycle,
    lastKey: lastKey,
    aired: aired,
    drawnAt: drawnAt,
    drawnAtStart: drawnAtStart,
    avoid: avoid,
    remaining: remaining == null ? null : [...remaining!],
  );

  Map<String, Object?> toJson() => {
    'v': 2,
    'cycle': cycle,
    'lastKey': ?lastKey,
    if (aired.isNotEmpty) 'aired': aired.toList(),
    if (drawnAt != 0) 'drawnAt': drawnAt,
    if (drawnAtStart) 'start': true,
    'avoid': ?avoid,
  };

  factory RotationState.fromJson(Map<String, Object?> json) {
    final cycle = (json['cycle'] as num?)?.toInt() ?? 0;
    final lastKey = json['lastKey'] as String?;
    if (json['v'] != 2) {
      // Saved by an older version: item keys, and the shuffle itself. Keep
      // what has aired; the rest of the cycle is shuffled again.
      final aired = [for (final key in _strings(json['aired'])) itemFingerprint(key)];
      return RotationState(cycle: cycle, lastKey: lastKey, aired: aired, drawnAt: aired.length);
    }
    return RotationState(
      cycle: cycle,
      lastKey: lastKey,
      aired: _strings(json['aired']),
      drawnAt: (json['drawnAt'] as num?)?.toInt() ?? 0,
      drawnAtStart: json['start'] == true,
      avoid: json['avoid'] as String?,
    );
  }
}

/// A short stand-in for an item key in saved rotations: 48 bits, so two
/// items of one pool sharing one is vanishingly rare (and would only skip
/// one item for a cycle).
String itemFingerprint(String key) {
  final known = _fingerprints[key];
  if (known != null) return known;
  if (_fingerprints.length > 100000) _fingerprints.clear();
  final high = _fnv1a(key);
  final low = _fnv1a('$key#') & 0xFFFF;
  return _fingerprints[key] = ((high << 16) | low).toRadixString(36);
}

final Map<String, String> _fingerprints = {};

/// The block currently on air.
class ActiveBlock {
  ActiveBlock({
    required this.blockId,
    required this.scheduledStart,
    this.nextIndex = 0,
    this.joinOffset = Duration.zero,
  });

  final String blockId;

  /// When the airing was scheduled to begin (it may have started later).
  final DateTime scheduledStart;

  /// Next marathon entry to play.
  int nextIndex;

  /// How far into [nextIndex] to start, when joining a marathon late.
  Duration joinOffset;

  ActiveBlock copy() =>
      ActiveBlock(blockId: blockId, scheduledStart: scheduledStart, nextIndex: nextIndex, joinOffset: joinOffset);

  Map<String, Object?> toJson() => {
    'blockId': blockId,
    'scheduledStart': scheduledStart.toUtc().millisecondsSinceEpoch,
    'nextIndex': nextIndex,
    if (joinOffset > Duration.zero) 'joinOffsetMs': joinOffset.inMilliseconds,
  };

  static ActiveBlock? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final start = raw['scheduledStart'];
    if (raw['blockId'] is! String || start is! int) return null;
    return ActiveBlock(
      blockId: raw['blockId'] as String,
      scheduledStart: DateTime.fromMillisecondsSinceEpoch(start, isUtc: true),
      nextIndex: (raw['nextIndex'] as num?)?.toInt() ?? 0,
      joinOffset: Duration(milliseconds: (raw['joinOffsetMs'] as num?)?.toInt() ?? 0),
    );
  }
}

/// The rest of an episode interrupted by a commercial break.
class PendingPart {
  const PendingPart({required this.key, required this.offset, required this.slotEnd});

  /// The episode's entry key.
  final String key;

  /// Where in the episode it resumes.
  final Duration offset;

  /// When its slot ends (the next start mark, or a block): the episode and
  /// its breaks fit before it.
  final DateTime slotEnd;

  Map<String, Object?> toJson() => {
    'key': key,
    'offsetMs': offset.inMilliseconds,
    'slotEnd': slotEnd.toUtc().millisecondsSinceEpoch,
  };

  static PendingPart? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'];
    final offset = raw['offsetMs'];
    final slotEnd = raw['slotEnd'];
    if (key is! String || offset is! int || slotEnd is! int) return null;
    return PendingPart(
      key: key,
      offset: Duration(milliseconds: offset),
      slotEnd: DateTime.fromMillisecondsSinceEpoch(slotEnd, isUtc: true),
    );
  }
}

/// Everything needed to continue a channel's schedule.
class PlayoutState {
  PlayoutState({
    required this.cursor,
    this.lastBlockStart,
    this.active,
    this.breakEnd,
    this.breakClip,
    this.clipBy,
    this.part,
    this.groupEnd,
    Map<String, RotationState>? rotations,
  }) : rotations = rotations ?? {};

  /// A commercial break is due next: one clip that ends by this time (when
  /// one fits), then the program continues. Null otherwise.
  DateTime? clipBy;

  /// The rest of an episode interrupted by a commercial break; null when
  /// none is.
  PendingPart? part;

  /// While short programs share a half hour: when it ends. Null otherwise.
  DateTime? groupEnd;

  /// The time up to which the schedule has been generated.
  DateTime cursor;

  /// When the break under way (on a channel whose programs start on a grid)
  /// ends and the next program starts; null outside a break.
  DateTime? breakEnd;

  /// The clip shown last in the break under way, which may not follow
  /// itself; null before its first clip and outside a break.
  String? breakClip;

  /// Scheduled start of the latest block airing begun (or passed over), so
  /// each airing is considered exactly once.
  DateTime? lastBlockStart;

  ActiveBlock? active;

  /// Rotation per pool: `lineup`, or a time slot's block id.
  Map<String, RotationState> rotations;

  PlayoutState copy() => PlayoutState(
    cursor: cursor,
    lastBlockStart: lastBlockStart,
    active: active?.copy(),
    breakEnd: breakEnd,
    breakClip: breakClip,
    clipBy: clipBy,
    part: part,
    groupEnd: groupEnd,
    rotations: {for (final e in rotations.entries) e.key: e.value.copy()},
  );

  /// The same rotations, restarted at [time] with nothing on air.
  PlayoutState restartedAt(DateTime time) => copy()
    ..cursor = time
    ..lastBlockStart = null
    ..active = null
    ..endBreak()
    ..endCommercials();

  /// Out of any commercial break, episode part, or shared half hour.
  void endCommercials() {
    clipBy = null;
    part = null;
    groupEnd = null;
  }

  /// Out of any break, so the next program starts at [cursor].
  void endBreak() {
    breakEnd = null;
    breakClip = null;
  }

  Map<String, Object?> toJson() => {
    'cursor': cursor.toUtc().millisecondsSinceEpoch,
    if (lastBlockStart != null) 'lastBlockStart': lastBlockStart!.toUtc().millisecondsSinceEpoch,
    if (active != null) 'active': active!.toJson(),
    if (breakEnd != null) 'breakEnd': breakEnd!.toUtc().millisecondsSinceEpoch,
    'breakClip': ?breakClip,
    if (clipBy != null) 'clipBy': clipBy!.toUtc().millisecondsSinceEpoch,
    if (part != null) 'part': part!.toJson(),
    if (groupEnd != null) 'groupEnd': groupEnd!.toUtc().millisecondsSinceEpoch,
    'rotations': {for (final e in rotations.entries) e.key: e.value.toJson()},
  };

  static PlayoutState? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cursor = raw['cursor'];
    if (cursor is! int) return null;
    final lastBlock = raw['lastBlockStart'];
    final breakEnd = raw['breakEnd'];
    final clipBy = raw['clipBy'];
    final groupEnd = raw['groupEnd'];
    final rawRotations = raw['rotations'];
    return PlayoutState(
      cursor: DateTime.fromMillisecondsSinceEpoch(cursor, isUtc: true),
      lastBlockStart: lastBlock is int ? DateTime.fromMillisecondsSinceEpoch(lastBlock, isUtc: true) : null,
      active: ActiveBlock.fromJson(raw['active']),
      breakEnd: breakEnd is int ? DateTime.fromMillisecondsSinceEpoch(breakEnd, isUtc: true) : null,
      breakClip: raw['breakClip'] is String ? raw['breakClip'] as String : null,
      clipBy: clipBy is int ? DateTime.fromMillisecondsSinceEpoch(clipBy, isUtc: true) : null,
      part: PendingPart.fromJson(raw['part']),
      groupEnd: groupEnd is int ? DateTime.fromMillisecondsSinceEpoch(groupEnd, isUtc: true) : null,
      rotations: {
        if (rawRotations is Map)
          for (final e in rawRotations.entries)
            if (e.key is String && e.value is Map)
              e.key as String: RotationState.fromJson((e.value as Map).cast<String, Object?>()),
      },
    );
  }
}

/// The result of running a playout up to a moment.
class PlayoutRun {
  const PlayoutRun({required this.programs, required this.committed});

  /// Programs from the committed point onward, in order.
  final List<ScheduledProgram> programs;

  /// The state to save: just before the program airing at the time asked
  /// about, so the next run regenerates the same schedule from there.
  final PlayoutState committed;

  ScheduledProgram? programAt(DateTime time) {
    for (final program in programs) {
      if (program.airsAt(time)) return program;
    }
    return null;
  }

  /// Programs overlapping `[from, to)`.
  List<ScheduledProgram> between(DateTime from, DateTime to) => [
    for (final p in programs)
      if (p.end.isAfter(from) && p.start.isBefore(to)) p,
  ];
}

/// A lineup that airs only on some days of every year: a season (Winter,
/// Dec 1 – Feb 28) or a holiday on top of one (Christmas, Dec 1 – Dec 25).
/// Each keeps its own rotation, so next year it carries on where it stopped.
class SeasonalLineup {
  const SeasonalLineup({
    required this.id,
    required this.lineup,
    required this.fromMonth,
    required this.fromDay,
    required this.toMonth,
    required this.toDay,
    this.holiday = false,
    this.mixIn = false,
  });

  final String id;
  final Lineup lineup;
  final int fromMonth;
  final int fromDay;
  final int toMonth;
  final int toDay;

  /// A holiday sits on top of the season it falls in.
  final bool holiday;

  /// A holiday that takes turns with its season instead of taking over.
  final bool mixIn;

  /// Whether [day]'s month and day fall in this window. A window may wrap
  /// past the new year (Dec 1 – Feb 28).
  bool activeOn(DateTime day) => isInYearWindow(day.month, day.day, fromMonth, fromDay, toMonth, toDay);
}

/// Whether month/day [month]-[day] lies from [fromMonth]-[fromDay] through
/// [toMonth]-[toDay], every year; the window may wrap past the new year.
bool isInYearWindow(int month, int day, int fromMonth, int fromDay, int toMonth, int toDay) {
  final at = month * 100 + day;
  final from = fromMonth * 100 + fromDay;
  final to = toMonth * 100 + toDay;
  return from <= to ? at >= from && at <= to : at >= from || at <= to;
}

/// The first start mark of [starts] at or after [time] (on the wall clock of
/// [time]'s zone, or UTC with [utc]); null when programs run back to back.
DateTime? nextStartMark(DateTime time, ProgramStarts starts, {bool utc = false}) {
  final grid = starts.gridMinutes;
  if (grid == null) return null;
  final t = utc ? time.toUtc() : time.toLocal();
  final minute = t.minute - t.minute % grid;
  final floor = utc
      ? DateTime.utc(t.year, t.month, t.day, t.hour, minute)
      : DateTime(t.year, t.month, t.day, t.hour, minute);
  return floor.isAtSameMomentAs(t) ? floor : floor.add(Duration(minutes: grid));
}

/// One channel's playout rules: its lineup and blocks.
class ChannelPlayout {
  ChannelPlayout({
    required this.channelId,
    required this.lineup,
    this.seasons = const [],
    this.skippedAirings = const {},
    List<PlayoutBlock> blocks = const [],
    this.lateStartGrace = const Duration(minutes: 10),
    this.maxIdle = const Duration(days: 60),
    this.utc = false,
    this.programStarts = ProgramStarts.continuous,
    Lineup? filler,
    this.commercialBreaks = false,
    this.breakMarks = const {},
  }) : filler = filler ?? Lineup(const []),
       blocks = {
         for (final b in blocks)
           if (!b.isEmpty) b.id: b,
       };

  /// Pool id of the channel's own lineup in [PlayoutState.rotations].
  static const lineupPoolId = 'lineup';

  /// Pool id of the break clips in [PlayoutState.rotations].
  static const fillerPoolId = 'filler';

  /// When lineup programs may start. On a grid, the time from a program's
  /// end to the next mark (or an earlier block) is a break: [filler] clips
  /// that fit air back to back, and the rest is off air (the player counts
  /// down to the next program). Programs are never cut to make a mark.
  final ProgramStarts programStarts;

  /// Break clips, each aired once before any repeats (a clip only airs when
  /// it fits in what is left of the break).
  final Lineup filler;

  /// On a grid: episodes air in parts at their [breakMarks], with one clip
  /// at each mark that fits in the slot's spare time (the rest stays at the
  /// end), and programs shorter than [shortProgram] share a half hour, with
  /// one clip between them.
  final bool commercialBreaks;

  /// Where to cut into each entry (by key), in order; entries without marks
  /// play whole.
  final Map<String, List<Duration>> breakMarks;

  /// Programs shorter than this share a half hour.
  static const shortProgram = Duration(minutes: 15);

  bool get _commercials => commercialBreaks && programStarts != ProgramStarts.continuous;

  final String channelId;
  final Map<String, int> skippedAirings;
  final Lineup lineup;

  /// Seasons and holidays that replace [lineup] on their days. A take-over
  /// holiday plays alone; mix-in holidays take turns with their season. On a
  /// day no season covers, [lineup] plays.
  final List<SeasonalLineup> seasons;
  final Map<String, PlayoutBlock> blocks;

  /// A lineup item may run this far into a block's start; the block then
  /// starts late instead of cutting the item.
  final Duration lateStartGrace;

  /// After this long without a run, the channel restarts at the current time
  /// instead of working out everything that aired meanwhile.
  final Duration maxIdle;

  /// Interpret block times in UTC instead of local time (for tests).
  final bool utc;

  late final Duration _longestBlock = blocks.values.fold(
    Duration.zero,
    (longest, b) => b.expectedLength > longest ? b.expectedLength : longest,
  );

  /// Generate from [saved] (or a fresh start at [now]) through at least
  /// [until] (default [now] plus [horizon]).
  PlayoutRun run(
    PlayoutState? saved,
    DateTime now, {
    Duration horizon = const Duration(hours: 24),
    DateTime? until,
  }) {
    var state = saved ?? PlayoutState(cursor: now);
    // A break saved while the channel was on a grid; off the grid now (or a
    // movie channel), the next program starts where the last one ended.
    if (programStarts == ProgramStarts.continuous && state.breakEnd != null) state = state.copy()..endBreak();
    // Commercial breaks turned off: no more clips mid-episode or between
    // shared programs (an episode under way still plays to its end).
    if (!_commercials && (state.clipBy != null || state.groupEnd != null)) {
      state = state.copy()
        ..clipBy = null
        ..groupEnd = null;
    }
    final idle = now.difference(state.cursor);
    if (idle > maxIdle) {
      // What was on when the channel was last watched counts as aired, so
      // the restart begins with the next item instead of airing it again.
      state = _afterOnAir(state).restartedAt(now);
    } else if (idle < const Duration(minutes: -1)) {
      state = state.restartedAt(now);
    }
    final end = until != null && until.isAfter(now.add(horizon)) ? until : now.add(horizon);

    final steps = generate(state, end);
    var committed = state;
    for (final (program, before) in steps) {
      if (program.start.isAfter(now)) break;
      committed = before;
    }
    final committedPrograms = [
      for (final (program, _) in steps)
        if (!program.start.isBefore(committed.cursor)) program,
    ];
    return PlayoutRun(programs: committedPrograms, committed: committed);
  }

  /// [s] with its times in this playout's time zone (UTC with [utc], the
  /// device's clock otherwise), so the programs generated from it are too.
  /// Saved state comes back from storage in UTC.
  PlayoutState _inZone(PlayoutState s) {
    DateTime zoned(DateTime t) => utc ? t.toUtc() : t.toLocal();
    final active = s.active;
    return s
      ..cursor = zoned(s.cursor)
      ..lastBlockStart = s.lastBlockStart == null ? null : zoned(s.lastBlockStart!)
      ..breakEnd = s.breakEnd == null ? null : zoned(s.breakEnd!)
      ..clipBy = s.clipBy == null ? null : zoned(s.clipBy!)
      ..groupEnd = s.groupEnd == null ? null : zoned(s.groupEnd!)
      ..part = s.part == null
          ? null
          : PendingPart(key: s.part!.key, offset: s.part!.offset, slotEnd: zoned(s.part!.slotEnd))
      ..active = active == null
          ? null
          : ActiveBlock(
              blockId: active.blockId,
              scheduledStart: zoned(active.scheduledStart),
              nextIndex: active.nextIndex,
              joinOffset: active.joinOffset,
            );
  }

  /// [from] moved past the program it airs next: the one that was on when
  /// the schedule was last consulted.
  PlayoutState _afterOnAir(PlayoutState from) {
    final s = _inZone(from.copy());
    for (var guard = 0; guard < 1000; guard++) {
      final (program, stop) = _step(s);
      if (stop || program != null) break;
    }
    return s;
  }

  /// Every program from [from] until the schedule passes [until], each with
  /// the state just before it.
  List<(ScheduledProgram, PlayoutState)> generate(PlayoutState from, DateTime until) {
    final s = _inZone(from.copy());
    final out = <(ScheduledProgram, PlayoutState)>[];
    PlayoutState? since;
    final consumed = <String>{};
    ScheduledProgram? skipped;
    for (var guard = 0; s.cursor.isBefore(until) && guard < 50000; guard++) {
      since ??= s.copy();
      final (program, stop) = _step(s);
      if (stop) break;
      if (program != null) {
        // The rotation has consumed this entry. Give its time to the next
        // program, retaining the pre-skip state until a replacement starts.
        if (skippedAirings.isNotEmpty) {
          // With no alternative, leave this airing empty instead of
          // restarting the same episode immediately.
          if (skipped != null && skipped.entry.key == program.entry.key && program.start.isBefore(skipped.end)) {
            s.cursor = skipped.end;
            skipped = null;
            continue;
          }
          skipped = null;
          final resume = skippedAirings[program.airingKey];
          if (resume != null && consumed.add(program.airingKey)) {
            skipped = program;
            // A skipped episode part: the rest of the episode is skipped too,
            // and the time to its slot's end is a break.
            final part = s.part;
            if (program.continues && part != null) {
              s
                ..endCommercials()
                ..breakEnd = part.slotEnd;
            }
            s.cursor = _zoned(
              DateTime.fromMillisecondsSinceEpoch(
                resume.clamp(program.start.millisecondsSinceEpoch, program.end.millisecondsSinceEpoch),
              ),
            );
            continue;
          }
        }
        out.add((program, since));
        since = null;
      }
    }
    return out;
  }

  /// The next [count] scheduled starts of [blockId] at or after [from].
  List<DateTime> nextAirings(String blockId, DateTime from, {int count = 3}) {
    final block = blocks[blockId];
    if (block == null) return const [];
    final result = <DateTime>[];
    var windowStart = from;
    final limit = from.add(const Duration(days: 400));
    while (result.length < count && windowStart.isBefore(limit)) {
      final windowEnd = windowStart.add(const Duration(days: 8));
      for (final start in _startsBetween(block.recurrence, windowStart, windowEnd)) {
        if (result.length < count && (result.isEmpty || start.isAfter(result.last))) result.add(start);
      }
      windowStart = windowEnd;
    }
    return result;
  }

  /// Advance [s] by one step. Returns the program aired, if any, and whether
  /// nothing can ever air again.
  (ScheduledProgram?, bool) _step(PlayoutState s) {
    final active = s.active;
    if (active != null) return (_stepBlock(s, active), false);

    final breakEnd = s.breakEnd;
    if (breakEnd != null) return (_stepBreak(s, breakEnd), false);

    final clipBy = s.clipBy;
    if (clipBy != null) return (_stepCommercial(s, clipBy), false);

    final part = s.part;
    if (part != null) return (_stepPart(s, part), false);

    final next = _nextOccurrence(s);
    if (next != null && !next.$2.isAfter(s.cursor)) {
      _beginBlock(s, next.$1, next.$2);
      return (null, false);
    }

    // Before a block, only an item that ends in time may start; in a shared
    // half hour, only one that ends with it.
    var fitWithin = next == null ? null : next.$2.difference(s.cursor) + lateStartGrace;
    final groupEnd = s.groupEnd;
    if (groupEnd != null) {
      final left = groupEnd.difference(s.cursor);
      if (fitWithin == null || left < fitWithin) fitWithin = left;
    }
    final entry = _takeLineup(s, fitWithin: fitWithin);
    if (entry == null && groupEnd != null) {
      // The half hour is full after all: its break, to the next mark.
      s
        ..groupEnd = null
        ..breakEnd = _breakAfter(s.cursor, next?.$2);
      return (null, false);
    }
    if (entry == null) {
      if (seasons.isNotEmpty) {
        // Nothing for today's season: off air until tomorrow (or the next
        // block), when another season may have something.
        final day = _zoned(s.cursor);
        final tomorrow = utc
            ? DateTime.utc(day.year, day.month, day.day + 1)
            : DateTime(day.year, day.month, day.day + 1);
        s.cursor = next != null && next.$2.isBefore(tomorrow) ? next.$2 : tomorrow;
        return (null, false);
      }
      // Nothing (that fits) to play: off air until the next block, if any.
      if (next == null) return (null, true);
      s.cursor = next.$2;
      return (null, false);
    }

    final start = s.cursor;
    final end = start.add(entry.duration);
    final slotEnd = _breakAfter(end, next?.$2);
    final marks = _commercials && slotEnd != null && groupEnd == null ? _marksOf(entry) : const <Duration>[];
    if (marks.isNotEmpty && _clipFits(s, slotEnd!.difference(end))) {
      // The first part, to the first mark; a commercial follows.
      _cutAt(s, entry, marks.first, slotEnd);
      return (
        ScheduledProgram(entry: entry, start: start, end: s.cursor, source: ProgramSource.lineup, continues: true),
        false,
      );
    }
    s.cursor = end;
    if (!_shareHalfHour(s, entry, next?.$2)) {
      s
        ..groupEnd = null
        ..breakEnd = slotEnd;
    }
    return (ScheduledProgram(entry: entry, start: start, end: s.cursor, source: ProgramSource.lineup), false);
  }

  /// [entry]'s break marks strictly inside it, in order.
  List<Duration> _marksOf(ScheduleEntry entry) => [
    for (final mark in breakMarks[entry.key] ?? const <Duration>[])
      if (mark > Duration.zero && mark < entry.duration) mark,
  ];

  /// Whether a commercial of at most [spare] would air now. An episode is
  /// only cut where one does, so its parts never follow each other directly.
  /// Looked up on a copy; the real pick next step is the same clip.
  bool _clipFits(PlayoutState s, Duration spare) =>
      spare > Duration.zero && _take(s.copy(), fillerPoolId, filler, fitWithin: spare) != null;

  /// End the part of [entry] under way at [mark] (from the cursor, which is
  /// that far into it less where the part began): the rest is pending, and a
  /// commercial that leaves room for it before [slotEnd] is due.
  void _cutAt(PlayoutState s, ScheduleEntry entry, Duration mark, DateTime slotEnd, {Duration from = Duration.zero}) {
    s
      ..cursor = s.cursor.add(mark - from)
      ..part = PendingPart(key: entry.key, offset: mark, slotEnd: slotEnd)
      ..clipBy = slotEnd.subtract(entry.duration - mark);
  }

  /// After a short program [entry] (now ended at the cursor), whether
  /// another short program fits in the rest of its half hour (and before
  /// [nextBlock]); if so, the half hour is shared: one clip, then that
  /// program.
  bool _shareHalfHour(PlayoutState s, ScheduleEntry entry, DateTime? nextBlock) {
    if (!_commercials || entry.duration >= shortProgram) return false;
    final end = s.cursor;
    final groupEnd = s.groupEnd ?? nextStartMark(end, ProgramStarts.halfHour, utc: utc)!;
    if (!groupEnd.isAfter(end) || (nextBlock != null && nextBlock.isBefore(groupEnd))) return false;
    // Look ahead on a copy: the real pick after the clip is the same one,
    // as the clip's rotation is separate and leaves at least as much room.
    final following = _takeLineup(s.copy(), fitWithin: groupEnd.difference(end));
    if (following == null) return false;
    s
      ..groupEnd = groupEnd
      ..clipBy = groupEnd.subtract(following.duration);
    return true;
  }

  /// A commercial: one whole clip that ends by [clipBy], when one fits.
  ScheduledProgram? _stepCommercial(PlayoutState s, DateTime clipBy) {
    s.clipBy = null;
    final left = clipBy.difference(s.cursor);
    final clip = left > Duration.zero ? _take(s, fillerPoolId, filler, fitWithin: left) : null;
    if (clip == null) return null;
    final start = s.cursor;
    s.cursor = start.add(clip.duration);
    return ScheduledProgram(entry: clip, start: start, end: s.cursor, source: ProgramSource.filler);
  }

  /// The next part of an episode interrupted by a commercial: to its next
  /// mark (another commercial follows), or to its end (then its break).
  ScheduledProgram? _stepPart(PlayoutState s, PendingPart part) {
    final entry = _lineupEntry(part.key);
    if (entry == null || part.offset >= entry.duration) {
      // No longer in the lineup: what is left of the slot is a break.
      s
        ..part = null
        ..breakEnd = _breakAfter(s.cursor, _nextOccurrence(s)?.$2);
      return null;
    }
    final start = s.cursor;
    final mark = _marksOf(entry).where((m) => m > part.offset).firstOrNull;
    final spare = part.slotEnd.difference(start.add(entry.duration - part.offset));
    if (mark != null && _clipFits(s, spare)) {
      _cutAt(s, entry, mark, part.slotEnd, from: part.offset);
      return ScheduledProgram(
        entry: entry,
        start: start,
        end: s.cursor,
        entryOffset: part.offset,
        source: ProgramSource.lineup,
        continues: true,
      );
    }
    s
      ..part = null
      ..cursor = start.add(entry.duration - part.offset);
    s.breakEnd = _breakAfter(s.cursor, _nextOccurrence(s)?.$2);
    return ScheduledProgram(
      entry: entry,
      start: start,
      end: s.cursor,
      entryOffset: part.offset,
      source: ProgramSource.lineup,
    );
  }

  /// The lineup entry (of the channel's lineup or any season) with [key].
  ScheduleEntry? _lineupEntry(String key) {
    final entry = lineup.byKey[key];
    if (entry != null) return entry;
    for (final season in seasons) {
      if (season.lineup.byKey[key] case final found?) return found;
    }
    return null;
  }

  /// One step of a break: the next clip that fits in what is left of it, or,
  /// when none does, off air until it ends.
  ScheduledProgram? _stepBreak(PlayoutState s, DateTime breakEnd) {
    final left = breakEnd.difference(s.cursor);
    final before = s.rotations[fillerPoolId]?.copy();
    var clip = left > Duration.zero ? _take(s, fillerPoolId, filler, fitWithin: left) : null;
    if (clip != null && clip.key == s.breakClip) {
      // Only the clip just shown fits (a small collection): the countdown
      // instead of the same clip twice in a row.
      s.rotations[fillerPoolId] = before!;
      clip = null;
    }
    if (clip == null) {
      if (s.cursor.isBefore(breakEnd)) s.cursor = breakEnd;
      s.endBreak();
      return null;
    }
    s.breakClip = clip.key;
    final start = s.cursor;
    s.cursor = start.add(clip.duration);
    return ScheduledProgram(entry: clip, start: start, end: s.cursor, source: ProgramSource.filler);
  }

  /// The end of the break after a lineup program ending at [end]: the next
  /// start mark, or [nextBlock] when that comes first. Null when the next
  /// program may start at [end] (no grid, already on a mark, or a block due).
  DateTime? _breakAfter(DateTime end, DateTime? nextBlock) {
    final mark = nextStartMark(end, programStarts, utc: utc);
    if (mark == null || !mark.isAfter(end)) return null;
    if (nextBlock != null && nextBlock.isBefore(mark)) return nextBlock.isAfter(end) ? nextBlock : null;
    return mark;
  }

  ScheduledProgram? _stepBlock(PlayoutState s, ActiveBlock active) {
    final block = blocks[active.blockId];
    if (block == null) {
      s.active = null;
      return null;
    }
    if (block.isMarathon) {
      if (active.nextIndex >= block.entries.length) {
        s.active = null;
        return null;
      }
      final entry = block.entries[active.nextIndex];
      final into = active.joinOffset;
      active
        ..nextIndex += 1
        ..joinOffset = Duration.zero;
      final start = s.cursor;
      s.cursor = start.add(entry.duration - into);
      return ScheduledProgram(
        entry: entry,
        start: start,
        end: s.cursor,
        entryOffset: into,
        source: ProgramSource.marathon,
        blockId: block.id,
      );
    }
    final slotEnd = active.scheduledStart.add(block.slotLength!);
    final entry = s.cursor.isBefore(slotEnd) ? _take(s, block.id, block.lineup!) : null;
    if (entry == null) {
      s.active = null;
      return null;
    }
    final start = s.cursor;
    s.cursor = start.add(entry.duration);
    return ScheduledProgram(
      entry: entry,
      start: start,
      end: s.cursor,
      source: ProgramSource.timeSlot,
      blockId: block.id,
    );
  }

  void _beginBlock(PlayoutState s, PlayoutBlock block, DateTime scheduledStart) {
    s.lastBlockStart = scheduledStart;
    // Already over (e.g. the channel restarted after it ended): skip it.
    if (!scheduledStart.add(block.expectedLength).isAfter(s.cursor)) return;
    final active = ActiveBlock(blockId: block.id, scheduledStart: scheduledStart);
    // A start up to the grace late is a delayed start (the previous item ran
    // over), so the marathon plays from the top. Later than that, the channel
    // was restarted mid-marathon: join the movie on air, partway in.
    if (block.isMarathon && s.cursor.difference(scheduledStart) > lateStartGrace) {
      var elapsed = s.cursor.difference(scheduledStart);
      while (active.nextIndex < block.entries.length && elapsed >= block.entries[active.nextIndex].duration) {
        elapsed -= block.entries[active.nextIndex].duration;
        active.nextIndex += 1;
      }
      active.joinOffset = elapsed;
    }
    s.active = active;
  }

  /// The first block airing after [PlayoutState.lastBlockStart] (or, when
  /// there is none, one still running at the cursor or starting later).
  (PlayoutBlock, DateTime)? _nextOccurrence(PlayoutState s) {
    if (blocks.isEmpty) return null;
    final last = s.lastBlockStart;
    var windowStart = last != null ? last.add(const Duration(milliseconds: 1)) : s.cursor.subtract(_longestBlock);
    final limit = s.cursor.add(const Duration(days: 400));
    while (windowStart.isBefore(limit)) {
      final windowEnd = windowStart.add(const Duration(days: 8));
      (PlayoutBlock, DateTime)? best;
      for (final block in blocks.values) {
        final starts = _startsBetween(block.recurrence, windowStart, windowEnd);
        if (starts.isNotEmpty && (best == null || starts.first.isBefore(best.$2))) best = (block, starts.first);
      }
      if (best != null) return best;
      windowStart = windowEnd;
    }
    return null;
  }

  DateTime _zoned(DateTime t) => utc ? t.toUtc() : t.toLocal();

  /// The next lineup item at [PlayoutState.cursor]: from the season and
  /// holidays of that day when the channel has any, else from [lineup].
  ScheduleEntry? _takeLineup(PlayoutState s, {Duration? fitWithin}) {
    if (seasons.isEmpty) return _take(s, lineupPoolId, lineup, fitWithin: fitWithin);
    final day = _zoned(s.cursor);
    final active = [for (final season in seasons) if (season.activeOn(day)) season];
    final takeOver = active.where((x) => x.holiday && !x.mixIn && !x.lineup.isEmpty).firstOrNull;
    if (takeOver != null) return _take(s, seasonPoolId(takeOver.id), takeOver.lineup, fitWithin: fitWithin);
    final base = active.where((x) => !x.holiday).firstOrNull;
    final pools = [
      if (base != null) (seasonPoolId(base.id), base.lineup) else (lineupPoolId, lineup),
      for (final h in active)
        if (h.holiday && h.mixIn) (seasonPoolId(h.id), h.lineup),
    ].where((p) => !p.$2.isEmpty).toList();
    if (pools.isEmpty) return null;
    // Mix-in holidays take turns with the season, one program each.
    final turn = s.rotations.putIfAbsent(mixTurnPoolId, RotationState.new);
    for (var i = 0; i < pools.length; i++) {
      final (poolId, pool) = pools[(turn.cycle + i) % pools.length];
      final entry = _take(s, poolId, pool, fitWithin: fitWithin);
      if (entry != null) {
        turn.cycle = (turn.cycle + i + 1) % 1000000;
        return entry;
      }
    }
    return null;
  }

  /// Rotation id of a season or holiday in [PlayoutState.rotations].
  static String seasonPoolId(String seasonId) => 'season:$seasonId';

  /// Where whose turn it is among mixed-in pools is kept (in its cycle).
  static const mixTurnPoolId = 'mix-turn';

  /// The next item of [pool] for rotation [poolId], never repeating an item
  /// before the whole pool has aired. With [fitWithin], only an item at most
  /// that long is taken: a shuffled pool takes the first one in its order
  /// that fits, an ordered pool only its next item; null when none fits.
  ScheduleEntry? _take(PlayoutState s, String poolId, Lineup pool, {Duration? fitWithin}) {
    if (pool.isEmpty) return null;
    final rotation = s.rotations.putIfAbsent(poolId, RotationState.new);
    final key = pool.order == PoolOrder.shuffle
        ? _takeShuffled(rotation, poolId, pool, fitWithin)
        : _takeOrdered(rotation, pool, fitWithin);
    if (key == null) return null;
    rotation
      ..aired.add(itemFingerprint(key))
      ..lastKey = key;
    return pool.byKey[key];
  }

  String? _takeShuffled(RotationState rotation, String poolId, Lineup pool, Duration? fitWithin) {
    _prepareShuffle(rotation, poolId, pool);
    final remaining = rotation.remaining!;
    for (var i = 0; i < remaining.length; i++) {
      final key = remaining[i];
      final entry = pool.byKey[key];
      if (entry == null || rotation.hasAired(key)) continue;
      if (fitWithin != null && entry.duration > fitWithin) continue;
      remaining.removeAt(i);
      return key;
    }
    return null;
  }

  /// Make sure [RotationState.remaining] holds at least one item that can
  /// air: draw it again after loading, drop stale keys, add items new to the
  /// pool, or start a new cycle.
  void _prepareShuffle(RotationState rotation, String poolId, Lineup pool) {
    final remaining = rotation.remaining ??= _redraw(rotation, poolId, pool);
    remaining.removeWhere((key) => !pool.byKey.containsKey(key) || rotation.hasAired(key));
    if (remaining.isNotEmpty) return;
    // Items added since this cycle's order was drawn join the cycle.
    final fresh = [
      for (final e in pool.entries)
        if (!rotation.hasAired(e.key)) e.key,
    ];
    if (fresh.isNotEmpty) {
      rotation
        ..drawnAt = rotation.aired.length
        ..drawnAtStart = false
        ..avoid = null
        ..remaining = _shuffle(fresh, '$channelId#$poolId#${rotation.cycle}#${rotation.aired.length}');
      return;
    }
    // Everything has aired: start a new cycle.
    final previous = rotation.lastKey;
    rotation
      ..cycle += 1
      ..aired.clear()
      ..drawnAt = 0
      ..drawnAtStart = true
      ..avoid = previous == null ? null : itemFingerprint(previous);
    rotation.remaining = _cycleOrder(rotation, poolId, pool);
  }

  /// A new cycle's order; the previous cycle's last item never airs first.
  List<String> _cycleOrder(RotationState rotation, String poolId, Lineup pool) {
    final order = _shuffle([for (final e in pool.entries) e.key], '$channelId#$poolId#${rotation.cycle}');
    final avoid = rotation.avoid;
    if (avoid != null && order.length >= 2 && itemFingerprint(order.first) == avoid) {
      final first = order[0];
      order[0] = order[1];
      order[1] = first;
    }
    return order;
  }

  /// The current shuffle, drawn again from what was saved: the same order
  /// as before saving, as long as the pool hasn't changed (when it has, the
  /// order changes but still nothing repeats).
  List<String> _redraw(RotationState rotation, String poolId, Lineup pool) {
    final List<String> drawn;
    if (rotation.drawnAtStart) {
      drawn = _cycleOrder(rotation, poolId, pool);
    } else {
      final before = rotation.aired.take(rotation.drawnAt).toSet();
      drawn = _shuffle(
        [
          for (final e in pool.entries)
            if (!before.contains(itemFingerprint(e.key))) e.key,
        ],
        '$channelId#$poolId#${rotation.cycle}#${rotation.drawnAt}',
      );
    }
    return [
      for (final key in drawn)
        if (!rotation.hasAired(key)) key,
    ];
  }

  String? _takeOrdered(RotationState rotation, Lineup pool, Duration? fitWithin) {
    final keys = pool.entries;
    String? next;
    final lastIndex = rotation.lastKey == null ? -1 : keys.indexWhere((e) => e.key == rotation.lastKey);
    for (var i = lastIndex + 1; i < keys.length && next == null; i++) {
      if (!rotation.hasAired(keys[i].key)) next = keys[i].key;
    }
    for (var i = 0; i <= lastIndex && i < keys.length && next == null; i++) {
      if (!rotation.hasAired(keys[i].key)) next = keys[i].key;
    }
    if (next == null) {
      // Everything has aired: start a new cycle from the top.
      rotation
        ..cycle += 1
        ..aired.clear()
        ..remaining = null;
      next = keys.first.key;
    }
    if (fitWithin != null && pool.byKey[next]!.duration > fitWithin) return null;
    return next;
  }

  List<String> _shuffle(List<String> keys, String seed) {
    final list = [...keys];
    final random = _Mulberry32(_fnv1a(seed));
    for (var i = list.length - 1; i > 0; i--) {
      final j = random.nextInt(i + 1);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    return list;
  }

  /// Wall-clock starts of [recurrence] in `[from, to)`, in order.
  List<DateTime> _startsBetween(Recurrence recurrence, DateTime from, DateTime to) {
    DateTime at(int y, int m, int d) =>
        utc ? DateTime.utc(y, m, d, 0, recurrence.startMinute) : DateTime(y, m, d, 0, recurrence.startMinute);
    DateTime day(int y, int m, int d) => utc ? DateTime.utc(y, m, d) : DateTime(y, m, d);

    final result = <DateTime>[];
    final date = recurrence.date;
    if (date != null) {
      final start = at(date.year, date.month, date.day);
      if (!start.isBefore(from) && start.isBefore(to)) result.add(start);
      return result;
    }
    if (recurrence.weekdays.isEmpty) return result;
    final local = utc ? from.toUtc() : from.toLocal();
    // Start a day early so a start earlier in the day than `from` is still
    // considered on the boundary day.
    for (var d = day(local.year, local.month, local.day - 1); ; d = day(d.year, d.month, d.day + 1)) {
      final start = at(d.year, d.month, d.day);
      if (!start.isBefore(to)) break;
      if (recurrence.weekdays.contains(d.weekday) && !start.isBefore(from)) result.add(start);
    }
    return result;
  }
}

List<String> _strings(Object? v) => v is List ? v.whereType<String>().toList() : [];

/// 32-bit FNV-1a hash, used to seed shuffles so every platform agrees.
int _fnv1a(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

/// Small deterministic PRNG (Mulberry32). `dart:math`'s `Random(seed)` is not
/// guaranteed to produce the same sequence on every platform.
class _Mulberry32 {
  _Mulberry32(int seed) : _state = seed & 0xFFFFFFFF;

  int _state;

  int _next() {
    _state = (_state + 0x6D2B79F5) & 0xFFFFFFFF;
    var t = _state;
    t = _imul(t ^ (t >>> 15), t | 1);
    t ^= (t + _imul(t ^ (t >>> 7), t | 61)) & 0xFFFFFFFF;
    return (t ^ (t >>> 14)) & 0xFFFFFFFF;
  }

  int nextInt(int max) => _next() % max;

  static int _imul(int a, int b) {
    final aHi = (a >>> 16) & 0xFFFF;
    final aLo = a & 0xFFFF;
    final bHi = (b >>> 16) & 0xFFFF;
    final bLo = b & 0xFFFF;
    return ((aLo * bLo) + ((((aHi * bLo) + (aLo * bHi)) << 16) & 0xFFFFFFFF)) & 0xFFFFFFFF;
  }
}
