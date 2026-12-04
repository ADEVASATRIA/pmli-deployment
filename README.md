# pmli-deployment

Deployment scaffolding for the **PMLI LMS backend** (Laravel 13, PHP 8.3, Nginx + PHP-FPM, MySQL 8).
This repo holds only scripts, config templates and docs. It does **not** contain, and must never
contain, the backend application code or any secret.

> **WARNING: never commit secrets.** Real env files (`env/*.env`), DB passwords, SSH keys, Laravel `.env`
> files and SQL dumps are git-ignored. Only `*.env.example` files with non-secret values are tracked.

## Server mapping

| Role | Hostname | Private IP | Public | Notes |
|------|----------|-----------|--------|-------|
| API VM | `pmli-app-01-api` | 192.168.50.50 | 160.20.105.140 (`api-lms.pmli.co.id`) | Nginx + PHP 8.3-FPM + Laravel, app in `/var/www/pmli-backend` |
| DB VM | `pmli-db-01` | 192.168.50.55 | none | MySQL 8, listens on 192.168.50.55 only |

Traffic: API `192.168.50.50` → DB `192.168.50.55:3306` over the private subnet `192.168.50.0/24`.
The frontend domain is managed elsewhere.

## Scripts

| Script | Runs on | Purpose |
|--------|---------|---------|
| `scripts/00-preflight.sh <api\|db>` | both | Read-only inspection; non-zero only on critical incompatibility |
| `scripts/01-setup-db.sh` | **DB VM** | Install MySQL, bind to private IP, create DB + restricted app user |
| `scripts/02-setup-api.sh` | **API VM** | Install Nginx, PHP 8.3 + extensions, MySQL client, Composer |
| `scripts/03-deploy-app.sh` | **API VM** | Composer install, permissions, caches, Nginx site, maintenance mode |
| `scripts/04-verify-deployment.sh` | **API VM** | Read-only verification with pass/warn/fail summary |

Shared helpers live in `scripts/lib/common.sh`. All scripts use `set -Eeuo pipefail`, log with
`[INFO] [WARN] [ERROR] [OK]`, and are written to be safely re-runnable.

## Environment files

```bash
cp env/db.env.example  env/db.env    # on the DB VM
cp env/api.env.example env/api.env   # on the API VM
```

Only non-secret values live there. `DB_APP_PASSWORD` is supplied at runtime
(`sudo DB_APP_PASSWORD='…' ./scripts/01-setup-db.sh`), via a hidden prompt, or via your ignored `env/db.env`.
The Laravel `.env` lives in `/var/www/pmli-backend/.env` and is created by hand.

## First deployment

**DB VM**
1. `cp env/db.env.example env/db.env` and review it
2. `./scripts/00-preflight.sh db`
3. `sudo ./scripts/01-setup-db.sh`
4. Manually transfer and import the SQL dump (~71.2 MB) — see the runbook
5. Verify the DB (commands are printed by the script)

**API VM**
1. `cp env/api.env.example env/api.env` and review it (set `ALLOW_PHP_PPA=yes` to consent to the PHP PPA)
2. `./scripts/00-preflight.sh api`
3. `sudo ./scripts/02-setup-api.sh`
4. `git clone <backend-repo> /var/www/pmli-backend`
5. Create the Laravel `.env` from the application team's approved production configuration (`APP_DEBUG=false`; `SESSION_DRIVER=file` is recommended for the initial deployment; `CACHE_STORE`, `QUEUE_CONNECTION` and all other values are owned by the application, not this repo)
6. `sudo ./scripts/03-deploy-app.sh`
7. `sudo ./scripts/04-verify-deployment.sh`

Full detail: [docs/DEPLOYMENT_RUNBOOK.md](docs/DEPLOYMENT_RUNBOOK.md).

## Repeat deployment

1. In `/var/www/pmli-backend`: `git fetch && git pull` (manual, reviewed by you)
2. Review `.env` changes and new migrations
3. `sudo ./scripts/03-deploy-app.sh`
4. `sudo ./scripts/04-verify-deployment.sh`
5. If migrations are needed, run them **manually**, after taking a DB backup

## Intentionally NOT automated

- Database migrations (`php artisan migrate`) — only `migrate:status` is run
- SQL import
- `git clone` / `git pull` of the backend
- Creating or editing the Laravel `.env`, generating `APP_KEY`
- Enabling UFW (review the cloud Security Group first)
- Issuing or renewing the TLS certificate itself — `TLS_CERT_PATH`/`TLS_KEY_PATH` in `env/api.env` must already point at a valid cert/key pair before `03-deploy-app.sh` runs (it fails fast otherwise); see `docs/DEPLOYMENT_RUNBOOK.md` Phase J
- `mysql_secure_installation`, root DB authentication changes
- Any deletion of data

## Docs

- [Deployment runbook](docs/DEPLOYMENT_RUNBOOK.md)
- [Rollback](docs/ROLLBACK.md)
- [Security notes](docs/SECURITY_NOTES.md)
- [Generated files review](docs/GENERATED_FILES_REVIEW.md)

## Security check (php2shell, read-only)

`scripts/security/check-php2shell.sh [/var/www/pmli-backend ...]` inspects PHP versions per SAPI (CLI, FPM, Apache, Nginx mapping,
Docker, FrankenPHP/LiteSpeed) against CVE-2026-109618/109619 fixed versions, plus light compromise indicators. It changes nothing,
uses `sudo -n` only if available (otherwise prints `SKIP (butuh sudo)`), and writes `reports/php2shell-<host>-<time>.txt` (git-ignored).
Run on each VM: `./scripts/security/check-php2shell.sh /var/www/pmli-backend`.

## Backend update (interactive)

`scripts/update-api.sh [/var/www/pmli-backend] [--backup-tables "a b"]` updates an already-deployed backend: `git pull --ff-only`,
`composer install --no-dev`, DB backup to `~/backups/`, shows pending migrations + `migrate --pretend`, asks `y/N`, then
maintenance mode → `migrate --force` → caches → `queue:restart` → PHP-FPM restart. git/composer/artisan run as the folder owner (never root);
`artisan up` is guaranteed on failure. Unlike `03-deploy-app.sh`, it pulls code and migrates (only after your confirmation).

## Frontend update (Vue/Vite)

`scripts/update-frontend.sh /path/to/frontend-repo` (on the Frontend VM): checks node/npm vs `engines`, `git pull --ff-only`, lists `VITE_*` key
names, `npm ci && npm run build`, validates `dist/`, then releases atomically into `<FRONTEND_DIR parent>/releases/<timestamp>` and swaps the
`FRONTEND_DIR` symlink (keeps 3 releases; first run converts a real directory once). Web root/domain come from `env/frontend.env`, as in script 06.
Roll back with `./scripts/update-frontend.sh --rollback`; add `--reload-nginx` only after Nginx config changes.

## Rilis dengan manifest

Tiap rilis punya folder `releases/<tanggal>/` berisi `api.conf` dan `frontend.conf` (format `KEY="value"`, tanpa secret). Dengan
`--release FILE`, `update-api.sh` hanya menjalankan migration yang tercantum di `MIGRATIONS` (per file via `migrate --path`), memverifikasi
`EXPECT_COMMIT` setelah pull, mem-backup `BACKUP_TABLES` (koneksi default) dan `BACKUP_LEGACY_TABLES` (koneksi `legacy`), serta menjalankan
pre-flight upload (`MIN_UPLOAD_MB`). Migration pending di luar manifest, atau pending apa pun tanpa `--release`, menghentikan update.
Manifest juga boleh memuat `EXPECT_REMOTE="owner/repo"` (dipakai `deploy-release.sh`: remote `origin` harus cocok; kosong = hanya dicetak).
`update-frontend.sh --release` memeriksa `EXPECT_COMMIT`, SPA fallback/HTTPS, dan status 200 tiap `SPA_ROUTES` setelah rilis. Lihat `releases/2026-11-04/README.md`.
Rilis yang memuat migration `ALTER ... ENGINE=InnoDB` tidak bisa di-rollback kecuali dengan me-restore dump backup (DDL MySQL tidak transaksional); jalankan di luar jam sibuk. Tabel MyISAM di-dump dengan `--lock-tables` (kunci baca singkat, user DB perlu hak `LOCK TABLES`).

## Queue worker & scheduler

`sudo ./scripts/setup-workers.sh [/var/www/pmli-backend] [--dry-run]` (API VM, idempotent) membuat `/etc/cron.d/pmli-scheduler` (`schedule:run` tiap menit, hanya bila belum ada di crontab/cron.d) dan unit systemd `pmli-queue.service` (`queue:work database --queue=cen,default`, jalan sebagai web user), lalu `enable --now`. Cek: `systemctl status pmli-queue`, `journalctl -u pmli-queue -n 50`. `update-api.sh` menampilkan status unit setelah `queue:restart`.

## Deploy rilis (satu perintah per VM)

`./scripts/deploy-release.sh <YYYY-MM-DD> [api|fe] [--yes]` memakai `releases/<tanggal>/api.conf` (API VM) atau `frontend.conf` (Frontend VM); role dideteksi dari `env/api.env` (`APP_DIR`) / `env/frontend.env` (`FRONTEND_REPO_DIR`). API: preflight (branch `main`, remote, `EXPECT_COMMIT`, `.env`) → `update-api.sh` → `permissions:sync` → worker → smoke check. FE: preflight → `update-frontend.sh --reload-nginx`. Jalankan skrip ini, `rollback-release.sh`, `cen-setup.sh`, `env-set.sh`, `update-api.sh`, dan `update-frontend.sh` sebagai user deploy TANPA `sudo` (ditolak bila root; langkah root memakai `sudo -n`; bila sudo butuh password, `deploy-release.sh`, `rollback-release.sh`, dan `cen-setup.sh` (bukan `--check`) memintanya SEKALI lewat `sudo -v` di awal dan menjaga sesi sudo tetap hidup di background sampai selesai; `--check` tidak pernah meminta password dan hanya melaporkan saran `sudo -v`). Hanya `setup-workers.sh` dijalankan dengan `sudo`.
`./scripts/deploy-release.sh <tanggal> --check` hanya memeriksa (git, remote, `EXPECT_COMMIT`, `.env`, scheduler, worker, migration pending vs manifest, perintah artisan) dan mencetak daftar OK / PERLU PERBAIKAN dengan perintah perbaikan satu baris; tidak mengubah apa pun. `./scripts/env-set.sh KEY VALUE [--app DIR]` mengubah satu key `.env` API yang di-whitelist (`FRONTEND_URL`, `DB_QUEUE_RETRY_AFTER`, `MAIL_FROM_NAME`, `MAIL_FROM_ADDRESS`, `CACHE_STORE`, `QUEUE_CONNECTION`, `PAYMENT_SALES_EMAIL`, `PAYMENT_COURSE_SALES_ENABLED`, `DB_QUEUE`) dengan validasi, backup `.env.bak-<ts>`, lalu `config:clear`.
Frontend VM: bila `FRONTEND_REPO_DIR` kosong di `env/frontend.env`, skrip mencarinya otomatis (key repo lain di file itu, `$HOME/Learning-Course-FE`, git repo pertama di `$HOME` dengan `vite` di `package.json`) dan mencetak path-nya; jadikan permanen dengan `./scripts/env-set.sh --fe FRONTEND_REPO_DIR <path>` (juga `--fe FRONTEND_DIR <path>`; path harus ada, backup `env/frontend.env.bak-<ts>`). `./scripts/env-set.sh --fe VITE_SUPPORT_EMAIL <email>` menulis variabel build ke `<repo-FE>/.env.production.local` (git-ignored), berlaku pada deploy FE berikutnya.
Verifikasi CEN editor email (API VM, baca-saja, setelah rilis 2026-12-05): `./scripts/cen-verify.sh`. Key manifest opsional: `PREV_RELEASE` (api; rilis itu wajib sudah terpasang), `INFO_ROW_COUNTS` (api; jumlah baris dicetak), `API_PROBE` (fe; path API yang hanya ada di rilis API pasangannya, 404 = API belum dideploy). `deploy-release.sh ... --swagger` (api, opsional) meneruskan `--swagger` ke `update-api.sh`.
Verifikasi Payment (API VM, baca-saja, setelah rilis 2026-12-04): `./scripts/payment-verify.sh` (OK/FAIL per poin, log di `~/deploy-logs`). Worker `pmli-queue` memproses antrean `cen,pmli-v2,default` (`pmli-v2` = antrean default BE); `deploy-release.sh` api memperingatkan bila unit belum memuatnya.
Lihat log terbaru: `./scripts/last-log.sh [filter]` (`less -R +G`, mulai dari bawah; PageUp/PageDown scroll, `q` keluar; filter mis. `api`, `check`, `rollback`).
Log: `~/deploy-logs/`; state (commit sebelum/sesudah, migration, file backup): `~/deploy-state/<tanggal>-api.env` / `-fe.env`. Backup `~/backups/*.sql` > 30 hari dihapus setelah backup baru sukses.
Rollback: `./scripts/rollback-release.sh <tanggal> [api|fe]` (BE: `reset --hard` ke commit sebelum deploy, DB tidak dipulihkan; FE: release sebelumnya). Setup CEN: `./scripts/cen-setup.sh`. Membuat `MIGRATIONS` untuk manifest: `./scripts/list-migrations.sh <repo-be> <dari> <ke> --conf`.
Worker queue memakai `--timeout=120`: `retry_after` queue (`DB_QUEUE_RETRY_AFTER` di `.env` BE, default 90) harus > 120.
