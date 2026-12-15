/// Choosing between copies of the same show or movie on different servers:
/// a server on the local network first, then the best picture, or, with
/// [CopyGoal.quickStart], the copy a server away from home can send as it is.
library;

import 'dart:io';

import '../media/media_item.dart';
import '../media/media_server_client.dart';
import '../media/media_version.dart';
import '../services/jellyfin_client.dart';
import '../services/plex_client.dart';

/// Whether [client] is reached over the local network (a private address,
/// a LAN name, or a Plex local connection), going by the address it is using
/// right now.
bool isLocalServer(MediaServerClient client) {
  final url = serverUrlOf(client);
  if (url == null) return false;
  final host = Uri.tryParse(url)?.host.toLowerCase();
  return host != null && isLocalNetworkHost(host);
}

/// The address [client] is using right now, or null when unknown.
String? serverUrlOf(MediaServerClient client) => switch (client) {
  final PlexClient plex => plex.config.baseUrl,
  final JellyfinClient jellyfin => jellyfin.connection.baseUrl,
  _ => null,
};

/// Whether [host] names a machine on the local network: a private, link-local
/// or loopback address, a bare or LAN-only name, or a Plex `plex.direct` name
/// that encodes a private address (`192-168-1-5.<hash>.plex.direct`).
bool isLocalNetworkHost(String host) {
  final bare = host.startsWith('[') && host.endsWith(']') ? host.substring(1, host.length - 1) : host;
  if (bare.isEmpty) return false;
  final address = InternetAddress.tryParse(bare);
  if (address != null) return _isPrivateAddress(address);
  if (bare.endsWith('.plex.direct')) {
    final encoded = InternetAddress.tryParse(bare.split('.').first.replaceAll('-', '.'));
    return encoded != null && _isPrivateAddress(encoded);
  }
  if (bare == 'localhost' || !bare.contains('.')) return true;
  return bare.endsWith('.local') || bare.endsWith('.lan') || bare.endsWith('.home.arpa') || bare.endsWith('.internal');
}

bool _isPrivateAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    final a = bytes[0];
    final b = bytes[1];
    return a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
  }
  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    return address.isLoopback || (bytes[0] & 0xfe) == 0xfc || (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80);
  }
  return false;
}

/// The picture quality of [item]'s best version, as one comparable number:
/// height first, then bitrate. 0 when the server did not say.
int itemQuality(MediaItem item) {
  var best = 0;
  for (final version in item.mediaVersions ?? const []) {
    final height = version.height ?? _heightFor(version.videoResolution) ?? 0;
    final bitrate = (version.bitrate ?? 0).clamp(0, 999999);
    final score = height * 1000000 + bitrate;
    if (score > best) best = score;
  }
  return best;
}

int? _heightFor(String? resolution) => switch (resolution?.toLowerCase()) {
  null => null,
  '4k' || '2160' => 2160,
  '1080' => 1080,
  '720' => 720,
  '576' => 576,
  '480' || 'sd' => 480,
  final other => int.tryParse(other),
};

/// The picture quality of a copy of a show, from its episodes: the median of
/// [itemQuality], so a few odd files do not decide it.
int copyQuality(List<MediaItem> episodes) {
  if (episodes.isEmpty) return 0;
  final scores = [for (final episode in episodes) itemQuality(episode)]..sort();
  return scores[scores.length ~/ 2];
}

/// What decides between copies on servers away from home (a copy on the local
/// network always comes first, and among those the best picture wins).
enum CopyGoal {
  /// The best picture.
  bestPicture,

  /// The copy most likely to play without the server converting it, so
  /// channels start sooner: the smallest stream that is still HD.
  quickStart,
}

/// The version of [item] most likely to stream without conversion from a
/// server away from home: of the versions at 720p or more (all of them when
/// none is), the one with the lowest bitrate. Null when no version gives a
/// bitrate, or there is no choice to make.
({int index, MediaVersion version})? quickStartVersion(MediaItem item) {
  final versions = item.mediaVersions ?? const <MediaVersion>[];
  if (versions.isEmpty) return null;
  final indexed = [for (var i = 0; i < versions.length; i++) (index: i, version: versions[i])];
  final hd = [for (final v in indexed) if ((v.version.height ?? _heightFor(v.version.videoResolution) ?? 0) >= 720) v];
  ({int index, MediaVersion version})? best;
  for (final candidate in hd.isNotEmpty ? hd : indexed) {
    final bitrate = candidate.version.bitrate;
    if (bitrate == null || bitrate <= 0) continue;
    if (best == null || bitrate < best.version.bitrate!) best = candidate;
  }
  return best;
}

/// How heavy [item] is to stream with [CopyGoal.quickStart]: the bitrate of
/// its [quickStartVersion], or a very large number when unknown.
int streamCost(MediaItem item) => quickStartVersion(item)?.version.bitrate ?? _unknownCost;

const _unknownCost = 1 << 40;

/// A copy of a show: the show on one server and its episodes there.
typedef ShowCopy = ({MediaItem show, List<MediaItem> episodes, bool local});

/// The copy of a show to air. Copies on the local network come first; among
/// those left, any copy missing more than a tenth of the episodes another copy
/// has is passed over, and then the best picture wins, or, with
/// [CopyGoal.quickStart] and only servers away from home to choose from, the
/// lightest stream. Ties keep list order.
ShowCopy? preferredShowCopy(List<ShowCopy> copies, {CopyGoal goal = CopyGoal.bestPicture}) {
  if (copies.isEmpty) return null;
  final local = [for (final copy in copies) if (copy.local) copy];
  final pool = local.isNotEmpty ? local : copies;
  final most = pool.map((c) => c.episodes.length).reduce((a, b) => a > b ? a : b);
  final complete = [for (final copy in pool) if (copy.episodes.length * 10 >= most * 9) copy];
  if (goal == CopyGoal.quickStart && local.isEmpty) {
    ShowCopy? lightest;
    var lightestCost = 0;
    for (final copy in complete) {
      final cost = _medianCost(copy.episodes);
      if (lightest == null || cost < lightestCost) {
        lightest = copy;
        lightestCost = cost;
      }
    }
    return lightest;
  }
  ShowCopy? best;
  var bestQuality = -1;
  for (final copy in complete) {
    final quality = copyQuality(copy.episodes);
    if (quality > bestQuality) {
      best = copy;
      bestQuality = quality;
    }
  }
  return best;
}

int _medianCost(List<MediaItem> episodes) {
  if (episodes.isEmpty) return _unknownCost;
  final costs = [for (final episode in episodes) streamCost(episode)]..sort();
  return costs[costs.length ~/ 2];
}

/// Whether [candidate] should replace [current] as the copy of a movie (or a
/// show, with no episodes to compare): local first, then the better picture,
/// or, with [CopyGoal.quickStart] between servers away from home, the lighter
/// stream.
bool isPreferredCopy(
  MediaItem candidate, {
  required bool candidateLocal,
  required MediaItem current,
  required bool currentLocal,
  CopyGoal goal = CopyGoal.bestPicture,
}) {
  if (candidateLocal != currentLocal) return candidateLocal;
  if (goal == CopyGoal.quickStart && !candidateLocal) return streamCost(candidate) < streamCost(current);
  return itemQuality(candidate) > itemQuality(current);
}
