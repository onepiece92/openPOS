import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/core/theme/tokens.dart';
import 'package:pos_app/core/utils/async_feedback.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/core/utils/money.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart'
    show receiptsDir;
import 'package:pos_app/features/expenses/data/receipt_photos.dart';
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/shared/widgets/app_sheet.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/features/usage/usage_providers.dart';
import 'package:pos_app/features/usage/domain/usage_event.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

// ── Providers ─────────────────────────────────────────────────────────────────

final expensesStreamProvider = StreamProvider.autoDispose<List<Expense>>((ref) {
  return ref.watch(databaseProvider).expensesDao.watchAll();
});

final expenseCategoriesStreamProvider =
    StreamProvider.autoDispose<List<ExpenseCategory>>((ref) {
  return ref.watch(databaseProvider).expensesDao.watchCategories();
});

// ── Screen ────────────────────────────────────────────────────────────────────

class ExpensesScreen extends ConsumerStatefulWidget {
  const ExpensesScreen({super.key});

  @override
  ConsumerState<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends ConsumerState<ExpensesScreen> {
  int? _selectedCategoryId; // null = All

  void _openForm({Expense? expense}) {
    showAppSheet(
      context: context,
      builder: (_) => _ExpenseForm(expense: expense),
    );
  }

  @override
  Widget build(BuildContext context) {
    final expensesAsync = ref.watch(expensesStreamProvider);
    final categoriesAsync = ref.watch(expenseCategoriesStreamProvider);
    final fmt = ref.watch(currencyFormatterProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(title: const Text('Expenses')),
      body: Column(
        children: [
          // Category filter chips
          categoriesAsync.when(
            data: (cats) => _CategoryChips(
              categories: cats,
              selected: _selectedCategoryId,
              onSelect: (id) => setState(() => _selectedCategoryId = id),
            ),
            loading: () => const SizedBox(height: 48),
            error: (_, __) => const SizedBox.shrink(),
          ),
          // List
          Expanded(
            child: expensesAsync.when(
              data: (all) {
                final cats = categoriesAsync.valueOrNull ?? [];
                final catMap = {for (final c in cats) c.id: c};

                final filtered = _selectedCategoryId == null
                    ? all
                    : all
                        .where((e) => e.categoryId == _selectedCategoryId)
                        .toList();

                final total = filtered.fold(0.0, (sum, e) => sum + e.amount);

                if (all.isEmpty) {
                  return AppEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: kEmptyExpensesTitle,
                    subtitle: kEmptyExpensesBody,
                    action: AppEmptyState.button(
                      key: const ValueKey('empty-expenses-action'),
                      label: kAddExpense,
                      onPressed: () => _openForm(),
                    ),
                  );
                }

                if (filtered.isEmpty) {
                  return AppEmptyState(
                    icon: Icons.search_off_rounded,
                    title: kNoExpensesInCategory,
                    action: AppEmptyState.quietButton(
                      key: const ValueKey('expenses-clear-filter'),
                      label: kClearFilter,
                      onPressed: () =>
                          setState(() => _selectedCategoryId = null),
                    ),
                  );
                }

                return Column(
                  children: [
                    _TotalBar(total: total, fmt: fmt, cs: cs),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, indent: 72),
                        itemBuilder: (_, i) => _ExpenseTile(
                          expense: filtered[i],
                          category: catMap[filtered[i].categoryId],
                          fmt: fmt,
                          onTap: () => _openForm(expense: filtered[i]),
                        ),
                      ),
                    ),
                  ],
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
            ),
          ),
        ],
      ),
      floatingActionButton: expensesAsync.hasError ||
              expensesAsync.valueOrNull?.isEmpty == false
          // Hidden while loading and while the list is empty (the empty
          // state has the button); a failed load still lets you add.
          ? FloatingActionButton.extended(
                onPressed: () => _openForm(),
                icon: const Icon(Icons.add_rounded),
                label: const Text(kAddExpense),
              )
          : null,
    );
  }
}

// ── Category filter chips ──────────────────────────────────────────────────────

class _CategoryChips extends StatelessWidget {
  const _CategoryChips({
    required this.categories,
    required this.selected,
    required this.onSelect,
  });

  final List<ExpenseCategory> categories;
  final int? selected;
  final ValueChanged<int?> onSelect;

  @override
  Widget build(BuildContext context) {
    if (categories.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        children: [
          _Chip(
            label: 'All',
            selected: selected == null,
            onTap: () => onSelect(null),
          ),
          ...categories.map(
            (c) => _Chip(
              label: c.name,
              selected: selected == c.id,
              color: _parseColor(c.color),
              onTap: () => onSelect(c.id),
            ),
          ),
        ],
      ),
    );
  }

  Color? _parseColor(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    try {
      final v = hex.replaceFirst('#', '');
      return Color(int.parse('FF$v', radix: 16));
    } catch (_) {
      return null;
    }
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.color,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
        showCheckmark: false,
        selectedColor: color?.withValues(alpha: 0.2),
        side: selected && color != null ? BorderSide(color: color!) : null,
      ),
    );
  }
}

// ── Total bar ─────────────────────────────────────────────────────────────────

class _TotalBar extends StatelessWidget {
  const _TotalBar({
    required this.total,
    required this.fmt,
    required this.cs,
  });
  final double total;
  final CurrencyFormatter fmt;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: cs.surfaceContainerLow,
      child: Row(
        children: [
          Text(
            'Total',
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
          ),
          const Spacer(),
          Text(
            fmt.format(total),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: cs.error,
              fontSize: 15,
              fontFamily: AppFonts.mono, fontFamilyFallback: AppFonts.monoFallback,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Expense tile ───────────────────────────────────────────────────────────────

/// Dates on expense rows and in the form. Built once, not per tile build.
final _expenseDateFormat = DateFormat('d MMM y');

class _ExpenseTile extends StatelessWidget {
  const _ExpenseTile({
    required this.expense,
    required this.fmt,
    required this.onTap,
    this.category,
  });

  final Expense expense;
  final ExpenseCategory? category;
  final CurrencyFormatter fmt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final dateLabel = _expenseDateFormat.format(expense.date.toLocal());
    final catColor = _parseColor(category?.color) ?? cs.primary;
    final receiptPath = expense.receiptImagePath;

    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: catColor.withValues(alpha: 0.15),
        child: Icon(Icons.receipt_long_rounded, color: catColor, size: 20),
      ),
      title: Text(
        category?.name ?? 'Uncategorised',
        style: tt.bodyLarge,
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              [dateLabel, if (expense.notes != null) expense.notes!]
                  .join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
          ),
          if (receiptPath != null)
            _ReceiptMark(path: receiptPath, color: cs.onSurfaceVariant),
        ],
      ),
      trailing: Text(
        fmt.format(expense.amount),
        style: tt.bodyMedium?.copyWith(
          fontWeight: FontWeight.bold,
          color: cs.error,
          fontFamily: AppFonts.mono, fontFamilyFallback: AppFonts.monoFallback,
        ),
      ),
    );
  }

  Color? _parseColor(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    try {
      final v = hex.replaceFirst('#', '');
      return Color(int.parse('FF$v', radix: 16));
    } catch (_) {
      return null;
    }
  }
}

// ── Expense form ───────────────────────────────────────────────────────────────

/// The small camera mark on a row whose receipt photo is still on disk.
///
/// The file is looked up off the build path, once per path — a synchronous
/// existsSync() in the tile's build stalled scrolling on slow storage.
class _ReceiptMark extends StatefulWidget {
  const _ReceiptMark({required this.path, required this.color});
  final String path;
  final Color color;

  @override
  State<_ReceiptMark> createState() => _ReceiptMarkState();
}

class _ReceiptMarkState extends State<_ReceiptMark> {
  bool _exists = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void didUpdateWidget(_ReceiptMark old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _exists = false;
      _check();
    }
  }

  Future<void> _check() async {
    final path = widget.path;
    final exists = await File(path).exists();
    if (mounted && path == widget.path && exists != _exists) {
      setState(() => _exists = exists);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_exists) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Icon(Icons.photo_camera_rounded, size: 12, color: widget.color),
    );
  }
}

class _ExpenseForm extends ConsumerStatefulWidget {
  const _ExpenseForm({this.expense});
  final Expense? expense;

  @override
  ConsumerState<_ExpenseForm> createState() => _ExpenseFormState();
}

class _ExpenseFormState extends ConsumerState<_ExpenseForm> {
  final _formKey = GlobalKey<FormState>();
  late final _amountCtrl = TextEditingController(
      text: widget.expense?.amount.toStringAsFixed(2) ?? '');
  late final _notesCtrl =
      TextEditingController(text: widget.expense?.notes ?? '');
  late DateTime _date;
  late int? _categoryId;
  // The saved photo is only deleted once the change is written; a photo
  // picked here and not saved is deleted when the form is left.
  ReceiptPhotoDraft? _photo;
  String? get _imagePath =>
      _photo != null ? _photo!.current : widget.expense?.receiptImagePath;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _date = widget.expense?.date ?? DateTime.now();
    _categoryId = widget.expense?.categoryId;
  }

  Future<ReceiptPhotoDraft> _draft() async => _photo ??= ReceiptPhotoDraft(
      saved: widget.expense?.receiptImagePath,
      receiptsDir: await receiptsDir());

  bool get _isEdit => widget.expense != null;

  @override
  void dispose() {
    // Cancelled (or closed) without saving: drop photos picked here.
    unawaited(_photo?.discard());
    _amountCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  // ── Image helpers ─────────────────────────────────────────────────────────

  void _showImageSourceSheet() {
    showAppSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_rounded),
              title: const Text('Take a photo'),
              onTap: () {
                Navigator.pop(context);
                _pickImage(ImageSource.camera);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text('Choose from gallery'),
              onTap: () {
                Navigator.pop(context);
                _pickImage(ImageSource.gallery);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickImage(ImageSource source) async {
    // Camera needs an explicit runtime permission. Gallery uses the Android
    // system Photo Picker (image_picker ^1.x default on Android 13+) and
    // ACTION_GET_CONTENT on older Android — neither requires a permission.
    if (source == ImageSource.camera) {
      final status = await Permission.camera.request();
      if (!status.isGranted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Camera permission denied'),
              action: SnackBarAction(
                label: 'Settings',
                onPressed: openAppSettings,
              ),
            ),
          );
        }
        return;
      }
    }
    final picker = ImagePicker();
    final xFile = await picker.pickImage(
      source: source,
      maxWidth: 1200,
      maxHeight: 1200,
      imageQuality: 70, // ~70% JPEG quality — good balance for receipts
    );
    if (xFile == null || !mounted) return;

    // Copied into the app's receipts folder (the picker's temp copy is
    // deleted). The photo it replaces is deleted only once the expense is
    // saved.
    final draft = await _draft();
    final destPath = await importPickedPhoto(xFile.path, draft.receiptsDir,
        tempDir: await getTemporaryDirectory(),
        name: '${const Uuid().v4()}.jpg');
    if (!mounted) {
      // The form was closed while the photo was copied: nothing keeps it.
      await deleteReceiptPhoto(destPath, draft.receiptsDir);
      return;
    }
    await draft.pick(destPath);
    if (mounted) setState(() {});
  }

  Future<void> _removeImage() async {
    if (_imagePath == null) return;
    await (await _draft()).remove();
    if (mounted) setState(() {});
  }

  // ── Add category dialog ──────────────────────────────────────────────────

  Future<void> _showAddCategoryDialog() async {
    final nameCtrl = TextEditingController();
    final newId = await showDialog<int>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text('New Category'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Category name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) return;
              final db = ref.read(databaseProvider);
              final id = await db.expensesDao.insertCategory(
                ExpenseCategoriesCompanion(
                  name: Value(name),
                ),
              );
              if (ctx.mounted) Navigator.pop(ctx, id);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (newId != null && mounted) {
      setState(() => _categoryId = newId);
    }
  }

  // ── Save / delete ─────────────────────────────────────────────────────────

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_categoryId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a category')),
      );
      return;
    }
    setState(() => _loading = true);

    final db = ref.read(databaseProvider);
    final usage = ref.read(usageCounterProvider);
    final entry = ExpensesCompanion(
      id: _isEdit ? Value(widget.expense!.id) : const Value.absent(),
      amount: Value(double.parse(_amountCtrl.text)),
      date: Value(_date),
      categoryId: Value(_categoryId!),
      notes:
          Value(_notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim()),
      receiptImagePath: Value(_imagePath),
    );

    // While the row is written, leaving the form must not delete the photo
    // it is about to point at (the sheet is also held open meanwhile).
    final draft = _photo;
    draft?.beginSave();
    final saved = await withErrorSnackbar(
      context,
      () async {
        if (_isEdit) {
          await db.expensesDao.updateExpense(entry);
        } else {
          await db.expensesDao.insert(entry);
          usage.record(UsageEvent.expenseAdded);
        }
        return true;
      },
      failurePrefix: 'Save failed',
    );

    // Written: only now may the photo it replaced be deleted.
    if (saved == true) {
      await draft?.committed();
    } else {
      draft?.saveFailed();
      // Closed while saving, and the save failed: drop the picked photos.
      if (!mounted) await draft?.discard();
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (saved == true) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final cs = Theme.of(context).colorScheme;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AppDialog(
        title: const Text('Delete expense?'),
        content:
            const Text('This will permanently remove this expense record.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            // foregroundColor inherited from filledButtonTheme via onPrimary
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      // Also delete the receipt image file
      final draft = await _draft();
      final db = ref.read(databaseProvider);
      await (db.delete(db.expenses)
            ..where((e) => e.id.equals(widget.expense!.id)))
          .go();
      // After the row is gone; only files inside the receipts folder (the
      // stored path may come from a restored backup).
      await draft.expenseDeleted();
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final categoriesAsync = ref.watch(expenseCategoriesStreamProvider);
    final cs = Theme.of(context).colorScheme;

    // Held open while saving: no back / barrier tap (PopScope) and no
    // swipe down (this detector wins the drag over the sheet's own).
    return PopScope(
      canPop: !_loading,
      child: GestureDetector(
        onVerticalDragStart: _loading ? (_) {} : null,
        child: _formBody(context, categoriesAsync, cs),
      ),
    );
  }

  Widget _formBody(BuildContext context,
      AsyncValue<List<ExpenseCategory>> categoriesAsync, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── Header ───────────────────────────────────────────────────
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _isEdit ? 'Edit Expense' : 'New Expense',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (_isEdit)
                    IconButton(
                      icon: Icon(Icons.delete_outline_rounded, color: cs.error),
                      onPressed: _delete,
                      tooltip: 'Delete',
                    ),
                ],
              ),
              const SizedBox(height: 20),

              // ── Amount ───────────────────────────────────────────────────
              TextFormField(
                controller: _amountCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
                ],
                autofocus: !_isEdit,
                decoration: const InputDecoration(
                  labelText: 'Amount *',
                  prefixIcon: Icon(Icons.attach_money_rounded),
                  border: OutlineInputBorder(),
                ),
                validator: (v) => validateMoneyAmount(v, noun: 'Amount'),
              ),
              const SizedBox(height: 14),

              // ── Category ─────────────────────────────────────────────────
              categoriesAsync.when(
                data: (cats) => DropdownButtonFormField<int>(
                  key: ValueKey(_categoryId),
                  initialValue: _categoryId,
                  decoration: const InputDecoration(
                    labelText: 'Category *',
                    prefixIcon: Icon(Icons.label_outline_rounded),
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    ...cats.map((c) => DropdownMenuItem(
                          value: c.id,
                          child: Text(c.name),
                        )),
                    DropdownMenuItem(
                      value: -1,
                      child: Row(
                        children: [
                          Icon(Icons.add_rounded, size: 18, color: cs.primary),
                          const SizedBox(width: 8),
                          Text('Add new category',
                              style: TextStyle(color: cs.primary)),
                        ],
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    if (v == -1) {
                      _showAddCategoryDialog();
                      return;
                    }
                    setState(() => _categoryId = v);
                  },
                ),
                loading: () => const LinearProgressIndicator(),
                error: (_, __) => const SizedBox.shrink(),
              ),
              const SizedBox(height: 14),

              // ── Date ─────────────────────────────────────────────────────
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_today_outlined),
                title: const Text('Date'),
                subtitle: Text(_expenseDateFormat.format(_date)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _pickDate,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(color: cs.outline),
                ),
              ),
              const SizedBox(height: 14),

              // ── Notes ────────────────────────────────────────────────────
              TextFormField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                  prefixIcon: Icon(Icons.notes_rounded),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),

              // ── Receipt photo ────────────────────────────────────────────
              if (_imagePath != null && File(_imagePath!).existsSync())
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.file(
                        File(_imagePath!),
                        height: 160,
                        width: double.infinity,
                        fit: BoxFit.cover,
                      ),
                    ),
                    Positioned(
                      top: -8,
                      right: -8,
                      child: GestureDetector(
                        onTap: _removeImage,
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: cs.error,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.close_rounded,
                              size: 14, color: cs.onError),
                        ),
                      ),
                    ),
                  ],
                )
              else
                // shape/textStyle/side inherited from outlinedButtonTheme
                OutlinedButton.icon(
                  onPressed: _showImageSourceSheet,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Add Receipt Photo'),
                ),
              const SizedBox(height: 24),

              // ── Save ─────────────────────────────────────────────────────
              SizedBox(
                height: 56,
                child: FilledButton(
                  onPressed: _loading ? null : _save,
                  style: AppTheme.ctaButtonStyle(cs),
                  child: _loading
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_isEdit ? 'Save Changes' : 'Add Expense'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
