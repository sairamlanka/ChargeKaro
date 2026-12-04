-- Platform admin, part 1: the new role value.
--
-- Kept in its own migration because a value added with ALTER TYPE cannot be
-- used in the same transaction that adds it.
--
-- platform_admin sits above super_admin: it holds every permission, including
-- the ones marked platform_admin_only (user data writes and exports), and is
-- the only role that can grant those to a specific super admin.
alter type public.platform_role add value if not exists 'platform_admin' before 'super_admin';
