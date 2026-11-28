import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/haptics.dart';
import 'tabs/home_tab.dart';
import 'tabs/my_applications_tab.dart';
import 'tabs/notifications_tab.dart';
import 'tabs/chat_tab.dart';
import 'profile_screen.dart';
import '../../widgets/in_app_changelog_dialog.dart';
import '../../widgets/language_switcher_button.dart';

class CitizenDashboardShell extends StatefulWidget {
  const CitizenDashboardShell({super.key});

  @override
  State<CitizenDashboardShell> createState() => _CitizenDashboardShellState();
}

class _CitizenDashboardShellState extends State<CitizenDashboardShell> {
  int _currentIndex = 0;
  final List<ScrollController> _tabControllers = [
    ScrollController(),
    ScrollController(),
    ScrollController(),
    ScrollController(),
  ];

  late final List<Widget> _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = [
      HomeTab(scrollController: _tabControllers[0]),
      MyApplicationsTab(scrollController: _tabControllers[1]),
      NotificationsTab(scrollController: _tabControllers[2]),
      const ChatTab(),
    ];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        InAppChangelogDialog.checkAndShow(context);
      }
    });
  }

  @override
  void dispose() {
    for (final controller in _tabControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  void _onTabTapped(int index) {
    if (index == _currentIndex) {
      final controller = _tabControllers[index];
      if (controller.hasClients && controller.offset > 0) {
        controller.animateTo(
          0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }
    Haptics.selection();
    setState(() => _currentIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    return Title(
      title: 'Dashboard — Nyaya Saathi',
      color: AppColors.primaryBlue,
      child: Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                'assets/images/app_logo.png',
                width: 28,
                height: 28,
                fit: BoxFit.cover,
                cacheWidth: 96,
                errorBuilder: (context, error, stackTrace) => Container(
                  padding: const EdgeInsets.all(4),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.gavel_rounded,
                    color: AppColors.primaryBlue,
                    size: 20,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    context.tr("app_title"),
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 17,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    context.tr("by_slsa", fallback: "by Sikkim State Legal Services Authority"),
                    style: const TextStyle(
                      fontSize: 10,
                      color: AppColors.textSecondaryLight,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          const LanguageSwitcherButton(),
          IconButton(
            icon: const Icon(Icons.person_outline_rounded),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ProfileScreen()),
              );
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: IndexedStack(
        // Keeps every tab's State alive so switching tabs is instant and does
        // not re-run initState (which previously refetched data each time).
        index: _currentIndex,
        children: _tabs,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        onTap: _onTabTapped,
        type: BottomNavigationBarType.fixed,
        selectedItemColor: AppColors.primaryBlue,
        unselectedItemColor: AppColors.textSecondaryLight,
        selectedLabelStyle: const TextStyle(
          fontWeight: FontWeight.bold,
          fontSize: 12,
        ),
        items: [
          BottomNavigationBarItem(
            icon: const Icon(Icons.dashboard_outlined),
            activeIcon: const Icon(Icons.dashboard_rounded),
            label: context.tr("tab_dashboard"),
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.folder_open_outlined),
            activeIcon: const Icon(Icons.folder_rounded),
            label: context.tr("tab_applications"),
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.notifications_outlined),
            activeIcon: const Icon(Icons.notifications_rounded),
            label: context.tr("tab_notifications"),
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.help_outline_rounded),
            activeIcon: const Icon(Icons.help_rounded),
            label: context.tr("tab_chat"),
          ),
        ],
      ),
    ),
    );
  }
}
