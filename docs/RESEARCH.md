# RESEARCH — یافتههای فاز ۱ (پایه طراحی)

> تاریخ: ۲۲ نوامبر ۲۰۲۶ · وضعیت: مبنا برای `docs/ARCHITECTURE.md`
> منبع اصلی الهام: [salehMomtaz/proxyWars](https://github.com/salehMomtaz/proxyWars) + مراجع فنی زیر (لینک در هر بخش).

---

## ۱. رباتها و اسکنرهای فعال (۲۰۲۵–۲۰۲۶)

### ۱.۱ اسکنرهای اینترنت-عرض (Internet-wide scanners)
همیشه در حال اسکن کل IPv4. `robots.txt` را نادیده میگیرند — بلاک باید در Nginx/فایروال باشد.

| ابزار | UA پیشفرض / شناسه |
|---|---|
| zgrab2 (از پروژه ZMap) | `Mozilla/5.0 zgrab/0.x` — پیشفرض، تغییرش نداده |
| masscan | — |
| CensysInspect | `Mozilla/5.0 (compatible; CensysInspect/1.1; +https://about.censys.io/)` |
| l9scan / l9explore / l9tcpid | `l9scan` |
| LeakIX | `LeakIX` |
| goscan-mini | `goscan-mini` |
| Cortex-Xpanse (Palo Alto) | `Cortex-Xpanse` |

### ۱.۲ اسکنرهای آسیبپذیری / اکسپلویت
| نوع | نمونهها / الگوها |
|---|---|
| وردپرس/باتنت PHP | `/wp-login.php`, `/xmlrpc.php`, `/wp-admin/admin.php` |
| سرقت سکرت | `/.env`, `/.git/config`, `/.aws/credentials` |
| دارکتوری/بروتفورس | `gobuster`, `feroxbuster`, `pathscan` |
| اکسپلویت/CMS | nikto, sqlmap, WPScan, CT-WP-Scanner, symfony-scanner, MIKASA-scan |
| پروبهای CVE-شکل | توکنهایی مثل `cve-2026-18937-poc`, `metabase-cve-2026-72898-detect`, `sppb-rce-poc` |
| سرقت ریپو | `GitLeakScan`, `gitscan-go`, `leakfinder-scanner` |
| Fingerprint تکنولوژی | `stack-go-wappalyzer-api`, `h2-fingerprint` |
| هدلس | `HeadlessChrome` |

> داده واقعی یک VPS (dev.to): از ۱۸۰٬۰۰۰ درخواست HTTP، **نزدیک ۵۲٪** از اسکنر خودکار/باتنت/credential-stuffing؛ تفکیک: ۴۴٪ باتنت PHP/CMS، ۲۸٪ سرقت سکرت، ۱۹٪ شناسایی (Nikto/ZGrab/Censys/Masscan)، ۹٪ اکسپلویت CVE.

### ۱.۳ کرالرهای AI (فعال ۲۰۲۶ — دسته جدید)
| ربات | شرکت | UA |
|---|---|---|
| GPTBot | OpenAI | `GPTBot/1.1` |
| ChatGPT-User | OpenAI | `ChatGPT-User` |
| OAI-SearchBot | OpenAI | `OAI-SearchBot` |
| ClaudeBot | Anthropic | `ClaudeBot/1.0` |
| Claude-Web | Anthropic | `Claude-Web` |
| anthropic-ai | Anthropic | `anthropic-ai` |
| Bytespider | ByteDance | `Bytespider` |
| PerplexityBot | Perplexity | `PerplexityBot/1.0` |
| Amazonbot | Amazon | `Amazonbot` |
| Applebot-Extended | Apple | `Applebot-Extended` |
| CCBot | Common Crawl | `CCBot/2.0` |
| cohere-ai | Cohere | `cohere-ai/1.0` |
| DeepseekBot | DeepSeek | `DeepseekBot` |
| xAI-Bot | xAI | `xAI-Bot` |
| Ai2Bot | Allen Institute | `Ai2Bot` |
| Meta-ExternalAgent | Meta | `Meta-ExternalAgent/1.1` |
| HuggingFace-Bot | HF | `HuggingFace-Bot` |
| MistralAI-User | Mistral | `MistralAI-User` |

نکته: `Google-Extended` و `Applebot-Extended` فقط توکن robots.txt هستند (UA مجزا ندارند) → فقط فایل robots باید کار کند. `GPTBot` هم UA واقعی دارد هم توکن robots.

### ۱.۴ روش درست بلاک کردن
- **UA-blocking = کاهش نویز، نه امنیت** (UA با یک فلگ جعل میشود). همیشه با رفتار + IP + rate-limit ترکیب کن.
- **`return 444;` بهتر از `return 403;`**: اتصال را بیپاسخ میبندد — اسکنر هیچ `Server` header یا error page نمیبیند، سرور کار کمتری میکند. افکت کلاینت: `ERR_EMPTY_RESPONSE` / «Empty reply from server».
- **Rate-limit روی IP درست**: بعد از `real_ip` (فقط از پروکسیهای trusted)؛ بدون آن هدر `X-Forwarded-For` اسپوف میشود و limiter دور میزند. اگر Nginx بیرونیترین لایه است، اصلاً از هدر trust نکن — بزن روی `$binary_remote_addr` خود اتصال.
- **قضاوت با رفتار، نه فقط رشته**: UA را با الگوی path و IP ترکیب کن؛ اسکنرهای تحقیق قانونی هم از همین ابزارها استفاده میکنند.
- Rate-limit گزارش: ai-crawlerها به ۱ req/s محدود کن، و burst بده.

---

## ۲. جلوگیری از لو رفتن IP و هویت سرور

### ۲.۱ الگوی SNI-router روی پورت 443 (کلیدیترین الگو)
- جلوی همهچیز یک روتر SNI (HAProxy / sslh / nginx stream) بگذار که به ClientHello نگاه کند:
  - SNI دامنه خودی → proxy.
  - هر SNI دیگر / بدون SNI → وبسایت واقعی masquerade (backend با cert معتبر روی پورت غیراستاندارد).
- **پروب فعال باید یک سایت واقعی ببیند، نه RST/timeout** — RST به پروب یعنی «تقلب اینجاست».

### ۲.۲ SNI/IP mismatch — قاتل شماره ۱
- اگر IP سرور با مالک SNI جور نباشد، سانسور حتی بدون پروب، با یک DNS lookup لو میرود.
- راهحل: `dest` هم-ASN/هم-جغرافیای سرور انتخاب کن، یا selfsteal دامنه خودت (با SNI-filter قبل از Xray — همان تکنیک chika0801/nginx_sni_shunting در اسکیل proxy-wars).
- سِمت مشتری هم: SNI تصادفی که به IP سرور حل نمیشود، رد نمیشود (active flow correlation، ببین ۳.۲).

### ۲.۳ سرتیفیکیت لو نده
- بدون `ssl_reject_handshake on` (nginx ≥1.19.4)، اتصال مستقیم با IP، سرتیفیکیت واقعی را میدهد → hostname افشا.
- درست: بلوک `default_server` روی 443 که:
  - بازگشت `444` برای HTTP،
  - `ssl_reject_handshake on` برای TLS → فقط alert `unrecognized_name`، هیچ certی داده نمیشود (و cert هم در این بلوک لازم نیست).

### ۲.۴ Fail-closed / transparent forwarding
- هر اتصالی که auth/secret/SNI را پاس نکند → **transparently forward به backend واقعی**.
- حاصل: پروب و اسکنر همیشه «وبسایت عادی» میبینند. (الگوی mtg / teleproxy fake-tls).

### ۲.۵ بقیه
- سرتیفیکیتها را سراسری اکسپن نشو (OCSP stapling برای کاهش metadata).
- دامنههای پشتیبان و CDN: IP ارجین را فقط از IPهای CDN قبول کن (فایروال + real_ip فقط از رنج منتشرشده CDN).

---

## ۳. ضد-DPI و مخفیکاری ترافیک (بهروز ۲۰۲۶)

### ۳.۱ مسئله اصلی: TLS-in-TLS rhythm
- مطالعه USENIX Security 2024: **هر ۲۳ ستاپ اوبسکییت استاندارد** (Shadowsocks, VMess, Trojan, VLESS) با نرخ تشخیص >۷۰٪ و FPR ≤۰.۰۵۴٪ روی ترافیک زنده ISP شناسایی شدند.
- Random padding بهتنهایی شکست میخورد؛ **مالتیپلکس چند استریم روی یک اتصال** بیشتر کمک میکند (اما طبق همان مقاله، مالتیپلکسینگ+padding هم بلندمدت «inherently limited» است).
- **Vision** ریتم را کم میکند ولی کامل حل نمیکند: مطالعه همان سال ~۵۱٪ از Vision flows را گرفت — چون padding آن «ترتیب و جهت پکت» را دستنخورده میگذارد.

### ۳.۲ موج ۲۰۲۶: reassembly + flow correlation (TSPU)
- دو موج در ۲۰۲۶: آوریل (تغییر fingerprint ثابت)، اواخر مه–ژوئن (سختتر):
  - **TSPU قبل از fingerprint، استریم TCP را ریاسمبل میکند** → ClientHello fragmentation دیگر کار نمیکند. تست میدانی با MSS=88 و سپس ۲۵۶ (روی سیم تایید شده) باز هم بلاک شد.
  - **Active flow correlation**: چند ClientHello با یک SNI+JA4 یکسان به یک `ip:port` → قطع موقت. IP پروکسی با A-record دامنه cover نیز cross-check میشود.
  - راهنمای عمل: **rotate SNI روی چند domain واقعی که A-recordشان به IP سرور حل میشود + پخش روی چند IP/پورت**؛ و بادوامترین: خروج outbound روی VLESS+REALITY (بهجای fake-TLS) — آنچه از مرز میگذرد Reality است، نه fake-TLS شکل MTProto.
- **نتیجه تکنیکی**: fragment ساده = مرده. راهکار کارا برای DPIهای ریاسمبلکننده، الگوی **disorder** است (ببین ۳.۴).

### ۳.۳ بهینهسازی TLS و بافرینگ
- **Dynamic Record Sizing (DRS)**: اندازه رکوردهای TLS باید الگوی graduated داشته باشد (MTU-sized در slow-start، رَمپ به حداکثر) + نویز تصادفی روی هر رکورد — مثل سرور واقعی (Cloudflare/Caddy). رکورد یکنواخت = fingerprint آماری.
- **GCM/non-AEAD padding**: stateful bytes در رکوردهای Application Data برای بلند کردن اشتباه حجمسنجها.
- Forced ClientHello fragmentation (اعلان MSS کوچک مثل ۲۵۶ در SYN-ACK) — **فقط** علیه DPIهای غیرریاسمبلکننده مفید است؛ حالت پیشفرض بماند ولی بهعنوان fix اصلی حساب نشود.

### ۳.۴ ابزارهای کلاینتساید و تکنیک disorder
- ابزارها: zapret/zapret2 (Linux/Android-root)، GoodbyeDPI (Windows)، NoDPI (Android no-root)، SpoofDPI (macOS/Linux).
- **`--disorder` (پادزهر ریاسمبل)** — کارا در ۲۰۲۵–۲۰۲۶:
  1. اولین قطعه ClientHello (شامل SNI) با `TTL=1` فرستاده میشود → در اولین هوپ منقضی میشود، هرگز به DPI نمیرسد.
  2. بقیه قطعات با TTL نرمال.
  3. سرور قطعات بعدی را out-of-order میگیرد و SACK میزند → کرنل قطعه اول را خودکار retransmit میکند (حالا با TTL نرمال).
  4. سرور ClientHello معتبر ریاسمبل میکند؛ DPI فقط «وسط استریم» را دیده، SNI را نخوانده.
- در Xray: گزینههای فعلی `fragment` و `finalmask fragment` (همه بخشها به ترتیب و TTL نرمال) در برابر ریاسمبل **بیاثرند** — بحث openXTLS #7260.

### ۳.۵ QUIC / Hysteria
- **RFC 9287 (Greasing the QUIC bit)**: نوسازی بیت ثابت `0x40` در هدر QUIC → طبقهبندی Stage-1 مبدهای ساده فرو میپاشد.
- **RFC 8701 (TLS GREASE)**: تزریق cipher suite/extension/ALPN تصادفی در handshake. **Spin-bit GREASE + Packet-length padding (RFC 9000)**.
- ⚠️ هشدار مطالعه arxiv (QUIC padding vs Website Fingerprinting): padding لایهشبکهای بهتنهایی حجم کل و تعداد پکت را لو میدهد (>۹۲٪ F1 تشخیص وبسایت) → padding باید **سطح اپلیکیشن** هم باشد و در ابعاد مطلق (total bytes/packets) هم کار کند.
- MTU: اندازهگیری path MTU؛ اشتباه MTU شبیه «پرووایدر خرابه» میشود (درخواست کوچک جواب، بزرگ گیر میکند).

### ۳.۶ پروتکلها و ترنسپورتهای مدرن
**REALITY (Xray) — ستون TCP:**
- فقط با ترنسپورت `raw` / `xhttp` / `grpc`. با `flow=xtls-rprx-vision` (فقط روی raw)؛ روی xhttp/gRPC `flow` را خالی بگذار.
- `dest` باید: TLS 1.3 + H2، بدون ریدایرکت دامنه دیگر (apex→www اوکی)، دید ترافیک بالا، ترجیحاً هم-ASN/هم-جغرافیای VPS، OCSP stapling، cert بزرگ (>۳۵۰۰B برای seed ML-DSA-65).
- **تغییر ۲۶.۷.۲۸**: دیفالت `minClientVer: "26.3.27"` — کلاینتهای قدیمیتر از این هسته ساکت رد میشوند؛ برای سابسکریپشن عمومی یا نسخه را صریح بگذار یا آگاهانه نگهدار.
- `x25519` کلیدها با `xray x25519`؛ shortIds hex با طول زوج ≤۱۶.
- `show: false` در پرودکشن.
- selfsteal (دامنه خودت): target=`127.0.0.1:<port>`، و روی آن دامنه CF-proxy نباید روشن باشد (ACME و REALITY را میشکند).

**XHTTP (Xray) — ستون CDN:**
- سه حالت: TLS H2→stream-up، REALITY→stream-one، وگرنه packet-up (میتواند پشت CDN هم برود).
- XMUX: همه مقادیر ۰ → دیفالتهای تصادفی (maxConcurrency 16–32، hMaxRequestTimes 600–900، hMaxReusableSecs 1800–3000). یک مقدار را بدهی → باید همه را بدهی.
- CF اتصال خالی HTTP را بعد از ~۱۰۰ ثانیه downlink میکشد → keep-alive (`scStreamUpServerSecs` پیشفرض ۲۰–۸۰).
- split uplink/downlink via `downloadSettings` (کلاینت فقط).

**Hysteria2 (QUIC/UDP) — بکآپ UDP:**
- بهروزرسانی امنیتی: **≥2.9.2 لازم است** (۲.۸.۲ و ۲.۹.۲: crash سرور با پکتهای QUIC ساختهشده، ACL-bypass با trailing dots، OOM).
- اوبفسکیشن: `salamander` (XOR هر پکت با BLAKE2b-256(key+salt 8B) → «نویز تصادفی UDP» — هدر QUIC هم پنهان) / `gecko` (همان + split/pad پکتهای اول، v2.9.2+) / **Chrome-QUIC parroting (v2.11+)**.
- ⚠️ با obfs روشن (salamander/gecko)، masquerade بیفایده میشود (بدون password درست سرور ساکت است) — یا masquerade یا obfs.
- **Port hopping**: clients به پورتهای یک رنج میروند (`10000:60000` هم دیده شده) — وقتی UDP روی یک پورت block/throttle میشود؛ اگر کل UDP بسته است بیفایده.
- **mimic fake-TCP (v2.12+، Linux)**: وقتی UDP محدود است، hy2 روی TCP ظاهر میشود.
- `sniGuard: disable` مورد نیاز در ستاپهای prior — دوباره چک کن با نسخه جدید.
- جانبی: ECH (v2.10+)، Realms/NAT hole-punching، Traffic Stats API (مفید برای شمارش مصرف سابسکریپشن!).

**AnyTLS (sing-box) — جایگزین لایه TLS-in-TLS:**
- TLS-over-TLS بدون handshake-proxy، padding چندسطحی: ۳۰B اولیه، ۱۰۰–۴۰۰B کوچک، زنجیره ۴۰۰–۵۰۰→۵۰۰–۱۰۰۰B، `stop=N` (بعد از N اتصال padding قطع میشود — تنظیم بر اساس پنجره نمونهگیری DPI).
- uTLS chrome پیشفرض.
- ⚠️ نیمهکاره/جوان: لینک سابسکریپشن استاندارد ندارد، کلاینتها تقریباً فقط sing-box (v2rayNG/Shadowrocket محدود)، doc بهصراحت میگوید برای پروداکشن نه — VLESS/Hy2 را توصیه میکند. AnyTLS-REALITY در هیچ کلاینتی main نیست.
- sing-box ≥1.13.16 متاداده اضافه نمیفرستد (تغییر privacy).

---

## ۴. وضعیت ایران + درسهای عملیاتی

- **پایداری پروتکل (دادههای هفته ۲۷ اکتبر–۲ نوامبر ۲۰۲۶، HopFox)**: ایران — Reality ۷۵٪، XHTTP ۶۶٪، AmneziaWG ۳۴٪. چین ۹۲/۹۱/۳۴، روسیه ۵۹/۷۱/۶۳.
- **خاموشیهای سراسری** (فوریه–مه ۲۰۲۶، ۵۳ روز) هیچ پروتکلی را نجات نمیدهد وقتی bandwidth بینالمللی صفر است؛ در shutdown فقط XDNS/DNSTT (DNS tunnel) و relay داخل کشور جواب میدادند.
- **سرور با کاربر زیاد سریع آدرس-بلاک میشود** (IP blocklists) → بکآپ CDN (XHTTP+WS پشت Cloudflare روی localhost) و IPهای تمیز. **چک clean-IP قبل از deploy الزامی** — سابنتهای Hetzner/Aeza اغلب پیش-فلگ شدهاند.
- ایران ISP-specific است: همان پروتکل در MCI کار میکند و Irancell نه، و بالعکس؛ UDP 443 روی بعضی ISP ها بلاک است → چند پروتکل پشت هم.
- ایران ISPs پورتهای غیر ۸۰/۴۴۳ را drop میکنند → همهچیز روی ۴۴۳.
- `ufw reset` قانونهای NAT مخصوص (before.rules) را پاک میکند — بعد از هر reset دوباره add.
- REALITY پشت CDN نمینشیند (نیاز raw TCP دارد)؛ CDN-inbounds از ws/grpc/splithttp استفاده میکنند — دو inbound جدا.

---

## ۵. نگاشت یافتهها به معماری (خروجی فاز ۲)

| یافته | ماژول هدف در `ARCHITECTURE.md` |
|---|---|
| SNI-router + masquerade + fail-closed + ssl_reject_handshake/444 | `roles/edge/` |
| بلاک اسکنرها/exploit/AI + rate-limit + رفتار | `roles/botguard/` |
| REALITY + Vision + XHTTP + selfsteal | `roles/xray/` |
| Hysteria2 + salamander/gecko + port-hopping | `roles/hysteria/` |
| CDN fallback | `roles/xray/cdn-bridge` |
| چک clean-IP / MTU / fail-closed پس از deploy | `roles/verify/` |
| پارامتریک بودن همه متغیرها | `config/config.yaml` |
