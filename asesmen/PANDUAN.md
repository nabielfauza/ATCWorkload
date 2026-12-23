# Panduan Pasang Booking Asesmen Speaking

Ikuti berurutan. Waktu di sistem selalu WIB.

| File | Untuk apa |
|---|---|
| `supabase.sql` | database (tabel, function, keamanan) |
| `booking-asesmen.html` | halaman peserta |
| `admin-asesmen.html` | halaman bos/staf |

## A. Pasang database

1. Buka <https://supabase.com/dashboard/project/jkgvfvpwjkldrbhktoyv> dan login.
2. Menu kiri: **SQL Editor** → **New query**.
3. Buka `supabase.sql`, salin **seluruh isinya**, tempel, klik **Run**.
4. Harus muncul "Success". Kalau muncul tulisan merah, jangan lanjut; kirim pesan errornya ke saya.

File ini hanya membuat barang baru berawalan `asesmen_`. Tabel rekrutmen tidak diubah.

## B. Buat akun staf

1. Menu kiri: **Authentication** → **Users**.
2. Cek dulu apakah emailnya sudah ada. Kalau sudah ada, lewati; pakai password lamanya.
3. Kalau belum: **Add user** → **Create new user** → isi email dan password → centang **Auto Confirm User** → **Create**.
4. Pakai password yang tidak bisa ditebak (jangan nama, email, atau tanggal lahir). Halaman admin memuat nama dan nomor WA peserta.
5. Kembali ke **SQL Editor**, jalankan (ganti emailnya):

```sql
insert into public.asesmen_staf (user_id, nama)
select id, split_part(email, '@', 1) from auth.users
 where lower(email) in ('staf1@contoh.com', 'staf2@contoh.com')
on conflict (user_id) do nothing;

select s.nama, u.email from public.asesmen_staf s join auth.users u on u.id = s.user_id;
```

Hasil query kedua harus menampilkan semua staf. Kalau ada yang tidak muncul, akunnya belum dibuat atau emailnya salah ketik.

Mencabut akses seseorang:

```sql
delete from public.asesmen_staf
 where user_id = (select id from auth.users where lower(email) = 'staf1@contoh.com');
```

## C. Cek keamanan data lama (sekali saja)

Akun baru di langkah B adalah akun "login" di project rekrutmen. Jalankan:

```sql
select tablename, policyname, cmd, roles, qual, with_check
from pg_policies where schemaname in ('public','storage') and tablename not like 'asesmen%';
```

Kalau ada aturan yang isinya cuma `true` atau `auth.role() = 'authenticated'` pada data pelamar atau CV, berarti semua akun login bisa membacanya. Kirim hasilnya ke saya untuk dicek. Saya tidak mengubah aturan lama.

## D. Pasang halaman di WordPress

Lakukan dua kali, sama seperti halaman Recruitment Admin.

**Halaman peserta**
1. WordPress → **Pages** → **Add New**.
2. Judul: `Booking Asesmen`. Pastikan alamatnya (slug) `booking-asesmen`.
3. Tambah blok **Custom HTML** (atau widget **HTML** kalau pakai Elementor).
4. Buka `booking-asesmen.html`, salin seluruh isinya, tempel.
5. **Publish**.

**Halaman admin**
1. Ulangi dengan judul `Admin Asesmen`, slug `admin-asesmen`, isi dari `admin-asesmen.html`.
2. **Publish**.

Catatan:
- Gunakan akun WordPress **Administrator**. Peran lain bisa membuat kode script terhapus saat disimpan.
- Jangan edit isi blok lewat mode visual.
- Kalau ada plugin cache, klik **Purge/Clear cache** setelah Publish.
- Halaman admin sebaiknya tidak dimasukkan ke menu situs.

## E. Atur pertama kali

1. Buka `aliftrainingcentre.com/admin-asesmen/` dan login.
2. Bagian **Pengaturan**:
   - **Kode batch**: sudah terisi acak; boleh diganti (minimal 4 karakter, tanpa spasi). Yang susah ditebak lebih aman.
   - **Lokasi / link meeting**: isi alamat atau link Zoom/Meet.
   - **Alamat halaman peserta**: pastikan sama dengan alamat halaman yang kamu buat.
   - Klik **Simpan Pengaturan**.
3. **Buka slot massal**: pilih tanggal, jam mulai, jam selesai → **Buka Slot**.
4. **Salin link** dan kirim ke peserta.

Peserta hanya melihat slot dari hari ini sampai 3 hari ke depan, dan minimal 12 jam dari sekarang (bisa diubah di Pengaturan). Slot yang lebih jauh baru muncul saat waktunya.

## F. Cara tes (pakai HP)

Buka slot untuk **besok** dulu, lalu centang satu per satu:

- [ ] Halaman peserta **tanpa** `?k=...` tidak menampilkan jadwal.
- [ ] Dengan link lengkap, hari dan jam muncul, tampilan tidak melebar ke samping.
- [ ] Booking berhasil, muncul kode, tombol Google Calendar membuka jadwal yang benar.
- [ ] Booking lagi dengan nomor WA yang sama (tulis pakai `+62`) → ditolak.
- [ ] Buka link di dua HP, pilih jam yang sama, konfirmasi di HP 1 lalu HP 2 → HP 2 dapat pesan "baru saja diambil".
- [ ] "Pindah jadwal" berhasil, jam lama muncul lagi sebagai pilihan.
- [ ] Ubah **Batas pindah/batal** jadi 100 → tombol pindah/batal hilang untuk jadwal besok. Kembalikan ke 12.
- [ ] Ubah **Minimal booking** jadi 100 → jadwal besok hilang. Kembalikan ke 12.
- [ ] Di admin, tutup slot yang ada pesertanya → muncul peringatan nama peserta.
- [ ] Tombol WhatsApp membuka chat ke nomor yang benar dengan teks terisi.
- [ ] Export CSV bisa dibuka di Excel / Google Sheets.
- [ ] Login dengan akun yang bukan staf → ditolak.
- [ ] Halaman Recruitment Admin lama masih bisa dipakai seperti biasa.

Selesai tes, batalkan booking percobaan (status → **Batal**).

## G. Pemakaian sehari-hari

- **Jadwal Director berubah:** tutup slot atau satu hari. Booking tidak terhapus; pesertanya masuk daftar merah "perlu dijadwal ulang". Hubungi lewat tombol WhatsApp. Mereka boleh pindah walaupun sudah lewat batas waktu.
- **Setelah asesmen:** ubah status jadi **Selesai** atau **Tidak hadir**. "Tidak hadir" boleh booking lagi; "Selesai" tidak.
- **Ganti batch:** ganti kode batch. Link lama tidak bisa dipakai booking baru, tapi peserta lama masih bisa cek/pindah/batal dengan kode booking.
- **Ada booking palsu:** ubah statusnya jadi **Batal**, lalu ganti kode batch. Tanpa OTP, siapa pun yang punya link bisa booking.
- **Pengingat ke penguji:** di "Jadwal per hari" pilih tanggal → **Kirim jadwal ke WA** → pilih kontaknya → kirim.
- **Pengingat WA dikirim manual** lewat tombol. Tidak ada pesan otomatis.
