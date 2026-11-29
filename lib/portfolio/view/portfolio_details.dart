
import 'package:my_app/team/team_access_page.dart';
import 'dart:typed_data';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:my_app/theme/org_badge.dart';
import 'package:provider/provider.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/session/user_role.dart';

import '../../login/domain/orgUser.dart';
import '../../login/model/invitation_repository.dart';
import '../../login/model/org_user_repository.dart';
import '../../property/domain/property_model.dart';
import '../../route/route_constants.dart';
import '../model/portfolio_repository.dart';
import 'package:my_app/theme/app_colors.dart';



class PortfolioDetailsScreen extends StatefulWidget {
  final String portfolioId;

  const PortfolioDetailsScreen({super.key, required this.portfolioId});

  @override
  State<PortfolioDetailsScreen> createState() => _PortfolioDetailsScreenState();
}

class _PortfolioDetailsScreenState extends State<PortfolioDetailsScreen> {

  PortfolioModel? portfolio;
  bool isLoading = true;
  bool isReadOnly = true;

  // Section toggles
  bool infoOpen = true;
  bool accessOpen = false;
  bool ownershipOpen = false;

  // Ownership is edited as a draft so typing survives rebuilds and nothing
  // is written until "Save ownership" (or the check mark) is pressed.
  final Map<String, double> _pct = {}; // landlord userId -> draft percent
  final Set<String> _added = {}; // owners added in this edit, still at 0%
  final Map<String, TextEditingController> _pctCtrls = {};
  bool _ownershipDirty = false;


  // Controllers
  late TextEditingController nameCtrl;
  late TextEditingController descCtrl;

  @override
  void initState() {
    super.initState();
    _load();

  }

  @override
  void dispose() {
    for (final c in _pctCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }
  Future<void> _load() async {
    final session = context.read<AppSession>();
    final repo = context.read<PortfolioRepository>();

    final result = await repo.getPortfolio(widget.portfolioId);

    if (result == null) {
      // Portfolio deleted / archived / missing
      setState(() {
        isLoading = false;
        portfolio = null; // allow null
      });
      return;
    }


    portfolio = result;

    nameCtrl = TextEditingController(text: portfolio!.name);
    descCtrl = TextEditingController(text: portfolio!.description ?? "");
    try {
      final v = (await FirebaseDatabase.instance
              .ref('orgs/${widget.portfolioId}/logoUrl')
              .get())
          .value;
      _logoUrl = v is String ? v : '';
    } catch (_) {}

    setState(() => isLoading = false);
  }

  // ---- organization logo ----
  String _logoUrl = '';
  bool _logoBusy = false;

  /// Centre-crops to a square and shrinks to 256 px, keeping transparency.
  Future<void> _pickLogo() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (x == null) return;
      setState(() => _logoBusy = true);
      final raw = await x.readAsBytes();
      final decoded = img.decodeImage(raw);
      if (decoded == null) throw 'That file is not a picture.';
      final side = decoded.width < decoded.height ? decoded.width : decoded.height;
      final square = img.copyCrop(decoded,
          x: (decoded.width - side) ~/ 2,
          y: (decoded.height - side) ~/ 2,
          width: side,
          height: side);
      final small = side > 256 ? img.copyResize(square, width: 256, height: 256) : square;
      final png = Uint8List.fromList(img.encodePng(small));
      final ref = FirebaseStorage.instance
          .ref('orgs/${widget.portfolioId}/documents/branding_logo/logo.png');
      await ref.putData(png, SettableMetadata(contentType: 'image/png'));
      final url = await ref.getDownloadURL();
      await FirebaseDatabase.instance
          .ref('orgs/${widget.portfolioId}')
          .update({'logoUrl': url});
      if (!mounted) return;
      setState(() => _logoUrl = url);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not save the logo: $e')));
    } finally {
      if (mounted) setState(() => _logoBusy = false);
    }
  }

  Future<void> _removeLogo() async {
    setState(() => _logoBusy = true);
    try {
      await FirebaseDatabase.instance
          .ref('orgs/${widget.portfolioId}/logoUrl')
          .remove();
      try {
        await FirebaseStorage.instance
            .ref('orgs/${widget.portfolioId}/documents/branding_logo/logo.png')
            .delete();
      } catch (_) {}
      if (mounted) setState(() => _logoUrl = '');
    } finally {
      if (mounted) setState(() => _logoBusy = false);
    }
  }

  Widget _logoRow() {
    return Row(
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(14),
          ),
          clipBehavior: Clip.antiAlias,
          child: _logoUrl.isEmpty
              ? Center(
                  child: Text(OrgBadge.initials(nameCtrl.text),
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.primary)))
              : Padding(
                  padding: const EdgeInsets.all(4),
                  child: Image.network(_logoUrl,
                      fit: BoxFit.contain,
                      webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
                      errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _logoBusy
              ? const Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                      width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              : isReadOnly
                  ? Text(_logoUrl.isEmpty ? 'No logo yet. Tap the pencil to add one.' : 'Shown on everyone\'s home screen',
                      style: const TextStyle(fontSize: 12, color: Colors.black54))
                  : Wrap(spacing: 8, children: [
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 36)),
                        onPressed: _pickLogo,
                        child: Text(_logoUrl.isEmpty ? 'Add logo' : 'Change logo'),
                      ),
                      if (_logoUrl.isNotEmpty)
                        TextButton(
                          style: TextButton.styleFrom(minimumSize: const Size(0, 36)),
                          onPressed: _removeLogo,
                          child: const Text('Remove'),
                        ),
                    ]),
        ),
      ],
    );
  }

  Future<List<Map<String, dynamic>>> _loadInvitations(AppSession session) async {
    final repo = context.read<InvitationRepository>();
    return repo.loadInvitationsForOrg(session.activeOrgId!);
  }

  Future<bool> _save() async {
    final session = context.read<AppSession>();
    final repo = context.read<PortfolioRepository>();

    // Ownership first: if it does not add up, change nothing.
    if (_ownershipDirty) {
      if (!_ownershipValid) {
        setState(() => ownershipOpen = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Ownership must add up to 100%.')),
        );
        return false;
      }
      await _saveOwnership(session);
    }

    final updated = portfolio!.copyWith(
      name: nameCtrl.text.trim(),
      description: descCtrl.text.trim(),
    );


    // Save into THIS portfolio, not whichever one is active: you can open
    // the settings of a portfolio that is not the active one.
    await repo.updatePortfolio(widget.portfolioId, updated);

    // ⭐ Update session so HomeDashboard refreshes the portfolio card
    session.updateOrganizationName(widget.portfolioId, updated.name);
    if (session.activeOrgId == widget.portfolioId) {
      session.setActiveOrgName(updated.name);
    }

    setState(() => portfolio = updated);
    return true;
  }




  Future<void> _deletePortfolio() async {
    final session = context.read<AppSession>();
    final repo = PortfolioRepository();

    await repo.updatePortfolio(
      widget.portfolioId,
      portfolio!.copyWith(status: "deleted"),
    );

    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();

    // 1. Loading state
    if (isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    // 2. Portfolio missing / deleted / archived
    if (portfolio == null) {
      return Scaffold(
        appBar: AppBar(title: const Text("Portfolio")),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: const [
              Icon(Icons.warning_amber_rounded, size: 48, color: Colors.orange),
              SizedBox(height: 16),
              Text(
                "This portfolio is no longer available.",
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              SizedBox(height: 8),
              Text(
                "It may have been deleted or archived.",
                style: TextStyle(fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    // 3. Normal screen (portfolio is guaranteed non-null here)
    return Scaffold(
      backgroundColor: Colors.grey.shade100,
      appBar: AppBar(
        title: Text(portfolio!.name),
        actions: [
          IconButton(
            icon: Icon(isReadOnly ? Icons.edit : Icons.check),
            onPressed: () async {
              if (!isReadOnly) {
                final ok = await _save();
                if (!ok || !mounted) return;
              }
              setState(() => isReadOnly = !isReadOnly);
            },
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          _section("Portfolio Info", Icons.info_outline, infoOpen, () {
            setState(() => infoOpen = !infoOpen);
          }, _portfolioInfo()),

          _section(
            "Access",
            Icons.group_add,   // ⭐ Add icon
            accessOpen,
                () => setState(() => accessOpen = !accessOpen),
            _accessTable(session),
          ),




          const SizedBox(height: 20),
// ------------------------------------------------------------
// OWNERSHIP SECTION (LANDLORD ONLY)
// ------------------------------------------------------------
          _section(
            "Ownership %",
            Icons.percent,
            ownershipOpen,
                () => setState(() => ownershipOpen = !ownershipOpen),
            _ownershipSection(session),
          ),



          if (!isReadOnly)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _deleteButton(),
            ),


        ],
      ),
    );
  }

  // ============================================================
  // OWNERSHIP
  // ============================================================
  static const _eps = 0.005;

  List<OrgUser> _landlords(AppSession session) => session.orgUsersCache.values
      .where((u) => u.roles.containsKey("landlord"))
      .toList();

  /// Draft values follow the saved ones until the person starts editing.
  void _syncDraft(List<OrgUser> landlords) {
    if (_ownershipDirty) return;
    _pct
      ..clear()
      ..addEntries(landlords.map((u) => MapEntry(u.userId, u.ownershipPercent)));
    _added.clear();
    for (final u in landlords) {
      final c = _pctCtrls[u.userId];
      if (c != null) c.text = _fmt(u.ownershipPercent);
    }
  }

  String _fmt(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  double get _total => _pct.values.fold<double>(0, (a, b) => a + b);

  bool get _ownershipValid => (_total - 100).abs() < _eps;

  bool _isOwner(String id) => (_pct[id] ?? 0) > 0 || _added.contains(id);

  TextEditingController _ctrlFor(String id) => _pctCtrls.putIfAbsent(
      id, () => TextEditingController(text: _fmt(_pct[id] ?? 0)));

  void _setPct(String id, double v) {
    setState(() {
      _pct[id] = v < 0 ? 0 : v;
      _ownershipDirty = true;
    });
  }

  void _removeOwner(String id) {
    setState(() {
      _pct[id] = 0;
      _added.remove(id);
      _ctrlFor(id).text = '0';
      _ownershipDirty = true;
    });
  }

  void _addOwner(String id) {
    setState(() {
      _added.add(id);
      _pct[id] = _pct[id] ?? 0;
      _ctrlFor(id).text = _fmt(_pct[id] ?? 0);
      _ownershipDirty = true;
    });
  }

  void _splitEvenly(List<OrgUser> landlords) {
    final ids = landlords.map((u) => u.userId).where(_isOwner).toList();
    if (ids.isEmpty) return;
    // Whole-cent shares; the first owner absorbs the rounding.
    final share = (10000 / ids.length).floor() / 100.0;
    final first = double.parse((100 - share * (ids.length - 1)).toStringAsFixed(2));
    setState(() {
      for (var i = 0; i < ids.length; i++) {
        final v = i == 0 ? first : share;
        _pct[ids[i]] = v;
        _ctrlFor(ids[i]).text = _fmt(v);
      }
      _ownershipDirty = true;
    });
  }

  Future<void> _saveOwnership(AppSession session) async {
    final orgRepo = context.read<OrgUserRepository>();
    for (final u in _landlords(session)) {
      final want = double.parse((_pct[u.userId] ?? u.ownershipPercent).toStringAsFixed(2));
      if ((want - u.ownershipPercent).abs() < _eps) continue;
      final updated = u.copyWith(ownershipPercent: want);
      await orgRepo.updateOrgUser(updated);
      session.orgUsersCache[u.userId] = updated;
    }
    if (!mounted) return;
    setState(() {
      _ownershipDirty = false;
      _added.clear();
    });
  }

  Future<void> _onSaveOwnershipPressed(AppSession session) async {
    if (!_ownershipValid) return;
    await _saveOwnership(session);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Ownership saved.')));
  }

  Widget _ownershipSection(AppSession session) {
    final landlords = _landlords(session);
    if (landlords.isEmpty) {
      return const Text("No landlords assigned.");
    }
    _syncDraft(landlords);

    final owners = landlords.where((u) => _isOwner(u.userId)).toList();
    final others = landlords.where((u) => !_isOwner(u.userId)).toList();
    final total = _total;
    final ok = _ownershipValid;
    final over = total > 100 + _eps;
    final color = ok
        ? Colors.green.shade700
        : over
            ? Colors.red.shade700
            : Colors.orange.shade800;
    String nameOf(OrgUser u) =>
        session.userCache[u.userId]?.fullName ?? "Unknown User";

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---- total bar
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (total / 100).clamp(0.0, 1.0),
                  minHeight: 8,
                  backgroundColor: Colors.grey.shade200,
                  valueColor: AlwaysStoppedAnimation(color),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '${_fmt(total)}%',
              style: TextStyle(fontWeight: FontWeight.w700, color: color),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          ok
              ? 'Ownership adds up to 100%.'
              : over
                  ? 'Over by ${_fmt(total - 100)}%. Lower a share to continue.'
                  : '${_fmt(100 - total)}% is not assigned yet. Shares must total 100%.',
          style: TextStyle(fontSize: 12, color: color),
        ),
        const SizedBox(height: 12),

        // ---- owners
        if (owners.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('No owners have a share yet.'),
          ),
        for (final u in owners)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: AppColors.primarySoft,
                  child: Text(
                    nameOf(u).trim().isEmpty ? '?' : nameOf(u).trim()[0].toUpperCase(),
                    style: TextStyle(color: AppColors.primaryDark, fontSize: 13),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(nameOf(u),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (isReadOnly)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text('${_fmt(_pct[u.userId] ?? 0)}%',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  )
                else ...[
                  SizedBox(
                    width: 88,
                    child: TextField(
                      controller: _ctrlFor(u.userId),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      textAlign: TextAlign.right,
                      decoration: const InputDecoration(
                        isDense: true,
                        suffixText: '%',
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      ),
                      onChanged: (v) {
                        final n = double.tryParse(v.trim());
                        _setPct(u.userId, n == null ? 0 : n.clamp(0, 100).toDouble());
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove ownership',
                    icon: Icon(Icons.remove_circle_outline,
                        color: Colors.red.shade400),
                    onPressed: () => _removeOwner(u.userId),
                  ),
                ],
              ],
            ),
          ),

        // ---- edit actions
        if (!isReadOnly) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PopupMenuButton<String>(
                enabled: others.isNotEmpty,
                tooltip: others.isEmpty
                    ? 'Invite a landlord under Access first'
                    : 'Add owner',
                onSelected: _addOwner,
                itemBuilder: (_) => [
                  for (final u in others)
                    PopupMenuItem(value: u.userId, child: Text(nameOf(u))),
                ],
                child: Chip(
                  avatar: const Icon(Icons.person_add_alt_1, size: 16),
                  label: const Text('Add owner'),
                  backgroundColor:
                      others.isEmpty ? Colors.grey.shade200 : AppColors.primarySoft,
                ),
              ),
              ActionChip(
                avatar: const Icon(Icons.balance, size: 16),
                label: const Text('Split evenly'),
                onPressed: owners.isEmpty ? null : () => _splitEvenly(landlords),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _ownershipDirty && ok
                  ? () => _onSaveOwnershipPressed(session)
                  : null,
              child: const Text('Save ownership'),
            ),
          ),
        ],
      ],
    );
  }


  // ============================================================
  // SECTION WRAPPER
  // ============================================================
  Widget _section(String title, IconData icon, bool open, VoidCallback toggle, Widget child) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        children: [
          GestureDetector(
            onTap: toggle,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 18, color: Colors.grey.shade700),
                    const SizedBox(width: 6),
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                  ],
                ),
                Icon(open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
              ],
            ),
          ),
          if (open) ...[
            const SizedBox(height: 10),
            child,
          ]
        ],
      ),
    );
  }


  // ============================================================
  // PORTFOLIO INFO
  // ============================================================
  Widget _portfolioInfo() {
    return Column(
      children: [
        _logoRow(),
        _divider(),
        _row("Name", nameCtrl),
        _divider(),

        _multilineRow("Description", descCtrl),
      ],
    );
  }

  Widget _multilineRow(String label, TextEditingController ctrl) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 2,
          child: Text(label,
              style: const TextStyle(fontSize: 12, color: Colors.black)),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: TextField(
            controller: ctrl,
            readOnly: isReadOnly,
            maxLines: 4,
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(borderRadius: BorderRadius.zero),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(2.0),
                borderSide: BorderSide(
                  color: isReadOnly ? Colors.grey.shade300 : AppColors.brandLight,
                ),
              ),
              focusedBorder: const OutlineInputBorder(
                borderRadius: BorderRadius.zero,
                borderSide: BorderSide(color: AppColors.primary, width: 1.4),
              ),
              contentPadding: const EdgeInsets.all(8),
            ),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    );
  }

  // ============================================================
  // ACCESS TABLE
  // ============================================================
  Widget _accessTable(AppSession session) {
    final orgUsers = session.orgUsersCache.values.toList();

    final filtered = orgUsers.where((u) {
      final roles = u.roles.keys.toList();
      return !roles.contains(UserRole.tenant.name);
    }).toList();

    return FutureBuilder(
      future: _loadInvitations(session),
      builder: (context, snapshot) {
        final invites = snapshot.data ?? [];

        return Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ------------------------------------------------------------
              // HEADER + INVITE BUTTON
              // ------------------------------------------------------------
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    "User Access",
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => const TeamAccessPage()),
                        ),
                        child: const Text('Manage team'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.person_add, color: AppColors.primary),
                        onPressed: () => _showInviteDialog(session),
                      ),
                    ],
                  ),
                ],
              ),

              const Divider(),

              // ------------------------------------------------------------
              // EXISTING USERS
              // ------------------------------------------------------------
              ...filtered.map((u) {
                final userProfile = session.userCache[u.userId];
                final fullName = userProfile?.fullName ?? "Unknown User";
                final accessLevel = u.roles.keys.join(", ");

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(child: Text(fullName)),
                      Expanded(child: Text(accessLevel)),
                    ],
                  ),
                );
              }),

              const SizedBox(height: 16),
              const Text(
                "Invitations",
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const Divider(),

              // ------------------------------------------------------------
              // INVITATION STATUS LIST
              // ------------------------------------------------------------
              if (invites.isEmpty)
                const Text("No invitations sent.")
              else
                ...invites.map((inv) {
                  final invitedName = inv["metadata"]?["invitedName"] ?? "Unknown";
                  final role = inv["role"];
                  final createdMs = inv["createdAt"];
                  final created = (createdMs is int)
                      ? DateTime.fromMillisecondsSinceEpoch(createdMs)
                      : null;
                  final accepted = inv["accepted"] == true;

                  return Container(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ------------------------------------------------------------
                        // HEADER ROW WITH DELETE ICON
                        // ------------------------------------------------------------
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              invitedName,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),

                            // HARD DELETE ICON
                            IconButton(
                              icon: const Icon(Icons.delete_forever, color: Colors.red),
                              onPressed: () async {
                                final repo = context.read<InvitationRepository>();
                                await repo.db
                                    .child("invitations/${inv["inviteId"]}")
                                    .remove();

                                setState(() {}); // refresh UI
                              },
                            ),
                          ],
                        ),

                        const SizedBox(height: 4),
                        Text("Role: $role"),
                        Text("Invitation Sent: ${created ?? "Unknown"}"),
                        Text("Status: ${accepted ? "Accepted" : "Pending"}"),
                      ],
                    ),
                  );
                }),

            ],
          ),
        );
      },
    );
  }



  void _showInviteDialog(AppSession session) {
    final nameCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    String selectedRole = "landlord"; // default

    showDialog(
      context: context,
      builder: (_) {
        return AlertDialog(
          title: const Text("Invite User"),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: "Full Name",
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: emailCtrl,
                decoration: const InputDecoration(
                  labelText: "Email",
                ),
              ),
              const SizedBox(height: 10),

              // ROLE DROPDOWN
              DropdownButtonFormField<String>(
                value: selectedRole,
                items: const [
                  DropdownMenuItem(
                    value: "landlord",
                    child: Text("Landlord"),
                  ),
                  DropdownMenuItem(
                    value: "property_manager",
                    child: Text("Property Manager"),
                  ),
                  DropdownMenuItem(
                    value: "contractor",
                    child: Text("Contractor"),
                  ),
                ],
                onChanged: (v) => selectedRole = v!,
                decoration: const InputDecoration(labelText: "Role"),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              onPressed: () async {
                await _createInvitation(
                  session,
                  nameCtrl.text.trim(),
                  emailCtrl.text.trim(),
                  selectedRole,
                );
                Navigator.pop(context);
              },
              child: const Text("Send Invite"),
            ),
          ],
        );
      },
    );
  }
  Future<void> _createInvitation(
      AppSession session,
      String name,
      String email,
      String role,
      ) async {
    final repo = context.read<InvitationRepository>();

    await repo.createInvitation(
      orgId: session.activeOrgId!,
      email: email,
      role: role,
      inviter: session.user!.fullName,
      inviterEmail: session.user!.email,
      metadata: {
        "invitedName": name,
        "portfolioId": widget.portfolioId,
      },
    );

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Invitation sent")),
    );
  }
  // ============================================================
  // DELETE BUTTON
  // ============================================================
  Widget _deleteButton() {
    return Align(
      alignment: Alignment.center,
      child: IconButton(
        icon: const Icon(Icons.delete_forever, color: Colors.red, size: 32),
        onPressed: () => _confirmDelete(),
      ),
    );
  }


  void _confirmDelete() {
    showDialog(
      context: context,
      builder: (_) {
        return AlertDialog(
          title: const Text("Delete Portfolio"),
          content: const Text(
            "Are you sure you want to delete this portfolio? "
                "This is a soft delete and can be restored later.",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () async {
                await _deletePortfolio();
              },
              child: const Text("Delete"),
            ),
          ],
        );
      },
    );
  }

  // ============================================================
  // UTIL ROWS
  // ============================================================
  Widget _row(String label, TextEditingController ctrl,
      [TextInputType type = TextInputType.text]) {
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: Text(label,
              style: const TextStyle(fontSize: 12, color: Colors.black)),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: TextField(
            controller: ctrl,
            readOnly: isReadOnly,
            keyboardType: type,
            textAlign: TextAlign.right,
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(borderRadius: BorderRadius.zero),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(2.0),
                borderSide: BorderSide(
                  color: isReadOnly ? Colors.grey.shade300 : AppColors.brandLight,
                ),
              ),
              focusedBorder: const OutlineInputBorder(
                borderRadius: BorderRadius.zero,
                borderSide: BorderSide(color: AppColors.primary, width: 1.4),
              ),
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _divider() => const SizedBox(height: 12);
}
