/// Rows, labels and choice dialogs shared by the channel editing screens,
/// built for the remote: every row is one focus stop.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/dialogs.dart';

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
    this.icon,
    this.autofocus = false,
    this.emphasized = false,
    this.destructive = false,
  });

  final String title;
  final String? value;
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
      semanticLabel: value == null ? title : '$title, $value',
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              if (icon != null) ...[Icon(icon, color: color), const SizedBox(width: 12)],
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: color,
                    fontWeight: emphasized ? .w700 : .w500,
                  ),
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
