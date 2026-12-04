# Rilis 2026-12-05 (CEN editor email, BE + FE)

- **Isi:** BE `56e588e` (`ADEVASATRIA/pmli-backend`) dan FE `768fd69` (`angellfeliciaa/Learning-Course-FE`), di atas rilis 2026-12-04 (BE `cd5cca0`, FE `16376f2`).
  - Editor email CEN (penawaran/pengingat, untuk peserta/SDM): template global dan per task, format isi, pratinjau.
  - Email yang terkirim disimpan sebagai snapshot di `cen_notification_logs` (event, subjek, isi HTML, sumber template); Riwayat → Lihat isi menampilkan email persis seperti yang terkirim.
  - Paket composer baru `symfony/html-sanitizer` (isi HTML dibersihkan sebelum disimpan/dikirim); dipasang oleh `composer install` di dalam deploy.
- **3 migration** (tabel `cen_mail_templates`, kolom snapshot di `cen_notification_logs`, kolom `body_format`), dibuat dengan `list-migrations.sh` dan identik dengan daftar rilis. Backup otomatis: `cen_notification_logs`.
- **Prasyarat:** rilis 2026-12-04 sudah terpasang. Preflight API BERHENTI dengan "Jalankan rilis 2026-12-04 dulu" bila HEAD server belum mencapai `cd5cca0` atau ada migration Payment yang belum Ran. Preflight juga mencetak jumlah baris `cen_notification_logs` (untuk perkiraan lama `ALTER TABLE`).

## Langkah server (berurutan, TANPA sudo)

API VM:

1. `./scripts/deploy-release.sh 2026-12-05 --check` (baca-saja; harus tanpa masalah yang memblokir)
2. `./scripts/deploy-release.sh 2026-12-05` (password sudo sekali di awal; backup `cen_notification_logs`, `--pretend`, konfirmasi y/N, migrate)
3. `./scripts/cen-verify.sh` (baca-saja; semua poin harus OK)

Frontend VM (setelah API selesai):

4. `./scripts/deploy-release.sh 2026-12-05 --check` (memeriksa API lewat `GET <VITE_API_BASE_URL>/admin/cen/mail-templates` tanpa login: 401 = API sudah 2026-12-05, 404 = belum → peringatan; bila tidak bisa dicek, pastikan API 2026-12-05 sudah dideploy)
5. `./scripts/deploy-release.sh 2026-12-05`

Opsional: tambahkan `--swagger` pada langkah 2 (`./scripts/deploy-release.sh 2026-12-05 --swagger`) untuk membuat ulang dokumentasi API (`l5-swagger:generate`; tidak fatal bila gagal/tidak ada). Log: `./scripts/last-log.sh 2026-12-05`.

## Verifikasi (`cen-verify.sh`)

OK/FAIL: 3 migration rilis ini Ran; tabel `cen_mail_templates` ada; kolom `event_ids`, `subject`, `body_html`, `template_source` di `cen_notification_logs` ada; class `Symfony\Component\HtmlSanitizer\HtmlSanitizer` bisa dimuat; unit `pmli-queue` memuat `pmli-v2`. INFO: `failed_jobs`, jumlah log CEN berstatus `queued` (dan yang lebih dari 15 menit; > 0 berarti worker tidak memproses).

## Smoke test CEN (akun PIC/admin)

1. Buka sebuah task → tab **Pratinjau**: badge **Bawaan** tampil (belum ada template kustom).
2. **Edit email** terbuka; tutup tanpa menyimpan → pratinjau tetap Bawaan.
3. Kirim penawaran ke task **UJI** dengan **1 event** (penerima uji saja).
4. **Riwayat** → **Lihat isi**: subjek dan isi sama dengan email yang masuk ke kotak surat penerima uji.

## Rollback

- `./scripts/rollback-release.sh 2026-12-05 api` lalu `./scripts/rollback-release.sh 2026-12-05 fe`.
- Kode BE kembali ke `cd5cca0`. Tabel `cen_mail_templates` dan kolom snapshot baru di `cen_notification_logs` TIDAK dihapus dan aman dibiarkan: kode `cd5cca0` mengabaikan snapshot dan merender ulang email dari data terkini seperti sebelumnya. Template kustom yang sempat dibuat tidak dipakai selama rollback, tetapi tetap tersimpan.
- Restore `cen_notification_logs` dari backup tidak diperlukan; perintah restore manual tetap dicetak oleh rollback bila dibutuhkan.
