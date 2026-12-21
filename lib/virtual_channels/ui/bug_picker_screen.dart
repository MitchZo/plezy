/// Choose a channel's bug: a logo from the channel hub's bugs folder, how it
/// is drawn, and which corner it sits in.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../theme/mono_tokens.dart';
import '../channel_bugs.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'channel_bug_overlay.dart';
import 'editor_widgets.dart';
import 'ztv_style.dart';

/// What the picker hands back: the bug, or null for Ztv's own.
typedef BugChoice = ({ChannelBug? bug});

/// Opens the picker; null when nothing changed.
Future<BugChoice?> pickChannelBug(BuildContext context, ChannelBug? current) =>
    Navigator.of(context).push<BugChoice>(MaterialPageRoute(builder: (_) => BugPickerScreen(current: current)));

class BugPickerScreen extends StatefulWidget {
  const BugPickerScreen({super.key, this.current});

  final ChannelBug? current;

  @override
  State<BugPickerScreen> createState() => _BugPickerScreenState();
}

class _BugPickerScreenState extends State<BugPickerScreen> {
  late String? _file = widget.current?.file;
  late BugStyle _style = widget.current?.style ?? BugStyle.asIs;
  late BugCorner _corner = widget.current?.corner ?? BugCorner.topRight;
  /// Every bug to choose from: the app's own and the hub's.
  List<String> _names = const [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final names = await context.read<VirtualChannelsProvider>().bugs.names(fresh: true);
    if (!mounted) return;
    setState(() {
      _names = ChannelBugs.ordered(names);
      _loaded = true;
    });
  }

  ChannelBug? get _choice => switch (_file) {
    final file? => ChannelBug(file: file, style: _style, corner: _corner),
    null => null,
  };

  /// Back keeps what was chosen, like every channel page.
  void _done() => Navigator.of(context).pop<BugChoice>((bug: _choice));

  void _choose(String? file) {
    setState(() => _file = file);
    _done();
  }

  String _styleLabel(BugStyle style) => switch (style) {
    BugStyle.white => t.virtualChannels.bugWhite,
    BugStyle.asIs => t.virtualChannels.bugAsIs,
  };

  String _cornerLabel(BugCorner corner) {
    final vc = t.virtualChannels;
    return switch (corner) {
      BugCorner.topRight => vc.bugTopRight,
      BugCorner.topLeft => vc.bugTopLeft,
      BugCorner.bottomRight => vc.bugBottomRight,
      BugCorner.bottomLeft => vc.bugBottomLeft,
    };
  }

  Future<void> _chooseStyle() async {
    final chosen = await showChoiceDialog<BugStyle>(
      context,
      title: t.virtualChannels.bugStyle,
      options: [for (final style in BugStyle.values) (style, _styleLabel(style))],
      selected: {_style},
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    setState(() => _style = chosen.first);
  }

  Future<void> _chooseCorner() async {
    final chosen = await showChoiceDialog<BugCorner>(
      context,
      title: t.virtualChannels.bugCorner,
      options: [for (final corner in BugCorner.values) (corner, _cornerLabel(corner))],
      selected: {_corner},
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    setState(() => _corner = chosen.first);
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final muted = Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted);
    final names = _names;
    // The chosen file is no longer on the hub: still shown, to keep or change.
    final gone = switch (_file) {
      final file? when _loaded && !names.contains(file) => file,
      _ => null,
    };
    final tiles = <Widget>[
      _BugTile(label: vc.bugZtv, chosen: _file == null, onSelect: () => _choose(null)),
      for (final name in names)
        _BugTile(
          key: ValueKey(name),
          label: ChannelBug(file: name).label,
          file: name,
          style: _style,
          chosen: _file == name,
          onSelect: () => _choose(name),
        ),
      if (gone != null)
        _BugTile(
          key: ValueKey(gone),
          label: ChannelBug(file: gone).label,
          file: gone,
          style: _style,
          chosen: true,
          onSelect: () => _choose(gone),
        ),
    ];
    return EditorPage(
      title: vc.bug,
      onBack: _done,
      body: CustomScrollView(
        slivers: [
          SliverList.list(
            children: [
              const SizedBox(height: 8),
              SettingRow(
                title: vc.bugStyle,
                value: _styleLabel(_style),
                subtitle: vc.bugStyleHint,
                icon: Symbols.contrast_rounded,
                autofocus: true,
                onSelect: () => unawaited(_chooseStyle()),
              ),
              SettingRow(
                title: vc.bugCorner,
                value: _cornerLabel(_corner),
                icon: Symbols.picture_in_picture_rounded,
                onSelect: () => unawaited(_chooseCorner()),
              ),
              SectionLabel(vc.bugChoose),
            ],
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            sliver: SliverGrid.count(
              crossAxisCount: _columns(context),
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 1.6,
              children: tiles,
            ),
          ),
          if (!_loaded)
            const SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            )
          else if (names.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(vc.bugNone, style: muted),
              ),
            ),
        ],
      ),
    );
  }

  /// As many tiles across as fit at about 170 points each.
  static int _columns(BuildContext context) {
    final fit = (MediaQuery.sizeOf(context).width / 170).floor();
    return fit < 2 ? 2 : (fit > 12 ? 12 : fit);
  }
}

/// One choice: the bug alone, drawn as it would be on a dark picture. Its
/// name is only read out (for screen readers), never shown.
class _BugTile extends StatefulWidget {
  const _BugTile({super.key, required this.label, required this.chosen, required this.onSelect, this.file, this.style});

  final String label;
  final bool chosen;
  final VoidCallback onSelect;

  /// The hub file; null for Ztv's own bug.
  final String? file;
  final BugStyle? style;

  @override
  State<_BugTile> createState() => _BugTileState();
}

class _BugTileState extends State<_BugTile> {
  BugPicture? _picture;

  @override
  void initState() {
    super.initState();
    final file = widget.file;
    if (file != null) {
      context.read<VirtualChannelsProvider>().bugs.load(file).then((picture) {
        if (mounted) setState(() => _picture = picture);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final picture = _picture;
    final Widget preview = widget.file == null
        ? Text('Ztv', style: Ztv.text(30, weight: FontWeight.w800, color: Colors.white))
        : picture == null
        ? const SizedBox.shrink()
        // Scaled down to the tile, keeping how big each bug is beside the others.
        : FittedBox(
            fit: BoxFit.scaleDown,
            child: BugImage(picture: picture, style: widget.style ?? BugStyle.asIs, scale: 0.75),
          );
    return FocusableWrapper(
      autoScroll: true,
      borderRadius: 10,
      onSelect: widget.onSelect,
      semanticLabel: widget.label,
      child: InkWell(
        canRequestFocus: false,
        onTap: widget.onSelect,
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                // A dark box, like the picture the bug sits on.
                color: const Color(0xFF202020),
                borderRadius: BorderRadius.circular(10),
                border: widget.chosen ? Border.all(color: primary, width: 3) : null,
              ),
              child: preview,
            ),
            if (widget.chosen)
              Positioned(
                top: 6,
                right: 6,
                child: Icon(Symbols.check_circle_rounded, fill: 1, size: 22, color: primary),
              ),
          ],
        ),
      ),
    );
  }
}
