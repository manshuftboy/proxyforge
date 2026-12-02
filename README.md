# ProxyForge v4.0.0

<div dir="rtl">

یک مجموعه ابزار سبک، شفاف و قابل بررسی برای تبدیل یک سرور لینوکسی (VPS) به یک استک پراکسی امن و سخت‌شده:
**VLESS + REALITY + Vision** روی `TCP/443`، **VLESS + XHTTP** پشت CDN، **VLESS + XHTTP + REALITY** (بدون نیاز به گواهی CDN)، و **Hysteria 2** روی `UDP` — همگی با یک مالک واحد برای پورت `443`، یک لایه Nginx ضداسکنر و تست‌های عملیِ فقط‌خواندنی به‌جای حدس و گمان.

کل پروژه فقط از اسکریپت‌های ساده Bash و تمپلیت‌های `.j2` تشکیل شده است. هیچ سرویس پس‌زمینه اضافه (Daemon)، دیتابیس اختصاصی، پنل مدیریت جداگانه یا وضعیت پنهانی در کار نیست؛ هر دستور یا در حالت `--check` اجرا می‌شود (فقط رندر و بررسی می‌کند و هیچ فایلی نمی‌سازد) یا در حالت `--apply` (فایل‌ها را می‌نویسد، اعتبارسنجی می‌کند و سرویس‌ها را Reload می‌کند).

---

## قابلیت‌های جدید نسخه ۴ (v4.0.0)

- **XHTTP+REALITY (`domain.assets`):** اینباند سومِ پنل روی پورت `9446` که XHTTP را در بستر REALITY اجرا می‌کند — بدون نیاز به گواهی TLS/سربالاکه CDN، با `externalProxy` روی `domain.assets:443` برای لینک کلاینت کامل (`pbk`, `sid`, `fp`, `spx`, `host`). فعال‌سازی اختیاری از طریق ویزارد `domain.assets`.
- **SNI routing کاملاً بر پایه `map` در Nginx stream:** حذف `server_name` از بلاک stream (نیاز به Nginx ≥ 1.25.5 نبود) — مسیریابی روی تمام ورژن‌ها از 1.18 تا 1.24+ کار می‌کند؛ بلاک `default_server` با `ssl_reject_handshake` روی Nginx ≥ 1.19.4 فعال و روی 1.18 به‌صورت تمیز نادیده گرفته می‌شود (Fail-Close در لایه HTTP پوشش می‌دهد).
- **Sazگاری کامل با Ubuntu 22.04 (Nginx 1.18) و Ubuntu 24.04 (Nginx 1.24+)** بدون هیچ پچ دستی.
- **استقرار با یک دستور (One-Liner) روی هر سرور خام:** `bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)` — اسکریپت خودکار `git` را نصب می‌کند، شاخه `main` (v4) را کلون می‌کند و ویزارد را از `/dev/tty` می‌خواند تا حتی در حالت پایپ کار کند.
- **پنل 3x-ui v3.8.0 با تست لاگین CSRF-aware:** فیکس ارسال `X-CSRF-Token` در تست لاگین خودکار.
- **Hysteria2 با بلاک `geoip:ir`:** ترافیک ایران در اینباند Hysteria2 بلاک می‌شود.
- **صادرسازی خودکار گواهی برای تمام دامنه‌ها:** `domain.proxy`، `domain.panel`، `domain.cdn` (برای XHTTP TLS) در یک دستور `certbot` واحد.

---

## قابلیت‌های نسخه ۳ (v3.0.0) — همچنان پشتیبانی می‌شود

- **دامنه مجزا برای پنل (`panel.domain`):** می‌توانید برای پنل `3x-ui` یک دامنه جدا از دامنه اصلی پراکسی تعریف کنید تا دسترسی مدیریت کاملاً تفکیک شود.
- **گواهی SSL مستقل برای پنل:** اگر `panel.domain` با `domain.proxy` متفاوت باشد، به‌جای اضافه کردن دامنه به گواهی اصلی (`--expand`)، یک گواهی SSL مجزا از طریق `webroot` صادر و به‌صورت جداگانه تمدید می‌شود.
- **مسیریابی امن پنل با SNI (بدون تداخل با پورت 443):** ترافیک HTTPS دامنه پنل از طریق SNI به سرور داخلی Nginx روی `127.0.0.1` هدایت می‌شود، مسیر مخفی پنل با پشتیبانی کامل WebSocket به `127.0.0.1:2053` پروکسی شده و درخواست‌های ریشه (`/`) با کد `444` بدون پاسخ بسته می‌شوند.
- **حذف هشدارهای Nginx:** دستور منسوخ `listen ... http2;` به `http2 on;` تبدیل شده و تنظیمات قدیمی `ssl_stapling` حذف شده‌اند.

---

## نصب سریع با یک دستور (نسخه پنل‌دار v4.0.0)

روی یک سرور خام Ubuntu 22.04 یا 24.04 با دسترسی `root` دستور زیر را اجرا کنید:

</div>

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)
```

یا معادل پایپ:

```bash
curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh | sudo bash
```

<div dir="rtl">

این اسکریپت ابتدا سرور را بررسی می‌کند (نسخه اوبونتو، آزاد بودن پورت `TCP/443` و تنظیمات DNS)، سپس یک ویزارد کوتاه اجرا کرده، پیش‌نیازها را نصب می‌کند، BBR را فعال و فایروال UFW را تنظیم می‌کند، گواهی‌های SSL را می‌گیرد، کانفیگ را می‌سازد و در نهایت تمام نقش‌ها (Roles) را اعمال کرده و اطلاعات ورود به پنل را نمایش می‌دهد (این اطلاعات با سطح دسترسی `600` در فایل `/root/proxyforge-credentials.txt` هم ذخیره می‌شوند).

</div>

```bash
./install.sh --dry-run              # نمایش برنامه اجرا و تست‌های فقط‌خواندنی بدون تغییر روی سرور
./install.sh --help
PANEL_ENABLED=false ./install.sh    # حالت v1: اجرای مستقیم Xray بدون پنل 3x-ui
```

<div dir="rtl">

نصب دستی و مرحله‌به‌مرحله در ادامه توضیح داده شده است؛ اسکریپت `install.sh` در واقع فقط یک لایه ساده‌ساز روی همان اسکریپت‌های اصلی است.

---

## معماری و وظیفه هر بخش

| لایه (Role) | وظیفه | پورت یا مسیر تحت مالکیت |
|---|---|---|
| `edge` | مسیریاب SNI + سایت پوششی (Masquerade) + سرور پیش‌فرض Fail-Closed | `TCP/443` (تنها مالک پورت) |
| `panel` | پنل `3x-ui` پشت Nginx (رابط وب + سرور سابسکریپشن، پشتیبانی از `panel.domain` و `externalProxy` روی ۴۴۳) | `127.0.0.1:2053` / `2096` |
| `botguard` | فیلتر کردن User-Agent، مسیرها، محدودیت نرخ درخواست (Rate Limit) و تنظیم `real_ip` | فقط فایل‌های snippet در Nginx |
| `xray` | سرویس‌های VLESS+REALITY+Vision و VLESS+XHTTP روی Loopback (**فقط در حالت v1**) | `127.0.0.1:9443` / `9444` |
| `hysteria` | سرویس Hysteria 2 روی QUIC با قابلیت اختیاری مبهم‌سازی (`salamander` / `gecko`) | `UDP/443` |
| `subscription` | ساخت لینک‌ها و فایل‌های کلاینت از روی کانفیگ و کلیدها (**فقط در حالت v1**) | فقط پوشه `build/` |
| `verify` | تست‌های ضدافشا، بررسی MTU، OCSP و تمیزی IP | بدون تغییر (فقط‌خواندنی) |

### دو حالت اجرا روی یک معماری واحد

- **حالت پنل‌دار (پیش‌فرض، `panel.enabled: true`):** پنل `3x-ui` مدیریت اینباندهای REALITY (پورت `9443`) و XHTTP (پورت `9444`) را روی Loopback بر عهده دارد و رابط کاربری خود را روی پورت `2053` و لینک سابسکریپشن را روی `2096` پشت Nginx و در مسیرهای مخفی ارائه می‌دهد. پنل و سرور سابسکریپشن هرگز خارج از `127.0.0.1` در دسترس نیستند و TLS داخلی پنل خاموش می‌ماند، چون لایه `edge` مدیریت TLS را روی پورت `443` انجام می‌دهد.
- **حالت سبک بدون پنل (v1، `panel.enabled: false`):** بخش `roles/xray` فایل کانفیگ Xray را مستقیم می‌نویسد و `roles/subscription` لینک کلاینت‌ها را می‌سازد؛ بدون پنل و بدون دیتابیس.

**اصل کلیدی طراحی:** همیشه دقیقاً **یک سرویس** روی پورت `443` گوش می‌دهد. Nginx درخواست‌های با SNI ناشناس را با کد `444` قطع می‌کند؛ ترافیک دامنه REALITY بر اساس SNI به اینباند داخلی Xray هدایت می‌شود و هندشیک‌های ناموفق REALITY به سایت پوششی (Cover Site) فرستاده می‌شوند؛ در نتیجه اسکنرها فقط یک سایت HTTPS معمولی می‌بینند و هرگز پاسخ مشکوکی مثل `RST` دریافت نمی‌کنند. جزئیات بیشتر در [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) بخش ۴ آمده است.

**کارهایی که ProxyForge انجام نمی‌دهد:** در حالت نصب دستی، DNS را مدیریت نمی‌کند، به تنظیمات فایروال یا NAT دست نمی‌زند، تنظیمات داخلی پنل را تغییر نمی‌دهد و هرگز فایل کانفیگ ابزارهای دیگر را دستکاری نمی‌کند؛ دستورهای لازم را فقط برای شما چاپ می‌کند تا خودتان اجرا کنید.

---

## پیش‌نیازها

- سرور لینوکس (تست‌شده روی Ubuntu 22.04 و 24.04) با دسترسی `root` یا `sudo` و `systemd`
- ابزارهای `bash` (نسخه ۵ به بالا)، `nginx`، `openssl` نسخه `3.x`، `curl`، `iproute2` و `python3`
- فایل‌های اجرایی `xray` و `hysteria` (اگر در `PATH` نیستند، مسیرشان را با `--xray-bin` و `--hysteria-bin` بدهید)؛ همچنین `dig` و `nc` برای تست‌های اختیاری `verify`
- یک دامنه تحت کنترل خودتان (و در صورت تمایل یک ساب‌دامین جدا برای `panel.domain`) که رکورد آن به IP سرور اشاره کند
- پیش از شروع، راهنمای آماده‌سازی سرور را ببینید: [`docs/provisioning/os-prep.md`](docs/provisioning/os-prep.md)

---

## شروع سریع (نصب دستی و مرحله‌به‌مرحله)

</div>

```bash
git clone https://github.com/manshuftboy/proxyforge.git && cd proxyforge

# ۱. ساخت تعاملی فایل config/config.yaml و کلیدها در config/keys/ (بدون تغییر در سیستم)
sudo scripts/bootstrap.sh

# ۲. اعتبارسنجی کانفیگ با config/schema.yaml و رندر فایل‌ها در پوشه build/
scripts/render.sh --check
scripts/render.sh --out build/edge.example.com

# ۳. تست خشک (Dry-run) هر لایه — فقط رندر و بررسی می‌کند، هیچ فایلی نمی‌نویسد
sudo roles/edge/install.sh         --check
sudo roles/botguard/install.sh     --check
sudo roles/xray/install.sh         --check
sudo roles/hysteria/install.sh     --check
sudo roles/subscription/install.sh --check

# ۴. اعمال نهایی (ترتیب مهم است: ابتدا xray/hysteria و در آخر edge چون پورت 443 را می‌گیرد)
sudo roles/xray/install.sh         --apply
sudo roles/hysteria/install.sh     --apply
sudo roles/botguard/install.sh     --apply
sudo roles/edge/install.sh         --apply
sudo roles/subscription/install.sh --apply
```

<div dir="rtl">

فایل `config/config.yaml` و پوشه‌های `config/keys/` و `build/` به‌صورت خودکار ساخته می‌شوند و در `.gitignore` قرار دارند تا هرگز روی گیت‌هاب آپلود نشوند. توضیح همه کلیدها در `config/config.example.yaml` آمده و مرجع نوع داده‌ها و قوانین اعتبارسنجی، فایل `config/schema.yaml` است.

---

## دستورات لایه‌ها (Roles)

ساختار اجرای تمام اسکریپت‌های لایه‌ها یکسان است:

</div>

```text
roles/<role>/install.sh [--check|--apply|--remove] [options]
```

<div dir="rtl">

| اسکریپت | گزینه‌ها (Options) | کدهای خروج (Exit Codes) |
|---|---|---|
| `scripts/bootstrap.sh` | `--force`، `--keys-dir DIR`؛ ارسال ورودی‌ها با env مثل `DOMAIN_MAIN=…` | `0` موفق · `2` رد شده |
| `scripts/render.sh` | `--check`، `--out DIR`، `--set key=value`، `--only NAME`، `--config`، `--schema`، `--templates` | `0` موفق · `2` کانفیگ نامعتبر · `3` متغیر رندرنشده |
| `roles/edge/install.sh` | `--config`، `--build`، `--force`، `--allow-missing-cert`، `--set` | `0` موفق · `2` کانفیگ · `3` خطای Nginx · `4` پیش‌نیاز |
| `roles/botguard/install.sh` | `--config`، `--build` | `0` موفق · `2` کانفیگ · `3` خطای Nginx · `4` پیش‌نیاز |
| `roles/xray/install.sh` | `--config`، `--build`، `--xray-bin PATH` | `0` موفق · `2` کانفیگ · `3` خطای سرویس/کانفیگ · `4` پیش‌نیاز |
| `roles/panel/install.sh` | `--config`، `--db PATH`، `--skip-install`، `--force` | `0` موفق · `2` کانفیگ · `3` خطای نصب/دیتابیس · `4` پیش‌نیاز |
| `roles/hysteria/install.sh` | `--config`، `--build`، `--hysteria-bin PATH` | `0` موفق · `2` کانفیگ · `3` خطای سرویس · `4` پیش‌نیاز |
| `roles/subscription/install.sh` | `--config`، `--build` | `0` موفق · `2` کانفیگ · `3` نبود کلید محرمانه · `4` پیش‌نیاز |
| `roles/verify/check.sh` | `--probe-host`، `--host`، `--probe-port`، `--scan-ports`، `--config` | `0` همه PASS · `1` حداقل یک FAIL |

برای رندر کردن همان کانفیگ جهت راه‌اندازی یک ساب‌دامین دوم روی همان سرور بدون تداخل پورت:

</div>

```bash
scripts/render.sh --out build/site2   --set domain.proxy=site2.example.com --set port.reality=9543 --set port.masq=8543
```

<div dir="rtl">

---

## بررسی وضعیت و نگهداری روزمره

</div>

```bash
scripts/status.sh          # نمایش سرویس‌ها، پورت‌های باز، مالکیت 443 و وضعیت رندر (فقط‌خواندنی)
tests/sanity.sh            # تست سلامت ریپو: سینتکس، فایل‌ها، تمپلیت‌ها، کانفیگ و کلیدها (فقط‌خواندنی)
sudo roles/verify/check.sh --probe-host edge.example.com --scan-ports 22,80,8080
```

<div dir="rtl">

- اسکریپت `status.sh` وقتی کل سرویس‌ها سالم باشند (یا هنوز چیزی نصب نشده باشد) کد `0` برمی‌گرداند، و در صورت اختلال یا وجود بیش از یک مالک برای پورت `443` کد `1` می‌دهد.
- اسکریپت `verify/check.sh` ابزار راستی‌آزمایی نهایی است: تمیزی IP (بررسی DNSBL)، مقدار MTU مسیر، تست SNI تصادفی، تست عدم افشای گواهی SSL از طریق IP مستقیم، و اسکن پورت‌هایی که مشخص کرده‌اید را بررسی می‌کند. هیچ تغییری روی سرور نمی‌دهد و نتیجه هر مورد را با `PASS`، `WARN` یا `FAIL` چاپ می‌کند.

راهنمای کارهای روزمره (لاگ‌ها، آپدیت، تعویض کلیدها، تمدید گواهی پنل و عیب‌یابی): [`docs/operators.md`](docs/operators.md)

---

## ساختار پوشه‌های پروژه

</div>

```text
proxyforge/
├── install.sh                   # One-line installer (v3): preflight -> wizard -> roles
├── README.md  LICENSE  .gitignore
├── docs/
│   ├── ARCHITECTURE.md          # Design, :443 traffic contract & panel.domain routing
│   ├── RESEARCH.md              # Phase-1 research findings (basis for the design)
│   ├── operators.md             # Day-2 runbook: status, updates, cert renewal, troubleshooting
│   └── provisioning/os-prep.md  # Host prep: packages, BBR, SSH, firewall, DNS
├── config/
│   ├── config.example.yaml      # All config keys with placeholder values
│   ├── schema.yaml              # Field types, required flags, regex validation rules
│   └── keys/                    # Locally generated secrets (gitignored)
├── scripts/
│   ├── bootstrap.sh             # Interactive config & key generator
│   ├── render.sh                # Schema validator & template renderer
│   └── status.sh                # Read-only stack health summary
├── roles/
│   ├── edge/install.sh  edge/site-masquerade/
│   ├── botguard/install.sh  botguard/maps/
│   ├── xray/install.sh
│   ├── panel/install.sh         # 3x-ui behind edge
│   ├── hysteria/install.sh
│   ├── subscription/install.sh
│   └── verify/check.sh
├── templates/                   # All .j2 templates (nginx, xray, hysteria, systemd)
└── tests/sanity.sh              # Non-destructive repository health check
```

<div dir="rtl">

---

## مدل امنیتی (شفاف و بی‌تعارف)

- **احراز هویت اصلی با REALITY است.** لایه `botguard` فقط هزینه و زحمت اسکنرهای خودکار را بالا می‌برد؛ چون جعل کردن User-Agent کار ساده‌ای است. پس `botguard` ابزار کاهش نویز است، نه سیستم کنترل دسترسی.
- **طراحی Fail-Closed.** اگر لایه `edge` از کار بیفتد، هیچ سرویسی روی پورت `443` پاسخ نمی‌دهد؛ سکوت کامل خیلی بهتر از لو دادن گواهی SSL سرور است.
- **کلیدها هرگز از سرور خارج نمی‌شوند.** پوشه `config/keys/` روی خود سرور با سطح دسترسی `600` ساخته می‌شود و خروجی سابسکریپشن هیچ‌وقت کلید یک کاربر را در لینک کاربر دیگر قرار نمی‌دهد.
- **هیچ چیز بر پایه حدس نیست.** ابزار `verify` از بیرون سرور تست می‌گیرد تا عدم افشای اطلاعات واقعاً ثابت شود، نه اینکه صرفاً به درست بودن فایل کانفیگ اکتفا کند.
- این ابزار را فقط روی سرورها و زیرساخت‌هایی اجرا کنید که مالک آن‌ها هستید یا مجوز مدیریت آن‌ها را دارید و قوانین مربوطه را رعایت نمایید.

---

## مجوز (License)

تحت مجوز MIT منتشر شده است — فایل [LICENSE](LICENSE) را ببینید.

</div>
