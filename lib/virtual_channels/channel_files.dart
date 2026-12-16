/// Files the channels keep on this TV.
///
/// They live in the Caches folder: on Apple TV it is the only folder an app
/// may keep files in, and its preferences are limited to about 1 MB (past
/// that, tvOS ends the app). The system may empty Caches when the TV runs
/// low on space, so nothing kept here is the only copy: the channel hub has
/// the channels and their playout, and the servers have the lineups.
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/app_logger.dart';

class ChannelFiles {
  ChannelFiles({Future<Directory> Function()? root}) : _root = root ?? _defaultRoot;

  final Future<Directory> Function() _root;
  Future<Directory?>? _dir;

  static Future<Directory> _defaultRoot() async =>
      Directory(p.join((await getApplicationCacheDirectory()).path, 'virtual_channels'));

  /// The folder, or null when this device offers none (then every read
  /// finds nothing and every write reports failure, once logged).
  Future<Directory?> _folder() => _dir ??= () async {
    try {
      final dir = await _root();
      await dir.create(recursive: true);
      return dir;
    } on MissingPluginException {
      // No platform folder at all (tests, or a platform without one).
      appLogger.d('Virtual channels: no folder for cached files here; using preferences instead');
      return null;
    } catch (e) {
      appLogger.w('Virtual channels: no folder for cached files; using preferences instead', error: e);
      return null;
    }
  }();

  static final _safeName = RegExp(r'^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$');

  Future<File?> _file(String name) async {
    if (!_safeName.hasMatch(name) || name.split('/').contains('..')) {
      throw ArgumentError.value(name, 'name', 'not a safe file name');
    }
    final dir = await _folder();
    return dir == null ? null : File(p.joinAll([dir.path, ...name.split('/')]));
  }

  /// [name]'s text, or null when there is no such file (or it can't be read).
  Future<String?> read(String name) async {
    try {
      final file = await _file(name);
      if (file == null || !await file.exists()) return null;
      return await file.readAsString();
    } catch (e) {
      appLogger.w('Virtual channels: could not read $name', error: e);
      return null;
    }
  }

  /// When [name] was last written, or null.
  Future<DateTime?> modified(String name) async {
    try {
      final file = await _file(name);
      if (file == null || !await file.exists()) return null;
      return await file.lastModified();
    } catch (_) {
      return null;
    }
  }

  /// Write [text] to [name] in one step (a reader never sees half a file).
  /// Returns false when it could not be written.
  Future<bool> write(String name, String text) async {
    try {
      final file = await _file(name);
      if (file == null) return false;
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.${_random.nextInt(1 << 32)}.tmp');
      await temp.writeAsString(text, flush: true);
      await temp.rename(file.path);
      return true;
    } catch (e) {
      appLogger.w('Virtual channels: could not write $name', error: e);
      return false;
    }
  }

  Future<void> delete(String name) async {
    try {
      final file = await _file(name);
      if (file != null && await file.exists()) await file.delete();
    } catch (e) {
      appLogger.d('Virtual channels: could not delete $name', error: e);
    }
  }

  /// Delete the files in [folder] not written for [olderThan], and any
  /// half-written leftovers.
  Future<void> prune(String folder, Duration olderThan) async {
    try {
      final dir = await _folder();
      if (dir == null) return;
      final target = Directory(p.joinAll([dir.path, ...folder.split('/')]));
      if (!await target.exists()) return;
      final cutoff = DateTime.now().subtract(olderThan);
      await for (final entry in target.list()) {
        if (entry is! File) continue;
        final modified = await entry.lastModified();
        final age = DateTime.now().difference(modified);
        final leftover = entry.path.endsWith('.tmp') && age > const Duration(minutes: 5);
        if (leftover || modified.isBefore(cutoff)) {
          await entry.delete();
        }
      }
    } catch (e) {
      appLogger.d('Virtual channels: could not tidy $folder', error: e);
    }
  }

  static final _random = Random();
}
