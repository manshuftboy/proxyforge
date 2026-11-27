# proxyforge

<div dir="rtl">

یک toolchain کوچک و auditable که یک VPS لینوکس را به یک استک پراکسیِ سخت‌شده تبدیل می‌کند:
**VLESS + REALITY + Vision** روی TCP/443، **VLESS + XHTTP** پشت CDN، و
**Hysteria 2** روی UDP — همه با یک مالک واحدِ پورت ۴۴۳، لایه Nginx ضداسکنر، و verifyِ فقط‌خواندنی به‌جای وعده‌وعده.

</div>

همش Bash + تمپلیت‌های `.j2` است. Daemon نیست، دیتابیس نیست، پنل کنترل اختصاصی نیست، حالت مخفی نیست: هر اکشن یا `--check` است (رندر و assert می‌کند، چیزی نمی‌نویسد) یا `--apply` (فایل‌ها را می‌نویسد، validate می‌کند، reload می‌کند).

---

## نصب یک‌خطی (v2، ویرایش پنل)

روی یک VPS اوبونتو ۲۲.۰۴/۲۴.۰۴ تازه، به عنوان root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)
```

انستالر پیش‌چک می‌کند (ورژن اوبونتو، پورت ۴۴۳ آزاد، DNS)، یک جادوگر کوتاه می‌گیرد، پکیج‌ها را نصب می‌کند، BBR را فعال می‌کند، UFW را ستاپ می‌کند، گواهی صادر می‌کند، کانفیگ می‌سازد، سپس رول‌ها را اعمال می‌کند و یوزر/پسورد پنل را چاپ می‌کند (همین‌جا هم ذخیره می‌شود: `/root/proxyforge-credentials.txt`، mode 600).

```bash
./install.sh --dry-run     # برنامه را چاپ می‌کند + چک‌های فقط‌خواندنی، چیزی تغییر نمی‌دهد
./install.sh --help
PANEL_ENABLED=false ./install.sh    # حالت v1: Xray ساده، بدون پنل 3x-ui
```

نصب دستی قدم‌به‌قدم پایین‌تر توضیح داده شده — انستالر فقط یک wrapper نازک روی همون اسکریپت‌هاست.

---

## چی کار می‌کند

<div dir="rtl">

| لایه | رول | مالک |
|---|---|---|
| `edge` | SNI router + سایت masquerade + default_server fail-closed | TCP/443 (تنها مالک) |
| `panel` | 3x-ui پشت Nginx: Web UI + سرور اشتراک، `externalProxy` روی 443 | 127.0.0.1:2053 / 2096 |
| `botguard` | فیلتر UA/مسیر/rate-limit، trust `real_ip` | فقط snippetهای Nginx |
| `xray` | VLESS+REALITY+Vision، VLESS+XHTTP (loopback) — **فقط حالت v1** | 127.0.0.1:9443 / 9444 |
| `hysteria` | Hysteria 2 (QUIC)، obfs اختیاری salamander/gecko | UDP/443 |
| `subscription` | لینک‌های کلاینت و باندل از کانفیگ + کلیدها — **فقط حالت v1** | فقط `build/` |
| `verify` | Probeهای ضدافشا، MTU، OCSP، clean-IP | هیچی (فقط‌خواندنی) |

</div>

دو حالت، یک `edge`:

<div dir="rtl">

- **v2 (پیش‌فرض، `panel.enabled: true`)** — 3x-ui مالک اینباند REALITY (`:9443`) و XHTTP (`:9444`) روی loopback است، و Web UI را روی `:2053` و اندپوینت اشتراک را روی `:2096` سرو می‌کند، هر دو پشت Nginx روی مسیرهای مخفی. پنل و سرور اشتراکش **هرگز** از `127.0.0.1` listen نمی‌کنند، و TLSِ خودش خالی می‌ماند چون `edge` روی ۴۴۳ TLS را terminate می‌کند.
- **v1 (`panel.enabled: false`)** — `roles/xray` مستقیم کانفیگ Xray را می‌نویسد و `roles/subscription` لینک‌های کلاینت را می‌سازد؛ پنل نیست، دیتابیس نیست.

</div>

**انوریانت طراحی:** دقیقا یک proses روی `:443` listen می‌کند. Nginx SNI ناشناس را می‌گیرد و `444` می‌دهد؛ دامنه REALITY با SNI به اینباند Xray روی loopback route می‌شود، و هندشیک‌های REALITY که fail می‌شوند به سایت cover فوروارد می‌شوند — پس probe یک هاست TLS معمولی می‌بیند، هرگز RST نمی‌بیند. جزئیات: [`docs/ARCHITECTURE.md` §4](docs/ARCHITECTURE.md#4-مسیر-ترافیک-روی-۴۴۳--قرارداد-صریح-بدون-تداخل).

**غیرهدف‌ها:** DNS مدیریت نمی‌شود، فایروال/NAT لمس نمی‌شود، پنل کانفیگ نمی‌شود، و کانفیگ ابزاری دیگر ادیت نمی‌شود. آن مراحل برای شما چاپ می‌شوند تا خودتان اجرا کنید.

---

## پیش‌نیازها

- VPS لینوکس (اوبونتو ۲۲.۰۴/۲۴.۰۴ تست شده)، root یا sudo، systemd
- `bash` ≥ 5، `nginx`، `openssl` 3.x، `curl`، `iproute2`، `python3`
- باینری‌های `xray` و `hysteria` (اگر تو `PATH` نیستند `--xray-bin` / `--hysteria-bin` بدهید)؛ `dig` و `nc` برای چک‌های اختیاری `verify`
- یک دامنه که کنترلش را دارید؛ دامنه REALITY باید به VPS resolve شود
- اول هاست را آماده کنید: [`docs/provisioning/os-prep.md`](docs/provisioning/os-prep.md)

---

## استارت سریع

```bash
git clone <repo> proxyforge && cd proxyforge

# 1. کانفیگ و کلیدها را به صورت تعاملی بسازید (چیزی تغییر نمی‌کند)
sudo scripts/bootstrap.sh

# 2. کانفیگ را در برابر schema.yaml validate کنید و تو build/ رندر کنید (خارجش چیزی نمی‌نویسد)
scripts/render.sh --check
scripts/render.sh --out build/edge.example.com

# 3. dry-run هر رول — رندر و assert می‌کند، چیزی نمی‌نویسد
sudo roles/edge/install.sh       --check
sudo roles/botguard/install.sh   --check
sudo roles/xray/install.sh       --check
sudo roles/hysteria/install.sh   --check
sudo roles/subscription/install.sh --check

# 4. اعمال (ترتیب مهم است: xray/hysteria اول، edge آخر — چون edge پورت ۴۴۳ را می‌گیرد)
sudo roles/xray/install.sh       --apply
sudo roles/hysteria/install.sh   --apply
sudo roles/botguard/install.sh   --apply
sudo roles/edge/install.sh       --apply
sudo roles/subscription/install.sh --apply
```

`config/config.yaml`، `config/keys/` و `build/` generate می‌شوند و gitignore هستند.
`config/config.example.yaml` هر کلید را document می‌کند؛ `config/schema.yaml` مرجعِ typeها، flagهای required و محدودیت‌های regex است.

---

## دستورات رول‌ها

همه اسکریپت‌های رول یک‌شکل هستند:

```
roles/<role>/install.sh [--check|--apply|--remove] [options]
```

<div dir="rtl">

| اسکریپت | آپشن‌ها | کد خروج |
|---|---|---|
| `scripts/bootstrap.sh` | `--force`, `--keys-dir DIR`؛ هر پرامپت با env (`DOMAIN_MAIN=…`) | 0 ok · 2 refused |
| `scripts/render.sh` | `--check`, `--out DIR`, `--set key=value`, `--only NAME`, `--config`, `--schema`, `--templates` | 0 ok · 2 invalid config · 3 unresolved placeholder |
| `roles/edge/install.sh` | `--config`, `--build`, `--force`, `--allow-missing-cert` | 0 ok · 2 config · 3 nginx rejected · 4 precondition |
| `roles/botguard/install.sh` | `--config`, `--build` | 0 ok · 2 config · 3 nginx rejected · 4 precondition |
| `roles/xray/install.sh` | `--config`, `--build`, `--xray-bin PATH` | 0 ok · 2 config · 3 service/config rejected · 4 precondition |
| `roles/panel/install.sh` | `--config`, `--db PATH`, `--skip-install`, `--force` | 0 ok · 2 config · 3 install/db failed · 4 precondition |
| `roles/hysteria/install.sh` | `--config`, `--build`, `--hysteria-bin PATH` | 0 ok · 2 config · 3 service rejected · 4 precondition |
| `roles/subscription/install.sh` | `--config`, `--build` | 0 ok · 2 config · 3 secret missing · 4 precondition |
| `roles/verify/check.sh` | `--probe-host`, `--host`, `--probe-port`, `--scan-ports`, `--config` | 0 all PASS · 1 any FAIL |

</div>

رندر همون کانفیگ برای یک ساب‌دامین دوم روی همون هاست، بدون تداخل:

```bash
scripts/render.sh --out build/site2 \
  --set domain.proxy=site2.example.com --set port.reality=9543 --set port.masq=8543
```

---

## آپرات کردن (Day-2)

```bash
scripts/status.sh          # سرویس‌ها، listenerها، مالکیت ۴۴۳، وضعیت رندر (فقط‌خواندنی)
tests/sanity.sh            # سلامت ریپو: syntax، فایل‌ها، تمپلیت‌ها، کانفیگ، secretها (فقط‌خواندنی)
sudo roles/verify/check.sh --probe-host edge.example.com --scan-ports 22,80,8080
```

`status.sh` کد خروجی `0` می‌دهد وقتی استک کامل up است **یا** اصلا نصب نشده، و `1` وقتی degraded است یا بیش از یک proses مالک `:443` باشد.

`verify/check.sh` دروازه‌ی پذیرش است: clean-IP (DNSBL)، MTU مسیر، probe SNI رندم، افشای گواهی مستقیم-IP، OCSP stapling، و سطح پورت‌هایی که بهش می‌دهید. چیزی نمی‌نویسد و برای هر چک `PASS`/`WARN`/`FAIL` چاپ می‌کند، اگر چیزی fail شد کد ۱ برمی‌گرداند.

عملیات روزهای بعد (لاگ‌ها، آپدیت، rotation کلید، عیب‌یابی):
[`docs/operators.md`](docs/operators.md).

---

## ساختار مخزن

```
proxyforge/
├── install.sh                   # انستالر یک‌خطی (v2): preflight -> wizard -> roles
├── README.md  LICENSE  .gitignore
├── docs/
│   ├── ARCHITECTURE.md          # طراحی + قرارداد ترافیک ۴۴۳
│   ├── RESEARCH.md              # یافته‌های فاز ۱ (مبنای طراحی)
│   ├── operators.md             # runbook: status، آپدیت، عیب‌یابی
│   └── provisioning/os-prep.md  # پیش‌تیپ هاست: پکیج‌ها، BBR، SSH، فایروال، DNS
├── config/
│   ├── config.example.yaml      # همه کلیدها، فقط مقادیر placeholder
│   ├── schema.yaml              # typeها، flagهای required، محدودیت‌های regex
│   └── keys/                    # secretهای generate شده (gitignored)
├── scripts/
│   ├── bootstrap.sh             # کانفیگ تعاملی + متریال کلید
│   ├── render.sh                # چک schema + رندر تمپلیت
│   └── status.sh                # جمع‌بندی استک فقط‌خواندنی
├── roles/
│   ├── edge/install.sh  edge/site-masquerade/
│   ├── botguard/install.sh  botguard/maps/
│   ├── xray/install.sh
│   ├── panel/install.sh         # 3x-ui پشت edge (v2)
│   ├── hysteria/install.sh
│   ├── subscription/install.sh
│   └── verify/check.sh
├── templates/                   # همه تمپلیت‌های .j2 (nginx، xray، hysteria، systemd)
└── tests/sanity.sh              # چک سلامت ریپو غیرمخرب
```

---

## مدل امنیتی، به زبان ساده

<div dir="rtl">

- **REALITY احراز هویت می‌کند.** لایه botguard فقط هزینه اسکن را بالا می‌برد: user-agentها راحت جعل می‌شوند. این کاهش نویز است، نه کنترل دسترسی.
- **Fail closed.** اگر `edge` down باشد، هیچی روی `:443` جواب نمی‌دهد — سکوت بهتر است از لو دادن گواهی.
- **کلیدها لوکال می‌مانند.** `config/keys/` روی هاست generate می‌شود، `chmod 600`، و ازش خارج نمی‌شود؛ خروجی subscription کلید کلاینت دیگر را در خود نمی‌گذارد.
- **هیچی تمیز فرض نمی‌شود.** `verify` از بیرون عدم‌افشا را ثابت می‌کند، به‌جای اعتماد به نیت کانفیگ.
- فقط روی زیرساختی که مالک خودتان هستید یا مجاز به vận영ش هستید اجرا کنید، و قوانینِ مربوطه را رعایت کنید.

</div>

---

## لایسنس

MIT — ببین [LICENSE](LICENSE).

---

## چی нового در v3.0.0

<div dir="rtl">

**پنل با دامنه جداگانه (`panel.domain`)**
اکنون می‌توانید برای پنل 3x-ui یک دامنه جدا ست کنید (مثلا `panel.example.com`) که کاملاً جدا از دامنه اصلی پروکسی (`domain.proxy` مثلا `edge.example.com`) کار می‌کند.

**گواهی SSL جداگانه با webroot**
اگر `panel.domain` با `domain.proxy` متفاوت باشد، اسکریپت `roles/edge/install.sh` به‌جای `--expand` روی گواهی اصلی، به صورت **webroot** یک گواهی Let's Encrypt جدا برای `panel.domain` در `/etc/letsencrypt/live/panel.example.com/` صادر می‌کند. دو گواهی کاملاً مستقل، بدون تداخل.

**مسیریابی SNI روی Nginx بدون تداخل با ۴۴۳**
در تمپلیت `nginx-sni-router.conf.j2` یک ردیف SNI برای `panel.domain` → `127.0.0.1:<port.masq>` اضافه شده. یعنی ترافیک HTTPS پنل مستقیم از لایه `edge` (stream) به پورتِ masquerade Nginx می‌رود، اصلا با REALITY تداخل ندارد.

**بلوک HTTPS مخصوص پنل**
در `nginx-site-masquerade.conf.j2` یک `server` جداگانه برای `panel.domain` ساخته می‌شود:
- `listen 127.0.0.1:<port.masq> ssl; http2 on;` (هرگز `listen 443` نیست)
- مسیر مخفی پنل (`panel.webBasePath`) به `http://127.0.0.1:<panel.port>` با هدرهای کامل WebSocket proxy می‌شود
- ریشه `/` روی `panel.domain` جواب `444` می‌دهد (هیچ محتوایی نشان نمی‌دهد)

**حالت پیش‌فرض حفظ شده**
اگر `panel.domain` خالی باشد یا برابر `domain.proxy` باشد: **هیچ بلوک HTTPS جداگانه و هیچ ردیف SNI برای پنل ساخته نمی‌شود** — پنل از همان گواهی و مسیر `domain.proxy` پوشش داده می‌شود (همان رفتار v2).

**حذف Warningهای Nginx**
- دستور منسوخ `listen ... http2;` کاملاً به `http2 on;` تبدیل شده (نیاز به Nginx ≥ 1.25.1)
- `ssl_stapling` و `ssl_stapling_verify` کامل حذف شده از همه تمپلیت‌ها

**داکیومنت‌ها آپدیت شده‌اند**
`docs/ARCHITECTURE.md` بخش ۳.۷ بازنویسی شده و `docs/operators.md` نکته renew گواهی پنل اضافه شده.

</div>