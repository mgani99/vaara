import 'package:flutter/material.dart';
import 'package:my_app/contractor/view/contractor_home.dart';
import 'package:my_app/contractor/view/contractor_invoices_page.dart';
import 'package:my_app/finance/view/financial_dashboard_page.dart';
import 'package:my_app/home/view/app_bottom_nav.dart';
import 'package:my_app/home/view/home_dashboard.dart';
import 'package:my_app/issues/view/issues_dashboard_page.dart';
import 'package:my_app/payments/view/payment_dashboard_page.dart';
import 'package:my_app/profile/view/profile_settings_page.dart';
import 'package:my_app/property/view/property_dashboard.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/tenant/view/tenant_home.dart';
import 'package:my_app/tenant/view/tenant_issues_page.dart';
import 'package:my_app/tenant/view/tenant_rent_page.dart';

class NavBarController extends ChangeNotifier {
  int selectedIndex = 0;

  void onTap(int index) {
    selectedIndex = index;
    notifyListeners();
  }

  /// The tabs of the bottom bar for the signed-in role: one list, so the
  /// icons and the pages can never get out of step. Profile is opened from
  /// the avatar at the top right (except for roles without that header).
  List<NavDestination> destinations(AppSession session) {
    final role = session.activeRole;
    if (role == null) {
      return const [
        NavDestination(
          icon: Icons.home_outlined,
          activeIcon: Icons.home,
          label: 'Home',
          page: SizedBox(),
        ),
      ];
    }

    const home = NavDestination(
      icon: Icons.home_outlined,
      activeIcon: Icons.home,
      label: 'Home',
      page: HomeDashboard(),
    );

    final List<NavDestination> tabs;
    switch (role) {
      case 'landlord':
        tabs = const [
          home,
          NavDestination(
            icon: Icons.home_work_outlined,
            activeIcon: Icons.home_work,
            label: 'Properties',
            page: PropertyDashboard(),
          ),
          NavDestination(
            icon: Icons.build_circle_outlined,
            activeIcon: Icons.build_circle,
            label: 'Maintenance',
            page: IssuesDashboardPage(),
          ),
          NavDestination(
            icon: Icons.payments_outlined,
            activeIcon: Icons.payments,
            label: 'Rents',
            page: PaymentDashboardPage(),
          ),
          NavDestination(
            icon: Icons.account_balance_wallet_outlined,
            activeIcon: Icons.account_balance_wallet,
            label: 'Finance',
            page: FinancialDashboardPage(),
          ),
        ];
        break;

      case 'tenant':
        // Their own home, issues and rent. Nothing from the landlord's
        // dashboards (properties, finances, other tenants) is reachable.
        tabs = const [
          NavDestination(
            icon: Icons.home_outlined,
            activeIcon: Icons.home,
            label: 'Home',
            page: TenantHome(),
          ),
          NavDestination(
            icon: Icons.build_circle_outlined,
            activeIcon: Icons.build_circle,
            label: 'Maintenance',
            page: TenantIssuesPage(),
          ),
          NavDestination(
            icon: Icons.receipt_long_outlined,
            activeIcon: Icons.receipt_long,
            label: 'Rent',
            page: TenantRentPage(),
          ),
        ];
        break;

      case 'contractor':
        // Their own home: jobs and invoices only. It never shows rents,
        // finances or unit counts (those are in the owner's HomeDashboard).
        tabs = const [
          NavDestination(
            icon: Icons.home_outlined,
            activeIcon: Icons.home,
            label: 'Home',
            page: ContractorHome(),
          ),
          NavDestination(
            icon: Icons.build_circle_outlined,
            activeIcon: Icons.build_circle,
            label: 'Jobs',
            page: IssuesDashboardPage(title: 'Jobs'),
          ),
          NavDestination(
            icon: Icons.receipt_long_outlined,
            activeIcon: Icons.receipt_long,
            label: 'Invoices',
            page: ContractorInvoicesPage(),
          ),
        ];
        break;

      default:
        tabs = const [
          home,
          NavDestination(
            icon: Icons.person_outline,
            activeIcon: Icons.person,
            label: 'Profile',
            page: ProfileSettingsPage(),
          ),
        ];
        break;
    }

    // SAFETY: Prevent RangeError when the role changed.
    if (selectedIndex >= tabs.length) selectedIndex = 0;
    return tabs;
  }

  List<Widget> getPages(AppSession session) =>
      [for (final d in destinations(session)) d.page];
}
