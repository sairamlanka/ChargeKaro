# Customer support tickets

Customers raise tickets in the ChargeKaro app; support staff answer them in the Admin app.

## Roles

| Role | Support permissions | What they see |
|---|---|---|
| platform_admin, super_admin | all (implicit) | Everything, Support in the menu |
| admin | read, handle, manage | Support page; can reassign and act on any ticket |
| customer_support | read, handle | Only Support (their home page) and Notifications |
| compliance_reviewer | none | No Support page |

Permissions: `support.tickets.read` (queue and tickets), `support.tickets.handle` (accept, reply, resolve the tickets you hold), `support.tickets.manage` (reassign, act on anyone's ticket). They can be granted or removed per person with the existing permission overrides on the Admins page. Grant the role from Admins > Grant access > Customer support (the person needs a ChargeKaro login first).

Staff 2FA (20261120000300) applies: every support RPC and the RLS policies go through `has_platform_permission`, so once a support agent has an authenticator (or `security.mfa_required` is on), they need an aal2 session.

Customer phone and email are shown only to the agent holding the ticket and to managers.

## Ticket life cycle

`open` (in the queue) → accepted → `in_progress` ↔ `waiting_customer` → `resolved` → `closed`

- Only one agent can accept a ticket (row lock).
- A customer reply moves `waiting_customer` back to `in_progress`; replying to a `resolved` ticket within 7 days reopens it.
- "Put back in queue" returns a ticket to `open` and restarts the 15-minute clock.
- Internal notes are never shown to the customer (RPCs and RLS).
- Limits: 5 unfinished tickets per customer, 10 new tickets a day, 20 replies an hour.
- Deleting a customer account deletes their tickets.

## 15-minute escalation

`platform_settings.support.accept_sla_minutes` (default 15). pg_cron job `chargekaro-support-escalations` runs `public.run_support_escalations()` every minute. When a ticket has waited longer than the limit, it calls the `support-escalations` Edge Function (Vault secrets `functions_base_url` and `cron_secret`, same as push). The function sends one email listing the overdue tickets and marks them escalated (once per stay in the queue). Staff with `support.tickets.manage` also get an in-app notification.

Secrets:

| Secret | Example | Notes |
|---|---|---|
| `SUPPORT_ESCALATION_TO` | `chargekaroo@gmail.com` | Falls back to `SECURITY_ALERT_EMAIL` |
| `SUPPORT_ESCALATION_CC` | `sairam8458@gmail.com` | Comma separated |
| `ADMIN_APP_URL` | `https://graceful-gumption-d2177a.netlify.app` | Optional link in the email |
| `BREVO_API_KEY` + `BREVO_SENDER_EMAIL` | already set | Used first |
| `RESEND_API_KEY` + `EMAIL_FROM` | already set (key) | Used when Brevo is not set; needs a verified domain |

If no email provider works, the ticket is still marked escalated (`escalation_email = 'no_provider'`) and the in-app notification still goes out. A temporary send failure releases the claim and retries about 10 minutes later.
