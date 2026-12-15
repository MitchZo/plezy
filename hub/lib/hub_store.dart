/// The hub's memory: versioned JSON documents, each kept in its own file.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One stored document. A deleted one stays as a tombstone so the change feed
/// can report the deletion.
class HubDoc {
  HubDoc({required this.path, required this.rev, required this.updatedAt, required this.value, this.deleted = false});

  final String path;

  /// The hub-wide revision of the write that produced this version.
  final int rev;
  final DateTime updatedAt;
  final Object? value;
  final bool deleted;

  Map<String, Object?> toJson() => {
    'path': path,
    'rev': rev,
    'updatedAt': updatedAt.toUtc().millisecondsSinceEpoch,
    if (deleted) 'deleted': true else 'value': value,
  };

  static HubDoc fromJson(Map<String, Object?> json) => HubDoc(
    path: json['path']! as String,
    rev: (json['rev']! as num).toInt(),
    updatedAt: DateTime.fromMillisecondsSinceEpoch((json['updatedAt']! as num).toInt(), isUtc: true),
    value: json['value'],
    deleted: json['deleted'] == true,
  );
}

/// The result of a conditional write.
sealed class WriteResult {
  const WriteResult();
}

class Written extends WriteResult {
  const Written(this.doc);
  final HubDoc doc;
}

/// The document was not at the expected revision; [current] is what is
/// there now (null when it does not exist).
class Conflict extends WriteResult {
  const Conflict(this.current);
  final HubDoc? current;
}

/// What changed after a revision.
class Changes {
  const Changes({required this.rev, required this.docs, this.reset = false});

  /// The hub's latest revision.
  final int rev;

  /// Documents written or deleted after the asked revision, without values.
  final List<HubDoc> docs;

  /// The asked revision is newer than anything the hub has (its data was
  /// wiped): the caller should read everything again.
  final bool reset;
}

/// Paths are one to three segments of letters, digits, `.`, `_` and `-`,
/// e.g. `channels`, `playout/<id>`, `lineup/<hash>`.
final _pathPattern = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}(/[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}){0,2}$');

bool isValidPath(String path) => _pathPattern.hasMatch(path);

class HubStore {
  HubStore(this.directory, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// Where the documents are kept, one file each.
  final Directory directory;
  final DateTime Function() _now;

  final Map<String, HubDoc> _docs = {};
  int _rev = 0;
  final List<Completer<void>> _waiters = [];

  int get rev => _rev;

  int get count => _docs.values.where((d) => !d.deleted).length;

  /// Read every document file. Unreadable files are skipped with a warning.
  Future<void> load() async {
    await directory.create(recursive: true);
    await for (final entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final json = jsonDecode(await entity.readAsString());
        final doc = HubDoc.fromJson((json as Map).cast<String, Object?>());
        _docs[doc.path] = doc;
        if (doc.rev > _rev) _rev = doc.rev;
      } catch (e) {
        stderr.writeln('plezy-hub: skipping unreadable ${entity.path}: $e');
      }
    }
  }

  HubDoc? get(String path) {
    final doc = _docs[path];
    return doc == null || doc.deleted ? null : doc;
  }

  /// Write [value] at [path]. With [ifRev], only when the document is at that
  /// revision (0: only when it does not exist).
  Future<WriteResult> put(String path, Object? value, {int? ifRev}) async {
    final current = get(path);
    if (ifRev != null && (current?.rev ?? 0) != ifRev) return Conflict(current);
    final doc = HubDoc(path: path, rev: ++_rev, updatedAt: _now(), value: value);
    _docs[path] = doc;
    await _persist(doc);
    _wake();
    return Written(doc);
  }

  /// Delete [path], with the same [ifRev] rule as [put]. Deleting what does
  /// not exist succeeds.
  Future<WriteResult> delete(String path, {int? ifRev}) async {
    final current = get(path);
    if (ifRev != null && (current?.rev ?? 0) != ifRev) return Conflict(current);
    if (current == null) return Written(HubDoc(path: path, rev: _rev, updatedAt: _now(), value: null, deleted: true));
    final doc = HubDoc(path: path, rev: ++_rev, updatedAt: _now(), value: null, deleted: true);
    _docs[path] = doc;
    await _persist(doc);
    _wake();
    return Written(doc);
  }

  /// Documents changed after [since], waiting up to [wait] for one when
  /// there is none yet.
  Future<Changes> changes(int since, {Duration wait = Duration.zero}) async {
    if (since > _rev) return Changes(rev: _rev, docs: const [], reset: true);
    if (since == _rev && wait > Duration.zero) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future.timeout(wait, onTimeout: () {});
      _waiters.remove(waiter);
    }
    final docs = [
      for (final doc in _docs.values)
        if (doc.rev > since) doc,
    ]..sort((a, b) => a.rev.compareTo(b.rev));
    return Changes(rev: _rev, docs: docs);
  }

  void _wake() {
    for (final waiter in [..._waiters]) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
  }

  File _fileFor(String path) => File('${directory.path}/${path.replaceAll('/', '__')}.json');

  /// Write to a temporary file and rename it over the old one, so a crash
  /// mid-write never leaves half a document.
  Future<void> _persist(HubDoc doc) async {
    final file = _fileFor(doc.path);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(doc.toJson()), flush: true);
    await temp.rename(file.path);
  }
}
