# Rilis 2026-12-05-2 (DOKU SNAP nonaktif + perbaikan instansi, BE + FE)

- **Isi:** BE `d1d74a1` (`ADEVASATRIA/pmli-backend`) dan FE `191abf0` (`angellfeliciaa/Learning-Course-FE`), di atas rilis 2026-12-05 (BE `56e588e`, FE `768fd69`).
  - DOKU SNAP (Virtual Account + QRIS) **terpasang tetapi NONAKTIF**: metode baru `qris` dibuat dengan `is_active=0`, kunci/kredensial DOKU belum diisi. Pembayaran tetap hanya Transfer Bank.
  - Perbaikan instansi dan dashboard instansi berisi data nyata (program, tagihan, hal yang perlu perhatian).
  - Tiket/absensi event memakai jadwal event terkini.
  - Modal undang dan loader halaman.
- **1 migration** (`2026_12_08_100000_add_snap_columns_to_payments_table`: kolom `api`, `channel`, `va_bank`, `va_number`, `external_id`, ... di `payments` + baris `qris` nonaktif). Backup otomatis: `payments payment_methods`.
- **Prasyarat:** rilis 2026-12-05 sudah terpasang (preflight API berhenti dengan "Jalankan rilis 2026-12-05 dulu"). Preflight mencetak jumlah baris `payments`.

## Langkah server (berurutan, TANPA sudo)

API VM (backup → pull BE → migrate → `optimize:clear` (config/route clear) + cache → restart, semuanya di dalam `deploy-release.sh`):

1. `./scripts/deploy-release.sh 2026-12-05-2 --check`
2. `./scripts/deploy-release.sh 2026-12-05-2`
3. `./scripts/payment-verify.sh releases/2026-12-05-2/api.conf`

Frontend VM (setelah API selesai):

4. `./scripts/deploy-release.sh 2026-12-05-2 --check` (cek API lewat `GET <VITE_API_BASE_URL>/organization/dashboard` tanpa login: 401 = API sudah, 404 = belum)
5. `./scripts/deploy-release.sh 2026-12-05-2`

Opsional: `--swagger` pada langkah 2. JANGAN isi `DOKU_SNAP_*` dan JANGAN jalankan `doku-snap-keygen.sh` pada rilis ini (untuk go-live nanti).

## Cek pasca-rilis

- `/admin/payment-methods`: hanya **Transfer Bank** aktif (QRIS dan lainnya nonaktif).
- Checkout individual dengan Transfer Bank (manual) berjalan sampai halaman pembayaran; jangan selesaikan pembayaran sungguhan.
- `/instansi` (akun instansi): dashboard tampil dengan data nyata, tanpa error.
- Tiket event peserta menampilkan tanggal event yang benar (sesuai jadwal terkini).

## Rollback

- `./scripts/rollback-release.sh 2026-12-05-2 api` lalu `./scripts/rollback-release.sh 2026-12-05-2 fe`.
- Kolom baru di `payments` dan baris `qris` (nonaktif) TIDAK dihapus dan aman dibiarkan; kode `56e588e` tidak memakainya.
