# proxyforge

<div dir="rtl">

یه 툴‌چین کوچک وِ أُدیتیبل که یه وی‌پی‌اس لینوکس رو به یه استِک پراکسیِ سخت‌شده تبدیل می‌کنه:
**VLESS + REALITY + Vision** روی TCP/443، **VLESS + XHTTP** پشت CDN، و
**Hysteria 2** روی UDP — همه با یه مالک واحدِ پورت ۴۴۳، لایه نِی‌جینکس ضداسکنر، و وِرِفایِ فقط‌خواندنی به‌جای قول‌ولولی.

</div>

همش بش + تمپلیت‌های `.j2` هست. دِیمُن نیس، دیتابیس نیس، پنل کنترل اختصاصی نیس، حالت مخفی نیس: هر اکشن یا `--check` هست (رندر می‌کنه و چک می‌کنه، هیچی نمی‌نویسه) یا `--apply` (فایل‌ها رو می‌نویسه، ولیدیت می‌کنه، ریلود می‌کنه).

---

## نصب یک‌خطی (v2، ویرایش پنل)

روی یه وی‌پی‌اس اوبونتو ۲۲.۰۴/۲۴.۰۴ تازه، به عنوان روت:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)
```

انستالر پیش‌چک می‌کنه (ورژن اوبونتو، پورت ۴۴۳ آزاد، دی‌ان‌اس)، یه جادوگر کوتاه می‌گیره، پکیج‌ها رو نصب می‌کنه، BBR رو فعال می‌کنه، UFW ستاپ می‌کنه، گواهی صادر می‌کنه، کانفیگ می‌سازه، بعد رول‌هارو اعمال می‌کنه و یوزر/پسورد پنل رو چاپ می‌کنه (همین‌جا هم ذخیره میشه: `/root/proxyforge-credentials.txt`، مود ۶۰۰).

```bash
./install.sh --dry-run     # برنامه رو چاپ می‌کنه + چک‌های فقط‌خواندنی، چیزی تغیر نمی‌ده
./install.sh --help
PANEL_ENABLED=false ./install.sh    # حالت v1: Xray ساده، بدون پنل 3x-ui
```

نصب دستی قدم‌به‌قدم پایین‌تر توضیح داده شده — انستالر فقط یه رپرِ نازک روی همون اسکریپت‌هاست.

---

## چی کار می‌کنه

<div dir="rtl">

| لایه | رول | مالک |
|---|---|---|
| `edge` | SNI روتِر + سایت مسكرِید + دیفالت‌سرور fail-closed | TCP/443 (تنها مالک) |
| `panel` | 3x-ui پشت nginx: وب‌یوآی + سرور اشتراک، `externalProxy` روی 443 | 127.0.0.1:2053 / 2096 |
| `botguard` | فیلتر UA/مسیر/رییت‌لیمیت، تراست `real_ip` | فقط اسنیپت‌های nginx |
| `xray` | VLESS+REALITY+Vision، VLESS+XHTTP (loopback) — **فقط حالت v1** | 127.0.0.1:9443 / 9444 |
| `hysteria` | Hysteria 2 (QUIC)، اُبفس اختیاری salamander/gecko | UDP/443 |
| `subscription` | لینک‌های کلاینت و باندل از کانفیگ + کلیدها — **فقط حالت v1** | فقط `build/` |
| `verify` | پروب‌های ضدافشا، MTU، OCSP، کلین‌آی‌پی | هیچی (فقط‌خواندنی) |

</div>

دو حالت، یه `edge`:

<div dir="rtl">

- **v2 (پیش‌فرض، `panel.enabled: true`)** — 3x-ui مالک اینباند REALITY (`:9443`) و XHTTP (`:9444`) روی loopback هست، و وب‌یوآی‌ش رو روی `:2053` و اندپوینت اشتراک رو روی `:2096` سرو می‌کنه، هر دو پشت nginx روی مسیرهای مخفی. پنل و سرور اشتراکش **هرگز** از `127.0.0.1` لیسن نمی‌کنن، و TLSِ خودش خالی می‌مونه چون `edge` روی ۴۴۳ TLS رو خاتمه میده.
- **v1 (`panel.enabled: false`)** — `roles/xray` مستقیم کانفیگ Xray رو می‌نویسه و `roles/subscription` لینک‌های کلاینت رو می‌سازه؛ پنل نیس، دیتابیس نیس.

</div>

**انوریانت طراحی:** دقیقا یه پروسه روی `:443` لیسن می‌کنه. Nginx SNI ناشناس رو می‌گیره و `444` میده؛ دامنه REALITY با SNI به اینباند Xray روی loopback روت میشه، و هندشیک‌های REALITY که می‌فولندن به سایت کُور فوروارد میشن — پس پروب یه هاست TLS معمولی می‌بینه، هرگز RST نمیشه. جزئیات: [`docs/ARCHITECTURE.md` §4](docs/ARCHITECTURE.md#4-مسیر-ترافیک-روی-۴۴۳--قرارداد-صریح-بدون-تداخل).

**غیرهدف‌ها:** دی‌ان‌اس مدیریت نمیشه، فایروال/NAT رو لمس نمیشه، پنل کانفیگ نمیشه، و کانفیگ ابزاری دیگه رو ادیت نمیکنه. اون مراحل برات چاپ میشه تا خودت بْزنی.

---

## پیش‌نیازها

- وی‌پی‌اس لینوکس (اوبونتو ۲۲.۰۴/۲۴.۰۴ تست شده)، روت یا sudo، systemd
- `bash` ≥ 5، `nginx`، `openssl` 3.x، `curl`، `iproute2`، `python3`
- باینری‌های `xray` و `hysteria` (اگه تو `PATH` نیسن `--xray-bin` / `--hysteria-bin` بذار)؛ `dig` و `nc` برای چک‌های اختیاری `verify`
- یه دامنه که کنترلش رو داری؛ دامنه REALITY باید به وی‌پی‌اس رِزولو بشه
- اول هاست رو آماده کن: [`docs/provisioning/os-prep.md`](docs/provisioning/os-prep.md)

---

## استارت سریع

```bash
git clone <repo> proxyforge && cd proxyforge

# 1. کانفیگ و کلیدها رو به صورت تعاملی بساز (چیزی تغیر نمی‌کنه)
sudo scripts/bootstrap.sh

# 2. کانفیگ رو در برابر schema.yaml ولیدیت کن و تو build/ رندر کن (خارجش چیزی نمی‌نویسه)
scripts/render.sh --check
scripts/render.sh --out build/edge.example.com

# 3. درای‌ران هر رول — رندر و ASSERT می‌کنه، چیزی نمی‌نویسه
sudo roles/edge/install.sh       --check
sudo roles/botguard/install.sh   --check
sudo roles/xray/install.sh       --check
sudo roles/hysteria/install.sh   --check
sudo roles/subscription/install.sh --check

# 4. اعمال (ترتیب مهمه: xray/hysteria اول، edge آخر — چون edge پورت ۴۴۳ رو می‌گیره)
sudo roles/xray/install.sh       --apply
sudo roles/hysteria/install.sh   --apply
sudo roles/botguard/install.sh   --apply
sudo roles/edge/install.sh       --apply
sudo roles/subscription/install.sh --apply
```

`config/config.yaml`، `config/keys/` و `build/` جنریت میشن و gitignore هستن.
`config/config.example.yaml` هر کلید رو داکیومنت می‌کنه؛ `config/schema.yaml` مرجعِ تایپ‌ها، فلگ‌های required و محدودیت‌های regex هست.

---

## دستورات رول‌ها

همه اسکریپت‌های رول یک‌شکل هستن:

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

رندر همون کانفیگ برای یه ساب‌دامین دوم روی همون هاست، بدون تداخل:

```bash
scripts/render.sh --out build/site2 \
  --set domain.proxy=site2.example.com --set port.reality=9543 --set port.masq=8543
```

---

## آپرات کردن (Day-2)

```bash
scripts/status.sh          # سرویس‌ها، لیسنرها، مالکیت ۴۴۳، وضعیت رندر (فقط‌خواندنی)
tests/sanity.sh            # سلامت ریپو: syntax، فایل‌ها، تمپلیت‌ها، کانفیگ، سیکرت‌ها (فقط‌خواندنی)
sudo roles/verify/check.sh --probe-host edge.example.com --scan-ports 22,80,8080
```

`status.sh` کد خروجی `0` میده وقتی استک کامل آپه **یا** اصلا نصب نشده، و `1` وقتی degradedه یا بیش از یه پروسه मालک `:443` باشه.

`verify/check.sh` دروازهِ پذیرشه: کلین‌آی‌پی (DNSBL)، MTU مسیر، پروب SNI رندم، افشای گواهی مستقیم-آی‌پی، OCSP Stapling، و سطح پورت‌هایی که بهش میدی. چیزی نمی‌نویسه و برای هر چک `PASS`/`WARN`/`FAIL` می‌چاپه، اگه چیزی فِیل شد کد ۱ برمی‌گردونه.

عملیات روزهای بعد (لاگ‌ها، آپدیت، روتیشن کلید، عیب‌یابی):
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
│   ├── operators.md             # ران‌بوک: status، آپدیت، عیب‌یابی
│   └── provisioning/os-prep.md  # پیش‌تیپ هاست: پکیج‌ها، BBR، SSH، فایروال، DNS
├── config/
│   ├── config.example.yaml      # همه کلیدها، فقط مقادیر placeholder
│   ├── schema.yaml              # تایپ‌ها، فلگ‌های required، محدودیت‌های regex
│   └── keys/                    # سیکرت‌های جنریت‌شده (gitignored)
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

- **REALITY احراز هویت می‌کنه.** لایه botguard فقط هزینه اسکن رو بالا می‌بره: یوزر‌ایجنت‌ها راحت جعل میشن. این کاهش نویزه، نه کنترل دسترسی.
- **Fail closed.** اگه `edge`_down باشه، هیچی روی `:443` جواب نمیده — سکوت بهتره از لو دادن گواهی.
- **کلیدها لوکال می‌مونن.** `config/keys/` روی هاست جنریت میشه، `chmod 600`، و ازش خارج نمیشه؛ خروجی subscription کلید کلاینت دیگه رو تو خوده نمی‌گذاره.
- **هیچی تمیز فرض نمیشه.** `verify` از بیرون عدم‌افشا رو ثابت می‌کنه، به‌جای اعتماد به نیت کانفیگ.
- فقط روی زیرساختی که مالِ خودته یا مجاز به vận영ش هستی اجراش کن، و قوانینِ مربوطه رو رعایت کن.

</div>

---

## لیسانس

MIT — ببین [LICENSE](LICENSE).

---

## چی нового در v3.0.0

<div dir="rtl">

**پنل با دامنه جداگانه (`panel.domain`)**
الان می‌تونی برای پنل 3x-ui یه دامنه جدا ست کنی (مثلا `panel.example.com`) که کامل جدا از دامنه اصلی پروکسی (`domain.proxy` مثلا `edge.example.com`) کار می‌کنه.

**گواهی SSL جداگانه با webroot**
اگه `panel.domain` با `domain.proxy` متفاوت باشه، اسکریپت `roles/edge/install.sh` به‌جای `--expand` روی گواهی اصلی، به صورت **webroot** یه گواهی Let's Encrypt جدا برای `panel.domain` تو `/etc/letsencrypt/live/panel.example.com/` صادر می‌کنه. دو گواهی کاملاً مستقل، بدون تداخل.

**مسیریابی SNI روی Nginx بدون تداخل با ۴۴۳**
تو تمپلیت `nginx-sni-router.conf.j2` یه ردیف SNI برای `panel.domain` → `127.0.0.1:<port.masq>` اضافه شده. یعنی ترافیک HTTPS پنل مستقیم از لایه `edge` (stream) به پورتِ مسكرِید nginx میره، اصلا با REALITY تداخل نداره.

**بلوک HTTPS مخصوص پنل**
تو `nginx-site-masquerade.conf.j2` یه `server` جداگانه برای `panel.domain` ساخته میشه:
- `listen 127.0.0.1:<port.masq> ssl; http2 on;` (هرگز `listen 443` نیست)
- مسیر مخفی پنل (`panel.webBasePath`) به `http://127.0.0.1:<panel.port>` با هدرهای کامل WebSocket پروکسی میشه
- ریشه `/` روی `panel.domain` جواب `444` میده (هیچ محتوایی نشون نمیده)

**حالت پیش‌فرض حفظ شده**
اگه `panel.domain` خالی باشه یا برابر `domain.proxy` باشه: **هیچ بلوک HTTPS جداگانه و هیچ ردیف SNI برای پنل ساخته نمیشه** — پنل از همون گواهی و مسیر `domain.proxy` پوشش داده میشه (همان رفتار v2).

**حذف Warningهای Nginx**
- دستور منسوخ `listen ... http2;` کلاً به `http2 on;` تبدیل شده (نیاز به nginx ≥ 1.25.1)
- `ssl_stapling` و `ssl_stapling_verify` کامل حذف شدن از همه تمپلیت‌ها

**داکیومنت‌ها آپدیت شدن**
`docs/ARCHITECTURE.md` بخش ۳.۷ بازنویسی شده و `docs/operators.md` نکته رینو گواهی پنل اضافه شده.

</div>