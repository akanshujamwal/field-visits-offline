import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/visit.dart';
import '../visits_controller.dart';
import '../widgets/sync_badge.dart';
import 'log_visit_screen.dart';

/// Screen 1: everything logged today, each with its sync state.
///
/// States it handles: loading, failed to load (with retry), empty, a list,
/// and unsynced visits left over from earlier days.
class VisitsScreen extends StatelessWidget {
  const VisitsScreen({
    super.key,
    required this.controller,
    this.showNetworkSimulator = false,
  });

  final VisitsController controller;
  final bool showNetworkSimulator;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Today's visits"),
                Text(
                  DateFormat('EEEE, d MMM').format(DateTime.now()),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            actions: [
              if (showNetworkSimulator)
                IconButton(
                  tooltip: 'Network simulator',
                  icon: const Icon(Icons.tune),
                  onPressed: () => _showSimulator(context),
                ),
            ],
          ),
          body: Column(
            children: [
              _StatusBar(controller: controller),
              if (controller.loadError != null && controller.loaded)
                _InlineError(
                  message: controller.loadError!,
                  onRetry: controller.reload,
                ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: controller.syncNow,
                  child: _buildList(context),
                ),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            key: const Key('log-visit-fab'),
            icon: const Icon(Icons.add),
            label: const Text('Log visit'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => LogVisitScreen(controller: controller),
            )),
          ),
        );
      },
    );
  }

  Widget _buildList(BuildContext context) {
    if (!controller.loaded) {
      if (controller.loadError != null) {
        return _FullScreenMessage(
          icon: Icons.error_outline,
          title: controller.loadError!,
          subtitle: 'Your visits are not deleted. Try again in a moment.',
          action: FilledButton.icon(
            key: const Key('reload-visits'),
            onPressed: controller.reload,
            icon: const Icon(Icons.refresh),
            label: const Text('Try again'),
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    final today = controller.todaysVisits;
    final earlier = controller.earlierUnsynced;
    if (today.isEmpty && earlier.isEmpty) {
      return const _FullScreenMessage(
        icon: Icons.storefront_outlined,
        title: 'No visits logged today',
        subtitle: 'Tap "Log visit" after each shop.',
      );
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        if (today.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No visits logged today yet.',
                style: TextStyle(color: Colors.grey)),
          ),
        for (final (i, v) in today.indexed) ...[
          if (i > 0) const Divider(height: 1),
          _VisitTile(visit: v),
        ],
        if (earlier.isNotEmpty) ...[
          _SectionHeader(
              'From earlier days, not synced yet (${earlier.length})'),
          for (final (i, v) in earlier.indexed) ...[
            if (i > 0) const Divider(height: 1),
            _VisitTile(visit: v, showDate: true),
          ],
        ],
      ],
    );
  }

  void _showSimulator(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Network simulator',
                    style: Theme.of(context).textTheme.titleMedium),
                const Text('Controls the fake server, for demos and testing.',
                    style: TextStyle(color: Colors.grey)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Simulate no signal'),
                  value: controller.fakeApi.offline,
                  onChanged: controller.setSimulateOffline,
                ),
                Text('Random failure rate: '
                    '${(controller.fakeApi.failureRate * 100).round()}%'),
                Slider(
                  value: controller.fakeApi.failureRate,
                  divisions: 10,
                  onChanged: controller.setFailureRate,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller});

  final VisitsController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controller.online,
      builder: (context, online, _) {
        final noSignal = !online || controller.fakeApi.offline;
        final waiting = controller.unsyncedCount;
        final String text;
        final Color color;
        final IconData icon;
        if (waiting == 0) {
          text = 'All visits synced';
          color = Colors.green.shade700;
          icon = Icons.cloud_done;
        } else if (noSignal) {
          text = 'No signal · $waiting saved on phone, will sync later';
          color = Colors.orange.shade800;
          icon = Icons.signal_cellular_off;
        } else {
          text = '$waiting waiting to sync';
          color = Colors.blue.shade700;
          icon = Icons.sync;
        }
        return Container(
          width: double.infinity,
          color: color.withValues(alpha: 0.1),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(child: Text(text, style: TextStyle(color: color))),
            ],
          ),
        );
      },
    );
  }
}

class _VisitTile extends StatelessWidget {
  const _VisitTile({required this.visit, this.showDate = false});

  final Visit visit;
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final time = (showDate ? DateFormat('d MMM, h:mm a') : DateFormat.jm())
        .format(visit.createdAt);
    final details = [
      '${visit.outcome.label} · $time',
      if (visit.note.isNotEmpty) visit.note,
      if (visit.syncStatus == SyncStatus.failed && visit.lastError != null)
        'Last try failed: ${visit.lastError} (attempt ${visit.attempts})',
    ];
    return ListTile(
      title: Text(visit.shopName,
          style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(details.join('\n'),
          maxLines: 3, overflow: TextOverflow.ellipsis),
      isThreeLine: details.length > 1,
      trailing: SyncBadge(status: visit.syncStatus),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Text(text,
          style: Theme.of(context)
              .textTheme
              .titleSmall
              ?.copyWith(color: Colors.orange.shade900)),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;
    return Material(
      color: color.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            Icon(Icons.error_outline, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(message, style: TextStyle(color: color))),
            TextButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

/// Centred message inside a ListView, so pull-to-refresh still works.
class _FullScreenMessage extends StatelessWidget {
  const _FullScreenMessage({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      children: [
        const SizedBox(height: 120),
        Icon(icon, size: 56, color: Colors.grey),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center),
        const SizedBox(height: 4),
        Text(subtitle,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.grey)),
        if (action != null) ...[
          const SizedBox(height: 16),
          Center(child: action),
        ],
      ],
    );
  }
}
