-- =====================================================================
-- Tambahan halaman Stok: barang stok dan catatan keluar/masuknya.
--
-- Jalankan setup.sql lebih dulu. Lalu: SQL Editor > New query > tempel > Run.
-- Aman dijalankan ulang: data awal hanya masuk kalau inv_stok masih kosong.
-- Hanya membuat objek berawalan inv_stok dan tidak mengubah tabel lain.
-- =====================================================================

begin;

-- ------------------------------------------------------------- 1. Tabel

create table if not exists public.inv_stok (
  id          uuid primary key default gen_random_uuid(),
  nama        text not null
              check (btrim(nama) <> '' and char_length(nama) <= 120),
  satuan      text not null default 'pcs'
              check (btrim(satuan) <> '' and char_length(satuan) <= 30),
  sisa        integer not null default 0 check (sisa >= 0),
  catatan     text check (char_length(catatan) <= 500),
  urutan      integer not null default 0,
  dihapus     boolean not null default false,
  updated_at  timestamptz not null default now()
);

-- Setiap keluar/masuk satu baris. Jumlah seluruh "perubahan" yang tidak
-- dibatalkan selalu sama dengan inv_stok.sisa.
create table if not exists public.inv_stok_mutasi (
  id          uuid primary key,
  no          bigint generated always as identity,
  stok_id     uuid not null references public.inv_stok (id),
  jenis       text not null check (jenis in ('awal', 'masuk', 'keluar', 'hitung')),
  perubahan   integer not null,                 -- keluar bernilai minus
  tanggal     date,                             -- null = tanggal tidak tercatat di Excel
  keterangan  text check (char_length(keterangan) <= 200),
  dibatalkan  boolean not null default false,
  waktu       timestamptz not null default now()
);

create index if not exists inv_stok_mutasi_stok_id_idx on public.inv_stok_mutasi (stok_id, no);

-- ------------------------------- 2. Trigger (fungsinya sudah ada di setup.sql)

create or replace trigger inv_stok_updated_at
  before insert or update on public.inv_stok
  for each row execute function public.inv_set_updated_at();
create or replace trigger inv_stok_riwayat
  after insert or update on public.inv_stok
  for each row execute function public.inv_catat_riwayat();

-- ------------------------------------------------- 3. Catat keluar/masuk

-- Sisa hanya bisa berubah lewat dua fungsi ini, jadi selalu cocok dengan
-- catatannya. p_id dibuat aplikasi: kiriman ulang dengan id yang sama tidak
-- terhitung dua kali.
create or replace function public.inv_stok_catat(
  p_id uuid, p_stok_id uuid, p_jenis text, p_jumlah integer,
  p_tanggal date default null, p_keterangan text default null
)
returns public.inv_stok language plpgsql security definer set search_path = '' as $$
declare
  s     public.inv_stok;
  delta integer;
begin
  select * into s from public.inv_stok where id = p_stok_id and not dihapus for update;
  if not found then
    raise exception 'Barang stok tidak ditemukan atau sudah dihapus' using errcode = 'P0002';
  end if;
  if exists (select 1 from public.inv_stok_mutasi where id = p_id and stok_id = p_stok_id) then
    return s;
  end if;
  if p_jenis is null or p_jenis not in ('awal', 'masuk', 'keluar', 'hitung') then
    raise exception 'Jenis catatan tidak dikenal' using errcode = '22023';
  end if;
  if p_jumlah is null or p_jumlah < 0 or p_jumlah > 1000000 or (p_jumlah = 0 and p_jenis <> 'hitung') then
    raise exception 'Jumlah tidak sah' using errcode = '22023';
  end if;
  if p_jenis = 'keluar' and p_jumlah > s.sisa then
    raise exception 'Stok tidak cukup, sisa %', s.sisa using errcode = 'P0001', hint = 'stok_kurang';
  end if;

  delta := case p_jenis when 'keluar' then -p_jumlah when 'hitung' then p_jumlah - s.sisa else p_jumlah end;
  insert into public.inv_stok_mutasi (id, stok_id, jenis, perubahan, tanggal, keterangan)
  values (p_id, p_stok_id, p_jenis, delta,
          coalesce(p_tanggal, (now() at time zone 'Asia/Jakarta')::date),
          nullif(btrim(p_keterangan), ''));
  update public.inv_stok set sisa = sisa + delta where id = p_stok_id returning * into s;
  return s;
end $$;

create or replace function public.inv_stok_batal(p_id uuid)
returns public.inv_stok language plpgsql security definer set search_path = '' as $$
declare
  s public.inv_stok;
  m public.inv_stok_mutasi;
begin
  select st.* into s from public.inv_stok st
   where st.id = (select mu.stok_id from public.inv_stok_mutasi mu where mu.id = p_id)
     and not st.dihapus
   for update;
  if not found then
    raise exception 'Barang stok tidak ditemukan atau sudah dihapus' using errcode = 'P0002';
  end if;
  -- Dibaca setelah barisnya terkunci, supaya tidak dibatalkan dua kali.
  select * into m from public.inv_stok_mutasi where id = p_id;
  if m.dibatalkan then
    return s;
  end if;
  if s.sisa - m.perubahan < 0 then
    raise exception 'Tidak bisa dibatalkan, sisa akan minus' using errcode = 'P0001', hint = 'stok_kurang';
  end if;
  update public.inv_stok_mutasi set dibatalkan = true where id = p_id;
  update public.inv_stok set sisa = sisa - m.perubahan where id = s.id returning * into s;
  return s;
end $$;

-- ------------------------------------------------------- 4. Aturan akses

alter table public.inv_stok        enable row level security;
alter table public.inv_stok_mutasi enable row level security;

do $$
declare
  p record;
begin
  for p in
    select * from (values
      ('inv_stok',        'inv_stok_baca',        'for select to anon, authenticated using (true)'),
      ('inv_stok',        'inv_stok_tambah',      'for insert to anon, authenticated with check (true)'),
      ('inv_stok',        'inv_stok_ubah',        'for update to anon, authenticated using (true) with check (true)'),
      ('inv_stok_mutasi', 'inv_stok_mutasi_baca', 'for select to anon, authenticated using (true)')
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

-- Kolom sisa sengaja tidak diberi hak ubah. Tidak ada DELETE.
revoke all on public.inv_stok, public.inv_stok_mutasi from public, anon, authenticated;
grant select on public.inv_stok, public.inv_stok_mutasi to anon, authenticated;
grant insert (id, nama, satuan, catatan, urutan),
      update (nama, satuan, catatan, urutan, dihapus)
  on public.inv_stok to anon, authenticated;

revoke all on function public.inv_stok_catat(uuid, uuid, text, integer, date, text) from public, anon, authenticated;
revoke all on function public.inv_stok_batal(uuid) from public, anon, authenticated;
grant execute on function public.inv_stok_catat(uuid, uuid, text, integer, date, text) to anon, authenticated;
grant execute on function public.inv_stok_batal(uuid) to anon, authenticated;

-- ----------------------------------------------------------- 5. Realtime

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'inv_stok'
  ) then
    alter publication supabase_realtime add table public.inv_stok;
  end if;
end $$;

-- ---------------------------------------- 6. Data awal (hanya kalau kosong)
-- Sumber: sheet "Stock 2026". Sisa memakai hitungan 28 Desember 2026.

do $$
begin
  lock table public.inv_stok in share row exclusive mode;
  if not exists (select 1 from public.inv_stok) then
    insert into public.inv_stok (nama, sisa, urutan, catatan) values
      ('Modul baca 1', 15, 1, null),
      ('Modul baca 2', 9, 2, null),
      ('Modul tulis 1', 15, 3, null),
      ('Modul tulis 2', 19, 4, null),
      ('Flashcard abc', 13, 5, null),
      ('Tas murid', 14, 6, 'Cek: hitungan 28 Des 2026 ada 14, tapi rumus Sisa Stock di Excel 12'),
      ('Polimailer', 91, 7, null),
      ('Buku tulis / notebook', 18, 8, null),
      ('Rainbow Math 1 (SB)', 8, 9, null),
      ('Rainbow Math 2 (SB)', 7, 10, null),
      ('Rainbow Math 3 (SB)', 8, 11, null),
      ('Rainbow Math 4 (SB)', 9, 12, null),
      ('Ulti Maths 1 (TB)', 0, 13, null),
      ('Ulti Maths 2 (TB)', 0, 14, null),
      ('Ulti Maths 3 (TB)', 0, 15, null),
      ('Ulti Maths 4 (TB)', 0, 16, null),
      ('Ulti Maths 5 (TB)', 0, 17, null),
      ('Ulti Maths 6 (TB)', 0, 18, null),
      ('Ulti Maths 1 (WB)', 10, 19, null),
      ('Ulti Maths 2 (WB)', 10, 20, null),
      ('Ulti Maths 3 (WB)', 10, 21, null),
      ('Ulti Maths 4 (WB)', 9, 22, null),
      ('Ulti Maths 5 (WB)', 10, 23, null),
      ('Ulti Maths 6 (WB)', 10, 24, null),
      ('Rainbow English A (SB)', 9, 25, null),
      ('Rainbow English B (SB)', 9, 26, null),
      ('Rainbow English 1 (SB)', 11, 27, null),
      ('Rainbow English 2 (SB)', 9, 28, null),
      ('Rainbow English 3 (SB)', 9, 29, null),
      ('Rainbow English 4 (SB)', 9, 30, null),
      ('Hang Out 1 (SB)', 0, 31, null),
      ('Hang Out 2 (SB)', 0, 32, null),
      ('Hang Out 3 (SB)', 0, 33, null),
      ('Hang Out 4 (SB)', 0, 34, null),
      ('Hang Out 5 (SB)', 0, 35, null),
      ('Hang Out 6 (SB)', 0, 36, null),
      ('Hang Out 1 (WB)', 9, 37, null),
      ('Hang Out 2 (WB)', 9, 38, null),
      ('Hang Out 3 (WB)', 9, 39, null),
      ('Hang Out 4 (WB)', 9, 40, null),
      ('Hang Out 5 (WB)', 8, 41, null),
      ('Hang Out 6 (WB)', 9, 42, null),
      ('Achievement Passport', 8, 43, null);

    -- nomor barang, jenis, perubahan, tanggal, keterangan
    insert into public.inv_stok_mutasi (id, stok_id, jenis, perubahan, tanggal, keterangan)
    select gen_random_uuid(), s.id, v.jenis, v.perubahan, v.tanggal::date, v.keterangan
    from (values
      (1, 1, 'awal', 20, null, 'Stok awal di Excel'),
      (2, 1, 'keluar', -1, null, 'Display'),
      (3, 1, 'keluar', -1, '2026-09-14', null),
      (4, 1, 'keluar', -1, '2026-10-10', null),
      (5, 1, 'keluar', -1, '2026-10-19', null),
      (6, 1, 'keluar', -1, '2026-10-28', null),
      (7, 2, 'awal', 10, null, 'Stok awal di Excel'),
      (8, 2, 'keluar', -1, null, 'Display'),
      (9, 3, 'awal', 20, null, 'Stok awal di Excel'),
      (10, 3, 'keluar', -1, null, 'Display'),
      (11, 3, 'keluar', -1, '2026-09-14', null),
      (12, 3, 'keluar', -1, '2026-10-10', null),
      (13, 3, 'keluar', -1, '2026-10-19', null),
      (14, 3, 'keluar', -1, '2026-10-28', null),
      (15, 4, 'awal', 20, null, 'Stok awal di Excel'),
      (16, 4, 'keluar', -1, null, 'Display'),
      (17, 5, 'awal', 20, null, 'Stok awal di Excel'),
      (18, 5, 'keluar', -1, null, 'Display'),
      (19, 5, 'keluar', -1, '2026-09-14', null),
      (20, 5, 'keluar', -1, '2026-10-10', null),
      (21, 5, 'keluar', -1, '2026-10-19', null),
      (22, 5, 'keluar', -1, '2026-10-28', null),
      (23, 5, 'keluar', -2, '2026-12-12', '2 flashcard dibeli HLC untuk doorprize booth'),
      (24, 6, 'awal', 26, null, 'Stok awal di Excel'),
      (25, 6, 'keluar', -1, null, 'Display'),
      (26, 6, 'keluar', -1, '2026-08-27', null),
      (27, 6, 'keluar', -1, '2026-09-14', null),
      (28, 6, 'keluar', -1, '2026-09-15', null),
      (29, 6, 'keluar', -6, '2026-09-16', null),
      (30, 6, 'keluar', -1, '2026-09-17', null),
      (31, 6, 'keluar', -2, '2026-10-10', null),
      (32, 6, 'keluar', -1, '2026-10-28', null),
      (33, 6, 'hitung', 2, '2026-12-28', 'Hitungan 28 Des 14, sisa menurut rumus 12'),
      (34, 7, 'awal', 100, null, 'Stok awal di Excel'),
      (35, 7, 'keluar', -3, null, 'fluenzy (September)'),
      (36, 7, 'keluar', -1, '2026-09-14', null),
      (37, 7, 'keluar', -1, '2026-09-17', null),
      (38, 7, 'keluar', -2, '2026-10-10', null),
      (39, 7, 'keluar', -1, '2026-10-19', null),
      (40, 7, 'keluar', -1, '2026-10-28', null),
      (41, 8, 'awal', 20, null, 'Stok awal di Excel'),
      (42, 8, 'keluar', -1, '2026-08-27', null),
      (43, 8, 'keluar', -1, '2026-09-17', null),
      (44, 9, 'awal', 20, null, 'Stok awal di Excel'),
      (45, 9, 'keluar', -1, null, 'Display'),
      (46, 9, 'keluar', -10, '2026-09-16', null),
      (47, 9, 'keluar', -1, '2026-09-17', null),
      (48, 10, 'awal', 20, null, 'Stok awal di Excel'),
      (49, 10, 'keluar', -1, null, 'Display'),
      (50, 10, 'keluar', -10, '2026-09-16', null),
      (51, 10, 'keluar', -1, '2026-09-17', null),
      (52, 10, 'keluar', -1, '2026-10-19', null),
      (53, 11, 'awal', 20, null, 'Stok awal di Excel'),
      (54, 11, 'keluar', -1, null, 'Display'),
      (55, 11, 'keluar', -10, '2026-09-16', null),
      (56, 11, 'keluar', -1, '2026-10-19', null),
      (57, 12, 'awal', 20, null, 'Stok awal di Excel'),
      (58, 12, 'keluar', -1, null, 'Display'),
      (59, 12, 'keluar', -10, '2026-09-16', null),
      (60, 13, 'awal', 10, null, 'Stok awal di Excel'),
      (61, 13, 'keluar', -1, '2026-09-28', null),
      (62, 13, 'keluar', -9, '2026-09-29', null),
      (63, 14, 'awal', 10, null, 'Stok awal di Excel'),
      (64, 14, 'keluar', -10, '2026-09-29', null),
      (65, 15, 'awal', 10, null, 'Stok awal di Excel'),
      (66, 15, 'keluar', -10, '2026-09-29', null),
      (67, 16, 'awal', 10, null, 'Stok awal di Excel'),
      (68, 16, 'keluar', -10, '2026-09-29', null),
      (69, 17, 'awal', 10, null, 'Stok awal di Excel'),
      (70, 17, 'keluar', -10, '2026-09-29', null),
      (71, 18, 'awal', 10, null, 'Stok awal di Excel'),
      (72, 18, 'keluar', -10, '2026-09-29', null),
      (73, 19, 'awal', 10, null, 'Stok awal di Excel'),
      (74, 20, 'awal', 10, null, 'Stok awal di Excel'),
      (75, 21, 'awal', 10, null, 'Stok awal di Excel'),
      (76, 22, 'awal', 10, null, 'Stok awal di Excel'),
      (77, 22, 'keluar', -1, '2026-08-27', null),
      (78, 23, 'awal', 10, null, 'Stok awal di Excel'),
      (79, 24, 'awal', 10, null, 'Stok awal di Excel'),
      (80, 25, 'keluar', -1, null, 'Display'),
      (81, 25, 'masuk', 10, '2026-09-29', null),
      (82, 26, 'keluar', -1, null, 'Display'),
      (83, 26, 'masuk', 10, '2026-09-29', null),
      (84, 27, 'awal', 3, null, 'Stok awal di Excel'),
      (85, 27, 'keluar', -1, null, 'Display'),
      (86, 27, 'keluar', -1, '2026-09-17', null),
      (87, 27, 'masuk', 10, '2026-09-29', null),
      (88, 28, 'keluar', -1, null, 'Display'),
      (89, 28, 'masuk', 10, '2026-09-29', null),
      (90, 29, 'keluar', -1, null, 'Display'),
      (91, 29, 'masuk', 10, '2026-09-29', null),
      (92, 30, 'keluar', -1, null, 'Display'),
      (93, 30, 'masuk', 10, '2026-09-29', null),
      (94, 37, 'keluar', -1, null, 'Display'),
      (95, 37, 'masuk', 10, '2026-09-29', null),
      (96, 38, 'keluar', -1, null, 'Display'),
      (97, 38, 'masuk', 10, '2026-09-29', null),
      (98, 39, 'keluar', -1, null, 'Display'),
      (99, 39, 'masuk', 10, '2026-09-29', null),
      (100, 40, 'keluar', -1, null, 'Display'),
      (101, 40, 'masuk', 10, '2026-09-29', null),
      (102, 41, 'keluar', -1, null, 'Display'),
      (103, 41, 'masuk', 10, '2026-09-29', null),
      (104, 41, 'keluar', -1, '2026-10-10', null),
      (105, 42, 'keluar', -1, null, 'Display'),
      (106, 42, 'masuk', 10, '2026-09-29', null),
      (107, 43, 'awal', 12, null, 'Stok awal di Excel'),
      (108, 43, 'keluar', -1, null, 'Display'),
      (109, 43, 'keluar', -1, '2026-08-27', null),
      (110, 43, 'keluar', -1, '2026-09-04', null),
      (111, 43, 'keluar', -2, '2026-09-05', null),
      (112, 43, 'keluar', -2, '2026-09-15', null),
      (113, 43, 'keluar', -1, '2026-09-26', null),
      (114, 43, 'keluar', -2, '2026-10-10', null),
      (115, 43, 'keluar', -1, '2026-10-28', null),
      (116, 43, 'masuk', 8, '2026-10-28', null),
      (117, 43, 'keluar', -1, '2026-12-08', null)
    ) as v(no, barang, jenis, perubahan, tanggal, keterangan)
    join public.inv_stok s on s.urutan = v.barang
    order by v.no;
  end if;
end $$;

-- ------------------------------------- 7. Stok dari WorkOS (disalin 29 Des 2026)
-- Id dibuat tetap, jadi tidak masuk dua kali walau file ini dijalankan ulang.

insert into public.inv_stok (id, nama, sisa, urutan) values
  ('565f0400-5a6e-5389-b480-00a3fbdf7b2d', 'Polymailer Fluenzy (HLC)', 800, 44),
  ('e9bc8611-9258-5dca-a7e8-193f65cc4a27', 'Polymailer Fluenzy (Jombang)', 98, 45),
  ('2d05b78b-4073-54c4-bc55-70c65cd223f8', 'Polymailer Fluenzy (HLC Lantai 2)', 100, 46)
on conflict (id) do nothing;

insert into public.inv_stok_mutasi (id, stok_id, jenis, perubahan, tanggal, keterangan) values
  ('4aa2f408-1ecc-5118-8658-d840c3379911', '565f0400-5a6e-5389-b480-00a3fbdf7b2d', 'awal', 800, '2026-12-16', 'Dari stok WorkOS unit Fluenzy'),
  ('974417f5-798a-576d-8228-f21594d5952e', 'e9bc8611-9258-5dca-a7e8-193f65cc4a27', 'awal', 98, '2026-12-16', 'Dari stok WorkOS unit Fluenzy'),
  ('b0b3af37-8e86-5fd7-a301-9725e00c3f82', '2d05b78b-4073-54c4-bc55-70c65cd223f8', 'awal', 100, '2026-12-16', 'Dari stok WorkOS unit Fluenzy')
on conflict (id) do nothing;

commit;

-- ------------------------------------------------------- 8. Pemeriksaan
-- Setelah pemasangan pertama hasilnya harus: 46, 1400, 12, 120, 0.
select
  (select count(*) from public.inv_stok)                as barang,
  (select sum(sisa) from public.inv_stok)               as total_sisa,
  (select count(*) from public.inv_stok where sisa = 0) as habis,
  (select count(*) from public.inv_stok_mutasi)         as catatan,
  (select count(*) from public.inv_stok s
    where s.sisa <> (select coalesce(sum(m.perubahan), 0) from public.inv_stok_mutasi m
                      where m.stok_id = s.id and not m.dibatalkan)) as tidak_cocok;
