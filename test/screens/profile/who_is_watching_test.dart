import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/focus/focusable_wrapper.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/profiles/profile.dart';
import 'package:plezy/profiles/profile_avatar.dart';
import 'package:plezy/screens/profile/who_is_watching.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/widgets/app_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => LocaleSettings.setLocaleSync(AppLocale.en));

  final alex = _homeUser('alex', 'Alex', plexAdmin: true);
  final sam = _homeUser('sam', 'Sam', plexProtected: true);
  final junior = _homeUser('junior', 'Junior', plexRestricted: true);

  testWidgets('left and right move focus across the avatars and Select picks the focused user', (tester) async {
    final picked = <String>[];
    await _pump(tester, [alex, sam, junior], onPick: (profile) => picked.add(profile.id));

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.enter);

    expect(picked, ['alex', 'sam', 'junior', 'junior', 'sam']);
  });

  testWidgets('centres the heading above one row of avatars with each name beneath its avatar', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, [alex, sam, junior], onPick: (_) {});

    final screenCentre = tester.getCenter(find.byType(WhoIsWatching));
    final heading = find.text(t.profiles.whosWatching);
    expect(heading, findsOneWidget);
    expect(tester.getCenter(heading).dx, moreOrLessEquals(screenCentre.dx, epsilon: 1));

    final faces = [
      for (final user in [alex, sam, junior]) tester.getRect(_faceOf(user)),
    ];
    for (final face in faces) {
      expect(face.width, greaterThanOrEqualTo(200), reason: 'avatars read from across the room');
      expect(face.center.dy, moreOrLessEquals(faces.first.center.dy, epsilon: 1), reason: 'one horizontal row');
      expect(face.top, greaterThan(tester.getRect(heading).bottom));
    }
    expect(faces[0].center.dx, lessThan(faces[1].center.dx));
    expect(faces[1].center.dx, lessThan(faces[2].center.dx));
    expect(faces[1].center.dx, moreOrLessEquals(screenCentre.dx, epsilon: 1), reason: 'the row is centred');
    expect(faces.first.center.dy, moreOrLessEquals(screenCentre.dy, epsilon: 200), reason: 'the row sits mid-screen');

    for (final (index, user) in [alex, sam, junior].indexed) {
      final name = tester.getRect(find.text(user.displayName));
      expect(name.center.dx, moreOrLessEquals(faces[index].center.dx, epsilon: 1));
      expect(name.top, greaterThan(faces[index].bottom));
    }
  });

  testWidgets('shows no lock, PIN or kid badge on any avatar', (tester) async {
    await _pump(tester, [alex, sam, junior], onPick: (_) {});

    expect(find.byType(ProfileAvatar), findsAtLeastNWidgets(3));
    expect(find.byType(AppIcon), findsNothing);
    expect(find.byType(Icon), findsNothing);
    for (final avatar in tester.widgetList<ProfileAvatar>(find.byType(ProfileAvatar))) {
      expect(avatar.showLockBadge, isFalse);
    }
  });
}

Future<void> _pump(WidgetTester tester, List<Profile> profiles, {required ValueChanged<Profile> onPick}) async {
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        theme: monoTheme(dark: true),
        home: WhoIsWatching(profiles: profiles, avatarUrlFor: (_) => null, onPick: onPick),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _faceOf(Profile user) {
  return find.descendant(
    of: find.byType(FocusableWrapper),
    matching: find.byWidgetPredicate((widget) => widget is ProfileAvatar && widget.profile?.id == user.id),
  );
}

Profile _homeUser(
  String id,
  String name, {
  bool plexAdmin = false,
  bool plexProtected = false,
  bool plexRestricted = false,
}) {
  return Profile.plexHome(
    id: id,
    displayName: name,
    parentConnectionId: 'plex-account',
    plexHomeUserUuid: '$id-uuid',
    plexAdmin: plexAdmin,
    plexProtected: plexProtected,
    plexRestricted: plexRestricted,
    createdAt: DateTime(2026, 1, 1),
  );
}
