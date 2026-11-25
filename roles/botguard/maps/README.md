# roles/botguard/maps

Source lists consumed by `roles/botguard/install.sh`. They are plain text, one
pattern per line, so they can be diffed and extended without touching nginx
syntax. `#` starts a comment; blank lines are ignored.

| file | matched against | effect |
|---|---|---|
| `ua-scanners.txt` | `$http_user_agent` | `444` — internet-wide scanners, exploit frameworks, leak crawlers |
| `ua-ai-crawlers.txt` | `$http_user_agent` | `444` — 2026 AI crawlers |
| `ua-tools.txt` | `$http_user_agent` | rate limited to 2r/s, not blocked (monitoring and health checks use them) |
| `paths-blocked.txt` | `$request_uri` | `444` — secret files, admin panels, exploit paths |

Rules for edits:

- one fragment per line, **no spaces** (the loader inserts each line into a
  `map` block verbatim, space is the separator);
- fragments are PCRE and case-insensitive (`~*`): `.` and `+` are regex
  metacharacters — escape them or write them literally on purpose;
- keep fragments specific. A fragment that matches a browser will block real
  visitors, and that is indistinguishable from taking the site down;
- `ua-tools.txt` is for clients that are not hostile by themselves. Blocking
  them breaks certificate renewal and monitoring. Rate limiting is the right
  answer there.

Adding a scanner is a one-line diff plus `roles/botguard/install.sh --apply`.
No template change, no code change.
