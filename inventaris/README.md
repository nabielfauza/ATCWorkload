# Inventaris per lantai dan ruangan

Satu halaman web (`index.html`) dengan data di Supabase. Siapa pun yang punya link bisa membuka dan mengubah data.

## Pemasangan

1. **Database.** Supabase Dashboard > SQL Editor > New query. Tempel seluruh isi `setup.sql`, tekan Run. Hasilnya harus `15 | 171 | 2` (ruangan, barang, belum dihitung). Aman dijalankan ulang.
   Lalu buka query baru dan jalankan `setup-stok.sql` untuk halaman Stok. Hasilnya harus `45 | 1302 | 12 | 119 | 0` (barang, total sisa, habis, catatan, tidak cocok).
2. **Koneksi.** Buka `index.html` dengan editor teks, cari "ISI DUA BARIS INI", lalu isi:
   - `SUPABASE_URL`: Project Settings > Data API, contoh `https://namaproject.supabase.co`
   - `SUPABASE_KEY`: Project Settings > API Keys, pilih **publishable** atau **anon** key. Jangan memakai secret / service_role key.
3. **Netlify.** Taruh `index.html` sendirian di sebuah folder, lalu seret folder itu ke https://app.netlify.com/drop. Untuk versi baru, seret lagi di halaman Deploys pada situs yang sama.
4. **Cek.** Buka link-nya di dua HP, ubah satu jumlah, pastikan HP lain ikut berubah.

## Yang perlu diketahui

- Tombol hapus hanya menyembunyikan data. Pulihkan dari halaman Terhapus.
- Tidak ada login, jadi riwayat mencatat apa yang berubah dan kapan, bukan siapa yang mengubah.
- `noindex` hanya mencegah halaman muncul di mesin pencari. Link tetap bisa dibuka siapa pun yang menerimanya.
- Mengosongkan kolom jumlah berarti "belum dihitung". Ketik `0` kalau barangnya memang tidak ada.

## Halaman Stok

- Terpisah dari ruangan. Sisa hanya berubah lewat catatan Keluar, Masuk, atau Hitung ulang, jadi selalu cocok dengan catatannya.
- Salah catat? Buka barangnya, lalu tekan Batalkan pada catatan itu.
- Data awal dari sheet "Stock 2026", dengan sisa menurut hitungan 28 Desember 2026, ditambah 2 baris Polymailer Fluenzy dari WorkOS (hanya lokasi HLC). WorkOS hanya disalin sekali, tidak tersambung otomatis.
