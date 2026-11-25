# OS preparation (Ubuntu 22.04 / 24.04)

Do this once on a fresh VPS, before running `scripts/bootstrap.sh`. proxyforge
deliberately does **not** touch DNS, the firewall or SSH — those stay manual and
auditable.

---

## 1. Base packages

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y nginx curl openssl ca-certificates jq unzip \
                    dnsutils netcat-openbsd iproute2 python3 rsync
nginx -v && openssl version
```

Install the binaries somewhere on `PATH` (or point `--xray-bin` /
`--hysteria-bin` at them):

```bash
sudo install -m 755 xray     /usr/local/bin/xray
sudo install -m 755 hysteria /usr/local/bin/hysteria
xray version && hysteria version
```

`hysteria` must be **≥ 2.9.2** for the obfs options used by the templates.

## 2. Time and entropy (silent failure source)

```bash
sudo timedatectl set-ntp true && timedatectl status
```
Clock drift breaks REALITY handshakes and ACME validation.

## 3. Kernel / network tuning

```bash
sudo tee /etc/sysctl.d/99-proxyforge.conf >/dev/null <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.ip_forward = 0
EOF
sudo sysctl --system
sysctl net.ipv4.tcp_congestion_control   # -> bbr
```

If `bbr` is missing, the kernel module is unavailable — check
`lsmod | grep bbr` and your provider's kernel.

## 4. SSH hardening

```bash
sudo tee /etc/ssh/sshd_config.d/99-proxyforge.conf >/dev/null <<'EOF'
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
sudo sshd -t && sudo systemctl reload ssh
```
Keep your current session open until key-based login is confirmed in a second one.

## 5. Firewall

Only 443/TCP, 443/UDP and your SSH port need to be public. 80/TCP is optional
(ACME HTTP-01 only).

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
sudo ufw enable && sudo ufw status verbose
```

If you enable `hysteria.portHopping`, open the whole UDP range as well:

```bash
sudo ufw allow 20000:50000/udp
```

The loopback ports (`port.reality`, `port.masq`, `port.xhttp`) must **never** be
opened — they are reachable only through `edge`.

## 6. DNS

Create these records at your provider (proxyforge prints them too; it never
edits DNS itself):

| Name | Type | Value | Notes |
|---|---|---|---|
| `edge.example.com` | A | VPS IPv4 | `domain.proxy` — REALITY claims this name |
| `cdn.example.net` | A | VPS IPv4 (or CDN) | `domain.cdn` — XHTTP bridge |
| `example.com` | A | VPS IPv4 | `domain.main` — apex, for the cover/panel if used |

Do not proxy the REALITY hostname through a CDN: REALITY must terminate TLS
directly on your VPS.

## 7. TLS certificate for the cover site

```bash
sudo apt install -y certbot
sudo certbot certonly --webroot -w /var/www/html -d edge.example.com
sudo ls -l /etc/letsencrypt/live/edge.example.com/
```

Then set `tls.certFile` / `tls.keyFile` in `config/config.yaml` to those paths.
With `reality.destMode: selfsteal` the REALITY `dest` is the local masquerade
listener, so this certificate is what probes will see.

## 8. Pre-flight

```bash
cd /path/to/proxyforge
scripts/bootstrap.sh          # interactive: config.yaml + keys, nothing else
scripts/render.sh --check
sudo roles/edge/install.sh --check
```

All three must exit `0` before you apply any role.
