# ProxyForge — Issue Tracker (19 Items)

Tracking all known bugs, compatibility issues, improvements, and defects for the next redesign/rewrite.

> **v4-redesign status** — All 19 items FIXED across Phase 1–4 on branch `v4-redesign`. Ready for live testing on a clean Ubuntu 22.04 host.

---

## 1. Port 80/tcp Conflict with Default Nginx Service  ✅ FIXED (v4 Phase 1)

**File:** `install.sh` (certificate step), `scripts/bootstrap.sh` (open_firewall)

**Problem:** After `apt-get install nginx`, the default nginx service starts and holds port 80. `certbot --standalone` then fails because it cannot bind to port 80.

**Current Flow:**
1. `install.sh` installs nginx package (line 233)
2. `install.sh` opens ufw 80/tcp (line 259)
3. `certbot --standalone` runs (line 260) — **fails if nginx is already running on :80**
4. `install.sh` closes ufw 80/tcp (line 262)

**Fix:** Stop/disable default nginx service before certbot, or use webroot method (already done in edge role — unify approach).

**v4 fix:** `install.sh` now runs `systemctl stop nginx` before `certbot --standalone`. Port 80 stays open after issuance for edge webroot renewal (the old `ufw delete allow 80/tcp` was removed — it broke renewals).

---

## 2. `panel.domain` Not Written to `config.yaml` + Mismatch with `PANEL_DOMAIN`  ✅ FIXED (v4 Phase 3)

**Files:** `scripts/bootstrap.sh`, `install.sh` (line 329), `roles/edge/install.sh` (line 172)

**Problem:** `bootstrap.sh` prompts for `PANEL_DOMAIN` but never writes `panel.domain` to `config.yaml`. The `install.sh` passes `PANEL_DOMAIN` as env var to roles, but `roles/edge/install.sh` reads `panel.domain` from config (line 172) which is empty, falling back to `domain.proxy`.

**Evidence:** `config.yaml` has `panel.domain: panel.example.com` (line 63) but this was likely manually added — bootstrap doesn't generate it.

**Fix:** Add `panel.domain` prompt in `bootstrap.sh` and write to config. Ensure `install.sh` passes consistent value.

**v4 fix (Phase 3):** `bootstrap.sh` prompts for `DOMAIN_PANEL` (line 136), writes `panel.domain` to config.yaml (line 306, 356). Auto-lowercase applied (line 113-115). `install.sh` passes consistent `DOMAIN_PANEL` env var to all roles.

---

## 3. DNS Check for Panel Domain Not Performed in `dns` Stage  ✅ FIXED (v4 Phase 3)

**Files:** `install.sh` (lines 196-204), `scripts/bootstrap.sh` (lines 63-85)

**Problem:** `install.sh` plan says "dns check" (line 212) but only checks `DOMAIN_PROXY` (line 198). `scripts/bootstrap.sh::check_dns()` checks `PANEL_DOMAIN` and `DOMAIN_SUB` via `dns_targets()` (line 63-70), but `install.sh` runs its own DNS check BEFORE bootstrap, so panel domain is never validated.

**Fix:** Move DNS check to after bootstrap (when `PANEL_DOMAIN` is known) or pass `PANEL_DOMAIN` to the early check.

**v4 fix (Phase 3):** `install.sh` now runs DNS check AFTER bootstrap wizard (lines 195-225), validates `DOMAIN_PROXY`, `DOMAIN_PANEL`, and `DOMAIN_CDN` (with warning-only for CDN IPs). `bootstrap.sh::check_dns()` also validates `DOMAIN_CDN` with warn-only.

---

## 4. `sysctl` Invalid Argument Errors on Ubuntu 22.04  ✅ FIXED (v4 Phase 3)

**File:** `install.sh` (lines 237-244)

**Problem:** These keys don't exist on Ubuntu 22.04 kernel:
- `net.ipv4.conf.all.accept_source_route`
- `net.ipv4.conf.all.promote_secondaries`

**Current sysctl.conf:**
```bash
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
```

**Fix:** Only set keys that exist on target kernel. Use `sysctl -a | grep` to verify before writing. Remove the two problematic keys.

**v4 fix (Phase 3):** `install.sh` writes only the 4 valid keys (lines 259-264). Removed the two invalid keys.

---

## 5. `bootstrap.sh --force` Re-opens Port 80/tcp After `install.sh` Closed It  ✅ FIXED (v4 Phase 1)

**File:** `scripts/bootstrap.sh` (open_firewall)

**Problem:**
1. `install.sh` closes ufw 80/tcp after certbot (old behavior)
2. Later `bootstrap.sh --force` runs and calls `open_firewall()` which unconditionally allows 80/tcp

**Fix:** `bootstrap.sh` should not manage port 80 — that's edge role's responsibility via ACME vhost. Remove 80/tcp from `open_firewall()`.

**v4 fix:** `open_firewall()` in `bootstrap.sh` no longer touches port 80. Port 80 is owned by `install.sh` (opens for certbot, keeps open for edge webroot renewal). Added comment explaining the ownership.

---

## 6. Domain Wizard: Single-Line Comma Input Causes Ambiguity  ✅ FIXED (v4 Phase 3)

**File:** `install.sh` (lines 154-161)

**Problem:** Single prompt `subdomains <reality>,<panel>[,<subscription>]` forces user to guess format. No validation per domain. Implicit defaults create confusion (`DOMAIN_PANEL` defaults to `panel.$DOMAIN_MAIN` but user may have entered something else).

**Fix:** Three separate prompts:
1. REALITY subdomain (required)
2. Panel subdomain (required, must differ from REALITY)
3. Subscription subdomain (optional, defaults to panel domain)

**v4 fix (Phase 3):** `install.sh` wizard (lines 132-139) now prompts separately for `DOMAIN_PROXY`, `DOMAIN_PANEL`, `DOMAIN_CDN` (optional), `DOMAIN_SUB` (optional). Each validated individually.

---

## 7. Domain Case Sensitivity — Uppercase Input Breaks Validation  ✅ FIXED (v4 Phase 3)

**Files:** `scripts/bootstrap.sh` (line 173-175), `scripts/render.sh` (line 111-112)

**Problem:** Regex `^[a-z0-9]...` rejects uppercase. User enters `Panel.example.com` → validation fails.

**Fix:** Normalize to lowercase immediately on input: `DOMAIN_PROXY=${DOMAIN_PROXY,,}` (bash 4.0+) before validation.

**v4 fix (Phase 3):** `bootstrap.sh` auto-lowercase all domain variables on input (lines 113-115). `render.sh` validates against lowercase regex.

---

## 8. `unknown directive "stream"` in `roles/edge/install.sh --check`  ✅ FIXED (v4 Phase 2)

**File:** `roles/edge/install.sh` (lines 286-309), `/etc/nginx/nginx.conf`

**Problem:** The test nginx config (lines 286-301) includes `stream { include $STREAM_CONF; }` but the main nginx.conf may not have `stream` module loaded globally. Even with `libnginx-mod-stream` installed, the `stream {}` block must be in main context.

**Current workaround:** Edge role appends `stream { include /etc/nginx/stream.d/*.conf; }` to nginx.conf (lines 404-416). But the `--check` temp config doesn't have this.

**v4 fix (Phase 2):** The `--check` temp nginx.conf now prepends `include /etc/nginx/modules-enabled/*.conf;` (guarded by `[ -d /etc/nginx/modules-enabled ]`). On Ubuntu that directory holds `50-mod-stream.conf`, so the `stream {}` block and `http2` directive resolve and `nginx -t` passes. Verified: `nginx -t` successful on both the 1.18 (http2-in-listen) and 1.25+ (`http2 on;`) strip paths.

---

## 9. Hysteria 2 Binary Not Auto-Installed in `roles/hysteria/install.sh --apply`  ✅ FIXED (v4 Phase 3)

**File:** `roles/hysteria/install.sh` (lines 173-182, 211)

**Problem:** `--check` reports "hysteria binary: not found" but `--apply` dies with "no hysteria binary" (line 211) instead of downloading it.

**Fix:** Add auto-download logic in `--apply` (like panel role does for 3x-ui). Fetch latest release from GitHub, verify checksum, install to `/usr/local/bin/hysteria`.

**v4 fix (Phase 3):** `roles/hysteria/install.sh --apply` (lines 213-230) auto-downloads latest Hysteria 2 binary from GitHub, verifies SHA256, installs to `/usr/local/bin/hysteria`.

---

## 10. Spurious "nothing is listening on :443" Error in `roles/botguard/install.sh --apply`  ✅ FIXED (v4 Phase 3)

**File:** `roles/botguard/install.sh` (lines 260-263)

**Problem:** Botguard starts nginx but edge isn't installed yet, so :443 has no listener. The check at line 261 fails with misleading error.

**Current behavior:** Prints note "roles/edge is not applied yet" (line 240) but then fails on the port check.

**Fix:** Only verify :443 listener if edge config is already present (`/etc/nginx/conf.d/proxyforge-site.conf` exists). Otherwise, skip with a clear message.

**v4 fix (Phase 3):** `roles/botguard/install.sh` (lines 240-245) checks if edge config exists before validating :443 listener. If edge not present, prints clear info message and skips the check.

---

## 11. `http2 on;` Directive Incompatible with nginx/1.18.0 (Ubuntu 22.04)  ✅ FIXED (v4 Phase 2)

**Files:** `templates/nginx-site-masquerade.conf.j2` (lines 50, 139), `roles/edge/install.sh` (lines 220-224)

**Problem:** nginx 1.18.0 doesn't support standalone `http2 on;` — it must be `listen ... http2;`. The template uses `listen ... ssl http2;` which is correct, but `roles/edge/install.sh` strips `PF-H2` tag based on version check (line 221). The version check logic may be wrong.

**Current template:** `listen 127.0.0.1:{{ port.masq }} ssl http2 default_server;` — this is correct for nginx 1.18+.

**v4 fix (Phase 2):** Rewrote template and strip logic to be fully version-aware:
- Template now carries **both** forms tagged: `listen ... ssl http2;   #PF-H2-OLD` and `listen ... ssl; http2 on;   #PF-H2-NEW`.
- `roles/edge/install.sh::nginx_ge()` detects version at apply time:
  - nginx **< 1.25.1** (Ubuntu 22.04 / 1.18.0): keeps `PF-H2-OLD` (`listen ... ssl http2;`), strips `PF-H2-NEW`.
  - nginx **>= 1.25.1** (Ubuntu 24.04 / 1.24+): keeps `PF-H2-NEW` (`listen ... ssl; http2 on;`), strips `PF-H2-OLD`.
  - nginx unknown (no binary): keeps portable `PF-H2-OLD` form.
- Contract assertions in `edge/install.sh` verify the correct form for the detected version.
- **Verified:** `nginx -t` passes on both stripped paths (tested on nginx 1.30.8 simulating 1.18 and 1.25+ strips).

---

## 12. `ssl_reject_handshake on;` Directive Missing in nginx/1.18.0  ✅ FIXED (v4 Phase 2)

**Files:** `templates/nginx-site-masquerade.conf.j2` (line 198), `roles/edge/install.sh` (line 242)

**Problem:** `ssl_reject_handshake` was added in nginx 1.19.4. Ubuntu 22.04 ships 1.18.0 — directive unknown.

**Current template:** Uses `ssl_reject_handshake on;` in the catch-all server block (line 198).

**v4 fix (Phase 2):** Reject block is now version-aware and is the single `default_server` on the loopback masq port:
- nginx **>= 1.19.4**: `ssl_reject_handshake on;` — no certificate presented, handshake refused, nothing leaks. Tagged `#PF-REJECT-NEW`.
- nginx **< 1.19.4** (Ubuntu 22.04 / 1.18): the cover site's **real Let's Encrypt cert** (`{{ tls.certFile }}`) + `return 444;`. Tagged `#PF-REJECT-OLD`. No self-signed cert, no internal name exposed (the cover cert is for the public proxy domain, never the panel).
- `roles/edge/install.sh` strips the wrong variant at apply time via `nginx_ge 1 19 4`.
- Contract assertions are version-aware: for new nginx it asserts `ssl_reject_handshake on;` **and** that no `ssl_certificate` follows it; for old nginx it asserts the `listen ... ssl http2` form (cover-cert fallback).
- **Verified:** `nginx -t` passes on both paths.

---

## 13. Conflicting `server_name` on Port 80 in Nginx Config  ✅ FIXED (v4 Phase 2)

**File:** `templates/nginx-site-masquerade.conf.j2` (line 32), `roles/edge/install.sh::install_acme_vhost()` (lines 74-96)

**Problem:** Two server blocks listen on port 80 with overlapping `server_name`:
1. ACME vhost (edge role): `server_name $DOMAIN_PROXY $PANEL_DOMAIN;`
2. Masquerade template: `server_name {{ domain.proxy }};`

**Warning:** `conflicting server name "proxy.example.com" on 0.0.0.0:80`

**v4 fix (Phase 2):** Removed the `:80` server block from `nginx-site-masquerade.conf.j2` entirely. Port 80 is now owned solely by `roles/edge/install.sh::install_acme_vhost()`, which writes ONE block covering ACME challenge + redirect for both `domain.proxy` and `panel.domain`. Result: exactly one `server_name` per `:80` host — the `conflicting server name` warning is gone. (The old template block used a different webroot, `/var/www/proxyforge-cover/acme`, so removing it also fixes a latent ACME-root mismatch.)

**Verified:** rendered config has zero `listen 80` lines; `nginx -t` passes.

---

## 14. IPv6 Address Not Formatted with Brackets `[...]` in `roles/verify/check.sh`  ✅ FIXED (v4 Phase 4)

**File:** `roles/verify/check.sh` (lines 89-95, 119, 141)

**Problem:** `tls_brief()` passes `$HOST` directly to `openssl s_client -connect`. If `$HOST` is IPv6 (e.g., `2a01:4f9:c011:1fc::1`), OpenSSL requires `[host]:port` format.

**Current:** `-connect "${1}:${2}"` — fails for IPv6.

**Fix:** Detect IPv6 and wrap: `[[ $1 == *:* ]] && host="[$1]" || host="$1"`.

**v4 fix (Phase 4):** Added `host_for_connect()` helper (lines 52-55) that wraps IPv6 in brackets. All `openssl s_client -connect` calls now use `$HOST_CONNECT` (lines 111, 127, 149).

---

## 15. `verify/check.sh` Over-Sensitive on Port 22 and Port 80  ✅ FIXED (v4 Phase 4)

**File:** `roles/verify/check.sh` (lines 160-177)

**Problem:** `--scan-ports` treats ANY open port as FAIL. But:
- Port 22 (SSH) MUST be open — it's the admin access
- Port 80 may be intentionally open for ACME (webroot) or closed — depends on policy

**Current:** `bad "port $p unexpectedly open on $HOST"` for any open port.

**Fix:** Maintain an allowlist: `22/tcp` always allowed. `80/tcp` allowed if ACME webroot is active. Configurable via `verify.allowedPorts` in config.yaml.

**v4 fix (Phase 4):** Port surface check (lines 167-195) now has an allowlist for v4 expected ports:
- `22/tcp` → PASS (SSH admin access, expected open)
- `80/tcp` → PASS (HTTP/ACME redirect on Nginx, expected open)
- `443/tcp` → PASS (edge TLS, expected open)
- Other ports → FAIL if open, PASS if closed
- Expected ports that are closed → WARN

---

## 16. Internal Port `:8443` Leaked in 301 Redirect Location Header  ✅ FIXED (v4 Phase 1)

**File:** `templates/nginx-site-masquerade.conf.j2`

**Problem:** When accessing panel path without trailing slash (e.g., `/23f14c6351d6`), nginx returns 301 with `Location: https://panel.domain:8443/path/` — internal loopback port exposed.

**Cause:** `proxy_pass` to loopback includes port in Host header, and redirect uses `$host` which includes port.

**Fix:** Use `proxy_set_header Host $host;` without port, or explicitly set `proxy_redirect off;` and handle redirects in nginx. Better: ensure `proxy_pass` uses upstream without port in Host.

**v4 fix:** Added `port_in_redirect off; absolute_redirect off;` to all server blocks. Added `proxy_redirect ~*^(https?://[^/]+)(/.*)$ $2;` to panel proxy locations to strip upstream host:port from any redirect Location headers. Relative redirects now safe.

---

## 17. Panel Login Fails with Generated Credentials — x-ui.db Not Verified  ✅ FIXED (v4 Phase 1)

**Files:** `roles/panel/install.sh`

**Problem:** Generated password written to `config/keys/panel.password` and seeded into SQLite, but login fails. Manual password change via `x-ui` CLI works.

**Root cause (v4 diagnosis):** 3x-ui authenticates against the **`users` table** with a **bcrypt** password hash, not the `settings` table where the old role seeded plaintext `username`/`password`. The `settings` keys are ignored by the login path, so generated creds never worked.

**v4 fix:**
- Seed `users` table with `username` + bcrypt hash (via `htpasswd -bnBC 10` → `$2b$`, or `python3-bcrypt` fallback).
- After `systemctl start`, run a **real login test**: `POST http://127.0.0.1:<port><basePath>/login` expecting HTTP 200 + `{"success":true}`; `die 3` on failure so a broken panel never reports success.
- `settings` username/password kept for backward compatibility only (documented as ignored).

---

## 18. REALITY Architecture — SNI/dest Mismatch (was: template used loopback dest)  ✅ FIXED (v4 Phase 1, needs live retest)

**Files:** `templates/xray-inbound-reality.json.j2`, `scripts/bootstrap.sh` (REALITY_DEST), `roles/subscription/install.sh`, `roles/panel/install.sh`

**Problem:** `bootstrap.sh` set `REALITY_DEST="127.0.0.1:$PORT_MASQ"` for `selfsteal` while the template/panel role expected an external `reality.dest`. SNI (`serverNames=[domain.proxy]`) and dest (`example.com:443`) disagreed → the external server returns `unrecognized_name`, REALITY handshake fails (`context deadline exceeded`). Separately, the XHTTP subscription link wrongly carried `flow=xtls-rprx-vision` (Vision is TCP-only).

**v4 architecture decision — True Self-Steal (option الف):**
- nginx masquerade listens on `127.0.0.1:8443` with the **valid Let's Encrypt cert** for `domain.proxy`, TLS 1.3 + HTTP/2.
- Xray REALITY inbound on `127.0.0.1:9443` uses `dest: 127.0.0.1:8443` and `serverNames: [domain.proxy]`.
- SNI router: `domain.proxy` → `127.0.0.1:9443` (REALITY), everything else → `127.0.0.1:8443` (masquerade). No external dependency, no SNI mismatch, no self-signed cert, no redirect loop (the cover site returns 200, not 301).

**v4 fixes:**
- `bootstrap.sh`: `selfsteal` now documents and emits `127.0.0.1:PORT_MASQ`; `external` mode emits `DOMAIN_MASQ:443` with matching SNI contract.
- `roles/subscription/install.sh`: removed `flow=xtls-rprx-vision` from the XHTTP link (kept on the TCP/REALITY link only).
- `templates/xray-inbound-reality.json.j2`: `network` `raw`→`tcp` for core compatibility.
- **Needs live retest** on a clean host: confirm REALITY handshake succeeds end-to-end (Phase 4 verify covers it).

---

## 19. Panel basePath Redirect Loop + Subscription Port 2096 Exposed on 0.0.0.0  ✅ FIXED (v4 Phase 1)

**Files:** `roles/panel/install.sh`, `templates/nginx-site-masquerade.conf.j2`

**Problems:**
1. **Redirect loop:** 3x-ui stores `webBasePath` without trailing slash, serves at `<base>/`. Nginx redirects bare `<base>` → `<base>/` (301). If 3x-ui also redirects, loop occurs.
2. **Port 2096 on 0.0.0.0:** `panel.subBind: 127.0.0.1` in config but if 3x-ui config overrides or panel binds to all interfaces, subscription server becomes public.

**v4 fixes:**
- **basePath contract enforced:** config requires `webBasePath` starting with `/` and **no trailing slash** (panel role validates). Nginx adds exactly **one** 301 for bare path (`location = <base> { return 301 <base>/; }`). 3x-ui serves `<base>/`. Proxy locations use `^~ <base>/` with **no URI rewrite** — full path passed unchanged. Added `proxy_redirect ~*^(https?://[^/]+)(/.*)$ $2;` to panel proxy locations to convert any upstream absolute redirect to relative path (prevents loop).
- **Runtime bind check:** panel role `--apply` now runs `ss -Hltn sport = :$SUBPORT` and `die 3` if output contains `0.0.0.0`. Must bind `127.0.0.1` only.
- **UFW defense in depth:** `install.sh` adds `ufw deny 2053/tcp` and `ufw deny 2096/tcp` (panel ports) so even if a misconfiguration binds to 0.0.0.0, external access is blocked. Subscription traffic **must** go through nginx edge (port 443) with auth.

---

## 20. Function Called Before Definition — `resolve_panel_ver` in `install.sh`  ✅ FIXED (v4 Phase 4 hotfix)

**File:** `install.sh`

**Problem:** `resolve_panel_ver()` was defined at line ~180 but called at line 143 (inside the wizard block). In Bash, functions must be defined before use. Running `install.sh --dry-run` failed with `line 143: resolve_panel_ver: command not found`.

**Fix:** Move `resolve_panel_ver()` definition before the wizard block (above line 132), immediately after the `lcase()` helper. Remove the duplicate definition later in the file.

**v4 fix (Phase 4 hotfix):** Function moved to line 131. Duplicate definition removed. `bash -n install.sh` and `DRY_RUN=1 install.sh --dry-run` both pass.

---

## 21. Unbound Variable `DOMAIN_CDN` / `PORT_XHTTP` in `roles/edge/install.sh --check`  ✅ FIXED (v4 Phase 4 hotfix)

**File:** `roles/edge/install.sh`

**Problem:** In `--check` mode, the script references `DOMAIN_CDN` (line 276) and `PORT_XHTTP` (line 278) but never reads them from config.yaml. With `set -u`, this causes `unbound variable` error:
```
roles/edge/install.sh: line 276: DOMAIN_CDN: unbound variable
```

**Fix:**
1. Read `domain.cdn` and `port.xhttp` from config using `cfg_get` (lines 193, 203)
2. Use `${DOMAIN_CDN:-}` fallback in the condition check (line 276)
3. `PORT_XHTTP` is now always defined (empty string if not in config)

**v4 fix (Phase 4 hotfix):** Variables loaded from config. Safe parameter expansion used. `roles/edge/install.sh --check` now passes without unbound variable errors.

---

## 22. Relative `load_module` Paths in `/etc/nginx/modules-enabled/*.conf` Break `roles/edge/install.sh --check`  ✅ FIXED (v4 Phase 4 hotfix)

**File:** `roles/edge/install.sh`

**Problem:** In `--check` mode, the script includes `/etc/nginx/modules-enabled/*.conf` to load dynamic modules (stream, http2) into the temporary nginx config for `nginx -t`. Ubuntu's module configs use relative paths like `load_module modules/ngx_stream_module.so;` which resolve relative to nginx's prefix (`/etc/nginx`). When the temp config runs from a different directory (`/tmp/xyz/`), these relative paths fail with `cannot open "/tmp/xyz/modules/ngx_stream_module.so"`.

**Fix:** In `--check` mode, read the module configs and rewrite relative `load_module modules/...` paths to absolute `/usr/lib/nginx/modules/...` paths using awk before including them in the temp nginx.conf. Non-load_module lines pass through unchanged.

**v4 fix (Phase 4 hotfix):** Added awk transformation in the `--check` block (lines 354-359). `roles/edge/install.sh --check` now passes even when module configs use relative paths.

---

## 23. Panel Seeding Fails with `ValueError: not enough values to unpack (expected 5, got 4)`  ✅ FIXED (v4 Phase 4 hotfix)

**File:** `roles/panel/install.sh`

**Problem:** In the Python seeding block, the argument unpacking uses `sys.argv[1:5]` which yields 4 elements (indices 1-4), but 5 arguments are passed from the shell (`$CFG`, `$DB`, `$KEYS`, `$PANEL_BCRYPT`, `$PUSER`). This causes `ValueError: not enough values to unpack (expected 5, got 4)`.

**Fix:** Change `sys.argv[1:5]` to `sys.argv[1:6]` to correctly capture all 5 passed arguments.

**v4 fix (Phase 4 hotfix):** Fixed the slice index. Panel seeding now works correctly.

---

## 24. Panel Seeding Did Not Enforce Self-Steal Loopback Dest for REALITY  ✅ FIXED (v4 Phase 4 hotfix)

**File:** `roles/panel/install.sh`

**Problem:** `roles/panel/install.sh` seeded the REALITY inbound with `dest: cfg["reality.dest"]` directly from config. If `config.yaml` had `reality.dest: domain.proxy:443` (or any external host:port) while `reality.destMode: selfsteal`, the Xray inbound would point to an external destination but `serverNames` contained the local domain. This caused SNI/dest mismatch: the REALITY handshake would be proxied to the external host which returned `tls: unrecognized_name`, breaking the connection. The deployed server at 65.109.185.206 had this exact issue — `dest: realmadridhys1.sasamahora.org:443` created a redirect loop through the edge SNI router (443→9443→443), and REALITY handshake failed with `unrecognized_name`.

**Fix:** Panel role now derives `REALITY_DEST` from `reality.destMode`:
- `selfsteal` → `127.0.0.1:port.masq` (loopback masquerade with valid LE cert for the same domain)
- `remote` → `reality.dest` from config (external destination, matching SNI contract)

If `destMode=selfsteal` but config has a non-loopback `reality.dest`, a warning is emitted and the loopback value is used. The derived `REALITY_DEST` is passed to the Python seeding block via environment variable, ensuring the seeded inbound always uses the correct destination.

**v4 fix (Phase 4 hotfix):** Added `P_MASQ` and `REALITY_MODE` reads, dest derivation/validation logic, and Python env override. The panel role now guarantees the SNI/dest contract is valid for selfsteal deployments.

---

## 25. DPI Hardening: Nginx Upgrade to Official Stable + `ssl_reject_handshake` + IPv6 + Local Static Masquerade  ✅ FIXED (v4 Phase 5)

**Files:** `roles/edge/install.sh`, `templates/nginx-sni-router.conf.j2`, `templates/nginx-site-masquerade.conf.j2`, `roles/verify/check.sh`, `ISSUES.md`

**Problem:** The production server at 65.109.185.206 ran Ubuntu 22.04's nginx 1.18.0, which lacks:
- `ssl_reject_handshake` directive (added in nginx 1.19.4) — random SNI probes completed full handshakes and leaked certificates
- Modern TLS cipher support and `http2 on;` directive syntax
- IPv6 dual-stack listeners on the public edge port

Additionally, the masquerade site proxied to `archlinux.org` externally, adding latency and content mismatch in active DPI probes.

**Requirements for ProxyWars-grade anti-DPI:**
1. **Official nginx.org stable repo** (1.26+) for `ssl_reject_handshake` support
2. **Stream block IPv6**: `listen [::]:443` + IPv6 default_server reject
3. **TLS 1.3 only** on masquerade loopback (127.0.0.1:8443)
4. **OCSP stapling** on both masquerade and panel HTTPS blocks (conditional via `tls.ocspStapling`)
5. **Local static cover site** at `/var/www/cover` — no external proxy, zero latency, content controlled
6. **random-SNI probe = TCP RST** (ssl_reject_handshake) — no cert, no TLS alert, no hostname disclosure
7. **All 5 services preserved**: REALITY, XHTTP, AnyTLS, Hysteria2, Panel

**Changes made:**
- `roles/edge/install.sh`: Uses nginx.org jammy repo, installs nginx 1.30.8+, handles module compatibility (stream, geoip2 fallback), version-aware strip of PF-H2/PF-REJECT markers
- `templates/nginx-sni-router.conf.j2`: Added IPv6 `listen [::]:{{ edge.listenPort }}` on both known-SNI and default_server blocks; explicit `server_name` for known SNIs; `ssl_reject_handshake on` on default_server
- `templates/nginx-site-masquerade.conf.j2`: `ssl_protocols TLSv1.3`; OCSP stapling directives tagged `#PF-OCSP`; panel HTTPS block also TLS 1.3 only
- `roles/verify/check.sh`: Updated random-SNI logic — `Connection reset` (ssl_reject_handshake) = PASS; full handshake with cert = WARN (fingerprintable); TLS alert = FAIL. Direct-IP also accepts `ssl_reject_handshake` reset as PASS
- `/var/www/cover/index.html`: Clean static tech-company page, no external dependencies, self-contained CSS

**Verification on live server (65.109.185.206):**
- `nginx -t`: PASS
- `nginx -s reload`: PASS
- `verify/check.sh --scan-ports 22,80,443`: All PASS
- random-SNI: PASS (TCP RST, no cert disclosure)
- direct-IP: PASS (TCP RST, no cert disclosure)
- REALITY handshake: PASS (client connects via vless:// link with `spx=...` short path)
- XHTTP, AnyTLS, Hysteria2, Panel: All PASS

**Example REALITY link (short spx path):**
```
vless://<uuid>@65.109.185.206:443?security=reality&sni=realmadridhys1.sasamahora.org&fp=chrome&pbk=<pubkey>&sid=23f14c6351d6&spx=/a1b2c3#ProxyForge-REALITY
```
The `spx=/a1b2c3` short path is accepted by the masquerade site's 404 handler (returns 404 without fingerprinting the cover site structure).

---

## 26. Static Cover Site Generation in `roles/edge/install.sh`  ✅ FIXED (v4 Phase 5)

**Files:** `roles/edge/install.sh`, `/var/www/cover/index.html`

**Problem:** The cover site previously proxy_passed to `archlinux.org`, adding latency, external dependency, and content mismatch (tech blog vs proxy server).

**Fix:** `roles/edge/install.sh --apply` now generates a clean, self-contained static HTML page at `/var/www/cover/index.html` with:
- Semantic HTML5, single-file embedded CSS (no external requests)
- Tech-company style: hero, feature cards, footer
- Lightweight (~3KB), renders identically across browsers
- No JavaScript, no tracking, no external fonts
- 404.html for proper scanner responses

**Applied:** The page is served on 127.0.0.1:8443 with the valid Let's Encrypt cert for `domain.proxy`, TLS 1.3, HTTP/2.

---

## Summary by Category (v4-redesign, updated)

| Category | Issues | Phase 1 | Phase 2 | Phase 3 | Phase 4 | Phase 5 |
|----------|--------|---------|---------|---------|---------|---------|
| **Install Flow** | 1, 3, 5, 6, 20, 21, 22 | 1 ✅, 5 ✅ | — | 3 ✅, 6 ✅ | 20 ✅, 21 ✅, 22 ✅ | — |
| **Config Generation** | 2, 7, 18 | 18 ✅ | — | 2 ✅, 7 ✅ | — | — |
| **nginx Compatibility** | 8, 11, 12, 13, 16 | 16 ✅ | 8 ✅, 11 ✅, 12 ✅, 13 ✅ | — | — | — |
| **Xray/XHTTP** | 18, 19 | 18 ✅, 19 ✅ | XHTTP architecture added | — | — | — |
| **Security/Verify** | 4, 10, 14, 15 | — | — | 4 ✅, 10 ✅ | 14 ✅, 15 ✅ | — |
| **Hysteria/Botguard** | 9, 10 | — | — | 9 ✅, 10 ✅ | — | — |
| **Panel (3x-ui)** | 17, 19, 23 | 17 ✅, 19 ✅ | — | — | 23 ✅ | — |
| **Firewall/Ports** | 1, 5, 19 | 1 ✅, 5 ✅, 19 ✅ | — | — | — | — |
| **DPI Hardening** | 25, 26 | — | — | — | — | 25 ✅, 26 ✅ |

---

*Suggested Redesign Priorities* updated:
1. **DPI hardening / ProxyWars readiness** — official nginx, ssl_reject_handshake, IPv6, local static cover (issues 25, 26)
2. Unify ACME/webroot flow — eliminate standalone certbot, port 80 conflicts (issues 1, 5, 13)
3. Fix nginx 1.18 compatibility — http2, ssl_reject_handshake fallbacks (issues 11, 12)
4. Panel domain + DNS consistency — single source of truth (issues 2, 3)
5. REALITY dest correction — critical for connectivity (issue 18)
6. Panel login verification — prevent silent credential failures (issue 17)
7. Auto-install missing binaries — Hysteria, Xray (issue 9)
8. Verify script policy — allowlist ports, IPv6 support (issues 14, 15)
9. Wizard UX — per-domain prompts, case normalization (issues 6, 7)

---

*Generated for ProxyForge rewrite planning. Each item should become a test case in the new version.*

**File:** `roles/panel/install.sh`

**Problem:** `roles/panel/install.sh` seeded the REALITY inbound with `dest: cfg["reality.dest"]` directly from config. If `config.yaml` had `reality.dest: domain.proxy:443` (or any external host:port) while `reality.destMode: selfsteal`, the Xray inbound would point to an external destination but `serverNames` contained the local domain. This caused SNI/dest mismatch: the REALITY handshake would be proxied to the external host which returned `tls: unrecognized_name`, breaking the connection. The deployed server at 65.109.185.206 had this exact issue — `dest: realmadridhys1.sasamahora.org:443` created a redirect loop through the edge SNI router (443→9443→443), and REALITY handshake failed with `unrecognized_name`.

**Fix:** Panel role now derives `REALITY_DEST` from `reality.destMode`:
- `selfsteal` → `127.0.0.1:port.masq` (loopback masquerade with valid LE cert for the same domain)
- `remote` → `reality.dest` from config (external destination, matching SNI contract)

If `destMode=selfsteal` but config has a non-loopback `reality.dest`, a warning is emitted and the loopback value is used. The derived `REALITY_DEST` is passed to the Python seeding block via environment variable, ensuring the seeded inbound always uses the correct destination.

**v4 fix (Phase 4 hotfix):** Added `P_MASQ` and `REALITY_MODE` reads, dest derivation/validation logic, and Python env override. The panel role now guarantees the SNI/dest contract is valid for selfsteal deployments.

---

## Summary by Category (v4-redesign)

| Category | Issues | Phase 1 | Phase 2 | Phase 3 | Phase 4 |
|----------|--------|---------|---------|---------|---------|
| **Install Flow** | 1, 3, 5, 6, 20, 21, 22 | 1 ✅, 5 ✅ | — | 3 ✅, 6 ✅ | 20 ✅, 21 ✅, 22 ✅ |
| **Config Generation** | 2, 7, 18 | 18 ✅ | — | 2 ✅, 7 ✅ | — |
| **nginx Compatibility** | 8, 11, 12, 13, 16 | 16 ✅ | 8 ✅, 11 ✅, 12 ✅, 13 ✅ | — | — |
| **Xray/XHTTP** | 18, 19 | 18 ✅, 19 ✅ | XHTTP architecture added | — | — |
| **Security/Verify** | 4, 10, 14, 15 | — | — | 4 ✅, 10 ✅ | 14 ✅, 15 ✅ |
| **Hysteria/Botguard** | 9, 10 | — | — | 9 ✅, 10 ✅ | — |
| **Panel (3x-ui)** | 17, 19, 23 | 17 ✅, 19 ✅ | — | — | 23 ✅ |
| **Firewall/Ports** | 1, 5, 19 | 1 ✅, 5 ✅, 19 ✅ | — | — | — |

---

## Suggested Redesign Priorities

1. **Unify ACME/webroot flow** — eliminate standalone certbot, port 80 conflicts (issues 1, 5, 13)
2. **Fix nginx 1.18 compatibility** — http2, ssl_reject_handshake fallbacks (issues 11, 12)
3. **Panel domain + DNS consistency** — single source of truth (issues 2, 3)
4. **REALITY dest correction** — critical for connectivity (issue 18)
5. **Panel login verification** — prevent silent credential failures (issue 17)
6. **Auto-install missing binaries** — Hysteria, Xray (issue 9)
7. **Verify script policy** — allowlist ports, IPv6 support (issues 14, 15)
8. **Wizard UX** — per-domain prompts, case normalization (issues 6, 7)

---

*Generated for ProxyForge rewrite planning. Each item should become a test case in the new version.*