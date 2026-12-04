-- Restaurants and food pre-orders, part 1: enum values that the next
-- migration uses. Postgres can't use a new enum value in the same
-- transaction that adds it, so these live in their own file.

-- Restaurant staff: see and handle food orders at their assigned restaurants,
-- and mark menu items out of stock. Never prices, menu, payouts or team.
alter type public.business_member_role add value if not exists 'restaurant_staff';

-- Notifications about restaurants and food orders.
alter type public.notification_category add value if not exists 'food';
