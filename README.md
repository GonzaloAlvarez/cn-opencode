# cn-opencode

The [OpenCode](https://opencode.ai) background server of an operator Mac, published to the tailnet
as `https://<instance>.lab.gn.al` (today: `https://klausoc.lab.gn.al` on klaus). The clients are
OpenCode's own web UI in a phone browser and the OpenCode phone app; both see the same sessions as
the terminals on the Mac, because every `opencode` on the Mac already goes through that server.
Nothing exists on the LAN side, nothing is published on the Mac, the Mac does not have to be a
tailnet member, and OpenCode's own login is the credential. One command brings it up:

```sh
./opencode.sh klausoc
```

## Health checks first

```sh
./opencode.sh --status          # or just ./opencode.sh — status, then the usage
```

| Line | Healthy looks like | If not |
|---|---|---|
| `login agent` | `loaded (opens Docker Desktop at sign-in)` | re-run `./opencode.sh <instance>` |
| `containers` | four services `Up`, `ts-opencode` `(healthy)` | `docker compose -p cn-opencode logs --tail=50 <svc>`; nothing listed at all → Docker Desktop is not running (`open -g -a Docker`) |
| `tailnet` | `Running; node klausoc ip 100.64.0.x tags tag:svc` | `login needed → URL` means visit it; `tags NONE` means the tag was not granted at login — on the VPS `headscale nodes tag -i <id> -t tag:svc` |
| `opencode` | `server answering on 127.0.0.1:49374` | no OpenCode is running on the Mac: start `opencode` in a terminal (the first one spawns the server), or `opencode service start` |
| `proxy` | `reaches the Mac's server from the sidecar namespace` | the server is down (see above), or its port changed: re-run `./opencode.sh <instance>`, which re-reads it from `opencode service status` |
| `consul` | `passing` | `not registered` → the server is not answering, or the sidecar cannot reach `100.64.0.1:8500` (untagged node); `critical` → Consul's HTTP check from the VPS fails (node unreachable) |

From anywhere on the tailnet (the work Mac goes through `cn-socksnode`):

```sh
curl -sI --socks5-hostname 127.0.0.1:1055 https://klausoc.lab.gn.al/            # 200, LE wildcard
curl -s -o /dev/null -w '%{http_code}\n' --socks5-hostname 127.0.0.1:1055 https://klausoc.lab.gn.al/api/info   # 401 without credentials
```

`https://home.lab.gn.al` → **OpenCode connections** lists every server that answers right now. A
server that stops, or a Mac that leaves the tailnet, disappears from the list two minutes later and
its name answers 404 until it is back.

## How it works

```
phone (tailnet) ──https──▶ traefik-lab (VPS, LE wildcard)
                               │  route built from the Consul tags of opencode-<instance>
                               ▼
                 <instance>.ts.gn.al:49374   ts-opencode sidecar (tag:svc) on the Mac's Docker Desktop
                               │  proxy: socat in the sidecar namespace
                               ▼
                 host.docker.internal:49374 = the Mac's 127.0.0.1:49374   opencode serve --service
```

- **OpenCode stays on the Mac.** The server is the one every `opencode` terminal on the Mac uses
  (`opencode serve --service`, spawned by the first client, loopback only). This stack does not
  start, stop, reconfigure or rebind it. Sessions run on the Mac with the operator's shell
  environment; the phone is another client of the same server.
- **`ts-opencode`** is the tailnet identity, the `cn-collie` sidecar unchanged: it waits for the
  login instead of using containerboot, and asks for `tag:svc` at an interactive login (a tagged
  preauth key must not also request the tag, Headscale 0.29 rejects that).
- **`proxy`** is a `socat` in the sidecar's namespace. Docker Desktop reaches the Mac's loopback as
  `host.docker.internal`; the name comes from the sidecar's `/etc/hosts` (`extra_hosts`), which the
  namespace-joined containers share, because tailscaled owns `resolv.conf` there. Raw TCP, so event
  streams and WebSockets pass untouched.
- **`consul-register`** probes the server through the proxy and registers `opencode-<instance>` in
  VPS Consul (tag `opencode`, the Traefik router tags, an HTTP check on `/`) only while the probe
  succeeds. `DeregisterCriticalServiceAfter: 2m` removes it when the server or the Mac goes away.
- **`ts-opencode-watchdog`** recreates the two dependents when the sidecar comes back under a new
  network namespace (every Docker Desktop restart).
- **Login agent** `lab.gn.cn-opencode.docker` (`~/Library/LaunchAgents`, `RunAtLoad`,
  `open -g -a Docker`): Docker Desktop starts when the operator signs in, whatever its own
  "start at sign-in" setting says. That setting cannot be relied on from a script: writing
  `"AutoStart": true` into Docker Desktop's `settings-store.json` changes the checkbox but macOS
  keeps Docker's login item disabled (`sfltool dumpbtm`, klaus, 2026-12-12); only ticking it in the
  Docker Desktop window registers it. With FileVault there is no earlier moment than sign-in:
  nothing runs before the disk is unlocked.

## First install

Requirements on the Mac: Docker Desktop, the `opencode` CLI (gear `opencode`, ≥ 2.x: it needs
`opencode service` and `opencode pair`), `python3`, `curl`.

1. Clone next to the other stacks (`~/dev/cn-opencode`, or `~/dev/cloudnet/cn-opencode` on a
   thoth-managed Mac).
2. Optional, to skip the browser step: mint a one-hour tagged key on the VPS and put it in `.env`
   as `OPENCODE_AUTHKEY` (`cp .env.example .env` first):
   `headscale preauthkeys create --user 2 --tags tag:svc --expiration 1h`.
3. `./opencode.sh <instance>`. Without a key it prints a Headscale login URL: open it with the
   operator's Google account; the node registers as `tag:svc`. Blank `OPENCODE_AUTHKEY` afterwards,
   the identity lives in the `ts_state` volume.
4. `./opencode.sh --status` until `consul : passing` (within about a minute while an OpenCode
   server runs on the Mac).
5. `./opencode.sh --pair` on the Mac, then scan the QR with the OpenCode phone app, or open the
   printed link in the phone's browser. The link works once and expires after five minutes. The
   phone must be on the tailnet.

## Operations

| Task | How |
|---|---|
| Status | `./opencode.sh` |
| Pair a phone or browser | `./opencode.sh --pair` (wraps `opencode pair --url https://<instance>.lab.gn.al`) |
| Sign every paired device out | change the server password on the Mac: `opencode service set password …`, then `opencode service start` (this restarts the server) |
| Logs | `./opencode.sh --logs` |
| Update the images | `./opencode.sh --update` (pull + recreate; there is no Watchtower on a Mac and no daily updater here) |
| Stop everything | `./opencode.sh --down` — stops the containers and removes the login agent; keeps `ts_state` (no new login) |
| Forget the identity | `docker compose -p cn-opencode down -v`, then delete the stale node on the VPS (`headscale nodes list` / `headscale nodes delete -i <id>`) |
| Remove an instance completely | `./opencode.sh --down`; `docker volume rm cn-opencode_ts_state`; `docker image rm` the stack's images that nothing else uses; delete `.env`; delete the node on the VPS. Consul drops the service by itself after two minutes |
| After a Mac reboot | sign in → the login agent opens Docker Desktop → the containers return by their restart policy → the watchdog re-attaches the dependents. The connection is listed again once an OpenCode server runs on the Mac |
| Mac asleep or off | the node drops off; Consul deregisters the service after two minutes; on wake the loop re-registers within a minute |

## State, backup, restore

The only state is the sidecar's node key (`ts_state`); losing it means a new login and a stale node
to delete in Headscale. Sessions, configuration and the server password are OpenCode's own files on
the Mac (`~/.local/share/opencode`, `~/.config/opencode`) and are not this stack's to back up.

## Shared-infrastructure decisions

| Row | Decision |
|---|---|
| LAN DNS / LAN ingress / dynacat | **Skipped on purpose.** Tailnet-only: no Technitium or pfSense record, no `home.kaiser.lan` entry. Off the tailnet the name does not resolve (checked on the LAN and at a public resolver, 2026-12-12), and the VPS's public listener answers 404 for it. |
| Tailnet ingress | `consul-register` → `traefik-lab`; the LE wildcard already covers one label. |
| Policy | None needed: the node is `tag:svc`; `tag:infra → tag:svc:*` and `gonzaloab → tag:svc:*` exist. |
| Authentication | OpenCode's own: HTTP Basic with the server password, or the session a pairing link grants. No Authentik forward-auth: the phone app and the web UI call the server's API, and a browser gate in front of an API client breaks it. See [Who can reach it](#who-can-reach-it). |
| Metrics / logs / probes | **Deliberately none.** The Mac is a laptop: a blackbox target would page whenever the lid is closed. The Consul HTTP check and the Glance widget are the health surface. |
| Backups | None (see above). |
| Kauket | Nothing secret unless `OPENCODE_AUTHKEY` is used; like `cn-collie`, not Kauket-managed. |
| Homepages | Glance **OpenCode connections** widget (`cn-root-docker/tailnet/glance/glance.yml`), dynamic over Consul; no bookmark, monitor or dynacat row. |
| Resiliency | No `resiliency.yml` — the host is a Mac, not an `amun-docker` host. `opencode.sh` is the setup; the login agent starts Docker Desktop and the stack's own watchdog handles netns drift. |
| Updates | No Watchtower and no updater service; `./opencode.sh --update` by hand. Images: `tailscale/tailscale:latest`, `alpine/socat` and `curlimages/curl` pinned by tag, `docker:cli`. |

## Who can reach it

The headscale ACL lets every tailnet node open `*.lab.gn.al` on `traefik-lab` (family devices,
service sidecars, devboxes), and `tag:infra` plus the operator's devices can also reach the sidecar's
port directly. What stands between any of them and an agent that runs commands on the Mac is the
OpenCode server's password (HTTP Basic, user `opencode`) and the pairing links derived from it.
That is the same model `cn-collie` uses with its pairing codes. Keep the password long and random
(the default one is), never bind the server to `0.0.0.0` on a laptop that roams, and change the
password to revoke everything at once.

## Troubleshooting

- **The connection is not in the *OpenCode connections* widget and the URL answers 404.** Read
  `./opencode.sh --status` top to bottom. `containers : down` → Docker Desktop is not running
  (`open -g -a Docker`; the login agent does this at sign-in). `opencode : server NOT answering` →
  no OpenCode server on the Mac; open `opencode` there. `consul : not registered` with everything
  else healthy → the sidecar cannot reach Consul: check `tailnet` for `tags tag:svc`.
- **`proxy : does NOT reach the Mac's server` while `opencode` says it answers.** The port in `.env`
  is stale (re-run `./opencode.sh <instance>`), or the namespace cannot name the Mac:
  `docker compose -p cn-opencode exec proxy sh -c 'grep docker /etc/hosts'` must show
  `host.docker.internal`. A sidecar recreated without the `extra_hosts` entry loses it.
- **Works for a while after sign-in, then 502 after Docker Desktop restarted.** The dependents were
  left in the old network namespace; the watchdog recreates them within about 30 seconds
  (`docker compose -p cn-opencode logs ts-opencode-watchdog`).
- **The phone app does not accept the pairing link.** Open the same link in the phone's browser: the
  web UI is the same client. The link is single-use and lasts five minutes; run `--pair` again.
- **Sidecar loops on `requested tags [tag:svc] are invalid or not permitted`.** A tagged preauth key
  was combined with `--advertise-tags`; the compose file only asks for the tag on interactive
  logins, so this means the command was edited.
- **Renamed the instance.** The old node stays in Headscale and the old Consul service deregisters by
  itself after two minutes; delete the node by hand and pair the phone again.

## Linux hosts

This stack exists because Docker Desktop is the only way to give a Mac a second tailnet identity
without joining the Mac itself. A Linux box that is already a tagged tailnet node needs none of it:
publish its OpenCode port on `tailscale0` and register it in Consul with the same `opencode` tag.

## Files

| Path | Purpose |
|---|---|
| `opencode.sh` | operator entry point: bring-up, status, pair, logs, update, down; installs the login agent |
| `docker-compose.yml` | `ts-opencode`, `proxy`, `consul-register`, `ts-opencode-watchdog` (comments explain each choice) |
| `.env.example` | every variable with its reason; `.env` is written by `opencode.sh` and gitignored |

## License

GNU GPL v3 © 2026 Gonzalo Alvarez
