import 'dart:ui';

import 'package:flutter/material.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../profiles/profile.dart';
import '../../profiles/profile_avatar.dart';
import '../../theme/mono_motion.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/initials_palette.dart';
import '../../utils/layout_constants.dart';
import '../../utils/media_image_helper.dart';

class WhoIsWatching extends StatefulWidget {
  final List<Profile> profiles;
  final String? Function(String profileId) avatarUrlFor;
  final ValueChanged<Profile>? onPick;

  const WhoIsWatching({super.key, required this.profiles, required this.avatarUrlFor, required this.onPick});

  @override
  State<WhoIsWatching> createState() => _WhoIsWatchingState();
}

class _WhoIsWatchingState extends State<WhoIsWatching> {
  final Map<String, FocusNode> _focusNodes = {};
  String? _focusedId;

  @override
  void didUpdateWidget(WhoIsWatching oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = widget.profiles.map((profile) => profile.id).toSet();
    final removed = [
      for (final id in _focusNodes.keys.toList())
        if (!ids.contains(id)) _focusNodes.remove(id)!,
    ];
    if (removed.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final node in removed) {
        node.dispose();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _focusNodeFor(Profile profile) =>
      _focusNodes.putIfAbsent(profile.id, () => FocusNode(debugLabel: 'WhoIsWatching:${profile.id}'));

  @override
  Widget build(BuildContext context) {
    final scale = TvLayoutConstants.scaleOf(context);
    final colors = tokens(context);
    final profiles = widget.profiles;
    final focused = profiles.where((profile) => profile.id == _focusedId).firstOrNull ?? profiles.firstOrNull;
    final faceSize = 240 * scale;

    return ColoredBox(
      color: colors.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (focused != null)
            AnimatedSwitcher(
              duration: MonoMotion.fill(context),
              child: _Backdrop(
                key: ValueKey(focused.id),
                profile: focused,
                avatarUrl: widget.avatarUrlFor(focused.id),
                faceSize: faceSize,
                blurSigma: 40 * scale,
              ),
            ),
          ColoredBox(color: colors.bg.withValues(alpha: 0.7)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t.profiles.whosWatching,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: colors.text, fontSize: 64 * scale, fontWeight: FontWeight.w700, height: 1.35),
                ),
                SizedBox(height: 72 * scale),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (index, profile) in profiles.indexed)
                        _AvatarTile(
                          key: ValueKey(profile.id),
                          profile: profile,
                          avatarUrl: widget.avatarUrlFor(profile.id),
                          focusNode: _focusNodeFor(profile),
                          autofocus: index == 0,
                          focused: profile.id == focused?.id,
                          faceSize: faceSize,
                          gap: 80 * scale,
                          scale: scale,
                          onFocused: () => setState(() => _focusedId = profile.id),
                          onPick: widget.onPick,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AvatarTile extends StatelessWidget {
  final Profile profile;
  final String? avatarUrl;
  final FocusNode focusNode;
  final bool autofocus;
  final bool focused;
  final double faceSize;
  final double gap;
  final double scale;
  final VoidCallback onFocused;
  final ValueChanged<Profile>? onPick;

  const _AvatarTile({
    super.key,
    required this.profile,
    required this.avatarUrl,
    required this.focusNode,
    required this.autofocus,
    required this.focused,
    required this.faceSize,
    required this.gap,
    required this.scale,
    required this.onFocused,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final colors = tokens(context);
    final duration = MonoMotion.fill(context);
    final pick = onPick == null ? null : () => onPick!(profile);

    return FocusableWrapper(
      focusNode: focusNode,
      autofocus: autofocus,
      disableScale: true,
      delegateFocusBorder: true,
      semanticLabel: profile.displayName,
      onFocusChange: (hasFocus) {
        if (hasFocus) onFocused();
      },
      onSelect: pick,
      child: GestureDetector(
        onTap: pick,
        child: AnimatedOpacity(
          duration: duration,
          opacity: focused ? 1 : 0.6,
          child: SizedBox(
            width: faceSize + gap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedScale(
                  duration: duration,
                  curve: MonoMotion.standard,
                  scale: focused ? 1.12 : 1,
                  child: AnimatedContainer(
                    duration: duration,
                    curve: MonoMotion.standard,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        if (focused)
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.6),
                            offset: Offset(0, 24 * scale),
                            blurRadius: 60 * scale,
                          ),
                        BoxShadow(
                          color: focused ? colors.text : colors.text.withValues(alpha: 0),
                          spreadRadius: 5 * scale,
                        ),
                      ],
                    ),
                    child: ProfileAvatar(profile: profile, size: faceSize, avatarUrl: avatarUrl, showLockBadge: false),
                  ),
                ),
                SizedBox(height: 24 * scale),
                Text(
                  profile.displayName,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.text, fontSize: 32 * scale, fontWeight: FontWeight.w600, height: 1.35),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Backdrop extends StatelessWidget {
  final Profile profile;
  final String? avatarUrl;
  final double faceSize;
  final double blurSigma;

  const _Backdrop({
    super.key,
    required this.profile,
    required this.avatarUrl,
    required this.faceSize,
    required this.blurSigma,
  });

  @override
  Widget build(BuildContext context) {
    final override = avatarUrl;
    final thumb = override != null && override.isNotEmpty ? override : profile.avatarThumbUrl;
    final memSize = (faceSize * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipRect(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: colorForName(profile.displayName, Theme.of(context))),
            if (thumb != null && thumb.isNotEmpty)
              Image(
                image: MediaImageHelper.serverArtworkProvider(imageUrl: thumb, memWidth: memSize, memHeight: memSize),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }
}
