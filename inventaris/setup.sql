-- =====================================================================
-- Inventaris per lantai dan ruangan: tabel, trigger, fungsi, aturan akses,
-- Realtime, dan data awal.
--
-- Cara pakai: Supabase Dashboard > SQL Editor > New query > tempel semua > Run.
-- Aman dijalankan ulang: data awal hanya masuk kalau inv_ruangan masih kosong.
-- Hanya membuat objek berawalan inv_ dan tidak menyentuh tabel lain.
-- =====================================================================

begin;

-- ------------------------------------------------------------- 1. Tabel

create table if not exists public.inv_ruangan (
  id          uuid primary key default gen_random_uuid(),
  nama        text not null unique
              check (btrim(nama) <> '' and char_length(nama) <= 80),
  lantai      smallint,                         -- null = belum ditentukan
  urutan      integer not null default 0,
  dihapus     boolean not null default false,
  updated_at  timestamptz not null default now()
);

create table if not exists public.inv_barang (
  id          uuid primary key default gen_random_uuid(),
  ruangan_id  uuid not null references public.inv_ruangan (id),
  nama        text not null
              check (btrim(nama) <> '' and char_length(nama) between 1 and 120),
  jumlah      integer check (jumlah >= 0),      -- null = belum dihitung, bukan 0
  satuan      text not null default 'pcs'
              check (btrim(satuan) <> '' and char_length(satuan) <= 30),
  tanggal     date,
  catatan     text check (char_length(catatan) <= 500),
  dihapus     boolean not null default false,
  updated_at  timestamptz not null default now()
);

create index if not exists inv_barang_ruangan_id_idx on public.inv_barang (ruangan_id);

create table if not exists public.inv_riwayat (
  id         bigint generated always as identity primary key,
  tabel      text not null,
  baris_id   uuid not null,
  aksi       text not null,                     -- 'insert' atau 'update'
  data_lama  jsonb,
  data_baru  jsonb,
  waktu      timestamptz not null default now()
);

-- ----------------------------------------------------------- 2. Trigger

-- Dijalankan setelah baris terkunci, jadi clock_timestamp() selalu naik per
-- baris. Aplikasi memakainya untuk tahu versi mana yang paling baru.
create or replace function public.inv_set_updated_at()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := clock_timestamp();
  return new;
end $$;

-- security definer: pengunjung tidak punya hak tulis ke inv_riwayat,
-- hanya trigger ini yang bisa mengisinya.
create or replace function public.inv_catat_riwayat()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.inv_riwayat (tabel, baris_id, aksi, data_lama, data_baru)
  values (
    tg_table_name,
    new.id,
    lower(tg_op),
    case when tg_op = 'UPDATE' then to_jsonb(old) end,
    to_jsonb(new)
  );
  return null;
end $$;

create or replace trigger inv_ruangan_updated_at
  before insert or update on public.inv_ruangan
  for each row execute function public.inv_set_updated_at();
create or replace trigger inv_barang_updated_at
  before insert or update on public.inv_barang
  for each row execute function public.inv_set_updated_at();
create or replace trigger inv_ruangan_riwayat
  after insert or update on public.inv_ruangan
  for each row execute function public.inv_catat_riwayat();
create or replace trigger inv_barang_riwayat
  after insert or update on public.inv_barang
  for each row execute function public.inv_catat_riwayat();

-- ------------------------------------------- 3. Tambah/kurang jumlah atomik

-- Satu UPDATE mengunci barisnya, jadi dua orang yang menekan tombol bersamaan
-- tetap terhitung dua-duanya. Hasil tidak pernah di bawah 0.
create or replace function public.inv_ubah_jumlah(p_id uuid, p_delta integer)
returns public.inv_barang language plpgsql security invoker set search_path = '' as $$
declare
  hasil public.inv_barang;
begin
  update public.inv_barang
     set jumlah = greatest(0, coalesce(jumlah, 0) + p_delta)
   where id = p_id and not dihapus
  returning * into hasil;

  if not found then
    raise exception 'Barang tidak ditemukan atau sudah dihapus' using errcode = 'P0002';
  end if;
  return hasil;
end $$;

-- ------------------------------------------------------- 4. Aturan akses

alter table public.inv_ruangan enable row level security;
alter table public.inv_barang  enable row level security;
alter table public.inv_riwayat enable row level security;

do $$
declare
  p record;
begin
  for p in
    select * from (values
      ('inv_ruangan', 'inv_ruangan_baca',   'for select to anon, authenticated using (true)'),
      ('inv_ruangan', 'inv_ruangan_tambah', 'for insert to anon, authenticated with check (true)'),
      ('inv_ruangan', 'inv_ruangan_ubah',   'for update to anon, authenticated using (true) with check (true)'),
      ('inv_barang',  'inv_barang_baca',    'for select to anon, authenticated using (true)'),
      ('inv_barang',  'inv_barang_tambah',  'for insert to anon, authenticated with check (true)'),
      ('inv_barang',  'inv_barang_ubah',    'for update to anon, authenticated using (true) with check (true)'),
      ('inv_riwayat', 'inv_riwayat_baca',   'for select to anon, authenticated using (true)')
    ) as v(tabel, nama, aturan)
  loop
    if not exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = p.tabel and policyname = p.nama
    ) then
      execute format('create policy %I on public.%I %s', p.nama, p.tabel, p.aturan);
    end if;
  end loop;
end $$;

-- Supabase memberi semua hak ke anon/authenticated secara bawaan. Cabut dulu,
-- lalu beri seperlunya. Tidak ada DELETE maupun TRUNCATE.
-- id dan updated_at tidak bisa diubah lewat UPDATE.
revoke all on public.inv_ruangan, public.inv_barang, public.inv_riwayat
  from public, anon, authenticated;

grant usage on schema public to anon, authenticated;
grant select on public.inv_ruangan, public.inv_barang, public.inv_riwayat
  to anon, authenticated;
grant insert (id, nama, lantai, urutan, dihapus),
      update (nama, lantai, urutan, dihapus)
  on public.inv_ruangan to anon, authenticated;
grant insert (id, ruangan_id, nama, jumlah, satuan, tanggal, catatan, dihapus),
      update (ruangan_id, nama, jumlah, satuan, tanggal, catatan, dihapus)
  on public.inv_barang to anon, authenticated;

revoke all on function public.inv_set_updated_at() from public, anon, authenticated;
revoke all on function public.inv_catat_riwayat()  from public, anon, authenticated;
revoke all on function public.inv_ubah_jumlah(uuid, integer) from public, anon, authenticated;
grant execute on function public.inv_ubah_jumlah(uuid, integer) to anon, authenticated;

-- ----------------------------------------------------------- 5. Realtime

do $$
declare
  t text;
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
  foreach t in array array['inv_ruangan', 'inv_barang'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------------------------------------- 6. Data awal (hanya kalau kosong)

do $$
begin
  lock table public.inv_ruangan in share row exclusive mode;
  if not exists (select 1 from public.inv_ruangan) then
    insert into public.inv_ruangan (nama, lantai, urutan) values
      ('Depan Lt 1', 1, 1),
      ('Tengah Lt 1', 1, 2),
      ('Office', null, 3),
      ('Kitchen', null, 4),
      ('Gudang', null, 5),
      ('2A', 2, 6),
      ('2B', 2, 7),
      ('2C', 2, 8),
      ('3A', 3, 9),
      ('3B', 3, 10),
      ('3C', 3, 11),
      ('Kamar mandi + wastafel L1', 1, 12),
      ('Kamar mandi + wastafel L2', 2, 13),
      ('Kamar mandi + wastafel L3', 3, 14),
      ('Belum ada ruangan', null, 15);

    insert into public.inv_barang (ruangan_id, nama, jumlah, satuan, tanggal, catatan)
    select r.id, v.nama, v.jumlah, v.satuan, v.tanggal::date, v.catatan
    from (values
      -- Depan Lt 1
      (1, 'Depan Lt 1', 'Kursi geser', 1, 'pcs', null, null),
      (2, 'Depan Lt 1', 'Kursi plastik putih', 1, 'pcs', null, null),
      (3, 'Depan Lt 1', 'Remot AC', 1, 'pcs', null, null),
      (4, 'Depan Lt 1', 'Box ATK putih', 1, 'pcs', null, null),
      (5, 'Depan Lt 1', 'EDC', 2, 'pcs', null, null),
      (6, 'Depan Lt 1', 'Komputer', 1, 'pcs', null, null),
      (7, 'Depan Lt 1', 'P3K', 1, 'pcs', null, null),
      (8, 'Depan Lt 1', 'Jam dinding', 1, 'pcs', null, null),
      (9, 'Depan Lt 1', 'Vas bunga besar', 1, 'pcs', null, null),
      (10, 'Depan Lt 1', 'Vas bunga kecil', 3, 'pcs', null, null),
      (11, 'Depan Lt 1', 'Poster', 1, 'pcs', null, null),
      (12, 'Depan Lt 1', 'Papan akrilik kecil', 5, 'pcs', null, null),
      (13, 'Depan Lt 1', 'Papan akrilik sedang', 2, 'pcs', null, null),
      (14, 'Depan Lt 1', 'Papan akrilik besar', 1, 'pcs', null, null),
      (15, 'Depan Lt 1', 'Akrilik meja A5', 1, 'pcs', null, null),
      (16, 'Depan Lt 1', 'Akrilik meja A6', 1, 'pcs', null, null),
      (17, 'Depan Lt 1', 'Wifi', 1, 'pcs', null, null),
      (18, 'Depan Lt 1', 'Sign buka/tutup', 1, 'pcs', null, null),
      (19, 'Depan Lt 1', 'Tempat sampah', 1, 'pcs', null, null),
      -- Tengah Lt 1
      (20, 'Tengah Lt 1', 'Kursi', 5, 'pcs', null, null),
      (21, 'Tengah Lt 1', 'Flash card', 3, 'pcs', null, 'Cek: ada coretan di sebelah jumlah'),
      (22, 'Tengah Lt 1', 'Body parts', 1, 'pcs', null, null),
      (23, 'Tengah Lt 1', 'Pattern block', 1, 'pcs', null, null),
      (24, 'Tengah Lt 1', 'Meteran gulung', 1, 'pcs', null, 'Cek: tulisan buram'),
      (25, 'Tengah Lt 1', 'Miniatur bathroom', 1, 'pcs', null, null),
      (26, 'Tengah Lt 1', 'Miniatur livingroom', 1, 'pcs', null, null),
      (27, 'Tengah Lt 1', 'Miniatur dreamroom', 1, 'pcs', null, 'Cek: bisa jadi bedroom atau diningroom'),
      (28, 'Tengah Lt 1', 'Timbangan', 2, 'pcs', null, null),
      (29, 'Tengah Lt 1', 'Gelas tumpuk', 4, 'set', null, 'Cek: kata kedua buram'),
      (30, 'Tengah Lt 1', 'Jam kayu', 1, 'pcs', null, null),
      (31, 'Tengah Lt 1', 'Box file', 6, 'pcs', null, 'Cek: angka bisa 5, 6 atau 8'),
      (32, 'Tengah Lt 1', 'Puzzle jam', null::int, 'pcs', null, null),
      (33, 'Tengah Lt 1', 'Set penggaris', 3, 'pcs', null, null),
      (34, 'Tengah Lt 1', 'Rompi', 10, 'pcs', null, 'Cek: tulisan buram'),
      (35, 'Tengah Lt 1', 'Kemeja biru', 11, 'pcs', null, 'Cek: tulisan buram'),
      (36, 'Tengah Lt 1', 'TV + remot', 1, 'pcs', null, null),
      (37, 'Tengah Lt 1', 'Remot AC', 1, 'pcs', null, null),
      (38, 'Tengah Lt 1', 'Printer', 1, 'pcs', null, null),
      (39, 'Tengah Lt 1', 'Poster', 2, 'pcs', null, null),
      (40, 'Tengah Lt 1', 'Jam dinding', 1, 'pcs', null, null),
      (41, 'Tengah Lt 1', 'Vas besar', 2, 'pcs', null, 'Cek: sebagian tulisan dicoret'),
      (42, 'Tengah Lt 1', 'Papan', 1, 'pcs', null, 'Cek: tulisan buram'),
      (43, 'Tengah Lt 1', 'Vas bunga kecil', 1, 'pcs', null, null),
      (44, 'Tengah Lt 1', 'Tool kit', 1, 'pcs', null, null),
      (45, 'Tengah Lt 1', 'LMA', 2, 'pcs', null, null),
      (46, 'Tengah Lt 1', 'Underhalla/Sempoa', 1, 'pcs', null, 'Cek: kata pertama kurang jelas'),
      (47, 'Tengah Lt 1', 'City block hijaiyah', 1, 'pcs', null, 'Cek: kata terakhir kurang jelas'),
      (48, 'Tengah Lt 1', 'Keranjang gantung', 5, 'pcs', null, null),
      (49, 'Tengah Lt 1', 'Bucket balance', 1, 'pcs', null, null),
      (50, 'Tengah Lt 1', 'Puzzle geometri', 1, 'pcs', null, null),
      (51, 'Tengah Lt 1', 'Sand paper', 1, 'pcs', null, null),
      (52, 'Tengah Lt 1', 'Cards & counter', 1, 'pcs', null, null),
      (53, 'Tengah Lt 1', 'Sand tray', 1, 'pcs', null, null),
      (54, 'Tengah Lt 1', 'Skop pasir mini', 7, 'pcs', null, null),
      -- Office
      (55, 'Office', 'Box ATK putih', 1, 'pcs', '2026-12-12', null),
      (56, 'Office', 'Remot AC', 1, 'pcs', '2026-12-12', null),
      (57, 'Office', 'Kursi geser', 1, 'pcs', '2026-12-12', null),
      (58, 'Office', 'Kursi plastik putih', 1, 'pcs', '2026-12-12', null),
      (59, 'Office', 'Monitor CCTV', null::int, 'pcs', '2026-12-12', null),
      -- Kitchen
      (60, 'Kitchen', 'Gelas', 6, 'pcs', null, null),
      (61, 'Kitchen', 'Piring', 6, 'pcs', null, null),
      (62, 'Kitchen', 'Mangkuk', 6, 'pcs', null, null),
      (63, 'Kitchen', 'Sendok', 5, 'pcs', null, null),
      (64, 'Kitchen', 'Garpu', 5, 'pcs', null, null),
      (65, 'Kitchen', 'Dispenser', 1, 'pcs', null, null),
      (66, 'Kitchen', 'Oven', 1, 'pcs', null, null),
      (67, 'Kitchen', 'Galon', 2, 'pcs', null, null),
      -- Gudang
      (68, 'Gudang', 'Kursi lipat', 11, 'pcs', '2026-12-11', null),
      (69, 'Gudang', 'Kursi lipat plastik', 1, 'pcs', '2026-12-11', null),
      (70, 'Gudang', 'Vas bunga bulat sedang', 2, 'pcs', '2026-12-11', null),
      (71, 'Gudang', 'Pelan', 1, 'pcs', '2026-12-11', 'Cek: mungkin maksudnya alat pel'),
      (72, 'Gudang', 'Sapu', 1, 'pcs', '2026-12-11', null),
      (73, 'Gudang', 'Pengki', 1, 'pcs', '2026-12-11', null),
      (74, 'Gudang', 'Ember pel', 1, 'pcs', '2026-12-11', null),
      (75, 'Gudang', 'Sikat', 1, 'pcs', '2026-12-11', null),
      (76, 'Gudang', 'Wiper', 1, 'pcs', '2026-12-11', null),
      (77, 'Gudang', 'Wiper kaca', 1, 'pcs', '2026-12-11', null),
      (78, 'Gudang', 'Lap tangan', 1, 'pcs', '2026-12-11', null),
      (79, 'Gudang', 'Lap meja', 3, 'pcs', '2026-12-11', null),
      (80, 'Gudang', 'Kanebo', 1, 'pcs', '2026-12-11', null),
      -- 2A
      (81, '2A', 'Meja panjang anak', 1, 'pcs', '2026-12-11', null),
      (82, '2A', 'Meja pendek anak', 2, 'pcs', '2026-12-11', null),
      (83, '2A', 'Kursi anak', 7, 'pcs', '2026-12-11', null),
      (84, '2A', 'Keranjang spidol', 4, 'pcs', '2026-12-11', null),
      (85, '2A', 'Vas bunga kotak', 1, 'pcs', '2026-12-11', null),
      (86, '2A', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (87, '2A', 'Remot', 1, 'pcs', '2026-12-11', null),
      (88, '2A', 'Poster depan kelas', 1, 'pcs', '2026-12-11', null),
      (89, '2A', 'Remot AC', 1, 'pcs', '2026-12-11', null),
      (90, '2A', 'Keranjang gantung', 2, 'pcs', '2026-12-11', null),
      (91, '2A', 'Rak kelas', 1, 'pcs', '2026-12-11', null),
      (92, '2A', 'TV', 1, 'pcs', '2026-12-11', null),
      (93, '2A', 'Puzzle jam', 1, 'pcs', '2026-12-11', null),
      -- 2B
      (94, '2B', 'Kursi', 7, 'pcs', '2026-12-11', null),
      (95, '2B', 'Keranjang spidol', 4, 'pcs', '2026-12-11', null),
      (96, '2B', 'Keranjang gantung', 2, 'pcs', '2026-12-11', 'Catatan pinggir kertas: Ke TV'),
      (97, '2B', 'Vas bunga kotak', 1, 'pcs', '2026-12-11', null),
      (98, '2B', 'Box ATK putih', 1, 'pcs', '2026-12-11', null),
      (99, '2B', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (100, '2B', 'Remot', 1, 'pcs', '2026-12-11', null),
      (101, '2B', 'Colokan', 1, 'pcs', '2026-12-11', null),
      (102, '2B', 'Poster', 2, 'pcs', '2026-12-11', null),
      (103, '2B', 'Rak kelas', 1, 'pcs', '2026-12-11', null),
      (104, '2B', 'TV', 1, 'pcs', '2026-12-11', null),
      -- 2C
      (105, '2C', 'Kursi', 9, 'pcs', '2026-12-12', null),
      (106, '2C', 'Keranjang spidol', 4, 'pcs', '2026-12-12', null),
      (107, '2C', 'Tempat sampah', 1, 'pcs', '2026-12-12', null),
      (108, '2C', 'Poster', 2, 'pcs', '2026-12-12', null),
      (109, '2C', 'TV', 1, 'pcs', '2026-12-12', null),
      (110, '2C', 'Colokan', 1, 'pcs', '2026-12-12', null),
      (111, '2C', 'Box ATK putih', 1, 'pcs', '2026-12-12', null),
      (112, '2C', 'Vas bunga kotak', 1, 'pcs', '2026-12-12', null),
      (113, '2C', 'Rak kelas', 1, 'pcs', '2026-12-12', null),
      (114, '2C', 'Puzzle jam', 1, 'pcs', '2026-12-12', null),
      -- 3A
      (115, '3A', 'Kursi', 7, 'pcs', '2026-12-11', null),
      (116, '3A', 'Keranjang spidol', 4, 'pcs', '2026-12-11', null),
      (117, '3A', 'Colokan', 1, 'pcs', '2026-12-11', null),
      (118, '3A', 'Vas bunga kotak', 1, 'pcs', '2026-12-11', null),
      (119, '3A', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (120, '3A', 'TV + remot', 1, 'pcs', '2026-12-11', null),
      (121, '3A', 'Poster depan kelas', 1, 'pcs', '2026-12-11', null),
      (122, '3A', 'Rak kelas', 1, 'pcs', '2026-12-11', null),
      (123, '3A', 'Puzzle jam', 1, 'pcs', '2026-12-11', null),
      -- 3B
      (124, '3B', 'Kursi', 7, 'pcs', '2026-12-11', null),
      (125, '3B', 'Keranjang spidol', 4, 'pcs', '2026-12-11', null),
      (126, '3B', 'Colokan', 1, 'pcs', '2026-12-11', null),
      (127, '3B', 'Vas bunga bulat', 1, 'pcs', '2026-12-11', null),
      (128, '3B', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (129, '3B', 'Poster', 2, 'pcs', '2026-12-11', null),
      (130, '3B', 'TV + remot', 1, 'pcs', '2026-12-11', null),
      (131, '3B', 'Rak kelas', 1, 'pcs', '2026-12-11', null),
      (132, '3B', 'Puzzle jam', 1, 'pcs', '2026-12-11', null),
      -- 3C
      (133, '3C', 'Kursi', 10, 'pcs', '2026-12-11', null),
      (134, '3C', 'Keranjang spidol', 4, 'pcs', '2026-12-11', null),
      (135, '3C', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (136, '3C', 'Puzzle jam', 1, 'pcs', '2026-12-11', null),
      (137, '3C', 'Poster', 2, 'pcs', '2026-12-11', null),
      (138, '3C', 'TV', 1, 'pcs', '2026-12-11', null),
      (139, '3C', 'Rak kelas', 1, 'pcs', '2026-12-11', null),
      (140, '3C', 'Vas bunga kecil', 1, 'pcs', '2026-12-11', null),
      -- Kamar mandi + wastafel L1
      (141, 'Kamar mandi + wastafel L1', 'Vas bunga', 2, 'pcs', '2026-12-11', null),
      (142, 'Kamar mandi + wastafel L1', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (143, 'Kamar mandi + wastafel L1', 'Sikat closet', 1, 'pcs', '2026-12-11', null),
      (144, 'Kamar mandi + wastafel L1', 'Cermin', 1, 'pcs', '2026-12-11', null),
      (145, 'Kamar mandi + wastafel L1', 'Botol handsoap', 1, 'pcs', '2026-12-11', null),
      (146, 'Kamar mandi + wastafel L1', 'Wadah aroma terapi', 1, 'pcs', '2026-12-11', null),
      (147, 'Kamar mandi + wastafel L1', 'Lap tangan', 1, 'pcs', '2026-12-11', null),
      -- Kamar mandi + wastafel L2
      (148, 'Kamar mandi + wastafel L2', 'Vas bunga bulat', 1, 'pcs', '2026-12-11', null),
      (149, 'Kamar mandi + wastafel L2', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (150, 'Kamar mandi + wastafel L2', 'Sikat closet', 1, 'pcs', '2026-12-11', null),
      (151, 'Kamar mandi + wastafel L2', 'Cermin', 1, 'pcs', '2026-12-11', null),
      (152, 'Kamar mandi + wastafel L2', 'Botol handsoap', 1, 'pcs', '2026-12-11', null),
      (153, 'Kamar mandi + wastafel L2', 'Wadah aroma terapi', 1, 'pcs', '2026-12-11', null),
      (154, 'Kamar mandi + wastafel L2', 'Lukisan samping kamar mandi', 1, 'pcs', '2026-12-11', null),
      (155, 'Kamar mandi + wastafel L2', 'Lap tangan', 1, 'pcs', '2026-12-11', null),
      -- Kamar mandi + wastafel L3
      (156, 'Kamar mandi + wastafel L3', 'Vas bunga bulat', 2, 'pcs', '2026-12-11', null),
      (157, 'Kamar mandi + wastafel L3', 'Tempat sampah', 1, 'pcs', '2026-12-11', null),
      (158, 'Kamar mandi + wastafel L3', 'Sikat closet', 1, 'pcs', '2026-12-11', null),
      (159, 'Kamar mandi + wastafel L3', 'Cermin', 1, 'pcs', '2026-12-11', null),
      (160, 'Kamar mandi + wastafel L3', 'Botol handsoap', 1, 'pcs', '2026-12-11', null),
      (161, 'Kamar mandi + wastafel L3', 'Wadah aroma terapi', 1, 'pcs', '2026-12-11', null),
      (162, 'Kamar mandi + wastafel L3', 'Lap tangan', 1, 'pcs', '2026-12-11', null),
      -- Belum ada ruangan
      (163, 'Belum ada ruangan', 'Box L kuning', 7, 'pcs', null, null),
      (164, 'Belum ada ruangan', 'Box L abu-abu', 3, 'pcs', null, null),
      (165, 'Belum ada ruangan', 'Box S kuning', 4, 'pcs', null, null),
      (166, 'Belum ada ruangan', 'Box S coklat', 3, 'pcs', null, null),
      (167, 'Belum ada ruangan', 'Box S hijau', 6, 'pcs', null, null),
      (168, 'Belum ada ruangan', 'Box S oren', 1, 'pcs', null, null),
      (169, 'Belum ada ruangan', 'Box putih', 3, 'pcs', null, null),
      (170, 'Belum ada ruangan', 'Box hitam', 5, 'pcs', null, null),
      (171, 'Belum ada ruangan', 'Box abu-abu', 4, 'pcs', null, null)
    ) as v(no, ruangan, nama, jumlah, satuan, tanggal, catatan)
    join public.inv_ruangan r on r.nama = v.ruangan
    order by v.no;
  end if;
end $$;

commit;

-- ------------------------------------------------------- 7. Pemeriksaan
-- Setelah pemasangan pertama hasilnya harus: 15, 171, 2.
select
  (select count(*) from public.inv_ruangan)                      as ruangan,
  (select count(*) from public.inv_barang)                       as barang,
  (select count(*) from public.inv_barang where jumlah is null)  as belum_dihitung;
