// CORS allow-list (no imports, so http.ts and log.ts can use it).
// CORS_ALLOWED_ORIGINS: comma list of web origins (default: the Netlify admin
// site). CORS_ALLOW_LOCALHOST=false refuses http://localhost:*.

type Env = (name: string) => string | undefined;
const denoEnv: Env = (n) => Deno.env.get(n);

export const DEFAULT_ALLOWED_ORIGINS = ['https://graceful-gumption-d2177a.netlify.app'];

export function allowedOrigins(env: Env = denoEnv): string[] {
  const raw = env('CORS_ALLOWED_ORIGINS') ?? env('CORS_ALLOWED_ORIGIN');
  const list = (raw ?? '').split(',').map((s) => s.trim().replace(/\/+$/, '')).filter((s) => s && s !== '*');
  return list.length ? list : DEFAULT_ALLOWED_ORIGINS;
}

/** Whether a browser Origin may call our functions. No Origin (mobile apps, cron, webhooks) is fine. */
export function originAllowed(origin: string | null, env: Env = denoEnv): boolean {
  if (!origin) return true;
  const o = origin.replace(/\/+$/, '');
  if (allowedOrigins(env).includes(o)) return true;
  if (env('CORS_ALLOW_LOCALHOST') !== 'false' && /^http:\/\/(localhost|127\.0\.0\.1)(:\d{1,5})?$/.test(o)) return true;
  return false;
}

/** CORS headers for this request: the caller's origin when allowed, otherwise none. */
export function corsFor(req: Request, env: Env = denoEnv): Record<string, string> {
  const origin = req.headers.get('Origin');
  const base: Record<string, string> = {
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-ck-nonce, x-ck-ts, x-ck-device',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Access-Control-Max-Age': '600',
    Vary: 'Origin',
  };
  if (origin && originAllowed(origin, env)) base['Access-Control-Allow-Origin'] = origin.replace(/\/+$/, '');
  return base;
}

