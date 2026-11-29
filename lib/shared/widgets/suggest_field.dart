import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A text field whose grey placeholder is a REAL default value.
///
/// * Empty + focused: Tab fills the suggestion. Otherwise Tab moves focus on
///   as usual, and Shift+Tab never fills.
/// * If the user filled the field and then cleared it, Tab no longer fills.
/// * On touch platforms a small "Use" chip fills it instead.
///
/// Use this only where the hint is a real default, never for example hints.
class SuggestField extends StatefulWidget {
  const SuggestField({
    super.key,
    required this.controller,
    required this.suggestion,
    this.decoration = const InputDecoration(),
    this.keyboardType,
    this.inputFormatters,
    this.textCapitalization = TextCapitalization.none,
    this.validator,
    this.onChanged,
    this.showUseChip,
    this.autofocus = false,
    this.onFieldSubmitted,
    this.textInputAction,
  });

  final TextEditingController controller;

  /// The default value. Null or empty turns the behaviour off.
  final String? suggestion;
  final InputDecoration decoration;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final TextCapitalization textCapitalization;
  final FormFieldValidator<String>? validator;
  final ValueChanged<String>? onChanged;

  /// Overrides the touch-platform check for the "Use" chip.
  final bool? showUseChip;
  final bool autofocus;
  final ValueChanged<String>? onFieldSubmitted;
  final TextInputAction? textInputAction;

  @override
  State<SuggestField> createState() => _SuggestFieldState();
}

class _SuggestFieldState extends State<SuggestField> {
  final _focus = FocusNode();
  // True once the field has held text, so an empty field after that means the
  // user cleared it on purpose.
  bool _everFilled = false;

  String get _suggestion => widget.suggestion ?? '';

  @override
  void initState() {
    super.initState();
    _everFilled = widget.controller.text.isNotEmpty;
    widget.controller.addListener(_onText);
    _focus.onKeyEvent = _onKey;
  }

  @override
  void didUpdateWidget(SuggestField old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onText);
      widget.controller.addListener(_onText);
      _everFilled = widget.controller.text.isNotEmpty;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    _focus.dispose();
    super.dispose();
  }

  void _onText() {
    if (widget.controller.text.isNotEmpty && !_everFilled) _everFilled = true;
    if (mounted) setState(() {});
  }

  bool get _canFill => _suggestion.isNotEmpty && widget.controller.text.isEmpty;

  void _fill() {
    widget.controller.value = TextEditingValue(
      text: _suggestion,
      selection: TextSelection.collapsed(offset: _suggestion.length),
    );
    widget.onChanged?.call(_suggestion);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.tab ||
        HardwareKeyboard.instance.isShiftPressed ||
        _everFilled ||
        !_canFill) {
      return KeyEventResult.ignored;
    }
    _fill();
    return KeyEventResult.handled;
  }

  bool get _chipVisible {
    if (!_canFill) return false;
    return widget.showUseChip ??
        const {
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.fuchsia
        }.contains(defaultTargetPlatform);
  }

  @override
  Widget build(BuildContext context) {
    final hasSuggestion = _suggestion.isNotEmpty;
    final hintStyle = widget.decoration.hintStyle ??
        TextStyle(color: Theme.of(context).hintColor);
    // The tree shape never changes (same Row, same slots), so the field keeps
    // its State, IME connection and error text when the chip comes and goes.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Semantics(
            hint: hasSuggestion ? 'Suggested: $_suggestion' : null,
            child: TextFormField(
              controller: widget.controller,
              focusNode: _focus,
              autofocus: widget.autofocus,
              onFieldSubmitted: widget.onFieldSubmitted,
              textInputAction: widget.textInputAction,
              keyboardType: widget.keyboardType,
              inputFormatters: widget.inputFormatters,
              textCapitalization: widget.textCapitalization,
              validator: widget.validator,
              onChanged: widget.onChanged,
              decoration: hasSuggestion
                  ? widget.decoration.copyWith(
                      hintText: null,
                      // Excluded from semantics: the Semantics hint above
                      // already announces it once.
                      hint: ExcludeSemantics(
                          child: Text(_suggestion, style: hintStyle)),
                    )
                  : widget.decoration,
            ),
          ),
        ),
        _chipVisible
            ? Padding(
                padding: const EdgeInsets.only(left: 8, top: 12),
                child: Semantics(
                  button: true,
                  label: 'Use suggested value $_suggestion',
                  excludeSemantics: true,
                  onTap: _fill,
                  child: ActionChip(
                    label: const Text('Use'),
                    onPressed: _fill,
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ],
    );
  }
}
