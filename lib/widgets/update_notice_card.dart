import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_version.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import 'mindsync_widgets.dart';

/// Shows in Settings when the server has a newer build than the one running.
/// Shows nothing when this build is current or the check failed.
class UpdateNoticeCard extends StatelessWidget {
  const UpdateNoticeCard({super.key, required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final update = store.availableUpdate;
    if (update == null) return const SizedBox.shrink();
    final c = context.msColors;
    final url = update.downloadUrl;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: MindSyncCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.system_update_alt_rounded, color: c.blue, size: 20),
                const SizedBox(width: 8),
                Text(
                  'Update available',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: c.label,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'MindSync ${update.version} is ready. You have $kAppVersion. '
              'Install the new version for the latest features and fixes.',
              style: TextStyle(fontSize: 13, color: c.secondaryLabel, height: 1.35),
            ),
            const SizedBox(height: 12),
            if (url != null)
              PrimaryButton(
                icon: Icons.download_rounded,
                label: 'Download ${update.version}',
                onPressed: () => launchUrl(
                  Uri.parse(url),
                  mode: LaunchMode.externalApplication,
                ),
              )
            else
              Text(
                'Ask for the new installer, then install it over this one.',
                style: TextStyle(fontSize: 13, color: c.secondaryLabel, height: 1.35),
              ),
          ],
        ),
      ),
    );
  }
}
