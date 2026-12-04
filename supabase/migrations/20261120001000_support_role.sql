-- Customer support, part 1: the new role and notification category.
--
-- Kept in its own migration because a value added with ALTER TYPE cannot be
-- used in the same transaction that adds it (see 20261107000100).
--
-- customer_support sits at the bottom of the platform hierarchy:
--   platform_admin > super_admin > admin > compliance_reviewer / customer_support
-- It only sees and handles customer support tickets (20261120001100).
alter type public.platform_role add value if not exists 'customer_support' after 'compliance_reviewer';
alter type public.notification_category add value if not exists 'support';
