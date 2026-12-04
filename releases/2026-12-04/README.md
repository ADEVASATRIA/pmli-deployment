# Rilis 2026-12-04 (fitur Payment, BE + FE)

- **Isi:** BE `cd5cca0` (`ADEVASATRIA/pmli-backend`, lanjutan dari `83b88d1` = `release-2026-12-02`) dan FE `16376f2` (`angellfeliciaa/Learning-Course-FE`, lanjutan dari `d34a344` = `release-2026-12-01-2`).
  - Keranjang dan checkout peserta (rincian, metode), halaman pembayaran `/pembayaran/<kode-order>`, pesanan instansi.
  - Admin: dashboard Transaksi, daftar order, Metode Pembayaran, permintaan penawaran (quote request).
  - Metode bayar: hanya **Transfer Bank** aktif (bukti transfer diverifikasi admin); Virtual Account/Kartu/Invoice ada tetapi nonaktif. Penjualan kursus tetap mati (`PAYMENT_COURSE_SALES_ENABLED=false`).
  - Antrean default BE kini `pmli-v2` (`DB_QUEUE`); worker memproses `cen,pmli-v2,default`.
- **20 migration** (tabel/kolom baru Payment + 2 sinkron permission `payment.view/update/verify/methods`), dibuat dengan `list-migrations.sh` dan identik dengan daftar rilis. Backup otomatis: `permissions roles role_has_permissions`.

## Langkah server (berurutan, semua TANPA sudo kecuali disebut)

API VM:

1. `./scripts/deploy-release.sh 2026-12-04 --check` (baca-saja; perbaiki yang diminta)
2. `./scripts/env-set.sh DB_QUEUE pmli-v2`
3. `./scripts/env-set.sh PAYMENT_COURSE_SALES_ENABLED false`
4. `./scripts/env-set.sh PAYMENT_SALES_EMAIL <email-sales-pmli>`
5. `./scripts/deploy-release.sh 2026-12-04` (password sudo sekali di awal; menjalankan `setup-workers.sh` otomatis bila unit worker belum memuat `pmli-v2`)
6. Hanya bila langkah 5 memperingatkan "belum memuat pmli-v2": `sudo ./scripts/setup-workers.sh`
7. `./scripts/payment-verify.sh` (baca-saja; semua poin harus OK)

Frontend VM (setelah API selesai):

8. `./scripts/env-set.sh --fe VITE_SUPPORT_EMAIL <email-dukungan>` (variabel build; ditulis ke `.env.production.local` repo FE, git-ignored)
9. `./scripts/deploy-release.sh 2026-12-04 --check`
10. `./scripts/deploy-release.sh 2026-12-04`

Bila perlu melihat log: `./scripts/last-log.sh 2026-12-04` atau `./scripts/last-log.sh payment-verify`.

## Verifikasi (`payment-verify.sh`)

OK/FAIL per poin: 20 migration Payment Ran; `payment_methods` 4 baris dan hanya `bank_transfer` aktif; permission `payment.view/update/verify/methods` ada; `schedule:list` memuat `payment:expire`, `payment:reconcile`, `payment:invoice-reminders`, `payment:form-reminders`; unit `pmli-queue` memuat `pmli-v2`; `payment.course_sales_enabled = false`. INFO: jumlah rekening bank, job per antrean (`pmli-v2`/`cen`/`default`) dan `failed_jobs`.

## Smoke test UI

- Admin: menu Transaksi tampil; `/admin/transactions/orders` memuat daftar (boleh kosong); `/admin/payment-methods` menampilkan 4 metode dengan hanya Transfer Bank aktif; `/admin/quote-requests` terbuka tanpa error.
- Peserta: `/peserta/keranjang` terbuka; tambah event berbayar ke keranjang -> Checkout rincian -> Metode hanya menawarkan Transfer Bank. Jangan menyelesaikan pembayaran sungguhan; order uji yang tidak dibayar akan kedaluwarsa sendiri (`payment:expire`).
- Instansi: `/instansi/pesanan` terbuka tanpa error.
- Email dukungan (VITE_SUPPORT_EMAIL) tampil di kartu invoice/pembayaran.
- Task CEN (rilis sebelumnya) tetap berfungsi: Pratinjau email dengan harga, Riwayat tanpa error 500.

## Rollback

- `./scripts/rollback-release.sh 2026-12-04 api` lalu `./scripts/rollback-release.sh 2026-12-04 fe`.
- Kode kembali ke commit sebelum deploy. **Tabel/kolom baru Payment TIDAK dihapus** oleh rollback dan aman dibiarkan (hanya tabel/kolom tambahan; rilis 2026-12-02 sudah dirancang berjalan dengan atau tanpa tabel Payment).
- Permission `payment.*` yang baru tetap ada (tidak berbahaya). Restore `permissions/roles/role_has_permissions` dari backup hanya bila perlu; perintah restore manual dicetak oleh rollback.
- Unit worker boleh tetap memuat `pmli-v2` (antrean tambahan tidak berbahaya untuk kode lama).

## Tindakan admin pasca-rilis

1. Metode Pembayaran: isi rekening bank PMLI untuk Transfer Bank (cek jumlahnya di output `payment-verify.sh`).
2. Management Role: beri permission `payment.view`, `payment.update`, `payment.verify`, `payment.methods` ke role yang menangani transaksi (mis. admin keuangan) sesuai keputusan PMLI.
3. Atur harga jual event (dan harga korporat bila ada) untuk event yang mulai dijual.
4. Pastikan `PAYMENT_SALES_EMAIL` menerima permintaan penawaran; biarkan penjualan kursus nonaktif sampai diputuskan lain.
5. Pantau beberapa hari: `./scripts/payment-verify.sh` (job tertahan di `pmli-v2`, `failed_jobs`).
