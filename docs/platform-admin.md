# Platform admin and the Users area

Migrations: `20261107000100_platform_admin_role.sql`, `20261107000200_platform_admin_users.sql`.
Tests: `supabase/tests/platform_admin.test.mjs`, `apps/admin_panel/test/users_test.dart`.

## Roles (highest first)

| Role | What it holds |
| --- | --- |
| `platform_admin` | Every permission. Only role that can edit, approve/reject or export user data, manage platform admins, change a super admin's permissions, and grant a "platform admin only" permission. |
| `super_admin` | Every permission except those with `platform_permissions.platform_admin_only = true` (`users.manage`, `users.export`), so user data is read-only. A platform admin can grant either one to a specific super admin from Admins → tune icon. |
| `admin`, `compliance_reviewer` | Role defaults plus overrides, as before. No user permissions by default. |

Rules live in `private.has_platform_permission_for()` and in `grant_platform_role`,
`revoke_platform_role` and `set_platform_permission_override`. The app only hides
what the database would refuse anyway.

The first platform admin is set once from a trusted context:

```
npx supabase db query --linked "select public.bootstrap_platform_admin('you@example.com')"
```

After that, platform admins grant roles from the Admin Panel.

## Users area (Admin Panel → Users)

- **Retailer**: customer accounts (not platform staff, not business members; same rule as the dashboard count), with booking and roadside totals and pending account-deletion requests.
- **Power station**: owners, managers and staff of businesses that offer charging. One row per membership.
- **Garage**: owners, mechanics and members with roadside permissions of businesses that run a garage.

| Action | Permission | RPC |
| --- | --- | --- |
| List, counts, detail, deletion requests | `users.read` | `admin_list_users`, `admin_user_counts`, `admin_get_user`, `admin_list_deletion_requests` |
| Edit a name | `users.manage` | `admin_update_user_name` |
| Revoke / restore business access (not owners) | `users.manage` | `admin_set_member_status` |
| Approve / reject account deletion | `users.manage` | `admin_decide_account_deletion` |
| CSV export (audited as `users.export`) | `users.export` | `admin_export_users` |

Approving a deletion removes name, phone, email and receipt email from the profile
and sets `deleted_at`; bookings stay for finance records. The Supabase Auth login
itself is not removed yet (needs a service-role Edge Function).

## Dashboard drill-down

Every dashboard figure opens its page with matching filters: stations by status,
`/stations/points` for charging points, bookings by status and the dashboard date
range, applications by queue, Users → Retailer for customer figures, Finance for
money figures, Roadside requests for roadside figures.
