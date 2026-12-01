# Rilis 2026-12-01-2 (validasi role kustom di User Management)

Rilis kedua di hari yang sama dengan `2026-12-01`; state/log memakai id lengkap `2026-12-01-2`.

- **Isi:** BE `76b91c9` (`ADEVASATRIA/pmli-backend`, tag `release-2026-12-01-2`) dan FE `d34a344` (`angellfeliciaa/Learning-Course-FE`, tag `release-2026-12-01-2`), keduanya lanjutan dari `release-2026-12-01`.
  - Role kustom (mis. "Management Perencanaan PMLI") divalidasi terhadap tabel `roles`, bukan daftar tetap: filter Role, tambah/edit user, dan penentuan token staf.
  - FE: opsi filter Role dari API dan nama role kustom di-encode benar.
- **Tanpa migration:** `MIGRATIONS=""`, backup dan konfirmasi migrate dilewati. Preflight BERHENTI bila `migrate:status` punya Pending.
- **Perintah, API VM** (tanpa sudo): `./scripts/deploy-release.sh 2026-12-01-2 --check`, lalu `./scripts/deploy-release.sh 2026-12-01-2`.
- **Perintah, Frontend VM (setelah API, tanpa sudo):** `./scripts/deploy-release.sh 2026-12-01-2 --check`, lalu `./scripts/deploy-release.sh 2026-12-01-2`.
- **Smoke test UI:**
  - User Management -> filter Role "Management Perencanaan PMLI" menampilkan pengguna role itu tanpa error.
  - Filter role lain tetap normal.
  - Edit user dan simpan role kustom berhasil.
  - Login akun PIC tetap diarahkan ke Task CEN.
- **Rollback:** `./scripts/rollback-release.sh 2026-12-01-2 api` dan `./scripts/rollback-release.sh 2026-12-01-2 fe` (tanpa migration, DB tidak perlu dipulihkan).
