import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

/// One tab of a [SectionTabsPage]. Hidden when the caller lacks all of
/// [permissions] (empty = always shown).
class SectionTab {
  const SectionTab(this.key, this.label, this.builder, {this.permissions = const []});
  final String key;
  final String label;
  final WidgetBuilder builder;
  final List<String> permissions;
}

/// A menu section made of several pages, shown as tabs. Each tab is the
/// full page it replaces, without its own big title.
class SectionTabsPage extends ConsumerWidget {
  const SectionTabsPage({super.key, required this.title, required this.tabs, this.initialTab});

  final String title;
  final List<SectionTab> tabs;
  final String? initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(platformAccessProvider).value;
    final visible = tabs.where((t) => t.permissions.isEmpty || t.permissions.any((p) => access?.can(p) ?? false)).toList();
    if (visible.isEmpty) {
      return const EmptyState(icon: Icons.lock_outline, title: 'Not available for your role');
    }
    final start = visible.indexWhere((t) => t.key == initialTab);
    return DefaultTabController(
      length: visible.length,
      initialIndex: start < 0 ? 0 : start,
      child: PageFrame(
        title: title,
        scroll: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (visible.length > 1)
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [for (final t in visible) Tab(key: ValueKey('tab-${t.key}'), text: t.label)],
            ),
          Expanded(
            child: TabBarView(children: [
              for (final t in visible) EmbeddedPage(child: Builder(builder: t.builder)),
            ]),
          ),
        ]),
      ),
    );
  }
}
