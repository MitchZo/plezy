/// Rows, labels and choice dialogs shared by the channel editing screens,
/// built for the remote: every row is one focus stop.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../focus/focusable_text_field.dart';
import '../../focus/focusable_wrapper.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/dialogs.dart';
import 'default_focus.dart';

/// A page of the channel screens: a title bar over [body], with the remote's
/// Back button (and Escape) closing the page like every other Plezy screen.
/// [onBack], when given, runs instead of closing, for the remote's Back and
/// the system back gesture alike. The rule on every channel screen: Back
/// keeps what was changed, like Done; only the channel editor itself asks
/// before saving.
class EditorPage extends StatelessWidget {
  const EditorPage({super.key, required this.title, required this.body, this.onBack});

  final String title;
  final Widget body;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final back = onBack;
    final page = Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) =>
          back == null ? handleBackKeyNavigation(context, event) : handleBackKeyAction(event, back),
      // Always something focused, so Select and Back work from the start.
      child: DefaultFocus(
        child: Scaffold(
          appBar: AppBar(title: Text(title)),
          body: body,
        ),
      ),
    );
    if (back == null) return page;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: page,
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

/// Multiple-choice lists longer than this open full screen, with a filter.
const longChoiceList = 12;

/// Single-choice lists (which close as soon as one is picked) open full
/// screen only past this many, so hours or days of a month stay a dialog.
const longSingleChoiceList = 40;

/// A list of options to choose from. Returns the chosen values (one, unless
/// [multiple]), or null when dismissed. With [multiple], Done (the first
/// row, with a count) confirms, and Choose all / Clear are offered.
///
/// A short list is a dialog. A long one (more than [longChoiceList] options
/// to tick, more than [longSingleChoiceList] to pick one from, or with
/// [fullScreen] or [sectionOf]) opens as a page with a filter at the top;
/// there, Back keeps a multiple choice like Done. [sectionOf] puts options
/// under headings (give the options already in that order), and [hint] adds
/// a line of explanation.
Future<Set<T>?> showChoiceDialog<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required Set<T> selected,
  bool multiple = false,
  String? Function(T value)? sectionOf,
  String? hint,
  bool fullScreen = false,
}) {
  final long = options.length > (multiple ? longChoiceList : longSingleChoiceList);
  if (fullScreen || sectionOf != null || long) {
    return Navigator.of(context).push<Set<T>>(
      MaterialPageRoute(
        builder: (_) => _ChoiceListPage<T>(
          title: title,
          options: options,
          initial: selected,
          multiple: multiple,
          sectionOf: sectionOf,
          hint: hint,
        ),
      ),
    );
  }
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
    final vc = t.virtualChannels;
    final dialog = AlertDialog(
      title: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .start,
        children: [
          Text(widget.title),
          if (widget.multiple)
            SettingRow(
              title: vc.done,
              value: vc.chosenOfTotal(n: _selected.length, total: widget.options.length),
              icon: Symbols.check_rounded,
              emphasized: true,
              autofocus: true,
              onSelect: () => Navigator.of(context).pop(_selected),
            ),
        ],
      ),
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
                  autofocus: !widget.multiple && index == 0,
                  onSelect: () => _toggle(value),
                ),
            ],
          ),
        ),
      ),
    );
    if (!widget.multiple) return dialog;
    // Match the full-screen picker: Back commits the selection to the editor.
    return PopScope<Set<T>>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_selected);
      },
      child: dialog,
    );
  }
}

/// A long [showChoiceDialog] list as a page: a filter, then (for a multiple
/// choice) Done with a count, Choose all and Clear, then the options.
class _ChoiceListPage<T> extends StatefulWidget {
  const _ChoiceListPage({
    required this.title,
    required this.options,
    required this.initial,
    required this.multiple,
    this.sectionOf,
    this.hint,
  });

  final String title;
  final List<(T, String)> options;
  final Set<T> initial;
  final bool multiple;
  final String? Function(T value)? sectionOf;
  final String? hint;

  @override
  State<_ChoiceListPage<T>> createState() => _ChoiceListPageState<T>();
}

class _ChoiceListPageState<T> extends State<_ChoiceListPage<T>> {
  late final Set<T> _selected = {...widget.initial};
  final _filter = TextEditingController();

  @override
  void initState() {
    super.initState();
    _filter.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop<Set<T>>(widget.multiple ? _selected : null);

  void _toggle(T value) {
    if (!widget.multiple) {
      Navigator.of(context).pop<Set<T>>({value});
      return;
    }
    setState(() => _selected.contains(value) ? _selected.remove(value) : _selected.add(value));
  }

  /// The options the filter lets through, by label or section, ignoring case.
  List<(T, String)> get _visible {
    final query = _filter.text.trim().toLowerCase();
    if (query.isEmpty) return widget.options;
    return [
      for (final option in widget.options)
        if (option.$2.toLowerCase().contains(query) ||
            (widget.sectionOf?.call(option.$1)?.toLowerCase().contains(query) ?? false))
          option,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final visible = _visible;
    final filtered = visible.length != widget.options.length;
    // Rows: section headings where the section changes, then each option.
    final rows = <Object>[];
    String? section;
    for (final option in visible) {
      final next = widget.sectionOf?.call(option.$1);
      if (next != null && next != section) rows.add(next);
      section = next;
      rows.add(option);
    }
    return EditorPage(
        title: widget.title,
        onBack: _close,
        body: Column(
          children: [
            if (widget.hint case final hint?)
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 12, 40, 0),
                child: Align(
                  alignment: .centerLeft,
                  child: Text(hint, style: TextStyle(color: tokens(context).textMuted)),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(40, 12, 40, 4),
              child: FocusableTextField(
                controller: _filter,
                decoration: InputDecoration(
                  labelText: vc.filterList,
                  prefixIcon: const Icon(Symbols.search_rounded),
                ),
              ),
            ),
            if (widget.multiple)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    SettingRow(
                      title: vc.done,
                      value: vc.chosenOfTotal(n: _selected.length, total: widget.options.length),
                      icon: Symbols.check_rounded,
                      emphasized: true,
                      autofocus: true,
                      onSelect: _close,
                    ),
                    SettingRow(
                      title: filtered ? vc.chooseAllShown(n: visible.length) : vc.chooseAll,
                      icon: Symbols.done_all_rounded,
                      onSelect: () => setState(() => _selected.addAll(visible.map((o) => o.$1))),
                    ),
                    SettingRow(
                      title: filtered ? vc.clearShown : vc.clearChoices,
                      icon: Symbols.remove_done_rounded,
                      onSelect: () => setState(() => _selected.removeAll(visible.map((o) => o.$1))),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: rows.isEmpty
                  ? Center(child: Text(vc.nothingMatchesFilter))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                      itemCount: rows.length,
                      itemBuilder: (context, index) => switch (rows[index]) {
                        final String heading => SectionLabel(heading),
                        final (T, String) option => SettingRow(
                          title: option.$2,
                          icon: _selected.contains(option.$1) ? Symbols.check_rounded : null,
                          autofocus: !widget.multiple && index == 0,
                          onSelect: () => _toggle(option.$1),
                        ),
                        _ => const SizedBox.shrink(),
                      },
                    ),
            ),
          ],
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
