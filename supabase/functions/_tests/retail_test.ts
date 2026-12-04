import { assert, assertEquals, assertRejects, assertStringIncludes } from 'jsr:@std/assert@1.0.13';
import { type ClaimedMessage, dispatchCustomerMessages, type MessageSender, PermanentSendError, renderMessage, sendersFromEnv } from '../_shared/messaging.ts';
import { geocodeArea, PlaceCache } from '../_shared/geocode.ts';
import { HttpError } from '../_shared/http.ts';
import type { Db } from '../_shared/db.ts';

const payload = {
  reference: 'CKABCDEFGH12',
  station_name: 'Green Volt Koramangala',
  station_address: '80 Feet Road, Bengaluru',
  latitude: 12.93,
  longitude: 77.62,
  point_code: 'DC1',
  start_local: 'Thu 23 Oct 2026, 10:00 AM',
  end_local: '10:30 AM',
  duration_minutes: 30,
  amount_paise: 1200,
  payment_reference: 'pay_123',
};

const msg = (over: Partial<ClaimedMessage> = {}): ClaimedMessage => ({
  id: crypto.randomUUID(),
  channel: 'sms',
  template: 'booking_confirmed',
  destination: '+919800000001',
  payload,
  ...over,
});

function fakeDb(claimed: ClaimedMessage[]) {
  const completed: Record<string, unknown>[] = [];
  const db: Db = {
    rpc<T>(fn: string, args: Record<string, unknown> = {}) {
      if (fn === 'enqueue_booking_reminders') return Promise.resolve(2 as T);
      if (fn === 'claim_customer_messages') return Promise.resolve(claimed as T);
      if (fn === 'complete_customer_message') completed.push(args);
      return Promise.resolve(null as T);
    },
    orderOwner: () => Promise.resolve(null),
  };
  return { db, completed };
}

Deno.test('confirmation text carries reference, slot, amount and directions; html is escaped', () => {
  const sms = renderMessage(msg());
  assertStringIncludes(sms.text, 'CKABCDEFGH12');
  assertStringIncludes(sms.text, '₹12.00');
  assert(sms.text.split('\n').length <= 4, 'SMS stays short');
  const email = renderMessage(msg({ channel: 'email', destination: 'a@b.co', payload: { ...payload, station_name: '<b>X</b>' } }));
  assertStringIncludes(email.text, 'google.com/maps');
  assert(!email.html.includes('<b>X</b>'));
  assertEquals(email.subject, 'Booking confirmed: CKABCDEFGH12');
});

Deno.test('unconfigured channels are skipped, never reported as sent', async () => {
  const { db, completed } = fakeDb([msg(), msg({ channel: 'email', destination: 'a@b.co' })]);
  const summary = await dispatchCustomerMessages({ db, senders: [] });
  assertEquals(summary, { reminders_queued: 2, claimed: 2, sent: 0, skipped: 2, failed: 0, retry: 0, fallbacks: 0 });
  assert(completed.every((c) => c.p_status === 'skipped' && c.p_error === 'channel_not_configured'));
});

Deno.test('sent, permanent and transient outcomes are recorded distinctly', async () => {
  const a = msg();
  const b = msg();
  const c = msg();
  let call = 0;
  const sender: MessageSender = {
    channel: 'sms',
    send: () => {
      call++;
      if (call === 1) return Promise.resolve('SM1');
      if (call === 2) return Promise.reject(new PermanentSendError('twilio_21211'));
      return Promise.reject(new Error('timeout'));
    },
  };
  const { db, completed } = fakeDb([a, b, c]);
  const summary = await dispatchCustomerMessages({ db, senders: [sender] });
  assertEquals([summary.sent, summary.failed, summary.retry], [1, 1, 1]);
  assertEquals(completed.map((x) => x.p_status), ['sent', 'skipped', 'failed']);
  assertEquals(completed[0].p_provider_message_id, 'SM1');
});

Deno.test('senders are built only from complete provider secrets', () => {
  assertEquals(sendersFromEnv(() => undefined).length, 0);
  const env: Record<string, string> = { TWILIO_ACCOUNT_SID: 'AC1', TWILIO_AUTH_TOKEN: 't', RESEND_API_KEY: 'k', EMAIL_FROM: 'x@y.z' };
  assertEquals(sendersFromEnv((n) => env[n]).map((s) => s.channel), ['email']);
});

Deno.test('place search validates input and maps OpenStreetMap results inside India', async () => {
  await assertRejects(() => geocodeArea('a'), HttpError, 'Type 2 to 120 characters');
  let requested = '';
  let agent = '';
  const fake = (u: string, init?: RequestInit) => {
    requested = u;
    agent = new Headers(init?.headers).get('User-Agent') ?? '';
    return Promise.resolve(new Response(JSON.stringify({
      type: 'FeatureCollection',
      features: [
        { geometry: { coordinates: [78.35, 17.44] }, properties: { name: 'Gachibowli', city: 'Hyderabad', state: 'Telangana', postcode: '500032', countrycode: 'IN', type: 'district' } },
        { geometry: { coordinates: [78.35, 17.44] }, properties: { name: 'Gachibowli', city: 'Hyderabad', state: 'Telangana', postcode: '500032', countrycode: 'IN', type: 'district' } },
        { geometry: { coordinates: [78.36, 17.45] }, properties: { housenumber: '12', street: 'Old Mumbai Highway', city: 'Hyderabad', countrycode: 'IN', type: 'house' } },
        { geometry: { coordinates: [90.4, 23.8] }, properties: { name: 'Gachibowli Lane', countrycode: 'BD' } },
        { geometry: { coordinates: ['x', 17] }, properties: { name: 'Broken' } },
      ],
    })));
  };
  const r = await geocodeArea('Gachibowli', 'https://geo.example', fake, { latitude: 17.4, longitude: 78.4 });
  assertStringIncludes(requested, 'https://geo.example/api/?q=Gachibowli');
  assertStringIncludes(requested, 'bbox=68.0%2C6.0%2C97.5%2C37.6');
  assertStringIncludes(requested, 'lat=17.4&lon=78.4');
  assertStringIncludes(agent, 'ChargeKaro');
  assertEquals(r.results, [
    { label: 'Gachibowli', secondary: 'Hyderabad, Telangana, 500032', latitude: 17.44, longitude: 78.35, source: 'osm', precise: false },
    { label: '12 Old Mumbai Highway', secondary: 'Hyderabad', latitude: 17.45, longitude: 78.36, source: 'osm', precise: true },
  ]);
  assertStringIncludes(requested, 'zoom=8&location_bias_scale=0.6');
  // A city whose name starts with the query beats a road that shares it.
  const vja = await geocodeArea('Vijayawada', 'https://geo.example', () => Promise.resolve(new Response(JSON.stringify({
    features: [
      { geometry: { coordinates: [78.55, 17.35] }, properties: { name: 'Vijayawada Highway', city: 'Hyderabad', countrycode: 'IN', type: 'street' } },
      { geometry: { coordinates: [80.648, 16.506] }, properties: { name: 'Vijayawada', state: 'Andhra Pradesh', countrycode: 'IN', type: 'city' } },
    ],
  }))));
  assertEquals(vja.results.map((x) => [x.label, x.latitude]), [['Vijayawada', 16.506], ['Vijayawada Highway', 17.35]]);
  const none = await geocodeArea('zzzz', undefined, () => Promise.resolve(new Response(JSON.stringify({ features: [] }))));
  assertEquals(none.results, []);
  await assertRejects(() => geocodeArea('x y', undefined, () => Promise.resolve(new Response('{}', { status: 500 }))), HttpError);
  await assertRejects(() => geocodeArea('x y', undefined, () => Promise.reject(new Error('offline'))), HttpError, 'Place search is temporarily unavailable');
});

Deno.test('place answers are cached by query and nearby area, expire, and drop the oldest', () => {
  let now = 0;
  const cache = new PlaceCache(2, 1000, () => now);
  const one = { results: [] };
  assertEquals(PlaceCache.key(' Gachi ', { latitude: 17.441, longitude: 78.349 }), PlaceCache.key('gachi', { latitude: 17.44, longitude: 78.35 }));
  assert(PlaceCache.key('gachi') !== PlaceCache.key('gachi', { latitude: 17.44, longitude: 78.35 }));
  cache.set('a', one);
  assertEquals(cache.get('a'), one);
  now = 1001;
  assertEquals(cache.get('a'), undefined);
  cache.set('a', one);
  cache.set('b', one);
  cache.set('c', one);
  assertEquals(cache.get('a'), undefined);
  assertEquals(cache.get('c'), one);
});

Deno.test('reverse lookup names the area: neighbourhood and city, India only', async () => {
  const { reverseArea } = await import('../_shared/geocode.ts');
  let asked = '';
  const fake = (url: string) => {
    asked = url;
    return Promise.resolve(Response.json({ features: [{ properties: { countrycode: 'IN', locality: 'LB Nagar', city: 'Hyderabad' } }] }));
  };
  assertEquals(await reverseArea(17.35, 78.55, 'https://photon.test', fake), { label: 'LB Nagar, Hyderabad' });
  assert(asked.includes('/reverse') && asked.includes('lat=17.35000'));
  await assertRejects(() => reverseArea(51.5, -0.1, 'https://photon.test', fake), HttpError);
  const none = () => Promise.resolve(Response.json({ features: [] }));
  assertEquals(await reverseArea(17.35, 78.55, 'https://photon.test', none), { label: null });
});
