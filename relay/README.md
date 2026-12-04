# ChargeKaro static-IP relay

Charger networks that whitelist caller IPs cannot be called from Supabase Edge Functions (no fixed IP).
The Edge Function `connector-availability` calls this relay instead, and the relay calls the partner from
its own static IP. Until you buy the server, everything runs in **demo mode** and nothing here is needed.

## How it fits

| Piece | Where | Mode switch |
| --- | --- | --- |
| Edge Function `connector-availability` | `supabase/functions/connector-availability/` | `RELAY_MODE=demo` (default) answers from our database |
| Relay server | this folder (`server.mjs`, no dependencies) | `RELAY_DEMO=true` answers a fixed sample |
| Partner API keys | relay only (`PARTNERS_JSON`) | never in the app or Supabase |

Every call from Supabase is signed (`x-ck-ts`, `x-ck-nonce`, `x-ck-signature` = HMAC-SHA256 of `ts.nonce.body`
with `RELAY_SECRET`), must be under 60 seconds old and is accepted once. Only `GET` to partners listed in
`PARTNERS_JSON` is possible.

## Deploy on AWS Lightsail (Mumbai), click by click

| Step | Where | What to do |
| --- | --- | --- |
| 1 | lightsail.aws.amazon.com | **Create instance** → Region **Mumbai (ap-south-1)** → Platform **Linux/Unix** → Blueprint **OS Only → Ubuntu 24.04 LTS** → plan **$5** (1 GB) → name `chargekaro-relay` → **Create** |
| 2 | Instance → **Networking** | **Attach static IP** → create `chargekaro-relay-ip` → attach. Write the IP down (example `13.200.10.20`): this is the IP you give the charger networks |
| 3 | Networking → **IPv4 firewall** | Keep SSH (22). **Add rule** HTTPS 443. Do not open 8787 |
| 4 | Your domain DNS (when you have one) | Add an `A` record `relay.chargekaro.in` → the static IP. Until then you can test with the IP and plain HTTP only from your PC |
| 5 | Instance → **Connect using SSH** | Run the commands below |

```bash
sudo apt update && sudo apt install -y docker.io caddy
git clone https://github.com/sairamlanka/ChargeKaro.git && cd ChargeKaro/relay
openssl rand -hex 32          # copy this: RELAY_SECRET
sudo docker build -t chargekaro-relay .
sudo docker run -d --restart unless-stopped --name relay -p 127.0.0.1:8787:8787 \
  -e RELAY_SECRET=<paste> -e RELAY_DEMO=true \
  -e PARTNERS_JSON='{}' chargekaro-relay
curl -s http://127.0.0.1:8787/health      # {"ok":true,"demo":true,...}
# HTTPS in front (Caddy gets a free certificate automatically):
echo 'relay.chargekaro.in { reverse_proxy 127.0.0.1:8787 }' | sudo tee /etc/caddy/Caddyfile && sudo systemctl reload caddy
```

Then in Supabase (from the repo root on your PC):

```bash
npx supabase secrets set RELAY_URL=https://relay.chargekaro.in RELAY_SECRET=<same value> RELAY_MODE=live
npx supabase secrets set STATION_PARTNERS_JSON='{"<our station id>": {"partner": "tata", "location_id": "IN-TPW-123"}}'
```

When a partner gives you an API key, restart the container with
`-e RELAY_DEMO=false -e PARTNERS_JSON='{"tata":{"base":"https://api.partner.example/ocpi/2.2","headers":{"Authorization":"Token <key>"}}}'`.

## Test locally

```bash
node --test relay/server.test.mjs
```
