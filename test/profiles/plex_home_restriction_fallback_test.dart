import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/models/plex/plex_restriction.dart';
import 'package:plezy/services/plex_auth_service.dart';
import 'package:plezy/utils/media_server_http_client.dart';

Map<String, dynamic> _user(int id, {required bool restricted, String? restrictionProfile, bool admin = false}) => {
  'id': id,
  'uuid': id.toRadixString(16).padLeft(16, '0'),
  'title': 'User $id',
  'thumb': '',
  'hasPassword': false,
  'restricted': restricted,
  'admin': admin,
  'guest': false,
  'protected': false,
  'restrictionProfile': ?restrictionProfile,
};

const _usersXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<MediaContainer friendlyName="myPlex" totalSize="1" size="1">
  <User id="11" restricted="1" home="1" filterMovies="contentRating=G" filterTelevision="contentRating=TV-Y%2CTV-G" />
</MediaContainer>
''';

void main() {
  late List<String> requestedPaths;

  PlexAuthService authServing(List<Map<String, dynamic>> users, {http.Response? usersEndpoint}) {
    requestedPaths = [];
    final client = MediaServerHttpClient(
      client: MockClient((request) async {
        requestedPaths.add('${request.url.host}${request.url.path}');
        return switch (request.url.path) {
          '/api/v2/home/users' => http.Response(
            jsonEncode({'id': 1, 'name': 'Home', 'users': users}),
            200,
            headers: {'content-type': 'application/json'},
          ),
          '/api/users' => usersEndpoint ?? http.Response(_usersXml, 200, headers: {'content-type': 'application/xml'}),
          _ => http.Response('not found', 404),
        };
      }),
    );
    addTearDown(client.close);
    return PlexAuthService.forTesting(http: client);
  }

  test('uses restrictionProfile from the listing and skips the older users endpoint', () async {
    final auth = authServing([
      _user(1, restricted: false, admin: true),
      _user(11, restricted: true, restrictionProfile: 'teen'),
    ]);

    final home = await auth.getHomeUsers('token');

    expect(home.users.map((u) => u.restrictionLevel), [PlexRestrictionLevel.none, PlexRestrictionLevel.teen]);
    expect(requestedPaths, ['clients.plex.tv/api/v2/home/users']);
  });

  test('skips the older users endpoint when no user is restricted', () async {
    final auth = authServing([_user(1, restricted: false, admin: true)]);

    await auth.getHomeUsers('token');

    expect(requestedPaths, ['clients.plex.tv/api/v2/home/users']);
  });

  test('derives the level from the older users endpoint filter when the field is absent', () async {
    final auth = authServing([
      _user(1, restricted: false, admin: true),
      _user(11, restricted: true),
      _user(12, restricted: true),
    ]);

    final home = await auth.getHomeUsers('token');

    expect(requestedPaths, ['clients.plex.tv/api/v2/home/users', 'plex.tv/api/users']);
    expect(home.users.map((u) => u.restrictionLevel), [
      PlexRestrictionLevel.none,
      PlexRestrictionLevel.youngerKid,
      PlexRestrictionLevel.olderKid,
    ]);
    expect(home.users[1].restrictionProfile, PlexRestrictionProfile.littleKid);
  });

  test('a restrictionProfile in the listing wins over the filter when the fallback runs for another user', () async {
    final auth = authServing([_user(11, restricted: true, restrictionProfile: 'teen'), _user(12, restricted: true)]);

    final home = await auth.getHomeUsers('token');

    expect(requestedPaths, contains('plex.tv/api/users'));
    expect(home.users.map((u) => u.restrictionLevel), [PlexRestrictionLevel.teen, PlexRestrictionLevel.olderKid]);
  });

  test('a failing older users endpoint leaves restricted users at older kid', () async {
    final auth = authServing([_user(11, restricted: true)], usersEndpoint: http.Response('boom', 500));

    final home = await auth.getHomeUsers('token');

    expect(home.users.single.restrictionLevel, PlexRestrictionLevel.olderKid);
  });

  test('a malformed older users response leaves restricted users at older kid', () async {
    final auth = authServing([
      _user(11, restricted: true),
    ], usersEndpoint: http.Response('<MediaContainer', 200, headers: {'content-type': 'application/xml'}));

    final home = await auth.getHomeUsers('token');

    expect(home.users.single.restrictionLevel, PlexRestrictionLevel.olderKid);
  });
}
