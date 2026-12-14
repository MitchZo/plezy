/// Rows, labels and choice dialogs shared by the channel editing screens,
/// built for the remote: every row is one focus stop.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../focus/focusable_wrapper.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/dialogs.dart';

/// A page of the channel screens: a title bar over [body], with the remote's
/// Back button (and Escape) closing the page like every other Plezy screen.
/// [onBack], when given, runs instead of closing, e.g. to ask about unsaved
/// changes.
class EditorPage extends StatelessWidget {
  const EditorPage({super.key, required this.title, required this.body, this.onBack});

  final String title;
  final Widget body;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        final back = onBack;
        return back == null ? handleBackKeyNavigation(context, event) : handleBackKeyAction(event, back);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: body,
      ),
    );
  }
}

/// A muted heading over a group of rows.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: tokens(context).textMuted)),
  );
}

/// One focusable editor row: a title, an optional current value, and an
/// action on select.
class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.title,
    required this.onSelect,
    this.value,
    this.subtitle,
    this.icon,
    this.autofocus = false,
    this.emphasized = false,
    this.destructive = false,
  });

  final String title;
  final String? value;

  /// A muted line under [title] that explains the choice.
  final String? subtitle;
  final IconData? icon;
  final VoidCallback onSelect;
  final bool autofocus;
  final bool emphasized;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = destructive ? theme.colorScheme.error : null;
    return FocusableWrapper(
      autofocus: autofocus,
      autoScroll: true,
      useBackgroundFocus: true,
      disableScale: true,
      onSelect: onSelect,
      semanticLabel: [title, ?subtitle, ?value].join(', '),
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              if (icon != null) ...[Icon(icon, color: color), const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: color,
                        fontWeight: emphasized ? .w700 : .w500,
                      ),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          subtitle!,
                          style: theme.textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted),
                        ),
                      ),
                  ],
                ),
              ),
              if (value != null)
                Flexible(
                  child: Text(
                    value!,
                    textAlign: .end,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(color: tokens(context).textMuted),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A list of options in a dialog. Returns the chosen values (one, unless
/// [multiple]), or null when dismissed. With [multiple], a Done row confirms.
Future<Set<T>?> showChoiceDialog<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required Set<T> selected,
  bool multiple = false,
}) {
  return showScopedDialog<Set<T>>(
    context: context,
    builder: (dialogContext) => _ChoiceDialog<T>(title: title, options: options, initial: selected, multiple: multiple),
  );
}

class _ChoiceDialog<T> extends StatefulWidget {
  const _ChoiceDialog({required this.title, required this.options, required this.initial, required this.multiple});

  final String title;
  final List<(T, String)> options;
  final Set<T> initial;
  final bool multiple;

  @override
  State<_ChoiceDialog<T>> createState() => _ChoiceDialogState<T>();
}

class _ChoiceDialogState<T> extends State<_ChoiceDialog<T>> {
  late final Set<T> _selected = {...widget.initial};

  void _toggle(T value) {
    if (!widget.multiple) {
      Navigator.of(context).pop({value});
      return;
    }
    setState(() => _selected.contains(value) ? _selected.remove(value) : _selected.add(value));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: .min,
            children: [
              for (final (index, (value, label)) in widget.options.indexed)
                SettingRow(
                  title: label,
                  icon: _selected.contains(value) ? Symbols.check_rounded : null,
                  autofocus: index == 0,
                  onSelect: () => _toggle(value),
                ),
              if (widget.multiple)
                SettingRow(
                  title: t.virtualChannels.done,
                  emphasized: true,
                  onSelect: () => Navigator.of(context).pop(_selected),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A large choice card, e.g. one kind of channel: an icon, a title and a
/// line explaining it. [selected] draws it filled.
class ChoiceTile extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onSelect,
    this.selected = false,
    this.autofocus = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onSelect;
  final bool selected;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = selected ? scheme.onPrimary : null;
    return FocusableWrapper(
      autofocus: autofocus,
      autoScroll: true,
      onSelect: onSelect,
      semanticLabel: '$title, $subtitle',
      child: Material(
        color: selected ? scheme.primary : scheme.surfaceContainerHigh,
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        clipBehavior: .antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              crossAxisAlignment: .start,
              children: [
                Icon(icon, size: 30, color: foreground),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: .w600, color: foreground),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: selected ? foreground?.withValues(alpha: 0.75) : tokens(context).textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
