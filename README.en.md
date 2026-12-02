# proxyforge

A small, auditable toolchain that turns one Linux VPS into a hardened proxy stack:
**VLESS + REALITY + Vision** on TCP/443, **VLESS + XHTTP** behind a CDN, and
**Hysteria 2** on UDP — with a single owner of port 443, an anti-scanner nginx
layer, and read-only verification instead of promises.

Everything is plain bash plus `.j2` templates. No daemon, no database, no control
panel of its own, no hidden state: every action is either `--check` (renders and
asserts, writes nothing) or `--apply` (writes files, validates, reloads).

## One-line install (v2, panel edition)

On a fresh Ubuntu 22.04/24.04 VPS, as root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)
```

The installer preflights the host (Ubuntu version, free TCP/443, DNS), runs a
short wizard, installs packages, enables BBR, sets up UFW, issues the certificate,
generates the config, then applies the roles and prints the panel credentials
(also saved to `/root/proxyforge-credentials.txt`, mode 600).

```bash
./install.sh --dry-run     # print the plan + read-only checks, change nothing
./install.sh --help
PANEL_ENABLED=false ./install.sh    # v1 mode: plain Xray, no 3x-ui panel
```

Manual, step-by-step installation is described below — the installer is only a
thin wrapper around the same scripts.

---

## What it does

| Layer | Role | Owns |
|---|---|---|
| `edge` | SNI router + masquerade site + fail-closed default server | TCP/443 (the only owner) |
| `panel` | 3x-ui behind nginx: web UI + subscription server, `externalProxy` on 443 | 127.0.0.1:2053 / 2096 |
| `botguard` | UA/path/rate filtering, `real_ip` trust | nginx snippets only |
| `xray` | VLESS+REALITY+Vision, VLESS+XHTTP (loopback) — **v1 mode only** | 127.0.0.1:9443 / 9444 |
| `hysteria` | Hysteria 2 (QUIC), optional salamander/gecko obfs | UDP/443 |
| `subscription` | Client links & bundles from config + keys — **v1 mode only** | `build/` only |
| `verify` | Anti-disclosure probes, MTU, OCSP, clean-IP | nothing (read-only) |

Two modes, one edge:

- **v2 (default, `panel.enabled: true`)** — 3x-ui owns the REALITY (`:9443`) and
  XHTTP (`:9444`) inbounds on loopback and serves its UI on `:2053` and its
  subscription endpoint on `:2096`, both behind nginx at secret paths. The panel
  and its subscription server never listen off `127.0.0.1`, and the panel's own
  TLS is left empty because edge terminates TLS on 443.
- **v1 (`panel.enabled: false`)** — `roles/xray` writes the Xray config directly
  and `roles/subscription` builds the client links; no panel, no database.


**Design invariant:** exactly one process listens on `:443`. Nginx terminates
unknown SNI and answers `444`; the REALITY domain is routed by SNI to a loopback
Xray inbound, and failed REALITY handshakes are forwarded to the cover site — so
a probe sees an ordinary TLS host, never a RST. See `docs/ARCHITECTURE.md` §4.

**Non-goals:** it does not manage DNS, does not touch the firewall/NAT, does not
configure a panel, and never edits another tool's config. Those steps are printed
for you to run.

---

## Requirements

- Linux VPS (Ubuntu 22.04/24.04 tested), root or sudo, systemd
- `bash` ≥ 5, `nginx`, `openssl` 3.x, `curl`, `iproute2`, `python3`
- `xray` and `hysteria` binaries (pass `--xray-bin` / `--hysteria-bin` if they are
  not on `PATH`); `dig` and `nc` for the optional verify checks
- A domain you control; the REALITY domain must resolve to the VPS
- Prepare the host first: [`docs/provisioning/os-prep.md`](docs/provisioning/os-prep.md)

---

## Quick start

```bash
git clone <repo> proxyforge && cd proxyforge

# 1. generate config/config.yaml + config/keys/ interactively (nothing else touched)
sudo scripts/bootstrap.sh

# 2. validate config against config/schema.yaml and render into build/ (no writes outside it)
scripts/render.sh --check
scripts/render.sh --out build/edge.example.com

# 3. dry-run every role — renders and asserts, writes nothing
sudo roles/edge/install.sh       --check
sudo roles/botguard/install.sh   --check
sudo roles/xray/install.sh       --check
sudo roles/hysteria/install.sh   --check
sudo roles/subscription/install.sh --check

# 4. apply (order matters: xray/hysteria first, edge last — it takes :443)
sudo roles/xray/install.sh       --apply
sudo roles/hysteria/install.sh   --apply
sudo roles/botguard/install.sh   --apply
sudo roles/edge/install.sh       --apply
sudo roles/subscription/install.sh --apply
```

`config/config.yaml`, `config/keys/` and `build/` are generated and gitignored.
`config/config.example.yaml` documents every key; `config/schema.yaml` is the
authority on types, required flags and regex constraints.

---

## Role commands

All role scripts share the same shape:

```
roles/<role>/install.sh [--check|--apply|--remove] [options]
```

| Script | Options | Exit codes |
|---|---|---|
| `scripts/bootstrap.sh` | `--force`, `--keys-dir DIR`; any prompt via env (`DOMAIN_MAIN=…`) | 0 ok · 2 refused |
| `scripts/render.sh` | `--check`, `--out DIR`, `--set key=value`, `--only NAME`, `--config`, `--schema`, `--templates` | 0 ok · 2 invalid config · 3 unresolved placeholder |
| `roles/edge/install.sh` | `--config`, `--build`, `--force`, `--allow-missing-cert` | 0 ok · 2 config · 3 nginx rejected · 4 precondition |
| `roles/botguard/install.sh` | `--config`, `--build` | 0 ok · 2 config · 3 nginx rejected · 4 precondition |
| `roles/xray/install.sh` | `--config`, `--build`, `--xray-bin PATH` | 0 ok · 2 config · 3 service/config rejected · 4 precondition |
| `roles/panel/install.sh` | `--config`, `--db PATH`, `--skip-install`, `--force` | 0 ok · 2 config · 3 install/db failed · 4 precondition |
| `roles/hysteria/install.sh` | `--config`, `--build`, `--hysteria-bin PATH` | 0 ok · 2 config · 3 service rejected · 4 precondition |
| `roles/subscription/install.sh` | `--config`, `--build` | 0 ok · 2 config · 3 secret missing · 4 precondition |
| `roles/verify/check.sh` | `--probe-host`, `--host`, `--probe-port`, `--scan-ports`, `--config` | 0 all PASS · 1 any FAIL |

Rendering the same config for a second subdomain on the same host, without
collisions:

```bash
scripts/render.sh --out build/site2 \
  --set domain.proxy=site2.example.com --set port.reality=9543 --set port.masq=8543
```

---

## Operating it

```bash
scripts/status.sh          # services, listeners, :443 ownership, rendered state (read-only)
tests/sanity.sh            # repo health: syntax, files, templates, config, secrets (read-only)
sudo roles/verify/check.sh --probe-host edge.example.com --scan-ports 22,80,8080
```

`status.sh` exits `0` when the stack is fully up **or** nothing is installed, and
`1` when it is degraded or more than one process owns `:443`.

`verify/check.sh` is the acceptance gate: clean-IP (DNSBL), route MTU, random-SNI
probe, direct-IP certificate disclosure, OCSP stapling, and the port surface you
pass in. It writes nothing and prints `PASS`/`WARN`/`FAIL` per check, exiting `1`
if anything failed.

Day-2 operations (logs, updates, key rotation, troubleshooting):
[`docs/operators.md`](docs/operators.md).

---

## Repository layout

```
proxyforge/
├── install.sh                   # one-line installer (v2): preflight -> wizard -> roles
├── README.md  LICENSE  .gitignore
├── docs/
│   ├── ARCHITECTURE.md          # design + the :443 traffic contract
│   ├── RESEARCH.md              # phase-1 findings (basis for the design)
│   ├── operators.md             # runbook: status, updates, troubleshooting
│   └── provisioning/os-prep.md  # host prep: packages, BBR, SSH, firewall, DNS
├── config/
│   ├── config.example.yaml      # every key, placeholder values only
│   ├── schema.yaml              # types, required flags, regex constraints
│   └── keys/                    # generated secrets (gitignored)
├── scripts/
│   ├── bootstrap.sh             # interactive config + key material
│   ├── render.sh                # schema check + template rendering
│   └── status.sh                # read-only stack summary
├── roles/
│   ├── edge/install.sh  edge/site-masquerade/
│   ├── botguard/install.sh  botguard/maps/
│   ├── xray/install.sh
│   ├── panel/install.sh         # 3x-ui behind edge (v2)
│   ├── hysteria/install.sh
│   ├── subscription/install.sh
│   └── verify/check.sh
├── templates/                   # all .j2 templates (nginx, xray, hysteria, systemd)
└── tests/sanity.sh              # non-destructive repo health check
```

---

## Security model, honestly stated

- **REALITY does the authentication.** The botguard layer only raises the cost of
  scanning: user agents are trivially spoofable. It is noise reduction, not access
  control.
- **Fail closed.** If `edge` is down, nothing answers on `:443` — silence is
  preferred over leaking a certificate.
- **Keys stay local.** `config/keys/` is generated on the host, `chmod 600`, and
  never leaves it; subscription output never embeds another client's secret.
- **Nothing is assumed clean.** `verify` proves non-disclosure from the outside
  instead of trusting configuration intent.
- Run this only on infrastructure you own or are authorised to operate, and comply
  with the laws that apply to you.

## License

MIT — see [LICENSE](LICENSE).
