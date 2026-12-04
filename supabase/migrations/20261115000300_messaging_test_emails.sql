-- Brevo email (2026-11-15). In MESSAGING_MODE=demo only addresses listed
-- here receive emails (like messaging_test_numbers for WhatsApp/SMS).
-- Add one with:
--   insert into public.messaging_test_emails (email, label) values ('you@example.com', 'me');

create table public.messaging_test_emails (
  email text primary key check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  label text,
  created_at timestamptz not null default now()
);

comment on table public.messaging_test_emails is
  'MESSAGING_MODE=demo: only these addresses receive emails. Lower case.';

alter table public.messaging_test_emails enable row level security;

create or replace function public.messaging_is_test_email(p_email text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.messaging_test_emails where email = lower(trim(coalesce(p_email, ''))));
$$;

revoke all on public.messaging_test_emails from public, anon, authenticated;
grant all on public.messaging_test_emails to service_role;
revoke all on function public.messaging_is_test_email(text) from public, anon, authenticated;
grant execute on function public.messaging_is_test_email(text) to service_role;
