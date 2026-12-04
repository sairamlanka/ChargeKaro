-- Push payloads now carry the notification's type and category, so the
-- dispatcher can send new roadside offers as call-style alerts (a ringing,
-- full-screen notification in the Business app) and everything else as a
-- normal notification. Same signature and behaviour otherwise.

create or replace function public.claim_push_notifications(p_limit int default 100)
returns table (notification_id uuid, recipient_id uuid, title text, body text, data jsonb, tokens text[])
language plpgsql
security definer
set search_path = ''
as $$
begin
  return query
  with claimed as (
    update public.notifications n
       set push_status = 'sending', push_attempts = n.push_attempts + 1, push_claimed_at = now()
     where n.id in (
       select q.id from public.notifications q
        where (q.push_status = 'pending'
               or (q.push_status = 'sending' and q.push_claimed_at < now() - interval '5 minutes'))
          and q.push_attempts < 5
        order by q.created_at
        limit least(greatest(p_limit, 1), 500)
        for update skip locked)
    returning n.id, n.recipient_id, n.title, n.body, n.data, n.type, n.category
  )
  select c.id, c.recipient_id, c.title, c.body,
         c.data || jsonb_build_object('type', c.type, 'category', c.category::text),
         coalesce((select array_agg(t.token) from public.device_tokens t
                    where t.user_id = c.recipient_id and t.revoked_at is null), '{}')
    from claimed c;
end;
$$;
