# Stok Fluenzy

Halaman stok Fluenzy lama (`fluenzy-lama/index.html`, sudah digantikan Stok & Opname di WorkOS `workos/`), tersambung ke Supabase WorkOS.
Dua tab:

- **Stok**: angka stok per barang & lokasi, untuk perubahan harian (barang masuk/keluar).
  Setiap perubahan otomatis masuk **History**.
- **Stok Opname**: hitung ulang semua barang secara fisik, lihat selisihnya, lalu terapkan sekaligus.

## Hak akses

- Semua anggota WorkOS yang aktif: lihat stok, ubah angka, tambah barang/lokasi, jalankan stok opname.
- Hanya **Ari Armadi**: ubah/hapus history dan hapus barang/lokasi.
- Dijaga di database (RLS + fungsi), bukan cuma di tampilan. Angka stok hanya bisa diubah lewat
  fungsi database, jadi setiap perubahan pasti tercatat di history.

## Cara stok opname

1. Tab **Stok Opname** → isi catatan (opsional) → **Mulai opname**. Daftar hitung berisi semua barang & lokasi.
2. Hitung fisik di tiap lokasi, ketik di kolom **Hitung fisik**, tekan Enter (pindah ke baris berikutnya).
   Tersimpan otomatis. Bisa diisi beberapa orang bersamaan dan dilanjutkan di hari lain
   (klik **Muat ulang** untuk melihat isian orang lain).
3. Kolom **Selisih** menunjukkan beda hitungan fisik dengan stok sistem.
4. **Selesaikan opname** → cek ringkasan → **Ya, selesaikan**. Angka stok diganti hasil hitungan,
   tercatat di history dengan label *opname*. Lokasi yang belum dihitung tidak diubah.
5. Hasilnya ada di **Riwayat opname**: **Lihat** untuk detail, **Unduh CSV** untuk dibuka di Excel/Sheets.

**Batalkan** membuang opname yang sedang berjalan tanpa mengubah stok. Hanya bisa ada satu opname berjalan.

## Pasang di Supabase

1. Supabase Dashboard → SQL Editor → jalankan `supabase/migrations/20261216_fluenzy_stock_v2.sql`.
   **Ini menghapus semua data stok & history versi lama** lalu membuat tabel baru yang kosong.
2. Buka `index.html` (atau deploy ke hosting statis), masuk dengan akun WorkOS,
   lalu isi barang & lokasi lewat **+ Tambah barang / lokasi** di tab Stok
   (atau tambahkan dengan jumlah 0, lalu jalankan stok opname pertama).

Coba tanpa Supabase: buka `index.html?demo` (data hanya tersimpan di browser).

`supabase/migrations/20261214_fluenzy_stock.sql` adalah versi lama, disimpan sebagai arsip; jangan dijalankan lagi.

## Projects (menggantikan Joint Tasks di WorkOS)

Menu **Projects** di `workos/index.html`: tiap project punya anggota dan daftar task. PIC dan semua anggota bisa menambah, menyelesaikan, dan menghapus task; progres = task selesai / total.
SQL: `workos/sql/20261217_projects.sql` (menyusul `supabase/migrations/20261217_projects.sql`, sudah dijalankan).
