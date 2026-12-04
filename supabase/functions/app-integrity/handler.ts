// Device checks reported by the apps at start-up, LOG ONLY: nothing is
// blocked yet. Each report becomes a security event when something looks
// wrong, so the Suspicious activity page shows it.
//
// Body: {
//   app: 'retail' | 'business' | 'admin',
//   device_id, rooted: boolean, root_signals: string[],   // from the app's root check
//   integrity_token?: string, integrity_nonce?: string      // Play Integrity (Android release builds)
// }
//
// Play Integrity is decoded with Google's API when PLAY_INTEGRITY_SA_JSON
// (a service account with the Play Integrity API enabled; FCM_SERVICE_ACCOUNT_JSON
// is used when it is the same Google Cloud project) is set.

export interface IntegrityVerdict {
  requestDetails?: { requestPackageName?: string; nonce?: string };
  appIntegrity?: { appRecognitionVerdict?: string; packageName?: string };
  deviceIntegrity?: { deviceRecognitionVerdict?: string[] };
  accountDetails?: { appLicensingVerdict?: string };
}

export interface IntegrityDeps {
  decode?: (packageName: string, token: string) => Promise<IntegrityVerdict>;
  record: (e: { kind: string; severity: 'info' | 'warning' | 'critical'; details: Record<string, unknown> }) => Promise<void>;
  packages: Record<string, string>; // app -> Android package name
}

const APPS = new Set(['retail', 'business', 'admin']);

export async function handleIntegrity(body: Record<string, unknown>, deps: IntegrityDeps) {
  const app = typeof body.app === 'string' && APPS.has(body.app) ? body.app : 'unknown';
  const signals = Array.isArray(body.root_signals)
    ? body.root_signals.filter((s): s is string => typeof s === 'string').map((s) => s.slice(0, 40)).slice(0, 10)
    : [];
  const out: { rooted: boolean; integrity: string } = { rooted: body.rooted === true, integrity: 'not_checked' };

  if (out.rooted) {
    await deps.record({ kind: 'device.rooted', severity: 'warning', details: { app, signals } });
  }
  if (body.emulator === true) {
    await deps.record({ kind: 'device.emulator', severity: 'info', details: { app } });
  }

  const token = body.integrity_token;
  const pkg = deps.packages[app];
  if (typeof token === 'string' && token.length > 20 && token.length < 10000 && pkg && deps.decode) {
    try {
      const v = await deps.decode(pkg, token);
      const device = v.deviceIntegrity?.deviceRecognitionVerdict ?? [];
      const appOk = v.appIntegrity?.appRecognitionVerdict === 'PLAY_RECOGNIZED';
      const deviceOk = device.includes('MEETS_DEVICE_INTEGRITY') || device.includes('MEETS_STRONG_INTEGRITY');
      const nonceOk = !body.integrity_nonce || v.requestDetails?.nonce === body.integrity_nonce;
      out.integrity = appOk && deviceOk && nonceOk ? 'ok' : 'failed';
      if (out.integrity === 'failed') {
        await deps.record({
          kind: 'device.integrity_failed',
          severity: 'warning',
          details: { app, app_verdict: v.appIntegrity?.appRecognitionVerdict ?? null, device_verdict: device, nonce_ok: nonceOk },
        });
      }
    } catch (err) {
      out.integrity = 'error';
      await deps.record({ kind: 'device.integrity_error', severity: 'info', details: { app, error: String(err).slice(0, 200) } });
    }
  }
  // Log-only mode: the app is never told to stop.
  return { ok: true, mode: 'log_only', ...out };
}
