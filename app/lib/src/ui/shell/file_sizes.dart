import 'package:intl/intl.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';

/// [bytes] in megabytes, or in gigabytes from 1000 MB, with one decimal.
String fileSize(AppLocalizations l10n, int bytes) {
  final number = NumberFormat.decimalPatternDigits(
    locale: l10n.localeName,
    decimalDigits: 1,
  );
  final megabytes = bytes / 1e6;
  return megabytes < 1000
      ? l10n.sizeMegabytes(number.format(megabytes))
      : l10n.sizeGigabytes(number.format(megabytes / 1000));
}
