import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../state.dart';
import 'restaurant_state.dart';

/// Veg / egg / non-veg mark, like the one on food packets.
class FoodTypeMark extends StatelessWidget {
  const FoodTypeMark(this.type, {super.key, this.size = 16});
  final FoodItemType type;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = switch (type) {
      FoodItemType.veg => const Color(0xFF16A34A),
      FoodItemType.egg => const Color(0xFFF59E0B),
      FoodItemType.nonVeg => const Color(0xFFDC2626),
    };
    return Semantics(
      label: type.label,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(border: Border.all(color: color, width: 1.6), borderRadius: BorderRadius.circular(3)),
        child: Center(
          child: Container(width: size * 0.45, height: size * 0.45, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        ),
      ),
    );
  }
}

/// Categories and dishes. Owners edit everything; restaurant staff only
/// switch items in or out of stock.
class MenuPage extends ConsumerWidget {
  const MenuPage({super.key, required this.restaurantId});
  final String restaurantId;

  Future<void> _category(BuildContext context, WidgetRef ref, {MenuCategory? existing}) async {
    final c = TextEditingController(text: existing?.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'New category' : 'Rename category'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Name', hintText: 'For example Tiffins, Biryani, Drinks'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    c.dispose();
    if (name == null || name.length < 2 || !context.mounted) return;
    final ok = await runAction(context,
        () => ref.read(restaurantRepositoryProvider).saveCategory(restaurantId, categoryId: existing?.id, name: name, sortOrder: existing?.sortOrder ?? 0));
    if (ok) ref.invalidate(restaurantProvider(restaurantId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = ref.watch(restaurantProvider(restaurantId));
    final access = ref.watch(currentAccessProvider);
    final canEdit = access?.canRestaurant(BusinessPermission.restaurantEdit, restaurantId: restaurantId) ?? false;
    final canStock = canEdit || (access?.canRestaurant(BusinessPermission.menuStock, restaurantId: restaurantId) ?? false);
    return Scaffold(
      appBar: AppBar(
        title: Text(r.value == null ? 'Menu' : '${r.value!.name} menu'),
        actions: [
          if (canEdit)
            IconButton(tooltip: 'Add category', icon: const Icon(Icons.create_new_folder_outlined), onPressed: () => _category(context, ref)),
        ],
      ),
      floatingActionButton: canEdit && r.value != null
          ? FloatingActionButton.extended(
              onPressed: () => showMenuItemEditor(context, ref, r.value!),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add item'),
            )
          : null,
      body: AsyncView(
        value: r,
        onRetry: () => ref.invalidate(restaurantProvider(restaurantId)),
        builder: (rest) {
          final menu = rest.menu ?? const RestaurantMenu();
          if (menu.items.isEmpty && menu.categories.isEmpty) {
            return EmptyState(
              icon: Icons.restaurant_menu_rounded,
              title: 'No items yet',
              message: canEdit
                  ? 'Add at least 3 dishes with prices and prep time. Customers see them when they book a charging slot nearby.'
                  : 'The owner has not added the menu yet.',
              action: canEdit
                  ? GradientButton(label: 'Add first item', icon: Icons.add_rounded, onPressed: () => showMenuItemEditor(context, ref, rest))
                  : null,
            );
          }
          final sections = <(MenuCategory?, List<MenuItem>)>[
            for (final c in menu.categories) (c, menu.itemsIn(c.id)),
            if (menu.itemsIn(null).isNotEmpty) (null, menu.itemsIn(null)),
          ];
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(restaurantProvider(restaurantId)),
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
              Text('Prices are before GST (${rest.gstPercent.toStringAsFixed(0)}%). The customer sees GST and the ₹14.99 platform fee at checkout.',
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              for (final (cat, items) in sections) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Row(children: [
                    Expanded(child: Text(cat?.name ?? 'Other items', style: Theme.of(context).textTheme.titleMedium)),
                    if (canEdit && cat != null)
                      PopupMenuButton<String>(
                        tooltip: 'Category options',
                        onSelected: (v) async {
                          if (v == 'rename') return _category(context, ref, existing: cat);
                          final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).deleteCategory(cat.id),
                              success: 'Category removed. Its items moved to Other items.');
                          if (ok) ref.invalidate(restaurantProvider(restaurantId));
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'rename', child: Text('Rename')),
                          PopupMenuItem(value: 'delete', child: Text('Delete category')),
                        ],
                      ),
                  ]),
                ),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text('No items in this category yet.', style: Theme.of(context).textTheme.bodySmall),
                  ),
                for (final i in items) _ItemTile(rest: rest, item: i, canEdit: canEdit, canStock: canStock),
              ],
            ]),
          );
        },
      ),
    );
  }
}

class _ItemTile extends ConsumerStatefulWidget {
  const _ItemTile({required this.rest, required this.item, required this.canEdit, required this.canStock});
  final Restaurant rest;
  final MenuItem item;
  final bool canEdit;
  final bool canStock;

  @override
  ConsumerState<_ItemTile> createState() => _ItemTileState();
}

class _ItemTileState extends ConsumerState<_ItemTile> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final i = widget.item;
    final t = Theme.of(context);
    final repo = ref.read(restaurantRepositoryProvider);
    return Card(
      child: ListTile(
        onTap: widget.canEdit ? () => showMenuItemEditor(context, ref, widget.rest, item: i) : null,
        leading: i.photoPath == null
            ? CircleAvatar(backgroundColor: t.colorScheme.surfaceContainerHighest, child: FoodTypeMark(i.itemType))
            : ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(repo.mediaUrl(i.photoPath!), width: 48, height: 48, fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => FoodTypeMark(i.itemType)),
              ),
        title: Row(children: [
          if (i.photoPath != null) ...[FoodTypeMark(i.itemType, size: 14), const SizedBox(width: 6)],
          Expanded(child: Text(i.name)),
        ]),
        subtitle: Text('${i.price.format()} · ${i.prepMinutes} min prep${i.isAvailable ? '' : ' · Out of stock'}',
            style: TextStyle(color: i.isAvailable ? null : t.colorScheme.error)),
        trailing: widget.canStock
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                Switch(
                  value: i.isAvailable,
                  onChanged: _busy
                      ? null
                      : (v) async {
                          setState(() => _busy = true);
                          final ok = await runAction(context, () => repo.setItemAvailable(i.id, v),
                              success: v ? '${i.name} is back in stock' : '${i.name} is out of stock');
                          if (ok) ref.invalidate(restaurantProvider(widget.rest.id));
                          if (mounted) setState(() => _busy = false);
                        },
                ),
                Text(i.isAvailable ? 'In stock' : 'Out', style: t.textTheme.labelSmall),
              ])
            : null,
      ),
    );
  }
}

/// Add or edit one dish.
Future<void> showMenuItemEditor(BuildContext context, WidgetRef ref, Restaurant rest, {MenuItem? item}) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: _ItemEditor(rest: rest, item: item),
    ),
  );
  if (changed == true) {
    ref.invalidate(restaurantProvider(rest.id));
    ref.invalidate(restaurantsProvider);
  }
}

class _ItemEditor extends ConsumerStatefulWidget {
  const _ItemEditor({required this.rest, this.item});
  final Restaurant rest;
  final MenuItem? item;

  @override
  ConsumerState<_ItemEditor> createState() => _ItemEditorState();
}

class _ItemEditorState extends ConsumerState<_ItemEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.item?.name);
  late final _desc = TextEditingController(text: widget.item?.description);
  late final _price = TextEditingController(text: widget.item == null ? '' : (widget.item!.price.paise / 100).toStringAsFixed(widget.item!.price.paise % 100 == 0 ? 0 : 2));
  late final _prep = TextEditingController(text: '${widget.item?.prepMinutes ?? 15}');
  late FoodItemType _type = widget.item?.itemType ?? FoodItemType.veg;
  late String? _category = widget.item?.categoryId;
  late String? _photo = widget.item?.photoPath;
  late bool _available = widget.item?.isAvailable ?? true;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _desc, _price, _prep]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp']);
    if (file == null || !mounted) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() => _busy = true);
    String? path;
    await runAction(context, () async {
      path = await ref
          .read(restaurantRepositoryProvider)
          .uploadItemPhoto(businessId: widget.rest.businessId, restaurantId: widget.rest.id, bytes: bytes, fileName: file.name);
    });
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (path != null) _photo = path;
    });
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final ok = await runAction(
      context,
      () => ref.read(restaurantRepositoryProvider).saveItem(
            widget.rest.id,
            itemId: widget.item?.id,
            name: _name.text.trim(),
            description: _desc.text.trim().isEmpty ? null : _desc.text.trim(),
            price: Money.tryParseRupees(_price.text)!,
            itemType: _type,
            prepMinutes: int.parse(_prep.text.trim()),
            categoryId: _category,
            photoPath: _photo,
            isAvailable: _available,
          ),
      success: 'Saved',
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.pop(context, true);
  }

  Future<void> _archive() async {
    final yes = await confirm(context,
        title: 'Remove ${widget.item!.name}?',
        message: 'It disappears from the menu. Old orders keep their copy.',
        confirmLabel: 'Remove',
        destructive: true);
    if (!yes || !mounted) return;
    final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).archiveItem(widget.item!.id), success: 'Removed');
    if (ok && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cats = widget.rest.menu?.categories ?? const <MenuCategory>[];
    return SafeArea(
      child: Form(
        key: _form,
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Text(widget.item == null ? 'New item' : 'Edit item', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          TextFormField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Dish name'),
            textCapitalization: TextCapitalization.words,
            validator: Validators.length(min: 2, max: 120, field: 'Name'),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _desc,
            decoration: const InputDecoration(labelText: 'Short description (optional)'),
            maxLines: 2,
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextFormField(
                controller: _price,
                decoration: const InputDecoration(labelText: 'Price (₹, before GST)', prefixText: '₹ '),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                validator: (v) {
                  final m = Money.tryParseRupees(v ?? '');
                  if (m == null) return 'Enter a price like 180';
                  if (m.paise < 100) return 'At least ₹1';
                  return null;
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextFormField(
                controller: _prep,
                decoration: const InputDecoration(labelText: 'Prep time (min)'),
                keyboardType: TextInputType.number,
                validator: Validators.intRange(1, 180, field: 'Prep time'),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          SegmentedButton<FoodItemType>(
            segments: [
              for (final t in FoodItemType.values)
                ButtonSegment(value: t, icon: FoodTypeMark(t, size: 14), label: Text(t.label)),
            ],
            selected: {_type},
            onSelectionChanged: (s) => setState(() => _type = s.first),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            initialValue: cats.any((c) => c.id == _category) ? _category : null,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('Other items')),
              for (final c in cats) DropdownMenuItem<String?>(value: c.id, child: Text(c.name)),
            ],
            onChanged: (v) => setState(() => _category = v),
          ),
          const SizedBox(height: 12),
          Row(children: [
            if (_photo != null)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(ref.read(restaurantRepositoryProvider).mediaUrl(_photo!), width: 56, height: 56, fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const Icon(Icons.image_not_supported_outlined)),
                ),
              ),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _pickPhoto,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(_photo == null ? 'Add photo (optional)' : 'Change photo'),
              ),
            ),
            if (_photo != null)
              IconButton(tooltip: 'Remove photo', onPressed: () => setState(() => _photo = null), icon: const Icon(Icons.close_rounded)),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('In stock'),
            value: _available,
            onChanged: (v) => setState(() => _available = v),
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
          if (widget.item != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              onPressed: _busy ? null : _archive,
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Remove from menu'),
            ),
          ],
        ]),
      ),
    );
  }
}
