import 'package:flutter/material.dart';
import 'package:my_app/theme/menu_row.dart';
import 'package:my_app/finance/controller/transaction_category_controller.dart';
import 'package:my_app/finance/domain/finance_classification.dart';
import 'package:my_app/finance/domain/transaction_category.dart';

/// Add, rename, re-organize subcategories, archive and restore the
/// categories used to categorize bank transactions.
class TransactionCategoryManagerPage extends StatefulWidget {
  final TransactionCategoryController controller;
  final FinanceBucket initialBucket;

  const TransactionCategoryManagerPage({
    super.key,
    required this.controller,
    this.initialBucket = FinanceBucket.income,
  });

  @override
  State<TransactionCategoryManagerPage> createState() =>
      _TransactionCategoryManagerPageState();
}

class _TransactionCategoryManagerPageState
    extends State<TransactionCategoryManagerPage> {
  late FinanceBucket _bucket = widget.initialBucket;

  TransactionCategoryController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    if (!_c.loaded && !_c.loading) _c.load();
  }

  void _toast(String message, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  Future<void> _edit(TransactionCategory? existing) async {
    final result = await showDialog<_EditResult>(
      context: context,
      builder: (_) => _CategoryEditorDialog(
        bucket: _bucket,
        existing: existing,
        takenNames: _c.namesInBucket(_bucket, exceptId: existing?.id),
      ),
    );
    if (result == null) return;

    final error = existing == null
        ? await _c.add(
            bucket: _bucket,
            name: result.name,
            subcategories: result.subcategories,
          )
        : await _c.update(
            existing,
            name: result.name,
            subcategories: result.subcategories,
          );

    if (!mounted) return;
    if (error != null) _toast(error);
  }

  Future<void> _archive(TransactionCategory category) async {
    final error = await _c.setActive(category, false);
    if (!mounted) return;
    if (error != null) {
      _toast(error);
      return;
    }
    _toast(
      'Archived “${category.name}”',
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => _c.setActive(category, true),
      ),
    );
  }

  Future<void> _restore(TransactionCategory category) async {
    final error = await _c.setActive(category, true);
    if (!mounted) return;
    if (error != null) _toast(error);
  }

  String _short(FinanceBucket b) => b.shortLabel;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Transaction categories')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(null),
        icon: const Icon(Icons.add),
        label: const Text('Add category'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<FinanceBucket>(
                showSelectedIcon: false,
                segments: [
                  for (final b in FinanceBucket.values)
                    ButtonSegment(value: b, label: Text(_short(b))),
                ],
                selected: {_bucket},
                onSelectionChanged: (s) => setState(() => _bucket = s.first),
              ),
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _c,
              builder: (context, _) => _content(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _content() {
    if (_c.loading && !_c.loaded) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_c.error != null && !_c.loaded) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_c.error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _c.load, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }

    final active = _c.active(_bucket);
    final archived = _c.archived(_bucket);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        if (active.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Column(
              children: [
                Icon(
                  Icons.category_outlined,
                  size: 48,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 8),
                Text(
                  'No ${_short(_bucket).toLowerCase()} categories yet',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Add the categories you want to choose from when '
                  'categorizing transactions.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
        for (final category in active) _categoryCard(category),
        if (archived.isNotEmpty) ...[
          const SizedBox(height: 8),
          ExpansionTile(
            title: Text('Archived (${archived.length})'),
            children: [
              for (final category in archived)
                ListTile(
                  title: Text(category.name),
                  trailing: TextButton(
                    onPressed: () => _restore(category),
                    child: const Text('Restore'),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _categoryCard(TransactionCategory category) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _edit(category),
        title: Text(
          category.name,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: category.subcategories.isEmpty
            ? const Text('No subcategories')
            : Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final s in category.subcategories)
                      Chip(
                        label: Text(s),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                  ],
                ),
              ),
        trailing: PopupMenuButton<String>(
          tooltip: 'More actions',
          onSelected: (v) {
            if (v == 'edit') _edit(category);
            if (v == 'archive') _archive(category);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: MenuRow(Icons.edit_outlined, 'Edit')),
            PopupMenuItem(value: 'archive', child: MenuRow(Icons.archive_outlined, 'Archive')),
          ],
        ),
      ),
    );
  }
}

class _EditResult {
  final String name;
  final List<String> subcategories;
  const _EditResult(this.name, this.subcategories);
}

class _CategoryEditorDialog extends StatefulWidget {
  final FinanceBucket bucket;
  final TransactionCategory? existing;
  final Set<String> takenNames; // lower-case names already used in the bucket

  const _CategoryEditorDialog({
    required this.bucket,
    required this.existing,
    required this.takenNames,
  });

  @override
  State<_CategoryEditorDialog> createState() => _CategoryEditorDialogState();
}

class _CategoryEditorDialogState extends State<_CategoryEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  final _subInput = TextEditingController();
  late final List<String> _subs = [...?widget.existing?.subcategories];

  @override
  void dispose() {
    _name.dispose();
    _subInput.dispose();
    super.dispose();
  }

  void _addSub() {
    final value = _subInput.text.trim();
    if (value.isEmpty) return;
    if (_subs.any((s) => s.toLowerCase() == value.toLowerCase())) {
      _subInput.clear();
      return;
    }
    setState(() {
      _subs.add(value);
      _subInput.clear();
    });
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    _addSub(); // keep a half-typed subcategory
    Navigator.pop(context, _EditResult(_name.text.trim(), List.of(_subs)));
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;

    return AlertDialog(
      title: Text(editing ? 'Edit category' : 'New ${widget.bucket.shortLabel.toLowerCase()} category'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _name,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) {
                    final value = (v ?? '').trim();
                    if (value.isEmpty) return 'Name is required';
                    if (widget.takenNames.contains(value.toLowerCase())) {
                      return 'This name is already used';
                    }
                    return null;
                  },
                ),
                if (editing)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Renaming doesn’t change transactions that are '
                      'already categorized.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  'Subcategories (optional)',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                if (_subs.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final s in _subs)
                        InputChip(
                          label: Text(s),
                          onDeleted: () => setState(() => _subs.remove(s)),
                        ),
                    ],
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _subInput,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _addSub(),
                        decoration: const InputDecoration(
                          hintText: 'Add a subcategory',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Add subcategory',
                      icon: const Icon(Icons.add_circle_outline),
                      onPressed: _addSub,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
