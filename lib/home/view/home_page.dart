import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'package:my_app/session/app_data.dart';
import 'package:my_app/session/user_role.dart';
import 'package:my_app/home/controller/navbar_controller.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:my_app/home/view/app_bottom_nav.dart';
import 'package:my_app/theme/app_colors.dart';
import 'package:my_app/theme/brand_header.dart';
import 'package:my_app/messaging/service/push_service.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  @override
  void initState() {
    super.initState();

    // Load user profile if needed
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final session = context.read<AppSession>();
      Future<void>.sync(() => session.ensureUserLoaded()).whenComplete(() {
        if (mounted) PushService.instance.start(context);
      });
    });

  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();
    final nav = context.watch<NavBarController>();

    // Still loading session?
    if (session.activeRole == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final tabs = nav.destinations(session);

    return Scaffold(
      backgroundColor: AppColors.bg,
      // Keeps every tab clear of the status bar / Dynamic Island / camera
      // cut-out (Android 15 draws edge to edge). The bottom bar handles the
      // gesture area itself.
      body: SafeArea(
        top: false,
        bottom: false,
        child: tabs[nav.selectedIndex].page,
      ),
      bottomNavigationBar: AppBottomNav(
        items: tabs,
        currentIndex: nav.selectedIndex,
        onTap: nav.onTap,
      ),
    );
  }
}
