import 'package:flutter/material.dart';
import '../widgets/app_toast.dart';
import '../widgets/flow_popup.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';
import '../widgets/update_notice_card.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _desktopCategory = 0; // 0: General, 1: Account, 2: Privacy and data, 3: Security

  static const _categories = [
    'General',
    'Account',
    'Privacy and data',
    'Security',
  ];

  @override
  void initState() {
    super.initState();
    // Look for a newer version each time Settings opens, not only at app start.
    widget.store.checkForUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >= 760;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        return isDesktop ? _buildDesktop(context) : _buildPhone(context);
      },
    );
  }

  Widget _buildPhone(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Settings',
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: c.label,
              letterSpacing: -0.6,
            ),
          ),
          const SizedBox(height: 16),
          UpdateNoticeCard(store: store),
          MindSyncCard(
            onTap: () => _pushSubpage(context, _PhoneAccountPage(store: store)),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: c.fill,
                  child: Icon(Icons.person_outline_rounded,
                      color: c.secondaryLabel),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        store.userEmail,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: c.label,
                        ),
                      ),
                      Text(
                        'Account',
                        style: TextStyle(fontSize: 13, color: c.secondaryLabel),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
              ],
            ),
          ),
          const SizedBox(height: 12),
          MindSyncCard(
            child: Column(
              children: [
                _SettingsRowTile(
                  iconBg: c.fill,
                  iconColor: c.secondaryLabel,
                  icon: Icons.tune_rounded,
                  title: 'Appearance',
                  trailingText: store.themeLabel,
                  onTap: () => _pushSubpage(
                    context,
                    _PhoneAppearancePage(store: store),
                  ),
                ),
                Divider(height: 1, color: c.divider),
                _SettingsRowTile(
                  iconBg: c.orange,
                  iconColor: Colors.white,
                  icon: Icons.notifications_none_rounded,
                  title: 'Notifications',
                  onTap: () => _pushSubpage(
                    context,
                    _PhoneNotificationsPage(store: store),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          MindSyncCard(
            child: Column(
              children: [
                _SettingsRowTile(
                  iconBg: c.blue,
                  iconColor: Colors.white,
                  icon: Icons.shield_outlined,
                  title: 'Security',
                  onTap: () => _pushSubpage(
                    context,
                    _PhoneSecurityPage(store: store),
                  ),
                ),
                Divider(height: 1, color: c.divider),
                _SettingsRowTile(
                  iconBg: c.green,
                  iconColor: Colors.white,
                  icon: Icons.check_rounded,
                  title: 'Always-allow rules',
                  trailingText: '${store.alwaysAllowRules.length}',
                  onTap: () => _pushSubpage(
                    context,
                    _PhoneAlwaysAllowPage(store: store),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          MindSyncCard(
            child: Column(
              children: [
                _SettingsRowTile(
                  iconBg: c.blue,
                  iconColor: Colors.white,
                  icon: Icons.lock_outline_rounded,
                  title: 'Privacy and data',
                  onTap: () => _pushSubpage(
                    context,
                    _PhonePrivacyPage(store: store),
                  ),
                ),
                Divider(height: 1, color: c.divider),
                _SettingsRowTile(
                  iconBg: c.secondaryLabel,
                  iconColor: Colors.white,
                  icon: Icons.search_rounded,
                  title: 'Search and lookups',
                  onTap: () => _pushSubpage(
                    context,
                    _PhoneSearchLookupsPage(store: store),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          MindSyncCard(
            child: _SettingsRowTile(
              iconBg: c.blue,
              iconColor: Colors.white,
              icon: Icons.arrow_upward_rounded,
              title: 'About MindSync',
              trailingText: 'Version 0.1',
              onTap: () {
                showAboutDialog(
                  context: context,
                  applicationName: 'MindSync',
                  applicationVersion: 'Version 0.1 · design preview',
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Text(
              'MindSync · design preview',
              style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
            ),
          ),
        ],
      ),
    );
  }

  void _pushSubpage(BuildContext context, Widget page) {
    openFlow<void>(context, (_) => page);
  }

  Widget _buildDesktop(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;

    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Settings',
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: c.label,
              letterSpacing: -0.6,
            ),
          ),
          const SizedBox(height: 18),
          UpdateNoticeCard(store: store),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 190,
                  child: Column(
                    children: List.generate(_categories.length, (i) {
                      final active = i == _desktopCategory;
                      return GestureDetector(
                        onTap: () => setState(() => _desktopCategory = i),
                        child: Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: active ? c.blueSelected : Colors.transparent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _categories[i],
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight:
                                  active ? FontWeight.w600 : FontWeight.w500,
                              color: active ? c.blue : c.label,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                const SizedBox(width: 26),
                Expanded(
                  child: SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 660),
                      child: _buildDesktopPanel(context, store),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopPanel(BuildContext context, MindSyncStore store) {
    switch (_desktopCategory) {
      case 1:
        return _DesktopAccountPanel(store: store);
      case 2:
        return _DesktopPrivacyPanel(store: store);
      case 3:
        return _DesktopSecurityPanel(store: store);
      default:
        return _DesktopGeneralPanel(store: store);
    }
  }
}

/// Asks for the password, makes new recovery codes, and shows them once. The old codes stop working.
Future<void> showRegenerateRecoveryCodes(BuildContext context, MindSyncStore store) async {
  final passwordCtrl = TextEditingController();
  final password = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('New recovery codes'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('The codes you have now stop working. Confirm with your password.'),
          const SizedBox(height: 12),
          TextField(
            controller: passwordCtrl,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration: const InputDecoration(hintText: 'Password'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(passwordCtrl.text),
          child: const Text('Create codes'),
        ),
      ],
    ),
  );
  passwordCtrl.dispose();
  if (password == null || password.isEmpty || !context.mounted) return;

  final error = await store.regenerateRecoveryCodes(password);
  if (!context.mounted) return;
  if (error != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
    return;
  }
  final codes = store.recoveryCode;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Your new recovery codes'),
      content: SelectableText(
        '$codes\n\nEach code works once. Save them now: they are not shown again.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Done'),
        ),
      ],
    ),
  );
  store.finishRecoveryCodes();
}

class _SettingsRowTile extends StatelessWidget {
  const _SettingsRowTile({
    required this.iconBg,
    required this.iconColor,
    required this.icon,
    required this.title,
    this.trailingText,
    required this.onTap,
  });

  final Color iconBg;
  final Color iconColor;
  final IconData icon;
  final String title;
  final String? trailingText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListTile(
      onTap: onTap,
      leading: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: iconBg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, color: iconColor, size: 17),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: c.label,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trailingText != null) ...[
            Text(
              trailingText!,
              style: TextStyle(fontSize: 14, color: c.secondaryLabel),
            ),
            const SizedBox(width: 4),
          ],
          Icon(Icons.chevron_right_rounded, color: c.secondaryLabel, size: 20),
        ],
      ),
    );
  }
}

/// Screen 45: Desktop General Settings
class _DesktopGeneralPanel extends StatelessWidget {
  const _DesktopGeneralPanel({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('THEME', uppercase: true),
        Row(
          children: [
            Expanded(
              child: _ThemeOptionCard(
                title: 'Match this computer',
                selected: store.themeMode == ThemeMode.system,
                preview: const _ThemeThumbnail(kind: 'both'),
                onTap: () => store.setThemeMode(ThemeMode.system),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ThemeOptionCard(
                title: 'Light',
                selected: store.themeMode == ThemeMode.light,
                preview: const _ThemeThumbnail(kind: 'light'),
                onTap: () => store.setThemeMode(ThemeMode.light),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ThemeOptionCard(
                title: 'Dark',
                selected: store.themeMode == ThemeMode.dark,
                preview: const _ThemeThumbnail(kind: 'dark'),
                onTap: () => store.setThemeMode(ThemeMode.dark),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        const SectionLabel('THIS COMPUTER', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              _SettingsSwitchRow(
                title: 'Start when I sign in to Windows',
                subtitle: 'Needed so remote commands reach this computer.',
                value: store.startAtSignIn,
                onChanged: (v) {
                  store.startAtSignIn = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'Keep running in the tray when I close the window',
                subtitle:
                    'Quitting takes this computer offline for remote commands.',
                value: store.keepRunningInTray,
                onChanged: (v) {
                  store.keepRunningInTray = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Quick command shortcut',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                              color: c.label,
                            ),
                          ),
                          Text(
                            'Opens a small command box from anywhere.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.secondaryLabel,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: c.fill,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text('Ctrl',
                          style: TextStyle(fontSize: 12.5, color: c.label)),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: c.fill,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text('Space',
                          style: TextStyle(fontSize: 12.5, color: c.label)),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () => store.toggleQuickCommand(true),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: c.blueSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Try',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: c.blue,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('NOTIFICATIONS', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              const _SettingsSwitchRow(
                title: 'Approval requests',
                subtitle: 'Always on. These need your decision.',
                value: true,
                onChanged: null,
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'Run finished',
                value: store.notifyRunFinished,
                onChanged: (v) {
                  store.notifyRunFinished = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'Run failed',
                value: store.notifyRunFailed,
                onChanged: (v) {
                  store.notifyRunFailed = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'File transfer finished',
                value: store.notifyFileTransferFinished,
                onChanged: (v) {
                  store.notifyFileTransferFinished = v;
                  store.refresh();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('ABOUT', uppercase: true),
        MindSyncCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const MindSyncLogoBadge(size: 32, showText: false),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('MindSync',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: c.label)),
                  Text('Version 0.1 · design preview',
                      style: TextStyle(fontSize: 12.5, color: c.secondaryLabel)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Screen 46: Desktop Account Settings
class _DesktopAccountPanel extends StatelessWidget {
  const _DesktopAccountPanel({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MindSyncCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: c.fill,
                child: Icon(Icons.person_outline_rounded,
                    color: c.secondaryLabel),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(store.userEmail,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: c.label)),
                    Text('Your data stays under your own account.',
                        style:
                            TextStyle(fontSize: 12.5, color: c.secondaryLabel)),
                  ],
                ),
              ),
              SecondaryButton(
                expanded: false,
                height: 36,
                icon: Icons.download_rounded,
                label: 'Export my data',
                onPressed: () {
                  showAppToast(
                    context,
                    'Account overlay & history exported.',
                    icon: Icons.download_done_rounded,
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('SIGNED-IN DEVICES', uppercase: true),
        MindSyncCard(
          child: Column(
            children: List.generate(store.devices.length, (i) {
              final d = store.devices[i];
              return Column(
                children: [
                  if (i > 0) Divider(height: 1, color: c.divider),
                  ListTile(
                    leading: Icon(
                      d.isPhone
                          ? Icons.smartphone_rounded
                          : Icons.computer_rounded,
                      color: c.secondaryLabel,
                    ),
                    title: Text(
                      d.name == 'This phone' ? 'Phone' : d.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      d.isThisDevice
                          ? d.platformLabel
                          : (d.online ? 'Last used now' : d.lastSeen),
                    ),
                    trailing: d.isThisDevice
                        ? const StatusPill(
                            text: 'This computer',
                            tone: StatusTone.neutral,
                          )
                        : TextButton(
                            onPressed: () => store.removeDevice(d.id),
                            child: Text('Sign out',
                                style: TextStyle(color: c.blue)),
                          ),
                  ),
                ],
              );
            }),
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            SecondaryButton(
              expanded: false,
              height: 40,
              label: 'Sign out of all devices',
              onPressed: () async {
                final error = await store.signOutEverywhere();
                if (error != null && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
                }
              },
            ),
            const SizedBox(width: 10),
            SecondaryButton(
              expanded: false,
              height: 40,
              label: 'New recovery codes',
              onPressed: () => showRegenerateRecoveryCodes(context, store),
            ),
            const SizedBox(width: 10),
            DestructiveSoftButton(
              expanded: false,
              height: 40,
              label: 'Delete my data',
              onPressed: () {},
            ),
          ],
        ),
      ],
    );
  }
}

/// Screen 47: Desktop Privacy and data
class _DesktopPrivacyPanel extends StatelessWidget {
  const _DesktopPrivacyPanel({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('SHARING', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              _SettingsSwitchRow(
                title: 'Web lookups',
                subtitle:
                    'Only the topic words of a question go to Google. Names, numbers and messages never do.',
                value: store.webLookupsEnabled,
                onChanged: (v) {
                  store.webLookupsEnabled = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'Help improve the shared model',
                subtitle:
                    'Off. When on, only de-identified examples are used. What you taught stays yours.',
                value: store.helpImproveSharedModel,
                onChanged: (v) {
                  store.helpImproveSharedModel = v;
                  store.refresh();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('SEARCH AND LOOKUPS', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              _SettingsSwitchRow(
                title: 'Search with Google',
                subtitle: 'Used when you ask a question and no action fits.',
                value: store.searchWithGoogle,
                onChanged: (v) {
                  store.searchWithGoogle = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'Encyclopedias',
                value: store.searchEncyclopedias,
                onChanged: (v) {
                  store.searchEncyclopedias = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'Government sites',
                value: store.searchGovernmentSites,
                onChanged: (v) {
                  store.searchGovernmentSites = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              _SettingsSwitchRow(
                title: 'News sites',
                value: store.searchNewsSites,
                onChanged: (v) {
                  store.searchNewsSites = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              ListTile(
                title: const Text('Daily search limit'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${store.dailySearchLimit}',
                        style: TextStyle(color: c.secondaryLabel)),
                    Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('HISTORY', uppercase: true),
        MindSyncCard(
          child: ListTile(
            title: const Text('Keep command history'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(store.keepCommandHistory,
                    style: TextStyle(color: c.secondaryLabel)),
                Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        const PrivacyNoteRow(
          text: 'File names and file contents are never stored on the server.',
        ),
      ],
    );
  }
}

/// Screen 48: Desktop Security
class _DesktopSecurityPanel extends StatelessWidget {
  const _DesktopSecurityPanel({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('THIS COMPUTER', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              _SettingsSwitchRow(
                title: 'Approve steps on this computer with Windows Hello',
                subtitle: 'You can also approve on your phone.',
                value: store.approveWithBiometric,
                onChanged: (v) {
                  store.approveWithBiometric = v;
                  store.refresh();
                },
              ),
              Divider(height: 1, color: c.divider),
              ListTile(
                title: const Text('Lock the app after'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(store.lockAppAfter,
                        style: TextStyle(color: c.secondaryLabel)),
                    Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('SIGN-IN', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              ListTile(
                title: const Text('Authenticator app'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const StatusPill(text: 'Set up', tone: StatusTone.blue),
                    const SizedBox(width: 4),
                    Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
                  ],
                ),
              ),
              Divider(height: 1, color: c.divider),
              ListTile(
                title: const Text('Recovery code'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Make a new one',
                        style: TextStyle(color: c.secondaryLabel)),
                    Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SectionLabel('ALWAYS-ALLOW RULES', uppercase: true),
        MindSyncCard(
          child: Column(
            children: store.alwaysAllowRules.isEmpty
                ? const <Widget>[EmptyStateText('No always-allow rules yet.')]
                : List<Widget>.generate(store.alwaysAllowRules.length, (i) {
              final r = store.alwaysAllowRules[i];
              return Column(
                children: [
                  if (i > 0) Divider(height: 1, color: c.divider),
                  ListTile(
                    title: Text(r.title,
                        style: const TextStyle(fontWeight: FontWeight.w500)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(r.expiryLabel,
                            style: TextStyle(color: c.secondaryLabel)),
                        const SizedBox(width: 14),
                        TextButton(
                          onPressed: () => store.removeAlwaysAllowRule(r.id),
                          child: Text('Remove',
                              style: TextStyle(
                                  color: c.red, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }),
          ),
        ),
        const SizedBox(height: 10),
        const PrivacyNoteRow(
          icon: Icons.shield_outlined,
          text: "Deleting files always asks you. It can't be allowed here.",
        ),
      ],
    );
  }
}

// =========================================================================
// Phone Settings Subpages (Screens 32 to 38)
// =========================================================================

class _PhoneAccountPage extends StatelessWidget {
  const _PhoneAccountPage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(
                    backLabel: 'Settings',
                    title: 'Account',
                    subtitle: 'Your data stays under your own account.',
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: c.fill,
                          child: Icon(Icons.person_outline_rounded,
                              color: c.secondaryLabel),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(store.userEmail,
                                  style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: c.label),
                                  overflow: TextOverflow.ellipsis),
                              Text('Signed in on this phone',
                                  style: TextStyle(
                                      fontSize: 12.5, color: c.secondaryLabel),
                                  overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  MindSyncCard(
                    child: Column(
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(14),
                          child: PrivacyNoteRow(
                            text:
                                'Your commands, history and what you taught it belong to this account. Other accounts cannot see them, even on the same computer.',
                          ),
                        ),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          title: const Text('Devices'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('${store.devices.length}',
                                  style: TextStyle(color: c.secondaryLabel)),
                              Icon(Icons.chevron_right_rounded,
                                  color: c.secondaryLabel),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          title: const Text('What I taught it'),
                          trailing: Icon(Icons.chevron_right_rounded,
                              color: c.secondaryLabel),
                        ),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          title: const Text('Command history'),
                          trailing: Icon(Icons.chevron_right_rounded,
                              color: c.secondaryLabel),
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'Help improve the shared model',
                          subtitle:
                              'Off. When on, only de-identified examples are used. What you taught it stays yours.',
                          value: store.helpImproveSharedModel,
                          onChanged: (v) {
                            store.helpImproveSharedModel = v;
                            store.refresh();
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  SecondaryButton(
                    label: 'Sign out of this device',
                    onPressed: () {
                      closeFlow(context);
                      store.signOut();
                    },
                  ),
                  const SizedBox(height: 10),
                  DestructiveSoftButton(
                    label: 'Delete my data',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PhoneAppearancePage extends StatelessWidget {
  const _PhoneAppearancePage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(backLabel: 'Settings', title: 'Appearance'),
                  const SizedBox(height: 16),
                  const SectionLabel('THEME', uppercase: true),
                  _ThemeOptionCard(
                    title: 'Match this device',
                    subtitle:
                        'Switches when your phone changes between light and dark.',
                    selected: store.themeMode == ThemeMode.system,
                    preview: const _ThemeThumbnail(kind: 'both'),
                    onTap: () => store.setThemeMode(ThemeMode.system),
                  ),
                  const SizedBox(height: 10),
                  _ThemeOptionCard(
                    title: 'Light',
                    selected: store.themeMode == ThemeMode.light,
                    preview: const _ThemeThumbnail(kind: 'light'),
                    onTap: () => store.setThemeMode(ThemeMode.light),
                  ),
                  const SizedBox(height: 10),
                  _ThemeOptionCard(
                    title: 'Dark',
                    selected: store.themeMode == ThemeMode.dark,
                    preview: const _ThemeThumbnail(kind: 'dark'),
                    onTap: () => store.setThemeMode(ThemeMode.dark),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PhoneNotificationsPage extends StatelessWidget {
  const _PhoneNotificationsPage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(
                      backLabel: 'Settings', title: 'Notifications'),
                  const SizedBox(height: 16),
                  const SectionLabel('NEEDS YOU', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        const _SettingsSwitchRow(
                          title: 'Approval requests',
                          subtitle: 'Always on. These need your decision.',
                          value: true,
                          onChanged: null,
                        ),
                        Divider(height: 1, color: c.divider),
                        const _SettingsSwitchRow(
                          title: 'New device signed in',
                          subtitle: 'Always on. Protects your account.',
                          value: true,
                          onChanged: null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('UPDATES', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        _SettingsSwitchRow(
                          title: 'Run finished',
                          value: store.notifyRunFinished,
                          onChanged: (v) {
                            store.notifyRunFinished = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'Run failed',
                          value: store.notifyRunFailed,
                          onChanged: (v) {
                            store.notifyRunFailed = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'File transfer finished',
                          value: store.notifyFileTransferFinished,
                          onChanged: (v) {
                            store.notifyFileTransferFinished = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'Answers',
                          value: store.notifyAnswers,
                          onChanged: (v) {
                            store.notifyAnswers = v;
                            store.refresh();
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('QUIET', uppercase: true),
                  MindSyncCard(
                    child: _SettingsSwitchRow(
                      title: 'Quiet hours',
                      subtitle: 'Approvals still arrive.',
                      value: store.quietHours,
                      onChanged: (v) {
                        store.quietHours = v;
                        store.refresh();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PhoneSecurityPage extends StatelessWidget {
  const _PhoneSecurityPage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(backLabel: 'Settings', title: 'Security'),
                  const SizedBox(height: 16),
                  const SectionLabel('THIS PHONE', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        _SettingsSwitchRow(
                          title: 'Approve with face or fingerprint',
                          subtitle:
                              'Signs approvals with a key kept in secure hardware.',
                          value: store.approveWithBiometric,
                          onChanged: (v) {
                            store.approveWithBiometric = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          title: const Text('Lock the app after'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(store.lockAppAfter,
                                  style: TextStyle(color: c.secondaryLabel)),
                              Icon(Icons.chevron_right_rounded,
                                  color: c.secondaryLabel),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('SIGN-IN', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        ListTile(
                          title: const Text('Authenticator app'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const StatusPill(
                                  text: 'Set up', tone: StatusTone.blue),
                              Icon(Icons.chevron_right_rounded,
                                  color: c.secondaryLabel),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          title: const Text('Recovery code'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('Make a new one',
                                  style: TextStyle(color: c.secondaryLabel)),
                              Icon(Icons.chevron_right_rounded,
                                  color: c.secondaryLabel),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('DEVICES', uppercase: true),
                  MindSyncCard(
                    child: ListTile(
                      title: const Text('Signed-in devices'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('${store.devices.length}',
                              style: TextStyle(color: c.secondaryLabel)),
                          Icon(Icons.chevron_right_rounded,
                              color: c.secondaryLabel),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  SecondaryButton(
                    label: 'New recovery codes',
                    onPressed: () => showRegenerateRecoveryCodes(context, store),
                  ),
                  const SizedBox(height: 10),
                  DestructiveSoftButton(
                    label: 'Sign out of all devices',
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      closeFlow(context);
                      final error = await store.signOutEverywhere();
                      if (error != null) {
                        messenger.showSnackBar(SnackBar(content: Text(error)));
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PhonePrivacyPage extends StatelessWidget {
  const _PhonePrivacyPage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(
                      backLabel: 'Settings', title: 'Privacy and data'),
                  const SizedBox(height: 16),
                  const SectionLabel('SHARING', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        _SettingsSwitchRow(
                          title: 'Web lookups',
                          subtitle:
                              'Only the topic words of a question go to Google. Names, numbers and messages never do.',
                          value: store.webLookupsEnabled,
                          onChanged: (v) {
                            store.webLookupsEnabled = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'Help improve the shared model',
                          subtitle:
                              'Off. When on, only de-identified examples are used. What you taught stays yours.',
                          value: store.helpImproveSharedModel,
                          onChanged: (v) {
                            store.helpImproveSharedModel = v;
                            store.refresh();
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('YOUR DATA', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        ListTile(
                          title: const Text('Keep command history'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(store.keepCommandHistory,
                                  style: TextStyle(color: c.secondaryLabel)),
                              Icon(Icons.chevron_right_rounded,
                                  color: c.secondaryLabel),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          leading: Icon(Icons.download_rounded, color: c.blue),
                          title: Text('Export my data',
                              style: TextStyle(color: c.blue)),
                          trailing: Icon(Icons.chevron_right_rounded,
                              color: c.secondaryLabel),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  const PrivacyNoteRow(
                    text:
                        'File names and file contents are never stored on the server.',
                  ),
                  const Spacer(),
                  DestructiveSoftButton(
                    label: 'Delete my data',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PhoneSearchLookupsPage extends StatelessWidget {
  const _PhoneSearchLookupsPage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(
                      backLabel: 'Settings', title: 'Search and lookups'),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    child: _SettingsSwitchRow(
                      title: 'Search with Google',
                      subtitle:
                          'Used when you ask a question and no action fits.',
                      value: store.searchWithGoogle,
                      onChanged: (v) {
                        store.searchWithGoogle = v;
                        store.refresh();
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('SITES TO SEARCH', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        _SettingsSwitchRow(
                          title: 'Encyclopedias',
                          value: store.searchEncyclopedias,
                          onChanged: (v) {
                            store.searchEncyclopedias = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'Government sites',
                          value: store.searchGovernmentSites,
                          onChanged: (v) {
                            store.searchGovernmentSites = v;
                            store.refresh();
                          },
                        ),
                        Divider(height: 1, color: c.divider),
                        _SettingsSwitchRow(
                          title: 'News sites',
                          value: store.searchNewsSites,
                          onChanged: (v) {
                            store.searchNewsSites = v;
                            store.refresh();
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    child: Column(
                      children: [
                        ListTile(
                          title: const Text('Daily search limit'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('${store.dailySearchLimit}',
                                  style: TextStyle(color: c.secondaryLabel)),
                              Icon(Icons.chevron_right_rounded,
                                  color: c.secondaryLabel),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.divider),
                        const _SettingsSwitchRow(
                          title: 'Show sources with every answer',
                          subtitle: 'Always on.',
                          value: true,
                          onChanged: null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text:
                        'Until Google approves full-web search for this app, "Google" means the sites above.',
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PhoneAlwaysAllowPage extends StatelessWidget {
  const _PhoneAlwaysAllowPage({required this.store});

  final MindSyncStore store;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(
                    backLabel: 'Settings',
                    title: 'Always-allow rules',
                    subtitle: 'Choices you made with "Always allow".',
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    child: Column(
                      children: store.alwaysAllowRules.isEmpty
                          ? const <Widget>[EmptyStateText('No always-allow rules yet.')]
                          : List<Widget>.generate(store.alwaysAllowRules.length, (i) {
                        final r = store.alwaysAllowRules[i];
                        return Column(
                          children: [
                            if (i > 0) Divider(height: 1, color: c.divider),
                            ListTile(
                              title: Text(r.title,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w500)),
                              subtitle: Text(r.expiryLabel),
                              trailing: TextButton(
                                onPressed: () =>
                                    store.removeAlwaysAllowRule(r.id),
                                child: Text('Remove',
                                    style: TextStyle(
                                        color: c.red,
                                        fontWeight: FontWeight.w600)),
                              ),
                            ),
                          ],
                        );
                      }),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text:
                        "Deleting files always asks you. It can't be allowed here.",
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SettingsSwitchRow extends StatelessWidget {
  const _SettingsSwitchRow({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: c.label,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          MindSyncSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _ThemeOptionCard extends StatelessWidget {
  const _ThemeOptionCard({
    required this.title,
    this.subtitle,
    required this.selected,
    required this.preview,
    required this.onTap,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final Widget preview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return MindSyncCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      borderColor: selected ? c.blue : null,
      borderWidth: selected ? 1.5 : 0.8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: selected ? c.blue : c.tertiaryLabel,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: c.label,
                  ),
                ),
              ),
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
            ),
          ],
          const SizedBox(height: 10),
          preview,
        ],
      ),
    );
  }
}

class _ThemeThumbnail extends StatelessWidget {
  const _ThemeThumbnail({required this.kind});

  final String kind;

  Widget _miniWindow(bool dark) {
    return Container(
      width: 56,
      height: 36,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF000000) : const Color(0xFFE6E5EA),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: dark ? const Color(0xFF38383A) : const Color(0xFFC7C6CB),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 4,
            decoration: BoxDecoration(
              color: dark ? Colors.white : Colors.black87,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 4),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF48484A) : const Color(0xFFB5B5BA),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (kind == 'both') {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _miniWindow(false),
          const SizedBox(width: 6),
          _miniWindow(true),
        ],
      );
    }
    return _miniWindow(kind == 'dark');
  }
}
