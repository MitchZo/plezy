/// Nightly backups of the channels, as dated channel files in a folder.
///
/// Each backup is a channel file (the same kind Ztv's Share channels page
/// saves), so it is restored the same way: send it to a TV from the phone
/// page. It also carries every channel's playout state, under `hub`, for
/// a fuller restore later; the app ignores that part.
///
/// A backup is written once a day, and only when the channels changed since
/// the last one, so the folder keeps the last [HubBackups.keep] different
/// versions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'hub_store.dart';

/// The `format` and `version` of a channel file, as the app writes them.
const _channelFileFormat = 'ztv-channels';
const _channelFileVersion = 1;

final _backupName = RegExp(r'^channels-(\d{4}-\d{2}-\d{2})\.ztv\.json$');

/// Whether [name] is one of the backups' file names (and so safe to serve).
bool isBackupName(String name) => _backupName.hasMatch(name);

class HubBackups {
  HubBackups(this.store, this.directory, {this.keep = 30, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final HubStore store;

  /// Where the backups are written.
  final Directory directory;

  /// How many backups are kept; older ones are deleted.
  final int keep;

  final DateTime Function() _now;
  Timer? _timer;

  /// Back up now if one is due, then check every hour.
  void start() {
    unawaited(_safeBackUp());
    _timer = Timer.periodic(const Duration(hours: 1), (_) => unawaited(_safeBackUp()));
  }

  void stop() => _timer?.cancel();

  Future<void> _safeBackUp() async {
    try {
      final file = await backUpIfDue();
      if (file != null) stdout.writeln('plezy-hub: backed up the channels to ${file.path}');
    } catch (e) {
      stderr.writeln('plezy-hub: backup failed: $e');
    }
  }

  /// The backups, newest first.
  Future<List<File>> list() async {
    if (!await directory.exists()) return const [];
    final files = <File>[];
    await for (final entity in directory.list()) {
      if (entity is File && isBackupName(_name(entity))) files.add(entity);
    }
    // The date is in the name, so the names sort by age.
    files.sort((a, b) => _name(b).compareTo(_name(a)));
    return files;
  }

  /// The backup named [name], or null.
  Future<File?> find(String name) async {
    if (!isBackupName(name)) return null;
    final file = File('${directory.path}/$name');
    return await file.exists() ? file : null;
  }

  /// Write today's backup, unless there is one for today already, or the
  /// channels are the same as in the newest backup, or there are none.
  /// Returns the file written.
  Future<File?> backUpIfDue() async {
    final channels = store.get('channels')?.value;
    if (channels is! List || channels.isEmpty) return null;
    final now = _now();
    final name = 'channels-${_date(now)}.ztv.json';
    final backups = await list();
    if (backups.isNotEmpty) {
      if (_name(backups.first) == name) return null;
      if (await _sameChannels(backups.first, channels)) return null;
    }
    await directory.create(recursive: true);
    final playout = {
      for (final channel in channels)
        if (channel is Map && channel['id'] is String)
          if (store.get('playout/${channel['id']}')?.value case final state?) channel['id'] as String: state,
    };
    final file = File('${directory.path}/$name');
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'format': _channelFileFormat,
        'version': _channelFileVersion,
        'exported': now.toUtc().toIso8601String(),
        // The channels name every show and movie they use; the app matches
        // by those when the servers are not the same.
        'titles': <String, Object?>{},
        'channels': channels,
        'hub': {'rev': store.rev, 'playout': playout},
      }),
      flush: true,
    );
    await temp.rename(file.path);
    await _prune();
    return file;
  }

  Future<bool> _sameChannels(File backup, List<Object?> channels) async {
    try {
      final json = jsonDecode(await backup.readAsString());
      return json is Map && jsonEncode(json['channels']) == jsonEncode(channels);
    } catch (_) {
      return false;
    }
  }

  Future<void> _prune() async {
    final backups = await list();
    for (final old in backups.skip(keep)) {
      try {
        await old.delete();
      } catch (e) {
        stderr.writeln('plezy-hub: could not delete old backup ${old.path}: $e');
      }
    }
  }

  static String _name(File file) => file.uri.pathSegments.last;

  static String _date(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}
