# Rilis 2026-11-30-2 (login NIPP + Nomor Sertifikat PMLI opsional)

Rilis kedua di hari yang sama dengan `2026-11-30` (CEN). Id berakhiran `-N`; state/log memakai id lengkap sehingga `~/deploy-state/2026-11-30-*.env` tidak tertimpa.

- **Isi:** BE `7fcc670` (dari `e0614b1`, `ADEVASATRIA/pmli-backend`) dan FE `9403fd7` (dari `cccf74e`, `angellfeliciaa/Learning-Course-FE`).
  - Login memakai email atau NIPP untuk semua akun; batas 5 percobaan gagal per menit (rate limit memakai cache, jadi `CACHE_STORE` bukan array/null).
  - Nomor Sertifikat PMLI opsional di Tambah Sertifikat, Import Pemegang, dan Import Sertifikasi. Pencocokan baris import: NIPP + tanggal terbit, nomor mitra, atau nama + tanggal terbit.
- **Tanpa migration:** `MIGRATIONS=""`, backup dan konfirmasi migrate dilewati. Preflight BERHENTI bila `migrate:status` punya Pending (rilis ini tidak boleh membawa migration). Cache/optimize, `queue:restart`, dan restart PHP-FPM tetap jalan.
- **Smoke tambahan (baca-saja, tanpa login sungguhan):** `route:list --path=auth/login` ada, `CACHE_STORE` bukan array/null, `POST /api/v1/auth/login` dengan body kosong = 422 (bukan 500).
- **Perintah, API VM** (tanpa sudo): `./scripts/deploy-release.sh 2026-11-30-2 --check`, lalu `./scripts/deploy-release.sh 2026-11-30-2`.
- **Perintah, Frontend VM (setelah API, tanpa sudo):** `./scripts/deploy-release.sh 2026-11-30-2 --check`, lalu `./scripts/deploy-release.sh 2026-11-30-2`.
- **Smoke test UI:** login dengan email, login dengan NIPP, 6x password salah berturut-turut dalam semenit -> ditolak (429); Tambah Sertifikat tanpa Nomor Sertifikat PMLI tersimpan; Import Pemegang dan Import Sertifikasi tanpa kolom nomor berhasil dan baris cocok sesuai aturan di atas.
- **Rollback:** `./scripts/rollback-release.sh 2026-11-30-2 api` dan `./scripts/rollback-release.sh 2026-11-30-2 fe` (reset ke commit sebelum deploy; tidak ada migration sehingga DB tidak perlu dipulihkan).
