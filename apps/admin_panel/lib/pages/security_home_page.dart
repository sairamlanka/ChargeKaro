import 'package:flutter/material.dart';
import 'package:shared_models/shared_models.dart';

import '../widgets/section_tabs.dart';
import 'audit_page.dart';
import 'security_page.dart';

/// Security menu item: suspicious activity and the audit log.
class SecurityHomePage extends StatelessWidget {
  const SecurityHomePage({super.key, this.initialTab});
  final String? initialTab;

  @override
  Widget build(BuildContext context) => SectionTabsPage(
        title: 'Security',
        initialTab: initialTab,
        tabs: [
          SectionTab('activity', 'Suspicious activity', (_) => const SecurityPage(), permissions: [PlatformPermission.securityRead]),
          SectionTab('audit', 'Audit log', (_) => const AuditPage(), permissions: [PlatformPermission.auditRead]),
        ],
      );
}
