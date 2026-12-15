import 'package:my_app/documents/view/contractor_documents_page.dart';
import 'package:my_app/invoice/view/invoices_page.dart';
import 'package:my_app/tasks/view/tasks_page.dart';
import 'package:my_app/applicant/view/applicants_page.dart';
import 'package:my_app/documents/view/documents_page.dart';
import 'package:my_app/profile/view/storage_capacity_page.dart';
import 'package:my_app/team/team_access_page.dart';
import 'package:my_app/contacts/view/contacts_page.dart';
import 'package:my_app/profile/view/manage_organizations_page.dart';
import 'package:my_app/esign/view/saved_signature_sheet.dart';
import 'package:my_app/security/biometric_service.dart';
import 'package:flutter/material.dart';
import 'package:my_app/tenant/service/tenant_scope.dart';
import 'package:my_app/profile/view/user_avatar.dart';
import 'package:my_app/login/domain/orgUser.dart';
import 'package:my_app/login/controller/login_controller.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:provider/provider.dart';


import 'package:my_app/session/app_data.dart';
import '../controller/profile_controller.dart';
import '../../login/domain/re_user.dart';
import '../view/settings_section.dart';

class ProfileSettingsPage extends StatelessWidget {
  const ProfileSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    // watch: a new profile picture must show without leaving the page
    final session = context.watch<AppSession>();
    final ctrl = context.read<ProfileController>();

    final user = session.user;
    if (user == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          "Profile & Settings",
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontFamily: 'Roboto',
          ),
        ),
        actions: [
          _roleSwitcher(context, ctrl),
          _signOutButton(context, ctrl),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _header(context, user),
          const SizedBox(height: 24),
          _securitySection(context),
          _personalDetailsSection(context, user),
          _orgSection(context),
          _notificationsSection(),
          _documentsSection(context),
          _preferencesSection(context),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // HEADER
  // ------------------------------------------------------------
  /// Profile picture, or the photo taken from the person's ID when they have
  /// not set one (tenants keep it on their tenant record).
  String _pictureFor(BuildContext context, ReUser user) {
    if (user.profilePictureUrl.isNotEmpty) return user.profilePictureUrl;
    final s = context.read<AppSession>();
    for (final id in TenantScope(s).tenantIds) {
      final url = s.tenantCache[id]?.dlImageUrl ?? '';
      if (url.isNotEmpty) return url;
    }
    return '';
  }

  Widget _header(BuildContext context, ReUser user) {
    return Center(
      child: Column(
        children: [
          UserAvatar(
            url: _pictureFor(context, user),
            radius: 40,
            backgroundColor: Colors.white,
            fallback: const Icon(Icons.person, size: 40, color: Colors.grey),
          ),
          const SizedBox(height: 8),
          Text(
            "${user.firstName} ${user.lastName}",
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontWeight: FontWeight.bold,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            "Last login: ${DateTime.fromMillisecondsSinceEpoch(user.lastLoginAt)}",
            style: TextStyle(
              fontFamily: 'Roboto',
              color: Colors.grey.shade700,
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // ROLE SWITCHER (multi-role OrgUser)
  // ------------------------------------------------------------
  Widget _roleSwitcher(BuildContext context, ProfileController ctrl) {
    return FutureBuilder<OrgUser?>(
      future: ctrl.loadActiveOrgUser(),
      builder: (context, snap) {
        if (!snap.hasData) return const SizedBox();

        final orgUser = snap.data!;
        final roles = orgUser.roles.keys.toList();

        if (roles.isEmpty) return const SizedBox();

        final selectedRole = orgUser.defaultRole ?? roles.first;

        return Container(
          margin: const EdgeInsets.only(right: 12),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.black.withOpacity(0.4)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: selectedRole,
              items: roles.map((role) {
                return DropdownMenuItem(
                  value: role,
                  child: Text(
                    role,
                    style: const TextStyle(fontFamily: 'Roboto'),
                  ),
                );
              }).toList(),
              onChanged: (newRole) {
                if (newRole != null) {
                  //ctrl.(newRole);
                }
              },
            ),
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------
  // SIGN OUT BUTTON
  // ------------------------------------------------------------

  Widget _signOutButton(BuildContext context, ProfileController ctrl) {
    return Container(
      margin: const EdgeInsets.only(right: 12),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 6,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: GestureDetector(
        onTap: () async {
          final navigator = Navigator.of(context, rootNavigator: true);
          final messenger = ScaffoldMessenger.of(context);
          final ctrl = context.read<ProfileController>();
          final session = context.read<AppSession>();
          final login = context.read<LoginController>();

          try {
            await ctrl.signOut(); // Firebase only; the session is still intact
          } catch (e) {
            messenger.showSnackBar(
              SnackBar(content: Text('Could not sign out: $e')),
            );
            return;
          }

          // Go to the login screen FIRST. Clearing the session before this
          // rebuilt the home screen into a spinner and removed this page, so
          // the navigation below never ran and the spinner stayed forever.
          // The login screen would otherwise still see the previous
          // "LoginSuccess" and bounce straight back to the home screen.
          login.reset();
          navigator.pushNamedAndRemoveUntil(
            logInScreenRoute,
            (route) => false,
          );
          WidgetsBinding.instance
              .addPostFrameCallback((_) => session.clear());
        },

        child: Row(
          children: const [
            Icon(Icons.logout, color: Colors.red, size: 20),
            SizedBox(width: 6),
            Text(
              "Sign Out",
              style: TextStyle(
                color: Colors.red,
                fontWeight: FontWeight.bold,
                fontFamily: 'Roboto',
              ),
            ),
          ],
        ),
      ),
    );
  }


  // ------------------------------------------------------------
  // SECTIONS
  // ------------------------------------------------------------
  Widget _securitySection(BuildContext context) {
    final owner = context.read<AppSession>().activeRole == 'landlord';
    return SettingsSection(
      title: "Security & Privacy",
      icon: Icons.lock,
      items: [
        const SettingsItem(label: "Change password"),
        const SettingsItem(label: "Two-factor authentication"),
        SettingsItem(
            label: "My signature & initials",
            onTap: () => showSavedSignatureSheet(context)),
        // Who can use this organization's app: members, roles, invitations.
        SettingsItem(
          label: "App permissions",
          onTap: () {
            if (!owner) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Only the owner can manage app permissions.')));
              return;
            }
            Navigator.push(context,
                MaterialPageRoute(builder: (_) => const TeamAccessPage()));
          },
        ),
      ],
    );
  }

  Widget _personalDetailsSection(BuildContext context, ReUser user) {
    return const SettingsSection(
      title: "Personal Details",
      icon: Icons.person,
      items: [
        SettingsItem(label: "Phone"),
        SettingsItem(label: "Email"),
        SettingsItem(label: "Address"),
      ],
    );
  }

  Widget _orgSection(BuildContext context) {
    final canSeeStorage = const {'landlord', 'manager', 'property_manager'}
        .contains(context.read<AppSession>().activeRole);
    return SettingsSection(
      title: "Organizations",
      icon: Icons.apartment,
      items: [
        const SettingsItem(label: "Switch organization"),
        SettingsItem(
          label: "Manage organizations",
          onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => const ManageOrganizationsPage())),
        ),
        if (canSeeStorage)
          SettingsItem(
            label: "Contacts",
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ContactsPage()),
            ),
          ),
        if (canSeeStorage)
          SettingsItem(
            label: "Storage and capacity",
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const StorageCapacityPage()),
            ),
          ),
      ],
    );
  }

  Widget _notificationsSection() {
    return const SettingsSection(
      title: "Notifications",
      icon: Icons.notifications,
      items: [
        SettingsItem(label: "Email notifications"),
        SettingsItem(label: "SMS notifications"),
        SettingsItem(label: "Push notifications"),
      ],
    );
  }

  Widget _documentsSection(BuildContext context) {
    final manager = DocumentAccess.isManager(context.read<AppSession>());
    final isContractor = context.read<AppSession>().activeRole == 'contractor';
    void open() => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => isContractor
                  ? const ContractorDocumentsPage()
                  : const DocumentsPage()),
        );
    return SettingsSection(
      title: "Documents",
      icon: Icons.description,
      items: [
        SettingsItem(label: manager ? "All documents" : "My documents", onTap: open),
        if (manager)
          SettingsItem(
            label: "Applicants & onboarding",
            onTap: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const ApplicantsPage())),
          ),
        if (manager)
          SettingsItem(
            label: "Tasks",
            onTap: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const TasksPage())),
          ),
        if (manager)
          SettingsItem(
            label: "Contractor invoices",
            onTap: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const InvoicesPage())),
          ),
      ],
    );
  }

  Widget _preferencesSection(BuildContext context) {
    return SettingsSection(
      title: "Preferences",
      icon: Icons.settings,
      items: [
        const SettingsItem(label: "Language"),
        const SettingsItem(label: "Timezone"),
        SettingsItem(
            label: "Biometric sign-in",
            onTap: () => _biometricDialog(context)),
      ],
    );
  }

  Future<void> _biometricDialog(BuildContext context) async {
    final bio = BiometricService.instance;
    if (!await bio.isSupported) {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Biometric sign-in'),
          content: const Text(
              'This device has no fingerprint or face unlock set up, or you are '
              'on the web. Set one up in the phone settings, then come back.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('OK'))
          ],
        ),
      );
      return;
    }
    var on = await bio.isEnabled;
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Biometric sign-in'),
          content: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Unlock the app with fingerprint or face'),
            subtitle: const Text(
                'Asked each time the app is opened. "Use password instead" signs you out.'),
            value: on,
            onChanged: (v) async {
              final result = await bio.setEnabled(v);
              setD(() => on = result);
            },
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('Done'))
          ],
        ),
      ),
    );
  }
}
