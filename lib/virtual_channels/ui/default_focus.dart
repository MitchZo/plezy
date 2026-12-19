/// Keeps a Ztv screen from ever having nothing focused: on a TV the remote
/// only reaches what has focus, so a screen without it ignores Select and
/// even Back.
library;

import 'dart:async';

import 'package:flutter/material.dart';

/// Wrap a screen in this. When nothing on it has focus (on opening, once its
/// content has loaded, or after the focused row went away), its first item
/// takes focus. A screen that chose its own item first keeps it.
class DefaultFocus extends StatefulWidget {
  const DefaultFocus({super.key, required this.child});

  final Widget child;

  /// The first check: late enough that a screen's own choice (an autofocus,
  /// or a focus it asks for once built) has landed and is left alone.
  static const firstCheck = Duration(milliseconds: 150);

  /// How often to check after that: content that loads later (a guide row, a
  /// list from a server) gets focus soon after it appears.
  static const checkEvery = Duration(milliseconds: 400);

  @override
  State<DefaultFocus> createState() => _DefaultFocusState();
}

class _DefaultFocusState extends State<DefaultFocus> {
  final _anchor = FocusNode(debugLabel: 'default_focus', canRequestFocus: false, skipTraversal: true);
  Timer? _first;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Not straight after the first frame: the screen's own autofocus is only
    // applied after it, and taking focus first would override it.
    _first = Timer(DefaultFocus.firstCheck, _check);
    _timer = Timer.periodic(DefaultFocus.checkEvery, (_) => _check());
  }

  @override
  void dispose() {
    _first?.cancel();
    _timer?.cancel();
    _anchor.dispose();
    super.dispose();
  }

  /// Whether nothing real has focus: none at all, only a screen's own scope,
  /// or an item whose row is gone.
  static bool _nothingFocused() {
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || focused is FocusScopeNode) return true;
    return !(focused.context?.mounted ?? false);
  }

  void _check() {
    if (!mounted) return;
    // Not under a dialog or another screen on top of this one.
    if (ModalRoute.of(context)?.isCurrent == false) return;
    if (!_nothingFocused()) return;
    _anchor.traversalDescendants.firstOrNull?.requestFocus();
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _anchor, canRequestFocus: false, skipTraversal: true, child: widget.child);
}
