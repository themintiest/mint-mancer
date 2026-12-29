import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/job_queue_state.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

/// The fixed 88 px rail: one entry per Workspace at the top, then Models,
/// Settings and About pinned to the bottom. Each entry shows an icon with its
/// label below.
class AppNavigationRail extends StatelessWidget {
  const AppNavigationRail({super.key});

  static const width = 88.0;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final navigation = context.read<NavigationCubit>();
    final current = context.watch<NavigationCubit>().state;
    final colors = Theme.of(context).colorScheme;
    // The running Job's progress, shown on its Workspace's entry. Only the
    // Image Workspace runs Jobs so far.
    final percent = context.select((JobQueueCubit queue) {
      final status = queue.state.running?.status;
      return status is JobRunning ? (status.fraction * 100).floor() : null;
    });
    return Container(
      key: const ValueKey('navigation-rail'),
      width: width,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(right: BorderSide(color: colors.outlineVariant)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        spacing: 4,
        children: [
          _RailEntry(
            icon: Icons.image_outlined,
            selectedIcon: Icons.image,
            label: l10n.navImage,
            selected: current == const WorkspaceDestination(WorkspaceId.image),
            onTap: () => navigation.showWorkspace(WorkspaceId.image),
            badge: percent == null ? null : l10n.progressPercent(percent),
          ),
          const Spacer(),
          _RailEntry(
            icon: Icons.auto_awesome_outlined,
            selectedIcon: Icons.auto_awesome,
            label: l10n.navModels,
            selected: current is ModelsDestination,
            onTap: navigation.showModels,
          ),
          _RailEntry(
            icon: Icons.settings_outlined,
            selectedIcon: Icons.settings,
            label: l10n.navSettings,
            selected: current is SettingsDestination,
            onTap: navigation.showSettings,
          ),
          _RailEntry(
            icon: Icons.info_outline,
            selectedIcon: Icons.info,
            label: l10n.navAbout,
            selected: current is AboutDestination,
            onTap: navigation.showAbout,
          ),
        ],
      ),
    );
  }
}

class _RailEntry extends StatelessWidget {
  const _RailEntry({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// A short status on the icon, such as a running Job's percentage.
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: selected ? colors.onSurface : colors.onSurfaceVariant,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
    return MergeSemantics(
      child: Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: AppNavigationRail.width - 8,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                spacing: 4,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: 56,
                    height: 32,
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: selected
                          ? colors.secondaryContainer
                          : Colors.transparent,
                    ),
                    child: Badge(
                      isLabelVisible: badge != null,
                      label: Text(badge ?? ''),
                      backgroundColor: colors.primary,
                      textColor: colors.onPrimary,
                      offset: const Offset(12, -6),
                      child: Icon(
                        selected ? selectedIcon : icon,
                        color: selected
                            ? colors.onSecondaryContainer
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Text(
                    label,
                    style: labelStyle,
                    textAlign: TextAlign.center,
                    maxLines: 2,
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
