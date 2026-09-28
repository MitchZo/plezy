import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/plex_auth_service.dart';
import 'package:plezy/utils/media_server_http_client.dart';
import 'package:xml/xml.dart';

final _token = Platform.environment['PLEX_TOKEN'] ?? '';
final _shownValue = RegExp(r'^(restricted|admin|guest|protected|home)$|restrict|filter', caseSensitive: false);

String _redacted(Map<String, Object?> fields) {
  final keys = fields.keys.toList()..sort();
  return keys.map((key) => _shownValue.hasMatch(key) ? '$key=${fields[key]}' : key).join(', ');
}

void main() {
  test('prints the redacted plex.tv home users listing and older users filters', () async {
    final token = _token;
    final http = MediaServerHttpClient();
    addTearDown(http.close);
    final headers = {
      'X-Plex-Token': token,
      'X-Plex-Client-Identifier': 'plezy-restriction-probe',
      'X-Plex-Product': 'Plezy',
    };

    final listing = await http.get(
      'https://clients.plex.tv/api/v2/home/users',
      headers: {...headers, 'Accept': 'application/json'},
    );
    printOnFailure('home users status ${listing.statusCode}');
    expect(listing.statusCode, 200, reason: 'home users listing status');
    final users = ((listing.data as Map<String, dynamic>)['users'] as List).cast<Map<String, dynamic>>();
    for (final (index, user) in users.indexed) {
      // ignore: avoid_print
      print('home user #$index: ${_redacted(user)}');
    }

    final legacy = await http.get('https://plex.tv/api/users', headers: {...headers, 'Accept': 'application/xml'});
    // ignore: avoid_print
    print('older users endpoint status ${legacy.statusCode}');
    if (legacy.statusCode == 200 && legacy.data is String) {
      final elements = XmlDocument.parse(legacy.data as String).findAllElements('User');
      for (final (index, element) in elements.indexed) {
        final attributes = {for (final a in element.attributes) a.localName: a.value};
        // ignore: avoid_print
        print('older user #$index: ${_redacted(attributes)}');
      }
    }

    final resolved = await PlexAuthService.forTesting(http: http).getHomeUsers(token);
    for (final (index, user) in resolved.users.indexed) {
      // ignore: avoid_print
      print('resolved home user #$index: restricted=${user.restricted} level=${user.restrictionLevel.name}');
    }
  }, skip: _token.isEmpty ? 'PLEX_TOKEN not set' : false);
}
