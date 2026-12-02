# Rilis 2026-12-02 (API saja)

- **Isi:** BE `83b88d1` (`ADEVASATRIA/pmli-backend`, tag `release-2026-12-02`, lanjutan dari `release-2026-12-01-2`). Frontend TIDAK berubah, sehingga tidak ada `frontend.conf`.
  - Harga event untuk CEN dibaca tanpa membutuhkan tabel modul Payment (`event_sale_settings` tidak ada di produksi).
  - Pemilih event CEN hanya menampilkan event publik yang bisa dipilih.
- **Tanpa migration:** `MIGRATIONS=""`, backup dan konfirmasi migrate dilewati. Preflight BERHENTI bila `migrate:status` punya Pending.
- **Perintah, API VM** (tanpa sudo): `./scripts/deploy-release.sh 2026-12-02 --check`, lalu `./scripts/deploy-release.sh 2026-12-02`.
- **Frontend VM:** tidak perlu menjalankan apa pun. Bila tetap dijalankan, `deploy-release.sh 2026-12-02` mencetak "rilis ini tidak punya bagian frontend" dan keluar sukses (exit 0).
- **Smoke test UI:** login PIC -> buka task -> Pilih event: event publik tampil, pilih lalu Simpan; tab Pratinjau menampilkan contoh email dengan harga; tidak ada error 500 di Riwayat.
- **Rollback:** `./scripts/rollback-release.sh 2026-12-02 api` (tanpa migration, DB tidak perlu dipulihkan). Di VM Frontend `rollback-release.sh 2026-12-02 fe` hanya mencetak info dan keluar sukses.
