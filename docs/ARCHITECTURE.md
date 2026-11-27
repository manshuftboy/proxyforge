# ARCHITECTURE — proxyforge

> مبنا: `docs/RESEARCH.md` · الهام منطقی: [salehMomtaz/proxyWars](https://github.com/salehMomtaz/proxyWars)
> همه مقادیر در این سند **نمونه/عمومی** هستند (`example.com`, `203.0.113.x`, `<SECRET>`). هیچ داده واقعی، کلید یا IP در مخزن قرار نمی‌گیرد.

---

## ۱. تفاوت‌های کلیدی با proxyWars

| موضوع | proxyWars | proxyforge |
|---|---|---|
| شکل توزیع | مجموعه‌ای از گزارش‌های مارک‌داون + اسکریپت‌های تک‌منظوره | نقش‌های (roles) مستقل با ورودی/خروجی صریح |
| پیکربندی | مقادیر hardcode در هر سند | یک `config/config.yaml` + اعتبارسنجی `schema.yaml` |
| چند سرور / چند ساب‌دامین | دستی و prone به تداخل | `render.sh` با پارامتر دامنه → خروجی جدا، بدون تداخل با `@` یا سرور قبلی |
| بلاک ربات | پراکنده (Nginx snippet) | ماژول `botguard` با نقشه UA/رفتار/rate-limit |
| مسیر ۴۴۳ | REALITY / سایت / پنل روی هم با اسکریپت | لایه `edge` با SNI-router و قرارداد fail-closed مشخص (§۳) |
| امنیت هویت | متکی به تجربه اپراتور | `verify` خودکار: clean-IP، MTU، probe ضد افشا |
| شفافیت | «جعبه سیاه» اسکریپت | هر نقش `--check` دارد، خروجی و لاگ خوانا |

---

## ۲. ساختار درختی

```
proxyforge/
├── README.md                    # راهنمای نصب و استفاده
├── LICENSE                      # MIT
├── .gitignore                   # config.yaml، keys/، build/ هرگز commit نمی‌شوند
├── docs/
│   ├── RESEARCH.md              # یافته‌های فاز ۱ (مبنا)
│   ├── ARCHITECTURE.md          # این سند
│   ├── operators.md             # ران‌بوک عملیاتی و عیب‌یابی
│   └── provisioning/os-prep.md  # DNS، BBR، SSH، ufw
├── config/
│   ├── config.example.yaml      # نمونه عمومی (همه کلیدها، مقدار placeholder)
│   ├── schema.yaml              # اعتبارسنجی و نوع‌ها (۴۲ کلید)
│   ├── config.yaml              # (gitignore) خروجی bootstrap.sh
│   └── keys/                    # (gitignore) x25519 / password / shortId
├── scripts/
│   ├── bootstrap.sh             # پرسش تعاملی → config.yaml + keys/
│   ├── render.sh                # schema + templates → build/
│   └── status.sh                # وضعیت سرویس‌ها/پورت‌ها/مالکیت ۴۴۳ (read-only)
├── roles/
│   ├── edge/
│   │   ├── install.sh
│   │   └── site-masquerade/     # وب‌سایت cover: index.html، 404.html، robots.txt، assets/
│   ├── botguard/
│   │   ├── install.sh
│   │   └── maps/                # ua-scanners، ua-tools، ua-ai-crawlers، paths-blocked
│   ├── xray/
│   │   └── install.sh
│   ├── hysteria/
│   │   └── install.sh
│   ├── verify/
│   │   └── check.sh             # clean-IP، MTU، probe، OCSP، سطح پورت
│   └── subscription/
│       └── install.sh
├── templates/                   # همه قالب‌ها یک‌جا در ریشه (نه داخل roles/)
│   ├── nginx-sni-router.conf.j2
│   ├── nginx-botguard.conf.j2
│   ├── nginx-botguard-server.conf.j2
│   ├── nginx-site-masquerade.conf.j2
│   ├── xray-config.json.j2
│   ├── xray-inbound-reality.json.j2
│   ├── xray-inbound-xhttp-cdn.json.j2
│   ├── hysteria-config.yaml.j2
│   └── systemd/
│       ├── xray-proxyforge.service.j2
│       └── hysteria-proxyforge.service.j2
└── tests/
    └── sanity.sh                # سلامت مخزن: syntax، فایل‌ها، قالب‌ها، secrets
```

> قالب‌ها همه در `templates/` ریشه‌اند و `render.sh` آن‌ها را با `--only`/`--out` برای هر دامنه جدا رندر می‌کند؛ هر نقش فقط خروجی رندرشده را نصب می‌کند.

---

## ۳. نقش لایه‌ها

### ۳.۱ `edge` — مالک پورت ۴۴۳
مسئول: SNI-router، سایت masquerade، `ssl_reject_handshake on`، `return 444`، و قرارداد fail-closed.
پورت ۴۴۳ و ۸۰ فقط در اختیار این لایه است؛ هیچ نقش دیگری مستقیم روی ۴۴۳ bind نمی‌کند.

### ۳.۲ `botguard` — فیلتر اسکنر و ربات
- `map $http_user_agent` برای: zgrab2، masscan، CensysInspect، l9scan، LeakIX، nikto، sqlmap، gobuster، WPScan، پروب‌های CVE-شکل، و کرالرهای AI ۲۰۲۶ (GPTBot، ClaudeBot، Bytespider، CCBot، PerplexityBot، ...).
- عمل: `return 444` (نه 403 — بی‌پاسخ، بدون `Server` header یا صفحه خطا).
- rate-limit روی `$binary_remote_addr` **پس از** `real_ip` معتبر (فقط رنج CDN شناخته‌شده؛ بدون آن هدر `X-Forwarded-For` اسپوف می‌شود).
- فیلتر مسیر: `/.env`، `/.git/`، `/.aws/`، `/wp-login.php`، `/xmlrpc.php` → ۴۴۴.
- **پذیرش صریح**: UA قابل جعل است؛ این لایه کاهش نویز + هزینه است، نه کنترل امنیتی اصلی.

### ۳.۳ `xray` — مسیرهای پروکسی TCP
- **REALITY + Vision**: پورت ۴۴۳/TCP، ترنسپورت `raw`، `flow=xtls-rprx-vision`، `dest` واقعی با TLS 1.3 + H2 و ترجیحاً هم-ASN با VPS، `minClientVer` صریح.
- **XHTTP (packet-up)** برای بک‌آپ CDN: inbound روی `127.0.0.1:<port>` یا UDS، بدون `flow`، پشت Nginx؛ دامنه جدا از دامنه REALITY.
- selfsteal: `dest = 127.0.0.1:<edge_backend_port>` وقتی دامنه خودی مالک است.
- REALITY و CDN در **دو inbound جدا** — REALITY پشت CDN نمی‌نشیند.

### ۳.۴ `hysteria` — مسیر UDP
پورت ۴۴۳/UDP، نسخه ≥ 2.9.2، `obfs: salamander|gecko`، port-hopping، اختیاری `mimic` (fake-TCP) وقتی UDP محدود است.
قید معماری: با obfs فعال، masquerade بی‌معناست (سرور بی‌صدا) → این نقش masquerade ندارد؛ masquerade فقط روی TCP/edge است.

### ۳.۵ `verify` — اثبات، نه ادعا
- clean-IP: ساب‌نت VPS در بلاک‌لیست نباشد.
- MTU واقعی مسیر.
- **probe ضد افشا**: اتصال با SNI تصادفی → باید سایت واقعی/هندشیک عادی ببیند، نه RST/timeout.
- اتصال مستقیم با IP → نباید سرتیفیکیت واقعی لو برود (`unrecognized_name`).
- OCSP stapling فعال؛ پورت‌های اضافی بسته.
- خروجی: PASS/FAIL به‌ازای هر بررسی، کد خروج غیرصفر در صورت شکست.

### ۳.۶ `subscription` — لینک و مصرف
- تولید لینک/سابسکریپشن VLESS-REALITY، XHTTP-CDN، Hysteria2 از همان `config.yaml`.
- بسته‌بندی base64 استاندارد + گروه‌بندی بر اساس `domain.proxy` / `domain.cdn`.
- مصرف: از Traffic Stats API هاستریا و شمارش Xray؛ سهمیه و انقضا در فاز بعدی.
- کلیدها/مسیر مخفی همیشه از `config/keys/` خوانده می‌شوند، هرگز در خروجی سابسکریپشن عمومی درج نمی‌شوند مگر برای همان کاربر.

---

### ۳.۷ `panel` — 3x-ui پشت edge (v3)

- تنها رابط مدیریت: **MHSanaei/3x-ui**، با وب‌UI روی `127.0.0.1:<panel.port>` (نمونه ۲۰۵۳) و سرور اشتراک روی `127.0.0.1:<panel.subPort>` (نمونه ۲۰۹۶).
- هر دو مسیر مخفی‌اند (`panel.webBasePath`، `panel.subPath`) و فقط از طریق `edge` با `location ^~` پروکسی می‌شوند؛ مسیر خالی (`/`) دست‌نخورده و مال سایت پوششی + botguard است.
- **TLS پنل جداگانه (v3):** اگر `panel.domain` با `domain.proxy` متفاوت باشد، یک گواهی Let's Encrypt جداگانه برای `panel.domain` صادر می‌شود (webroot، نه `--expand` روی گواهی اصلی). Nginx یک بلوک `server` جداگانه HTTPS روی `listen 127.0.0.1:<port.masq> ssl; http2 on;` برای `panel.domain` می‌سازد که مسیر مخفی پنل را به `http://127.0.0.1:<panel.port>` (با هدرهای کامل WebSocket) پروکسی می‌کند و ریشه `/` روی `panel.domain` پاسخ `444` می‌دهد.
- در SNI-router (لایه `edge` / stream)، اگر `panel.domain` ≠ `domain.proxy` باشد، یک ردیف SNI برای `panel.domain` → `127.0.0.1:<port.masq>` اضافه می‌شود.
- اگر `panel.domain` خالی یا برابر `domain.proxy` باشد: **هیچ بلوک HTTPS جداگانه و هیچ ردیف SNI برای پنل ساخته نمی‌شود** — پنل از همان گواهی و مسیر `domain.proxy` پوشش داده می‌شود (حالت v2).
- TLS پنل در 3x-ui **خالی** می‌ماند (`webCertFile`/`webKeyFile`/`subCertFile`/`subKeyFile` = "") چون nginx روی ۴۴۳ خاتمه می‌دهد؛ پنل روی loopback فقط HTTP ساده دارد.
- اینباندهای REALITY (`:9443`) و XHTTP (`:9444`) داخل پنل ساخته می‌شوند، هر دو روی loopback، با `streamSettings.externalProxy` روی دامنه و پورت ۴۴۳ (`forceTls: same` برای REALITY، `tls` برای XHTTP) تا کلاینت‌ها آدرس عمومی ۴۴۳ را ببینند.
- ساخت اینباند idempotent است: اگر روی همان پورت اینباندی وجود داشت، دوباره ساخته نمی‌شود و کاربران قبلی دست نمی‌خورند.
- `panel.bind` و `panel.subBind` تنها `127.0.0.1` پذیرفته می‌شوند؛ `render.sh` و `status.sh` هر بایند دیگر را رد/گزارش می‌کنند.
- **حالت بدون پنل (v1):** با `panel.enabled: false` نقش `xray` مستقیم کانفیگ می‌نویسد و `subscription` لینک‌ها را می‌سازد؛ `edge`، `botguard` و `verify` بدون تغییر کار می‌کنند.

---

## ۴. مسیر ترافیک روی ۴۴۳ — قرارداد صریح (بدون تداخل)

اصل: **یک مالک پورت، دو مقصد، تصمیم فقط بر اساس SNI.** هیچ‌گاه Nginx و Xray هم‌زمان روی `0.0.0.0:443` گوش نمی‌دهند.

```
client ──TCP:443──► [edge: SNI-router / stream]
                         │
                         ├─ SNI == domain.proxy        ──► xray REALITY  127.0.0.1:<REALITY_PORT>
                         │        │
                         │        └─ (auth fail / probe) ──► REALITY خودش فوروارد می‌کند به
                         │                                    dest = 127.0.0.1:<MASQ_PORT>
                         │
                         └─ SNI != domain.proxy  یا  بدون SNI ──► nginx masquerade 127.0.0.1:<MASQ_PORT>
                                  │
                                  └─ default_server: ssl_reject_handshake on (TLS) / return 444 (HTTP)
```

### گام‌به‌گام
1. **مالکیت**: `edge` تنها bind روی `:443`. سرویس Xray روی `127.0.0.1:<REALITY_PORT>` (نمونه: 9443) و Nginx masquerade روی `127.0.0.1:<MASQ_PORT>` (نمونه: 8443) — هر دو loopback.
2. **تشخیص SNI**: `edge` فقط هدر ClientHello را می‌خواند (بدون رمزگشایی). تطابق دقیق رشته با `domain.proxy` → مقصد REALITY. هر چیز دیگر → masquerade. بدون SNI (IP خالی) هم → masquerade.
3. **REALITY عهده‌دار auth**: اگر کلید/shortId معتبر بود → تونل. اگر نبود (پروب فعال) → Xray همان بایت‌های ClientHello را به `dest` می‌فرستد و هندشیک واقعی سایت cover را به پروب برمی‌گرداند. این «fail-closed به سمت واقعیت» است، نه قطع اتصال.
4. **masquerade هرگز ۴۴۳ را نمی‌گیرد**: فقط از loopback و فقط از طریق `edge` یا `dest` در دسترس است، پس هرگز با REALITY بر سر پورت رقابت نمی‌کند.
5. **چرا بی‌تداخل**: مسیرها با SNI از هم جدا می‌شوند و هر دو مقصد loopback هستند. Xray هرگز ClientHello با SNI بیگانه را پاسخ نمی‌دهد (به `dest` پاس می‌دهد) و Nginx هرگز ClientHello با SNI خودی را نمی‌بیند.
6. **fallback امنیتی**: اگر `edge` از کار بیفتد، هیچ سرویسی روی `:443` بالا نمی‌آید → «ساکت» ترجیح دارد بر «لو دادن».

### قواعد سخت (checklist پیاده‌سازی)
- [ ] در Nginx هیچ بلوک `listen 443` به‌جز `default_server` وجود ندارد؛ دامنه واقعی روی loopback/8443 است.
- [ ] `default_server` شامل `ssl_reject_handshake on;` و `return 444;` است و **هیچ `ssl_certificate` ندارد**.
- [ ] در Xray، `realitySettings.serverNames` دقیقاً برابر `domain.proxy` است (بدون `*`، بدون دامنه اضافه).
- [ ] `dest` یا دامنه واقعیِ هم-ASN است یا `127.0.0.1:<MASQ_PORT>` (selfsteal).
- [ ] با `ss -ltnp` فقط یک فرایند روی `*:443` است.
- [ ] `verify` هر سه تست probe را PASS می‌دهد.

### مسیرهای فرعی (بدون تداخل با ۴۴۳)
- **۸۰/TCP**: فقطredirect یا `444`؛ بدون سایت واقعی (کاهش سطح).
- **۴۴۳/UDP**: فقط Hysteria2؛ جداست از TCP، هیچ اشتراک منبعی با edge ندارد.
- **CDN-bridge**: inbound روی loopback، دامنه `domain.cdn` جدا، مسیر مخفی `path.secret`. صرفاً ۸۰/۴۴۳ عمومی ندارد.
- **۲۰۵۳/۲۰۹۶ TCP (پنل v2)**: وب‌UI و سرور اشتراک 3x-ui، فقط روی `127.0.0.1`؛ از edge با `location ^~` روی مسیرهای مخفی پروکسی می‌شوند. اگر روی `0.0.0.0` باز شوند، `status.sh` آن‌ها را `EXPOSED` علامت می‌زند.
- **۹۴۴۳/۹۴۴۴ TCP**: اینباندهای REALITY و XHTTP، فقط loopback؛ در v2 مالکشان پنل است، در v1 خود `roles/xray`.

---

## ۵. پارامترهای نمونه (`config/config.yaml`)

| کلید | نمونه | توضیح |
|---|---|---|
| `domain.main` | `example.com` | دامنه پایه |
| `domain.proxy` | `edge.example.com` | دامنه‌ای که REALITY ادعا می‌کند |
| `domain.cdn` | `cdn.example.net` | دامنه CDN-bridge (مستقل) |
| `domain.masquerade` | `cover.example.org` | سایت cover؛ باید TLS1.3+H2 و هم-ASN باشد |
| `port.reality` | `9443` | loopback برای Xray |
| `port.masq` | `8443` | loopback برای nginx masquerade |
| `port.xhttp` | `9444` | loopback برای XHTTP |
| `port.hysteria` | `443` | UDP |
| `path.secret` | `<SECRET_PATH>` | مسیر مخفی HTTP (تولید تصادفی) |
| `keys.reality` | `config/keys/reality_x25519` | chmod 600 |
| `keys.hysteria` | `config/keys/hysteria.pass` | chmod 600 |
| `reality.shortIds` | `<HEX_SHORT_ID>` | hex زوج ≤۱۶ |
| `reality.dest` | `127.0.0.1:8443` | selfsteal |
| `tls.minVersion` | `1.3` | |
| `tls.ocspStapling` | `on` | |
| `botguard.rate` | `10r/s` | burst=`20` |
| `botguard.trustedCidrs` | `<CDN_CIDRS>` | فقط این‌ها `real_ip` |
| `panel.enabled` | `true` | حالت v2 (پنل) یا v1 (بدون پنل) |
| `panel.port` / `panel.subPort` | `2053` / `2096` | وب‌UI و اشتراک 3x-ui، فقط loopback |
| `panel.webBasePath` | `/change-me-...` | مسیر مخفی پنل (بدون اسلش انتهایی) |
| `panel.subPath` | `/change-me-...` | مسیر مخفی ساب (بدون اسلش انتهایی) |

`config/keys/` در `.gitignore`. `bootstrap.sh` همه را تعاملی می‌پرسد و مقدار پیش‌فرض واقعی ندارد.
