/// Reusable widgets-layer building blocks (no Material dependency).
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'follow_theme.dart';

const Map<ShortcutActivator, Intent> _activateShortcuts =
    <ShortcutActivator, Intent>{
      SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
    };

/// Visual variants for [FollowButton].
enum FollowButtonVariant { primary, secondary, ghost, danger, tab, tabSelected }

class _ButtonColors {
  const _ButtonColors({
    required this.background,
    required this.foreground,
    required this.border,
    required this.borderWidth,
    this.glow,
  });

  final Color background;
  final Color foreground;
  final Color border;
  final double borderWidth;
  final Color? glow;
}

/// Focusable, keyboard / remote activatable button used everywhere in the
/// follow center.
class FollowButton extends StatefulWidget {
  const FollowButton({
    super.key,
    required this.label,
    this.onPressed,
    this.variant = FollowButtonVariant.secondary,
    this.glyph,
    this.iconOnly = false,
    this.dense = false,
    this.autofocus = false,
    this.focusNode,
    this.semanticLabel,
    this.expand = false,
    this.textAlignStart = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final FollowButtonVariant variant;
  final FollowGlyph? glyph;
  final bool iconOnly;
  final bool dense;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? semanticLabel;
  final bool expand;
  final bool textAlignStart;

  @override
  State<FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends State<FollowButton> {
  bool _focused = false;
  bool _hovered = false;

  _ButtonColors _colors(FollowPalette p, bool enabled) {
    final focusGlow = p.accent.withValues(alpha: p.isDark ? 0.55 : 0.38);
    switch (widget.variant) {
      case FollowButtonVariant.primary:
        return _ButtonColors(
          background: p.accent,
          foreground: p.onAccent,
          border: _focused ? p.onAccent.withValues(alpha: 0.9) : p.accent,
          borderWidth: _focused ? 2.6 : 1.2,
          glow: _focused ? focusGlow : null,
        );
      case FollowButtonVariant.secondary:
        return _ButtonColors(
          background: _hovered
              ? p.surfaceRaised
              : p.surfaceRaised.withValues(alpha: 0.82),
          foreground: p.text,
          border: _focused ? p.accent : p.outline,
          borderWidth: _focused ? 2.4 : 1.2,
          glow: _focused ? focusGlow : null,
        );
      case FollowButtonVariant.ghost:
        return _ButtonColors(
          background: _hovered
              ? p.surfaceRaised.withValues(alpha: 0.8)
              : const Color(0x00000000),
          foreground: _hovered ? p.text : p.textMuted,
          border: _focused ? p.accent : const Color(0x00000000),
          borderWidth: _focused ? 2.4 : 1.2,
          glow: _focused ? focusGlow : null,
        );
      case FollowButtonVariant.danger:
        return _ButtonColors(
          background: p.dangerSoft,
          foreground: p.danger,
          border: _focused ? p.danger : p.danger.withValues(alpha: 0.35),
          borderWidth: _focused ? 2.4 : 1.2,
          glow: _focused ? p.danger.withValues(alpha: 0.4) : null,
        );
      case FollowButtonVariant.tab:
        return _ButtonColors(
          background: _hovered
              ? p.surfaceRaised.withValues(alpha: 0.8)
              : const Color(0x00000000),
          foreground: _hovered ? p.text : p.textMuted,
          border: _focused ? p.accent : const Color(0x00000000),
          borderWidth: _focused ? 2.4 : 1.2,
          glow: _focused ? focusGlow : null,
        );
      case FollowButtonVariant.tabSelected:
        return _ButtonColors(
          background: p.accentSoft,
          foreground: p.accent,
          border: _focused ? p.accent : p.accent.withValues(alpha: 0.55),
          borderWidth: _focused ? 2.4 : 1.2,
          glow: _focused ? focusGlow : null,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final enabled = widget.onPressed != null;
    final colors = _colors(p, enabled);
    final isTab =
        widget.variant == FollowButtonVariant.tab ||
        widget.variant == FollowButtonVariant.tabSelected;
    final radius = isTab ? 999.0 : 14.0;
    final minHeight = widget.dense
        ? (ui.tv ? 38.0 : 32.0)
        : (ui.tv ? 50.0 : 40.0);
    final fontSize = widget.dense ? ui.fs(12.5) : ui.fs(13.5);
    final glyphSize = widget.dense ? 15.0 : 17.0;

    Widget content;
    if (widget.iconOnly) {
      content = FollowGlyphView(
        glyph: widget.glyph ?? FollowGlyph.more,
        color: colors.foreground,
        size: glyphSize,
      );
    } else {
      content = Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: widget.textAlignStart
            ? MainAxisAlignment.start
            : MainAxisAlignment.center,
        children: <Widget>[
          if (widget.glyph != null) ...<Widget>[
            FollowGlyphView(
              glyph: widget.glyph!,
              color: colors.foreground,
              size: glyphSize,
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: widget.textAlignStart
                  ? TextAlign.start
                  : TextAlign.center,
              style: followTextStyle(
                size: fontSize,
                weight: FontWeight.w600,
                color: colors.foreground,
                height: 1.2,
              ),
            ),
          ),
        ],
      );
    }

    final box = Container(
      constraints: BoxConstraints(
        minHeight: minHeight,
        minWidth: widget.iconOnly ? minHeight : 0,
      ),
      padding: widget.iconOnly
          ? EdgeInsets.zero
          : EdgeInsets.symmetric(
              horizontal: widget.dense ? 10 : 14,
              vertical: widget.dense ? 6 : 8,
            ),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: colors.border, width: colors.borderWidth),
        boxShadow: colors.glow == null
            ? null
            : <BoxShadow>[
                BoxShadow(color: colors.glow!, blurRadius: 10, spreadRadius: 1),
              ],
      ),
      child: Center(widthFactor: 1, heightFactor: 1, child: content),
    );

    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.variant == FollowButtonVariant.tabSelected,
      label: widget.semanticLabel ?? (widget.iconOnly ? widget.label : null),
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        shortcuts: _activateShortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (enabled) widget.onPressed!.call();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        onShowHoverHighlight: (value) {
          if (_hovered != value) setState(() => _hovered = value);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? widget.onPressed : null,
          child: Opacity(opacity: enabled ? 1 : 0.45, child: box),
        ),
      ),
    );
  }
}

/// Custom switch row with label and description.
class FollowToggle extends StatefulWidget {
  const FollowToggle({
    super.key,
    required this.label,
    required this.description,
    required this.value,
    required this.onChanged,
    this.autofocus = false,
    this.focusNode,
  });

  final String label;
  final String description;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<FollowToggle> createState() => _FollowToggleState();
}

class _FollowToggleState extends State<FollowToggle> {
  bool _focused = false;

  void _toggle() {
    final callback = widget.onChanged;
    if (callback != null) callback(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final enabled = widget.onChanged != null;
    final glow = p.accent.withValues(alpha: p.isDark ? 0.5 : 0.32);
    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      label: widget.label,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        shortcuts: _activateShortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? _toggle : null,
          child: Opacity(
            opacity: enabled ? 1 : 0.5,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: ui.narrow ? 12 : 14,
                vertical: ui.tv ? 14 : 12,
              ),
              decoration: BoxDecoration(
                color: p.surfaceRaised.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: _focused ? p.accent : p.outline,
                  width: _focused ? 2.4 : 1.2,
                ),
                boxShadow: _focused
                    ? <BoxShadow>[
                        BoxShadow(color: glow, blurRadius: 10, spreadRadius: 1),
                      ]
                    : null,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.label,
                          style: followTextStyle(
                            size: ui.fs(14),
                            weight: FontWeight.w700,
                            color: p.text,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.description,
                          style: followTextStyle(
                            size: ui.fs(11.5),
                            color: p.textMuted,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    width: 46,
                    height: 28,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: widget.value ? p.accent : p.outlineStrong,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Align(
                      alignment: widget.value
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: widget.value ? p.onAccent : p.surface,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small pill label.
class FollowBadge extends StatelessWidget {
  const FollowBadge({
    super.key,
    required this.label,
    required this.color,
    this.background,
    this.icon,
  });

  final String label;
  final Color color;
  final Color? background;
  final FollowGlyph? icon;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background ?? color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            FollowGlyphView(glyph: icon!, color: color, size: 12),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: followTextStyle(
              size: ui.fs(11),
              weight: FontWeight.w700,
              color: color,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-width focusable option row (used in move sheets and menus).
class FollowOptionRow extends StatefulWidget {
  const FollowOptionRow({
    super.key,
    required this.label,
    this.subtitle,
    this.selected = false,
    this.onTap,
    this.autofocus = false,
    this.focusNode,
    this.leadingGlyph,
    this.trailingGlyph,
    this.semanticLabel,
  });

  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;
  final bool autofocus;
  final FocusNode? focusNode;
  final FollowGlyph? leadingGlyph;
  final FollowGlyph? trailingGlyph;
  final String? semanticLabel;

  @override
  State<FollowOptionRow> createState() => _FollowOptionRowState();
}

class _FollowOptionRowState extends State<FollowOptionRow> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final enabled = widget.onTap != null;
    final glow = p.accent.withValues(alpha: p.isDark ? 0.45 : 0.28);
    final borderColor = (widget.selected || _focused) ? p.accent : p.outline;
    final background = widget.selected
        ? p.accentSoft
        : (_hovered
              ? p.surfaceRaised
              : p.surfaceRaised.withValues(alpha: 0.55));
    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.semanticLabel ?? widget.label,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        shortcuts: _activateShortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (enabled) widget.onTap!.call();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        onShowHoverHighlight: (value) {
          if (_hovered != value) setState(() => _hovered = value);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? widget.onTap : null,
          child: Opacity(
            opacity: enabled ? 1 : 0.45,
            child: Container(
              constraints: BoxConstraints(minHeight: ui.tv ? 52 : 44),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: borderColor,
                  width: (widget.selected || _focused) ? 2.2 : 1.2,
                ),
                boxShadow: _focused
                    ? <BoxShadow>[
                        BoxShadow(color: glow, blurRadius: 10, spreadRadius: 1),
                      ]
                    : null,
              ),
              child: Row(
                children: <Widget>[
                  if (widget.leadingGlyph != null) ...<Widget>[
                    FollowGlyphView(
                      glyph: widget.leadingGlyph!,
                      color: widget.selected ? p.accent : p.textMuted,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          widget.label,
                          style: followTextStyle(
                            size: ui.fs(13.5),
                            weight: FontWeight.w600,
                            color: widget.selected ? p.accent : p.text,
                            height: 1.3,
                          ),
                        ),
                        if (widget.subtitle != null) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            widget.subtitle!,
                            style: followTextStyle(
                              size: ui.fs(11.5),
                              color: p.textMuted,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.selected)
                    FollowGlyphView(
                      glyph: FollowGlyph.check,
                      color: p.accent,
                      size: 18,
                    )
                  else if (widget.trailingGlyph != null)
                    FollowGlyphView(
                      glyph: widget.trailingGlyph!,
                      color: p.textMuted,
                      size: 16,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Text input built directly on [EditableText] so it works with or without a
/// Material ancestor.
class FollowTextField extends StatefulWidget {
  const FollowTextField({
    super.key,
    required this.controller,
    required this.focusNode,
    this.hint,
    this.prefixGlyph,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.semanticLabel,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String? hint;
  final FollowGlyph? prefixGlyph;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final String? semanticLabel;

  @override
  State<FollowTextField> createState() => _FollowTextFieldState();
}

class _FollowTextFieldState extends State<FollowTextField> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant FollowTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.focusNode.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    if (mounted && _focused != widget.focusNode.hasFocus) {
      setState(() => _focused = widget.focusNode.hasFocus);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final glow = p.accent.withValues(alpha: p.isDark ? 0.4 : 0.25);
    final showHint = widget.controller.text.isEmpty && widget.hint != null;
    final textStyle = followTextStyle(
      size: ui.fs(13.5),
      weight: FontWeight.w500,
      color: p.text,
      height: 1.3,
    );
    return Semantics(
      textField: true,
      label: widget.semanticLabel ?? widget.hint,
      child: Container(
        constraints: BoxConstraints(minHeight: ui.tv ? 48 : 40),
        decoration: BoxDecoration(
          color: p.inputBackground,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _focused ? p.accent : p.outline,
            width: _focused ? 2.0 : 1.2,
          ),
          boxShadow: _focused
              ? <BoxShadow>[
                  BoxShadow(color: glow, blurRadius: 8, spreadRadius: 1),
                ]
              : null,
        ),
        child: Row(
          children: <Widget>[
            if (widget.prefixGlyph != null)
              Padding(
                padding: const EdgeInsets.only(left: 12, right: 6),
                child: FollowGlyphView(
                  glyph: widget.prefixGlyph!,
                  color: p.textFaint,
                  size: 17,
                ),
              ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  left: widget.prefixGlyph == null ? 12 : 2,
                  right: 12,
                  top: 9,
                  bottom: 9,
                ),
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: <Widget>[
                    if (showHint)
                      IgnorePointer(
                        child: Text(
                          widget.hint!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle.copyWith(color: p.textFaint),
                        ),
                      ),
                    EditableText(
                      controller: widget.controller,
                      focusNode: widget.focusNode,
                      style: textStyle,
                      cursorColor: p.accent,
                      backgroundCursorColor: p.surface,
                      maxLines: 1,
                      minLines: 1,
                      autofocus: widget.autofocus,
                      textInputAction: TextInputAction.done,
                      keyboardType: TextInputType.text,
                      selectionColor: p.accent.withValues(alpha: 0.3),
                      scrollPadding: EdgeInsets.zero,
                      onChanged: widget.onChanged,
                      onSubmitted: widget.onSubmitted,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Simple horizontal progress bar.
class FollowProgressBar extends StatelessWidget {
  const FollowProgressBar({super.key, required this.fraction, this.height = 6});

  /// Fraction in `[0, 1]`; `null` renders an unknown / empty track.
  final double? fraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = FollowUi.of(context).palette;
    final value = fraction == null ? 0.0 : fraction!.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: Container(
        height: height,
        color: p.outline,
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: value,
          heightFactor: 1,
          child: ColoredBox(color: p.accent),
        ),
      ),
    );
  }
}
