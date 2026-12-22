import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';
import 'auth_screens.dart';
import 'chat_screen.dart';
import 'devices_screen.dart';
import 'files_screen.dart';
import 'google_screen.dart';
import 'home_screen.dart';
import 'runs_screen.dart';
import 'settings_screen.dart';
import 'small_windows.dart';
import 'teach_screen.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _desktopNavIdx = 0; // 0:Home, 1:Runs, 2:Devices, 3:Files, 4:Teach, 5:Settings, 6:Chat, 7:Google
  int _phoneTabIdx = 0; // 0:Home, 1:Runs, 2:Devices, 3:Teach, 4:Settings, 5:Chat
  bool _selectThisComputerInDevices = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final store = widget.store;
        if (store.authStage != AuthFlowStage.authenticated) {
          return AuthFlowNavigator(store: store);
        }

        final isDesktop = MediaQuery.of(context).size.width >= 760;
        store.isPhoneMode = !isDesktop;

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.space, control: true): () =>
                store.toggleQuickCommand(),
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (store.showQuickCommand) store.toggleQuickCommand(false);
              if (store.showTrayPopover) store.toggleTrayPopover(false);
            },
          },
          child: Focus(
            autofocus: true,
            child: Stack(
              children: [
                isDesktop
                    ? _buildDesktopScaffold(context)
                    : _buildPhoneScaffold(context),
                if (store.showQuickCommand)
                  QuickCommandOverlay(store: store),
                if (store.showTrayPopover)
                  TrayRemotePopover(
                    store: store,
                    onOpenMain: () => setState(() => _desktopNavIdx = 0),
                  ),
                if (store.pendingComputerApproval != null)
                  ComputerApprovalOverlay(
                    store: store,
                    approval: store.pendingComputerApproval!,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPhoneScaffold(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;

    Widget body;
    switch (_phoneTabIdx) {
      case 5:
        body = ChatScreen(store: store);
        break;
      case 1:
        body = RunsScreen(store: store);
        break;
      case 2:
        body = DevicesScreen(store: store);
        break;
      case 3:
        body = TeachScreen(store: store);
        break;
      case 4:
        body = SettingsScreen(store: store);
        break;
      default:
        body = HomeScreen(
          store: store,
          onNavigateTab: (i) => setState(() => _phoneTabIdx = i),
          onOpenRemoteSettings: () => setState(() => _phoneTabIdx = 2),
        );
    }

    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(child: body),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(top: BorderSide(color: c.divider, width: 0.7)),
        ),
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              Expanded(
                child: _PhoneNavItem(
                  icon: Icons.home_outlined,
                  activeIcon: Icons.home_rounded,
                  label: 'Home',
                  active: _phoneTabIdx == 0,
                  onTap: () => setState(() => _phoneTabIdx = 0),
                ),
              ),
              Expanded(
                child: _PhoneNavItem(
                  icon: Icons.chat_bubble_outline_rounded,
                  activeIcon: Icons.chat_bubble_rounded,
                  label: 'Chat',
                  active: _phoneTabIdx == 5,
                  onTap: () => setState(() => _phoneTabIdx = 5),
                ),
              ),
              Expanded(
                child: _PhoneNavItem(
                  icon: Icons.format_list_bulleted_rounded,
                  activeIcon: Icons.format_list_bulleted_rounded,
                  label: 'Runs',
                  active: _phoneTabIdx == 1,
                  showDot: store.hasNeedsYou,
                  onTap: () => setState(() => _phoneTabIdx = 1),
                ),
              ),
              Expanded(
                child: _PhoneNavItem(
                  icon: Icons.computer_outlined,
                  activeIcon: Icons.computer_rounded,
                  label: 'Devices',
                  active: _phoneTabIdx == 2,
                  onTap: () => setState(() => _phoneTabIdx = 2),
                ),
              ),
              Expanded(
                child: _PhoneNavItem(
                  icon: Icons.menu_book_outlined,
                  activeIcon: Icons.menu_book_rounded,
                  label: 'Teach',
                  active: _phoneTabIdx == 3,
                  onTap: () => setState(() => _phoneTabIdx = 3),
                ),
              ),
              Expanded(
                child: _PhoneNavItem(
                  icon: Icons.tune_rounded,
                  activeIcon: Icons.tune_rounded,
                  label: 'Settings',
                  active: _phoneTabIdx == 4,
                  onTap: () => setState(() => _phoneTabIdx = 4),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopScaffold(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;

    Widget content;
    switch (_desktopNavIdx) {
      case 6:
        content = ChatScreen(store: store);
        break;
      case 1:
        content = RunsScreen(store: store);
        break;
      case 2:
        content = DevicesScreen(
          store: store,
          initialSelectThisComputer: _selectThisComputerInDevices,
        );
        break;
      case 3:
        content = DesktopFilesScreen(store: store);
        break;
      case 7:
        content = GoogleScreen(baseUrl: store.api.baseUrl, token: store.sessionToken ?? '');
        break;
      case 4:
        content = TeachScreen(store: store);
        break;
      case 5:
        content = SettingsScreen(store: store);
        break;
      default:
        content = HomeScreen(
          store: store,
          onNavigateTab: (i) {
            // Map phone tab index to desktop nav index
            final mapped = i == 3 ? 4 : (i == 4 ? 5 : i);
            setState(() {
              _selectThisComputerInDevices = false;
              _desktopNavIdx = mapped;
            });
          },
          onOpenRemoteSettings: () {
            setState(() {
              _selectThisComputerInDevices = true;
              _desktopNavIdx = 2;
            });
          },
        );
    }

    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: Row(
        children: [
          Container(
            width: 232,
            margin: const EdgeInsets.all(10),
            padding: const EdgeInsets.fromLTRB(12, 18, 12, 14),
            decoration: BoxDecoration(
              color: c.sidebarBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: c.isDark
                    ? c.border.withOpacity(0.55)
                    : c.divider.withOpacity(0.8),
                width: 0.8,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: MindSyncLogoBadge(size: 30, fontSize: 18),
                ),
                const SizedBox(height: 20),
                _SidebarItem(
                  icon: Icons.home_outlined,
                  label: 'Home',
                  active: _desktopNavIdx == 0,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 0;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.chat_bubble_outline_rounded,
                  label: 'Chat',
                  active: _desktopNavIdx == 6,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 6;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.format_list_bulleted_rounded,
                  label: 'Runs',
                  active: _desktopNavIdx == 1,
                  showDot: store.hasNeedsYou,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 1;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.computer_rounded,
                  label: 'Devices',
                  active: _desktopNavIdx == 2,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 2;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.folder_outlined,
                  label: 'Files',
                  active: _desktopNavIdx == 3,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 3;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.cloud_outlined,
                  label: 'Google',
                  active: _desktopNavIdx == 7,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 7;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.menu_book_outlined,
                  label: 'Teach',
                  active: _desktopNavIdx == 4,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 4;
                  }),
                ),
                _SidebarItem(
                  icon: Icons.tune_rounded,
                  label: 'Settings',
                  active: _desktopNavIdx == 5,
                  onTap: () => setState(() {
                    _selectThisComputerInDevices = false;
                    _desktopNavIdx = 5;
                  }),
                ),
                const Spacer(),
                Divider(height: 20, color: c.divider),
                InkWell(
                  onTap: () => setState(() => _desktopNavIdx = 5),
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 16,
                          backgroundColor: c.fill,
                          child: Icon(
                            Icons.person_outline_rounded,
                            size: 18,
                            color: c.secondaryLabel,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                store.userEmail,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                'Your account',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: c.secondaryLabel,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => store.toggleTrayPopover(),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: c.green,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            'This computer: ${store.currentDeviceName}',
                            style: TextStyle(
                              fontSize: 12,
                              color: c.secondaryLabel,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.showDot = false,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: active ? c.blueSelected : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 19,
              color: active ? c.blue : c.label.withOpacity(0.8),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? c.blue : c.label,
                ),
              ),
            ),
            if (showDot)
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c.orange,
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PhoneNavItem extends StatelessWidget {
  const _PhoneNavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.active,
    required this.onTap,
    this.showDot = false,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: active ? c.blueSelected : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  active ? activeIcon : icon,
                  size: 21,
                  color: active ? c.blue : c.secondaryLabel,
                ),
                if (showDot)
                  Positioned(
                    right: -3,
                    top: -2,
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: c.orange,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? c.blue : c.secondaryLabel,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
