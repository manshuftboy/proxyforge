# Operators runbook

Short, practical day-2 guide. Everything here is read-only unless marked
**CHANGE**. Full design: [`ARCHITECTURE.md`](ARCHITECTURE.md).

---

## 1. Where things live

| What | Path |
|---|---|
| Config (generated) | `config/config.yaml` |
| Secrets | `config/keys/` (`chmod 600`, never commit) |
| Rendered output | `build/<domain.proxy>/` |
| Xray config | `/usr/local/etc/xray/proxyforge.json` |
| Hysteria config | `/etc/hysteria/proxyforge.yaml` |
| nginx stream (SNI router) | `/etc/nginx/stream.d/` |
| nginx http snippets | `/etc/nginx/conf.d/` |
| Cover site | `/var/www/proxyforge-masquerade/` |
| Units | `proxyforge-xray.service`, `proxyforge-hysteria.service`, `nginx.service` |

Paths for the proxy configs are configurable (`xray.configPath`,
`hysteria.configPath`); the table shows the defaults from
`config/config.example.yaml`.

---

## 2. Daily check

```bash
scripts/status.sh                      # services, listeners, :443 owner, rendered state
sudo systemctl is-active proxyforge-xray proxyforge-hysteria nginx
sudo ss -ltnp 'sport = :443'           # must show exactly one process
sudo ss -lunp 'sport = :443'           # hysteria2
```

Expected verdicts from `status.sh`:

- `OK` → all three services up, one owner of `:443`
- `NOT INSTALLED` → nothing running (exit 0; fine on a fresh box)
- `DEGRADED` (exit 1) → a service is down, or `:443` has more than one owner

Logs:

```bash
sudo journalctl -u proxyforge-xray -n 100 --no-pager
sudo journalctl -u proxyforge-hysteria -n 100 --no-pager
sudo tail -f /var/log/nginx/error.log
```

---

## 3. Change workflow

Never edit rendered files in place — they are regenerated.

```bash
$EDITOR config/config.yaml
scripts/render.sh --check                        # schema + placeholder check, no writes
sudo roles/<role>/install.sh --check             # render + assert, no writes
sudo roles/<role>/install.sh --apply             # write, validate, reload
scripts/status.sh
```

Role order: `xray` and `hysteria` before `edge` (edge takes `:443` last), and
`botguard` before `edge` if you changed the maps.

Rollback a role:

```bash
sudo roles/<role>/install.sh --remove     # drops that role's files, reloads nginx
```

---

## 4. Updates

```bash
# binaries
sudo /usr/local/bin/xray version
sudo /usr/local/bin/hysteria version
# upgrade, then re-assert the config before restarting
sudo xray -test -config /usr/local/etc/xray/proxyforge.json
sudo hysteria server -c /etc/hysteria/proxyforge.yaml --check 2>/dev/null || true
sudo systemctl restart proxyforge-xray proxyforge-hysteria

# this repo
git pull
scripts/render.sh --check
sudo roles/<role>/install.sh --apply      # only roles whose templates changed
sudo roles/verify/check.sh --probe-host <domain.proxy>
```

After any binary or template change, re-run `roles/verify/check.sh`: a version
bump that breaks REALITY fallback is invisible from `systemctl status`.

---

## 5. Key rotation

```bash
# back up first — old links stop working the moment keys change
sudo tar czf /root/pf-keys-$(date +%F).tgz config/keys config/config.yaml

scripts/bootstrap.sh --force                # regenerates uuid / x25519 / hysteria password
scripts/render.sh --check
sudo roles/xray/install.sh --apply
sudo roles/hysteria/install.sh --apply
sudo roles/subscription/install.sh --apply   # re-issue client links
sudo systemctl restart proxyforge-xray proxyforge-hysteria
```

Rotate certificates with your ACME client as usual, then `sudo nginx -t && sudo systemctl reload nginx`. If `panel.domain` ≠ `domain.proxy`, the panel cert renews separately (webroot hook).

---

## 6. Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| Clients connect but no traffic | `journalctl -u proxyforge-xray` for REALITY auth errors | wrong `uuid`/`shortId`/`serverNames`; re-render, re-apply |
| `:443` connection refused | `status.sh`, `ss -ltnp 'sport = :443'` | `edge` down → `systemctl status nginx`; nothing else may own 443 |
| Probe from outside sees RST | `roles/verify/check.sh --probe-host <domain>` | REALITY `dest` unreachable → point `reality.dest` at a live TLS 1.3/H2 host or `127.0.0.1:<port.masq>` |
| Certificate warning on the cover site | `openssl s_client -connect <domain>:443 -servername <domain.masq>` | cert paths in `tls.certFile` / `tls.keyFile` |
| Hysteria2 connects but stalls | `ss -lunp 'sport = :443'`, UDP blocked? | ISP blocks UDP → enable `hysteria.portHopping` and open the range |
| nginx won't start after apply | `sudo nginx -t` | port conflict; `--remove` the conflicting role |
| Everything 444s | botguard maps too broad | inspect `roles/botguard/maps/`, re-apply |
| `status.sh` says owner unproven | listener in another netns/container | run `ss -ltnp` on the host that actually owns the socket |

Diagnostic bundle (no secrets included):

```bash
{ scripts/status.sh; sudo nginx -t 2>&1; sudo ss -ltnp; sudo ss -lunp; } > /tmp/pf-diag.txt
```
