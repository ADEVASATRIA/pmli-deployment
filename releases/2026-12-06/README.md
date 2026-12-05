# Rilis 2026-12-06 (template email bermerek + CEN quick wins, BE + FE)

- **Isi:** BE `2c8dc1b` (`ADEVASATRIA/pmli-backend`) dan FE `1eb1edd` (`angellfeliciaa/Learning-Course-FE`), di atas rilis 2026-12-05-2 (BE `d1d74a1`, FE `191abf0`).
  - Template email bermerek (16 jenis email): logo, warna, footer dari `BRAND_*`.
  - QW-1: import pemegang, laporan jadwal course code, laporan nomor sertifikat legacy.
  - QW-2: pengingat otomatis (`cen:remind` 07:00 WIB lewat `schedule:run` yang sudah ada), opt-out (`/cen/berhenti-langganan`), audit log, bulk apply pengaturan.
  - QW-3: profil peserta, laporan kedaluwarsa, tawaran perpanjangan.
  - Lead time PIC, polish UI CEN, pratinjau file sertifikat peserta.
- **6 migration** `Modules/Cen` (tabel `cen_stage_dispatches`, `cen_opt_outs`, `cen_audit_logs`; kolom `auto_reminders`, `auto_expired_notice`, `pic_lead_days` di `cen_course_settings`; `trigger`, `stage_id` di `cen_notification_logs`). Backup otomatis: `cen_course_settings cen_notification_logs cen_tasks cen_task_items course_codes certificate_generals`. Worker tidak berubah.
- **Prasyarat:** rilis 2026-12-05-2 sudah terpasang (preflight berhenti bila belum). Preflight mencetak jumlah baris `cen_tasks` dan `cen_notification_logs`.
- **PENTING:** saklar email otomatis CEN (baris default `cen_course_settings`) **tetap OFF** setelah deploy dan **jangan dinyalakan sampai PMLI setuju**.

## Langkah WAJIB sebelum deploy (API VM, tanpa sudo)

1. `./scripts/env-set.sh --show MAIL_FROM_ADDRESS MAIL_FROM_NAME APP_NAME FRONTEND_URL BRAND_NAME BRAND_SUPPORT_EMAIL BRAND_LOGO_URL` (tidak menampilkan secret)
2. Bila salah/kosong, set satu per satu, mis.:
   - `./scripts/env-set.sh BRAND_NAME "PMLI Learning Center"`
   - `./scripts/env-set.sh BRAND_SUPPORT_EMAIL <email-bantuan-pmli>`
   - `./scripts/env-set.sh BRAND_LOGO_URL https://lms.pmli.co.id/images/logo-pmli.png`
   - (juga `MAIL_FROM_NAME`, `MAIL_FROM_ADDRESS`, `FRONTEND_URL` bila perlu; `APP_NAME` diubah manual di `.env`)
3. `curl -I https://lms.pmli.co.id/images/logo-pmli.png` → harus `200` (logo di email).

## Langkah server (berurutan, TANPA sudo)

API VM:

1. env (langkah WAJIB di atas)
2. `./scripts/deploy-release.sh 2026-12-06 --check`
3. `./scripts/deploy-release.sh 2026-12-06`
4. `./scripts/cen-verify.sh releases/2026-12-06/api.conf`

Frontend VM (setelah API selesai):

5. `./scripts/deploy-release.sh 2026-12-06 --check` (cek API lewat `GET <VITE_API_BASE_URL>/cen/opt-out` tanpa token: 422 = API sudah, 404 = belum)
6. `./scripts/deploy-release.sh 2026-12-06`

Opsional: `--swagger` pada langkah 3.

## Cek pasca-rilis

- Kirim ulang invoice/tiket ke akun uji: email tampil dengan layout baru, logo, dan footer (nama, email bantuan, alamat) benar.
- Pengaturan CEN: saklar otomatis (pengingat dan pemberitahuan kedaluwarsa) **OFF**.
- Halaman admin baru terbuka: `/admin/cen/opt-outs`, `/admin/cen/reports/expiry`, `/admin/cen/audit-log`, `/admin/certification/number-report`, `/admin/course-codes/schedule-report`.
- `/cen/berhenti-langganan` terbuka (tanpa token: pesan tautan tidak valid, tanpa error).

## Rollback

- `./scripts/rollback-release.sh 2026-12-06 api` lalu `./scripts/rollback-release.sh 2026-12-06 fe`.
- Tabel/kolom baru TIDAK dihapus dan aman dibiarkan; kode `d1d74a1` tidak memakainya. `cen:remind` hilang dari jadwal bersama kode lama.
