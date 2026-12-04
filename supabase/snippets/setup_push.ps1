# One-time push setup for the hosted Supabase project (roadside alarm when the
# Business app is closed). Run from the repo root:
#   powershell -ExecutionPolicy Bypass -File supabase\snippets\setup_push.ps1 -KeyFile "C:\path\to\firebase-key.json"
#
# What it does:
#   1. Sets Edge Function secrets FCM_SERVICE_ACCOUNT_JSON and CRON_SECRET.
#   2. Enables pg_net, stores cron_secret + functions_base_url in Vault,
#      marks old unsent notifications as skipped, and schedules
#      dispatch-notifications every minute.
# Safe to run again (it overwrites the same secrets and the same cron job).
# No secret is printed or left on disk.

param(
  [Parameter(Mandatory = $true)][string]$KeyFile,
  [string]$ProjectRef = 'uonxnnqyeubepfmvwmaf'
)
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $KeyFile)) { throw "Key file not found: $KeyFile" }
$sa = Get-Content $KeyFile -Raw | ConvertFrom-Json
foreach ($f in 'project_id', 'client_email', 'private_key') {
  if (-not $sa.$f) { throw "This is not a Firebase service account key (missing $f). Use Project settings > Service accounts > Generate new private key." }
}
$gs = 'apps\business_app\android\app\google-services.json'
if (Test-Path $gs) {
  $appProject = (Get-Content $gs -Raw | ConvertFrom-Json).project_info.project_id
  if ($appProject -ne $sa.project_id) { throw "Key is for Firebase project '$($sa.project_id)' but the app uses '$appProject'." }
}
Write-Host "Firebase key OK (project $($sa.project_id))."

# Random 48-character cron secret.
$bytes = New-Object byte[] 36
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$cron = [Convert]::ToBase64String($bytes).Replace('+', 'A').Replace('/', 'B')

$tmp = Join-Path $env:TEMP ("ck_push_" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
try {
  # 1. Edge Function secrets (env file so the JSON is not on the command line).
  $json = $sa | ConvertTo-Json -Compress -Depth 5
  $envFile = Join-Path $tmp 'push.env'
  [IO.File]::WriteAllText($envFile, "FCM_SERVICE_ACCOUNT_JSON='$json'`nCRON_SECRET=$cron`n")
  Write-Host 'Setting Edge Function secrets...'
  npx supabase secrets set --project-ref $ProjectRef --env-file $envFile
  if ($LASTEXITCODE -ne 0) { throw 'secrets set failed' }

  # 2. Database side.
  $base = "https://$ProjectRef.supabase.co/functions/v1"
  $sql = @"
create extension if not exists pg_net with schema extensions;

do `$`$
begin
  if exists (select 1 from vault.secrets where name = 'cron_secret') then
    perform vault.update_secret((select id from vault.secrets where name = 'cron_secret'), '$cron');
  else
    perform vault.create_secret('$cron', 'cron_secret');
  end if;
  if exists (select 1 from vault.secrets where name = 'functions_base_url') then
    perform vault.update_secret((select id from vault.secrets where name = 'functions_base_url'), '$base');
  else
    perform vault.create_secret('$base', 'functions_base_url');
  end if;
end;
`$`$;

-- Old notifications were never pushed; don't send them all at once now.
update public.notifications
   set push_status = 'skipped', push_last_error = 'before_push_setup'
 where push_status in ('pending', 'sending') and created_at < now() - interval '10 minutes';

select cron.schedule('chargekaro-dispatch-notifications', '* * * * *', `$cron`$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'functions_base_url') || '/dispatch-notifications',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret',
      (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')),
    body := '{}'::jsonb);
`$cron`$);
"@
  $sqlFile = Join-Path $tmp 'push.sql'
  [IO.File]::WriteAllText($sqlFile, $sql)
  Write-Host 'Setting up Vault, cleanup and the every-minute job...'
  npx supabase db query --linked -f $sqlFile | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'database setup failed' }
}
finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host 'Done. Check:'
npx supabase db query --linked "select jobname, schedule, active from cron.job where jobname = 'chargekaro-dispatch-notifications'"
Write-Host 'Now delete the downloaded Firebase key file (it is stored in Supabase secrets).'
