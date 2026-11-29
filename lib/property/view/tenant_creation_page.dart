import 'package:my_app/payments/view/rent_charge_prompt.dart';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:my_app/profile/view/user_avatar.dart';
import 'package:my_app/tenant/service/tenant_photo.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/service/tenant_service.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';
import '../../screens/view_util.dart';

enum TenantPageMode { create, edit, view }

/// Add, view or edit one person on a lease: contact details and their role.
class TenantCreationPage extends StatefulWidget {
  final String tenantId;
  final String leaseId;
  final TenantPageMode mode;

  /// Name / email / phone to start the form with (e.g. from an applicant).
  final Map<String, String>? prefill;

  const TenantCreationPage({
    super.key,
    required this.tenantId,
    required this.leaseId,
    required this.mode,
    this.prefill,
  });

  @override
  State<TenantCreationPage> createState() => _TenantCreationPageState();
}

class _TenantCreationPageState extends State<TenantCreationPage> {
  static const _holder = 'Lease Holder';
  static const _occupant = 'Occupant';

  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();

  late bool _readOnly;
  bool _saving = false;
  String _role = _holder;

  // App invitation. When adding someone: send one with the save. Otherwise the
  // current state of their invitation: none | invited | joined | declined.
  bool _invite = false;
  String _inviteStatus = 'none';
  bool _inviteLoaded = false;
  bool _inviteBusy = false;

  io.File? _photoFile;
  ImageProvider? _photo;
  String _photoUrl = '';

  bool get _isCreate => widget.mode == TenantPageMode.create;

  @override
  void initState() {
    super.initState();
    _readOnly = widget.mode == TenantPageMode.view;

    final s = context.read<AppSession>();
    final lease = s.currentLeaseCache[widget.leaseId];

    if (_isCreate) {
      _name.text = widget.prefill?['name'] ?? '';
      _email.text = widget.prefill?['email'] ?? '';
      _phone.text = widget.prefill?['phone'] ?? '';
      // The face taken from the applicant's ID.
      _photoUrl = widget.prefill?['photoUrl'] ?? '';
      if (_photoUrl.isNotEmpty) _photo = NetworkImage(_photoUrl);
      // The first person on a lease is the lease holder; the rest are
      // occupants until you say otherwise.
      _role = (lease == null || lease.tenantIds.isEmpty) ? _holder : _occupant;
      // Invite by default when the lease is in force or about to start.
      if (lease != null && !(lease.startDateEpoch == 0 && lease.endDateEpoch == 0)) {
        final soon = DateTime.now().add(const Duration(days: 30));
        _invite = DateTime.fromMillisecondsSinceEpoch(lease.startDateEpoch)
            .isBefore(soon);
      }
      return;
    }

    final t = s.tenantCache[widget.tenantId];
    if (t != null) {
      _name.text = t.name;
      _email.text = t.email;
      _phone.text = t.phone;
      _photoUrl = tenantPhotoUrl(s, t);
      if (_photoUrl.isNotEmpty) _photo = NetworkImage(_photoUrl);
    }
    _role = lease?.tenantRoles[widget.tenantId] ?? _holder;
    _loadInvite();
  }

  // ---------------------------------------------------------------
  // invitation
  // ---------------------------------------------------------------
  LeaseDetailsModel? get _lease {
    if (widget.leaseId.isEmpty) return null;
    return context.read<AppSession>().currentLeaseCache[widget.leaseId];
  }

  bool get _emailOk =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(_email.text.trim());

  Future<void> _loadInvite() async {
    final lease = _lease;
    final email = _email.text.trim();
    if (lease == null || email.isEmpty) {
      if (mounted) setState(() => _inviteLoaded = true);
      return;
    }
    try {
      final s = context.read<AppSession>();
      final found = await context.read<TenantService>().inviteFor(
          orgId: s.activeOrgId!, unitId: lease.unitId, email: email);
      if (!mounted) return;
      setState(() {
        _inviteStatus = found == null ? 'none' : TenantService.inviteStatus(found);
        _inviteLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _inviteLoaded = true);
    }
  }

  Future<void> _sendInviteNow() async {
    final lease = _lease;
    final existing = context.read<AppSession>().tenantCache[widget.tenantId];
    if (lease == null || existing == null) return;
    setState(() => _inviteBusy = true);
    try {
      final s = context.read<AppSession>();
      await context.read<TenantService>().inviteTenant(
            orgId: s.activeOrgId!,
            tenant: existing,
            propertyId: lease.propertyId,
            unitId: lease.unitId,
            inviter: s.user?.fullName,
            inviterEmail: s.user?.email,
          );
      await _loadInvite();
    } catch (e) {
      _snack('Could not send the invitation: $e');
    } finally {
      if (mounted) setState(() => _inviteBusy = false);
    }
  }

  Future<void> _cancelInviteNow() async {
    final lease = _lease;
    if (lease == null) return;
    setState(() => _inviteBusy = true);
    try {
      final s = context.read<AppSession>();
      await context.read<TenantService>().cancelInvite(
          orgId: s.activeOrgId!, unitId: lease.unitId, email: _email.text);
      await _loadInvite();
    } catch (e) {
      _snack('Could not cancel the invitation: $e');
    } finally {
      if (mounted) setState(() => _inviteBusy = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _phone.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------
  // build
  // ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final title = _isCreate
        ? 'Add tenant'
        : (_readOnly ? 'Tenant' : 'Edit tenant');
    final canRemove = !_isCreate && widget.leaseId.isNotEmpty;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text(title),
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          if (!_isCreate && _readOnly)
            IconButton(
              tooltip: 'Edit',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => setState(() => _readOnly = false),
            ),
          if (canRemove)
            IconButton(
              tooltip: 'Remove from lease',
              icon: const Icon(Icons.person_remove_outlined,
                  color: AppColors.danger),
              onPressed: _confirmRemove,
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Form(
            key: _form,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _contactCard(),
                const SizedBox(height: 12),
                _roleCard(),
                if (_lease != null) ...[
                  const SizedBox(height: 12),
                  _inviteCard(),
                ],
                if (_readOnly && _hasContactActions) ...[
                  const SizedBox(height: 12),
                  _actions(),
                ],
                if (!_readOnly) ...[
                  const SizedBox(height: 20),
                  FilledButton(
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48)),
                    onPressed: _saving ? null : _save,
                    child: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(_isCreate ? 'Add tenant' : 'Save changes'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool get _hasContactActions =>
      _phone.text.trim().isNotEmpty || _email.text.trim().isNotEmpty;

  Widget _contactCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: _avatar()),
          const SizedBox(height: 16),
          _field('Full name', _name,
              required: true, textCapitalization: TextCapitalization.words),
          const SizedBox(height: 12),
          _field('Email', _email,
              required: true,
              keyboard: TextInputType.emailAddress,
              formatters: [EmailFormatter()],
              validator: (v) {
                final t = (v ?? '').trim();
                if (t.isEmpty) return 'Required';
                final ok = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t);
                return ok ? null : 'Enter a valid email';
              }),
          const SizedBox(height: 12),
          _field('Phone', _phone,
              keyboard: TextInputType.phone, formatters: [PhoneFormatter()]),
        ],
      ),
    );
  }

  Widget _avatar() {
    final initials = _name.text.trim().isEmpty
        ? null
        : _name.text
            .trim()
            .split(RegExp(r'\s+'))
            .take(2)
            .map((p) => p[0].toUpperCase())
            .join();
    return GestureDetector(
      onTap: (_readOnly || kIsWeb) ? null : _pickPhoto,
      child: Stack(
        children: [
          CircleAvatar(
            radius: 44,
            backgroundColor: AppColors.primarySoft,
            backgroundImage: _photoFile != null ? _photo : null,
            child: _photoFile != null
                ? null
                : _photoUrl.isNotEmpty
                    // Network pictures go through UserAvatar: on web a plain
                    // NetworkImage of a Storage URL is blocked by CORS.
                    ? UserAvatar(
                        url: _photoUrl,
                        radius: 44,
                        backgroundColor: AppColors.primarySoft,
                        fallback: const Icon(Icons.person_outline,
                            size: 36, color: AppColors.primary))
                    : (initials != null
                    ? Text(initials,
                        style: const TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: AppColors.primary))
                    : const Icon(Icons.person_outline,
                        size: 36, color: AppColors.primary)),
          ),
          if (!_readOnly && !kIsWeb)
            const Positioned(
              right: 0,
              bottom: 0,
              child: CircleAvatar(
                radius: 14,
                backgroundColor: AppColors.primary,
                child: Icon(Icons.camera_alt, size: 15, color: Colors.white),
              ),
            ),
        ],
      ),
    );
  }

  Widget _roleCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Role on this lease',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: _holder, label: Text('Lease holder')),
              ButtonSegment(value: _occupant, label: Text('Occupant')),
            ],
            selected: {_role},
            onSelectionChanged:
                _readOnly ? null : (v) => setState(() => _role = v.first),
          ),
          const SizedBox(height: 8),
          Text(
            _role == _holder
                ? 'Signs the lease and is responsible for the rent.'
                : 'Lives in the unit but is not responsible for the rent.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _inviteCard() {
    const title = Text('App access',
        style: TextStyle(
            fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink));
    const note = 'They will see the invitation when they sign up or sign in '
        'with this email address. Nothing is emailed.';

    // --- adding someone: send with the save ---
    if (_isCreate) {
      return _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            title,
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Invite to the app'),
              subtitle: Text(
                  _emailOk
                      ? note
                      : 'Enter an email address to invite them.',
                  style: const TextStyle(fontSize: 12.5)),
              value: _invite && _emailOk,
              onChanged: _emailOk ? (v) => setState(() => _invite = v) : null,
            ),
          ],
        ),
      );
    }

    // --- existing tenant: show the state, allow invite / cancel ---
    final (label, color) = switch (_inviteStatus) {
      'joined' => ('Joined the app', AppColors.positive),
      'invited' => ('Invited, not joined yet', AppColors.warning),
      'declined' => ('Declined the invitation', AppColors.danger),
      _ => ('Not invited', AppColors.muted),
    };

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          const SizedBox(height: 8),
          if (!_inviteLoaded)
            const LinearProgressIndicator(minHeight: 2)
          else ...[
            Row(
              children: [
                Icon(Icons.circle, size: 10, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600, color: color)),
                ),
                if (!_inviteBusy && _emailOk && _inviteStatus != 'joined') ...[
                  if (_inviteStatus == 'invited')
                    TextButton(
                        onPressed: _cancelInviteNow,
                        child: const Text('Cancel invite'))
                  else
                    TextButton(
                        onPressed: _sendInviteNow,
                        child: Text(_inviteStatus == 'declined'
                            ? 'Invite again'
                            : 'Send invite')),
                ],
                if (_inviteBusy)
                  const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
            if (_inviteStatus != 'joined')
              Text(
                  _emailOk
                      ? note
                      : 'Add an email address to invite this person.',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
          ],
        ],
      ),
    );
  }

  Widget _actions() {
    final phone = _phone.text.replaceAll(RegExp(r'[^\d+]'), '');
    final email = _email.text.trim();
    return Row(
      children: [
        if (phone.isNotEmpty) ...[
          Expanded(child: _action(Icons.phone_outlined, 'Call', 'tel:$phone')),
          const SizedBox(width: 8),
          Expanded(child: _action(Icons.sms_outlined, 'Text', 'sms:$phone')),
        ],
        if (phone.isNotEmpty && email.isNotEmpty) const SizedBox(width: 8),
        if (email.isNotEmpty)
          Expanded(child: _action(Icons.mail_outline, 'Email', 'mailto:$email')),
      ],
    );
  }

  Widget _action(IconData icon, String label, String uri) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
      icon: Icon(icon, size: 18),
      label: Text(label),
      onPressed: () async {
        try {
          await launchUrl(Uri.parse(uri),
              mode: LaunchMode.externalApplication);
        } catch (_) {}
      },
    );
  }

  // ---------------------------------------------------------------
  // photo
  // ---------------------------------------------------------------
  Future<void> _pickPhoto() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    setState(() {
      _photoFile = io.File(picked.path);
      _photo = FileImage(_photoFile!);
    });
  }

  // ---------------------------------------------------------------
  // save
  // ---------------------------------------------------------------
  void _snack(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;

    final session = context.read<AppSession>();
    final service = context.read<TenantService>();
    final orgId = session.activeOrgId!;
    final now = DateTime.now().millisecondsSinceEpoch;
    setState(() => _saving = true);

    try {
      final lease = widget.leaseId.isEmpty
          ? null
          : session.currentLeaseCache[widget.leaseId];

      TenantModel tenant;
      if (_isCreate) {
        final created = TenantModel(
          tenantId: '',
          orgId: orgId,
          name: _name.text.trim(),
          email: _email.text.trim(),
          phone: _phone.text.trim(),
          createdAt: now,
        );
        final id = await service.createTenant(created);
        tenant = created.copyWith(tenantId: id);
      } else {
        final existing = session.tenantCache[widget.tenantId];
        if (existing == null) {
          _snack('This tenant could not be found.');
          return;
        }
        // The invitation is tied to the email address: a changed address
        // withdraws the old one (invite the new address afterwards).
        if (lease != null &&
            existing.email.trim().toLowerCase() !=
                _email.text.trim().toLowerCase()) {
          try {
            await service.cancelInvite(
                orgId: orgId, unitId: lease.unitId, email: existing.email);
          } catch (_) {}
        }
        // Bank and Zelle details already on file are left untouched.
        tenant = existing.copyWith(
          name: _name.text.trim(),
          email: _email.text.trim(),
          phone: _phone.text.trim(),
        );
      }

      // A photo that came from the ID (not picked from the gallery) is kept
      // as the tenant's picture too.
      if (_photoFile == null && _photoUrl.isNotEmpty && tenant.dlImageUrl.isEmpty) {
        tenant = tenant.copyWith(dlImageUrl: _photoUrl);
      }
      if (_photoFile != null && !kIsWeb) {
        try {
          final url = await service.uploadDLImage(
              orgId: orgId, tenantId: tenant.tenantId, file: _photoFile!);
          tenant = tenant.copyWith(dlImageUrl: url);
        } catch (_) {
          _snack('The details were saved, but the photo could not be uploaded.');
        }
      }

      if (_isCreate) {
        // createTenant already wrote the details; this adds the photo URL.
        if (tenant.dlImageUrl.isNotEmpty) await service.updateTenant(tenant);
      } else {
        await service.updateTenant(tenant);
      }
      session.updateTenantInCache(tenant);

      if (lease != null) {
        final ids = lease.tenantIds.contains(tenant.tenantId)
            ? lease.tenantIds
            : [...lease.tenantIds, tenant.tenantId];
        final roles = Map<String, String>.from(lease.tenantRoles)
          ..[tenant.tenantId] = _role;
        final updated = lease.copyWith(
          tenantIds: ids,
          tenantRoles: roles,
          updatedAt: now,
        );
        await session.leaseRepo.updateLease(updated);
        session.updateLeaseInCache(updated);
        // First tenant on the lease: add this month's rent charge now instead
        // of waiting for the nightly job.
        if (lease.tenantIds.isEmpty && mounted) {
          await setUpRentCharges(context, updated);
        }
      }

      if (_isCreate && _invite && _emailOk && lease != null) {
        try {
          await service.inviteTenant(
            orgId: orgId,
            tenant: tenant,
            propertyId: lease.propertyId,
            unitId: lease.unitId,
            inviter: session.user?.fullName,
            inviterEmail: session.user?.email,
          );
          _snack('Added ${tenant.name} and sent an app invitation.');
        } catch (e) {
          _snack('Added ${tenant.name}, but the invitation failed: $e');
        }
      }

      if (mounted) Navigator.pop(context, _isCreate ? 'tenant_added' : 'tenant_updated');
    } catch (e) {
      _snack('Could not save: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ---------------------------------------------------------------
  // remove from lease
  // ---------------------------------------------------------------
  Future<void> _confirmRemove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove from lease?'),
        content: Text(
            '${_name.text.trim().isEmpty ? 'This person' : _name.text.trim()} '
            'will no longer be on this lease. Their payment history is kept.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final session = context.read<AppSession>();
    final lease = session.currentLeaseCache[widget.leaseId];
    if (lease == null) return;
    try {
      try {
        await context.read<TenantService>().cancelInvite(
            orgId: session.activeOrgId!,
            unitId: lease.unitId,
            email: _email.text);
      } catch (_) {}
      final ids = lease.tenantIds.where((id) => id != widget.tenantId).toList();
      final roles = Map<String, String>.from(lease.tenantRoles)
        ..remove(widget.tenantId);
      final updated = lease.copyWith(
        tenantIds: ids,
        tenantRoles: roles,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await session.leaseRepo.updateLease(updated);
      session.updateLeaseInCache(updated);
      if (mounted) Navigator.pop(context, 'tenant_removed');
    } catch (e) {
      _snack('Could not remove the tenant: $e');
    }
  }

  // ---------------------------------------------------------------
  // small pieces
  // ---------------------------------------------------------------
  Widget _field(
    String label,
    TextEditingController c, {
    bool required = false,
    TextInputType? keyboard,
    List<TextInputFormatter>? formatters,
    TextCapitalization textCapitalization = TextCapitalization.none,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: c,
      readOnly: _readOnly,
      keyboardType: keyboard,
      inputFormatters: formatters,
      textCapitalization: textCapitalization,
      onChanged: (_) => setState(() {}),
      validator: validator ??
          (required
              ? (v) => (v ?? '').trim().isEmpty ? 'Required' : null
              : null),
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        filled: _readOnly,
        fillColor: AppColors.bg,
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _card({required Widget child}) => Material(
        color: AppColors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.border),
        ),
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      );
}
