# Rilis 2026-12-01 (masukan PMLI untuk CEN + apply_scope tanggal expired)

- **Isi:** BE `6b09a42` (dari `7fcc670`, `ADEVASATRIA/pmli-backend`, tag `release-2026-12-01`) dan FE `951d65d` (dari `9403fd7`, `angellfeliciaa/Learning-Course-FE`, tag `release-2026-12-01`).
  - Modal hasil scan CEN, empty state Task CEN, CEN Manual, subdivisi pemilik, halaman Edit Role.
  - Cakupan penerapan tanggal expired program ke pemegang (`apply_scope`).
  - Modal pemilih course code dengan paginasi.
- **Tanpa migration:** `MIGRATIONS=""`, backup dan konfirmasi migrate dilewati. Preflight BERHENTI bila `migrate:status` punya Pending. Cache/optimize, `queue:restart`, restart PHP-FPM tetap jalan.
- **Perintah, API VM** (tanpa sudo): `./scripts/deploy-release.sh 2026-12-01 --check`, lalu `./scripts/deploy-release.sh 2026-12-01`.
- **Perintah, Frontend VM (setelah API, tanpa sudo):** `./scripts/deploy-release.sh 2026-12-01 --check`, lalu `./scripts/deploy-release.sh 2026-12-01`.
- **Smoke test UI:**
  - Task CEN -> Pindai sekarang: modal berisi kartu "Syarat course code masuk Task CEN".
  - Task CEN: filter Course code membuka modal pemilih.
  - CEN Manual: tombol "Pilih course code" membuka modal (pencarian + paginasi).
  - Drawer Pengaturan CEN -> Subdivisi pemilik: pesan jelas bila subdivisi belum ada.
  - Management Role -> Edit role: kepala halaman tampil rapi.
  - Certification -> Edit Program: ada pilihan "Terapkan tanggal ini ke pemegang yang sudah ada".
- **Langkah data setelah deploy (lewat UI, bukan skrip):**
  1. Edit Program "TEST CEN Claude – Program Uji" -> Tanggal Expired 31/12/2026 -> pilih "Semua pemegang bertanggal" -> Simpan. Daftar Certification menjadi 31 Des 2026.
  2. Course Code: hapus tanda Sertifikasi/Butuh perpanjangan pada `FDJODDNDVIHD` dan `TESTCENCLAUDE9999` (data uji), hanya bila PMLI setuju.
- **Rollback:** `./scripts/rollback-release.sh 2026-12-01 api` dan `./scripts/rollback-release.sh 2026-12-01 fe` (reset ke commit sebelum deploy; tanpa migration, DB tidak perlu dipulihkan).
