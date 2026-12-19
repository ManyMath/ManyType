import 'package:flutter/widgets.dart';
import 'package:manyui/manyui.dart';

/// Background and text colours for the Anytype option palette
/// (`optionColorPalette`), as (light background, light text, dark
/// background, dark text). The names are data from the object format, so
/// they map to fixed colours instead of theme roles. Each pair keeps text
/// contrast above 4.5:1.
const _optionColors = <String, (Color, Color, Color, Color)>{
  'grey': (
    Color(0xFFEBEBEB),
    Color(0xFF474747),
    Color(0xFF3A3A3A),
    Color(0xFFD6D6D6),
  ),
  'yellow': (
    Color(0xFFFBF1C7),
    Color(0xFF6B4F00),
    Color(0xFF4A3F12),
    Color(0xFFF3DA7A),
  ),
  'orange': (
    Color(0xFFFDE4CF),
    Color(0xFF853D00),
    Color(0xFF4D2E14),
    Color(0xFFF8B57A),
  ),
  'red': (
    Color(0xFFFBDCDC),
    Color(0xFF9B1C1C),
    Color(0xFF4F1F1F),
    Color(0xFFF5A3A3),
  ),
  'pink': (
    Color(0xFFFADDEE),
    Color(0xFF8E2259),
    Color(0xFF4A1E36),
    Color(0xFFF2A6CF),
  ),
  'purple': (
    Color(0xFFEBE0FA),
    Color(0xFF572C91),
    Color(0xFF362450),
    Color(0xFFCDB3F2),
  ),
  'blue': (
    Color(0xFFDCE8FB),
    Color(0xFF1B4B96),
    Color(0xFF1C3254),
    Color(0xFF9FC0F2),
  ),
  'ice': (
    Color(0xFFD6EFF7),
    Color(0xFF0D5A72),
    Color(0xFF163C48),
    Color(0xFF95D6EA),
  ),
  'teal': (
    Color(0xFFD3F1E8),
    Color(0xFF0D5F4C),
    Color(0xFF15403A),
    Color(0xFF8ED9C5),
  ),
  'lime': (
    Color(0xFFE2F4D1),
    Color(0xFF3A6512),
    Color(0xFF2B3F19),
    Color(0xFFB5E08D),
  ),
};

/// A status or tag value as a small coloured label.
class OptionBadge extends StatelessWidget {
  const OptionBadge({required this.name, this.color, super.key});

  final String name;

  /// An `optionColorPalette` name; unknown or 'default' use the muted
  /// theme colours.
  final String? color;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    final dark = theme.colors.background.computeLuminance() < 0.5;
    final colors = _optionColors[color];
    final background = colors == null
        ? theme.colors.muted
        : dark
        ? colors.$3
        : colors.$1;
    final foreground = colors == null
        ? theme.colors.mutedForeground
        : dark
        ? colors.$4
        : colors.$2;
    return MBadge(
      variant: MBadgeVariant.secondary,
      style: MBadgeStyleDelta(
        backgroundColor: background,
        foregroundColor: foreground,
        borderColor: background,
      ),
      child: Text(name),
    );
  }
}
