# Stok Fluenzy

Halaman stok Fluenzy per lokasi (`index.html`), tersambung ke Supabase WorkOS.

- Semua anggota WorkOS yang aktif bisa mengubah angka stok; setiap perubahan otomatis masuk history.
- History hanya bisa diubah atau dihapus oleh **Ari Armadi** (dijaga oleh RLS di database, bukan cuma di tampilan).

## Pasang di Supabase

1. Supabase Dashboard → SQL Editor → jalankan `supabase/migrations/20261214_fluenzy_stock.sql`.
   Ini membuat tabel `fluenzy_stock` dan `fluenzy_stock_history`, aturan akses, dan data awal.
2. Isi `supabaseAnonKey` di `config.js` (Project Settings → API → anon public key).
3. Buka `index.html` (atau deploy ke hosting statis) dan masuk dengan akun WorkOS.

Selama anon key kosong, halaman berjalan dalam mode contoh (data hanya di browser).

## Data awal (14 Des 2026)

| Barang | Lokasi | Jumlah |
|---|---|---|
| Tas Fluenzy | Jombang | 150 |
| Tas Fluenzy | HLC | 50 |
| Polymailer Fluenzy | Jombang | 100 |
| Polymailer Fluenzy | HLC Lantai 2 | 800 |
| Polymailer Fluenzy | HLC Lantai 1 | 100 |
| Flashcard Fluenzy | Jombang | 189 |
| Flashcard Fluenzy | HLC | 10 |
| Flashcard Fluenzy | Cacat | 1 |

## Projects (pengganti Joint Task)

`projects.html` — project dengan anggota dan daftar task. Semua anggota project bisa menambah/menyelesaikan/menghapus task dan menambah anggota; progres = task selesai / total (terlihat di daftar dan di dalam project).
Pasang: jalankan `supabase/migrations/20261217_projects.sql` di SQL Editor (memakai ulang tabel `workos_joint_tasks` dan `workos_joint_members`, menambah `workos_project_tasks`).
