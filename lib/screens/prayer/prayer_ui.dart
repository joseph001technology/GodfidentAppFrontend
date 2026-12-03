import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../models/prayer.dart';

/// Small helpers shared by the "Other people’s prayers" screens, so the
/// answered / unanswered look is identical in the list and on the detail page.

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "2026-03-12T09:30:00Z" -> "12 Mar 2026" (empty if it cannot be read).
String prayerDate(String? iso) {
  final d = DateTime.tryParse(iso ?? '')?.toLocal();
  if (d == null) return '';
  return '${d.day} ${_months[d.month - 1]} ${d.year}';
}

String initialOf(String name) {
  final t = name.trim();
  return t.isEmpty ? '?' : String.fromCharCode(t.runes.first).toUpperCase();
}

/// The colour that means "answered" vs "still waiting" everywhere.
Color statusColor(Prayer p) => p.isAnswered ? AppTheme.emerald : AppTheme.goldDark;

/// Pill: ANSWERED (solid green, check) or UNANSWERED (gold outline, hourglass).
class PrayerStatusPill extends StatelessWidget {
  final Prayer prayer;
  const PrayerStatusPill({super.key, required this.prayer});

  @override
  Widget build(BuildContext context) {
    final answered = prayer.isAnswered;
    final color = statusColor(prayer);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: answered ? AppTheme.emerald : Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color, width: 1.2),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(answered ? Icons.check_circle : Icons.hourglass_top_rounded,
            size: 13, color: answered ? Colors.white : color),
        const SizedBox(width: 4),
        Text(
          answered ? 'ANSWERED' : 'UNANSWERED',
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 10,
            letterSpacing: 0.6,
            fontWeight: FontWeight.w800,
            color: answered ? Colors.white : color,
          ),
        ),
      ]),
    );
  }
}
