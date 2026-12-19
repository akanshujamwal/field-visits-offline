import 'package:flutter/material.dart';

import '../models/visit.dart';

/// Small pill that says, in words and colour, whether a visit is on the server.
class SyncBadge extends StatelessWidget {
  const SyncBadge({super.key, required this.status});

  final SyncStatus status;

  @override
  Widget build(BuildContext context) {
    final (label, icon, color) = switch (status) {
      SyncStatus.synced => ('Synced', Icons.cloud_done, Colors.green.shade700),
      SyncStatus.syncing => ('Syncing', Icons.sync, Colors.blue.shade700),
      SyncStatus.pending => ('Saved on phone', Icons.phone_android, Colors.grey.shade700),
      SyncStatus.failed => ('Will retry', Icons.cloud_off, Colors.orange.shade800),
    };
    return Semantics(
      label: 'Sync status: $label',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 12, color: color, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}
