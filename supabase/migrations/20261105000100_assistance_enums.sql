-- Roadside assistance, part 1: new enum values.
--
-- Kept in their own migration because a value added with ALTER TYPE cannot be
-- used in the same transaction that adds it.

-- Garage mechanics: respond to roadside requests at their assigned garages.
alter type public.business_member_role add value if not exists 'mechanic';

-- In-app notifications and push for roadside assistance.
alter type public.notification_category add value if not exists 'assistance';
