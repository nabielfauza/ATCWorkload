-- WorkOS · Stok & Opname v2 (HLC · Harakira, Fluenzy, ATC)
--
-- MENGHAPUS SEMUA data stok & opname lama (workos_stock_units, workos_stock_additional_units,
-- workos_stock_access, view workos_stock_all_units & workos_stock_dashboard, fungsi
-- workos_save_stock & workos_assign_stock_operator), lalu membuat struktur baru yang kosong.
-- Daftar operator per unit (workos_stock_unit_operators) TETAP dipertahankan.
--
-- Jalankan sekali di Supabase: SQL Editor -> paste seluruh isi file ini -> Run.
-- Semua dijalankan dalam satu transaksi: kalau ada error, tidak ada yang berubah.
--
-- Aturan akses:
-- * Lihat stok, mutasi, opname         : semua anggota WorkOS yang aktif.
-- * Catat (masuk/keluar/koreksi, tambah barang, opname, batas menipis):
--     operator unit tsb; kalau unit belum punya operator, master/manager.
-- * Atur operator                      : master/manager.
-- * Ubah catatan / hapus riwayat mutasi : Ari Armadi. Hapus barang/lokasi : master.
-- Angka stok hanya bisa diubah lewat fungsi di bawah, jadi setiap perubahan pasti tercatat.

begin;

-- ================================================================ hapus versi lama
-- lepas foreign key apa pun yang menunjuk ke tabel lama (mis. dari tabel operator)
do $$
declare r record;
begin
  for r in
    select c.conrelid::regclass as tbl, c.conname
      from pg_constraint c
     where c.contype = 'f'
       and c.confrelid in (select oid from pg_class
                            where relnamespace = 'public'::regnamespace
                              and relname in ('workos_stock_units', 'workos_stock_additional_units', 'workos_stock_access'))
       and c.conrelid not in (select oid from pg_class
                               where relnamespace = 'public'::regnamespace
                                 and relname in ('workos_stock_units', 'workos_stock_additional_units', 'workos_stock_access'))
  loop
    execute format('alter table %s drop constraint %I', r.tbl, r.conname);
  end loop;
end $$;

drop view if exists public.workos_stock_dashboard;
drop view if exists public.workos_stock_all_units;

-- hapus fungsi lama (semua versi parameternya)
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as fn
      from pg_proc p
     where p.pronamespace = 'public'::regnamespace
       and p.proname in ('workos_save_stock', 'workos_assign_stock_operator', 'workos_set_stock_unit_operators')
  loop
    execute 'drop function ' || r.fn;
  end loop;
end $$;

drop table if exists public.workos_stock_units;
drop table if exists public.workos_stock_additional_units;
drop table if exists public.workos_stock_access;

-- versi baru (aman dijalankan ulang)
drop view if exists public.workos_inv_dashboard;
drop function if exists public.workos_inv_log(public.workos_inv_stock, text, integer, integer, date, text, bigint);
drop function if exists public.workos_inv_lock(bigint);
drop table if exists public.workos_inv_opname_item;
drop table if exists public.workos_inv_move;
drop table if exists public.workos_inv_opname;
drop table if exists public.workos_inv_stock;
drop table if exists public.workos_inv_unit cascade;

-- pastikan tipe kolom operator_ids uuid[]
do $$
begin
  if to_regclass('public.workos_stock_unit_operators') is not null and (select format_type(atttypid, atttypmod) from pg_attribute
       where attrelid = 'public.workos_stock_unit_operators'::regclass and attname = 'operator_ids') <> 'uuid[]' then
    alter table public.workos_stock_unit_operators alter column operator_ids drop default;
    alter table public.workos_stock_unit_operators alter column operator_ids type uuid[] using operator_ids::text[]::uuid[];
    alter table public.workos_stock_unit_operators alter column operator_ids set default '{}';
  end if;
end $$;

-- ================================================================ helper hak akses
create or replace function public.workos_inv_is_member()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and active);
$$;

create or replace function public.workos_inv_is_manager()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and active and role in ('master', 'manager'));
$$;

create or replace function public.workos_inv_is_master()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and active and role = 'master');
$$;

-- sama dengan aturan lama: operator unit; kalau belum ada operator, master/manager
-- Ari Armadi: satu-satunya yang boleh mengubah catatan / menghapus riwayat mutasi
create or replace function public.workos_inv_is_history_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles
                  where id = auth.uid() and active and id = '8dda4b83-bb80-4fdd-aa23-a4cfa76811ac'::uuid);
$$;

create or replace function public.workos_inv_can_record(p_unit text)
returns boolean language sql stable security definer set search_path = public as $$
  select public.workos_inv_is_member() and (
    case when exists (select 1 from public.workos_stock_unit_operators o
                       where o.unit = p_unit and cardinality(o.operator_ids) > 0)
         then exists (select 1 from public.workos_stock_unit_operators o
                       where o.unit = p_unit and auth.uid() = any(o.operator_ids))
         else public.workos_inv_is_manager()
    end);
$$;

create or replace function public.workos_inv_my_name()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(full_name, email) from public.profiles where id = auth.uid();
$$;

-- ================================================================ tabel
create table public.workos_inv_unit (
  unit      text primary key,
  name      text not null,
  sort      integer not null default 0,
  low_limit integer not null default 5 check (low_limit >= 0)   -- stok <= batas ini = menipis
);
insert into public.workos_inv_unit (unit, name, sort) values
  ('harakira', 'HLC · Harakira', 1),
  ('fluenzy',  'Fluenzy',        2),
  ('atc',      'ATC',            3);

-- daftar operator per unit (dipertahankan dari versi lama kalau sudah ada)
create table if not exists public.workos_stock_unit_operators (
  unit         text primary key,
  operator_ids uuid[] not null default '{}',
  revision     integer not null default 0
);
insert into public.workos_stock_unit_operators (unit)
  select unit from public.workos_inv_unit on conflict (unit) do nothing;
delete from public.workos_stock_unit_operators where unit not in (select unit from public.workos_inv_unit);
-- buang aturan akses lama tabel operator; diganti di bagian RLS di bawah
do $$
declare r record;
begin
  for r in select policyname from pg_policies where schemaname = 'public' and tablename = 'workos_stock_unit_operators' loop
    execute format('drop policy %I on public.workos_stock_unit_operators', r.policyname);
  end loop;
end $$;
alter table public.workos_stock_unit_operators drop constraint if exists workos_stock_unit_operators_unit_fkey;
alter table public.workos_stock_unit_operators
  add constraint workos_stock_unit_operators_unit_fkey foreign key (unit) references public.workos_inv_unit(unit);

-- satu baris = satu barang di satu lokasi
create table public.workos_inv_stock (
  id         bigint generated always as identity primary key,
  unit       text not null references public.workos_inv_unit(unit),
  name       text not null check (trim(name) <> ''),
  category   text,
  location   text not null check (trim(location) <> ''),
  qty        integer not null default 0 check (qty >= 0),
  sort       integer not null default 0,
  updated_at timestamptz not null default now()
);
create unique index workos_inv_stock_key on public.workos_inv_stock (unit, lower(name), lower(location));

create table public.workos_inv_opname (
  id               bigint generated always as identity primary key,
  unit             text not null references public.workos_inv_unit(unit),
  status           text not null default 'draft' check (status in ('draft', 'selesai')),
  note             text,
  started_by       uuid references public.profiles(id),
  started_by_name  text,
  started_at       timestamptz not null default now(),
  finished_by      uuid references public.profiles(id),
  finished_by_name text,
  finished_at      timestamptz
);
-- satu unit hanya boleh punya satu opname yang sedang berjalan
create unique index workos_inv_opname_one_draft on public.workos_inv_opname (unit) where status = 'draft';

create table public.workos_inv_opname_item (
  id              bigint generated always as identity primary key,
  opname_id       bigint not null references public.workos_inv_opname(id) on delete cascade,
  stock_id        bigint references public.workos_inv_stock(id) on delete set null,
  name            text not null,
  location        text not null,
  sort            integer not null default 0,
  qty_system      integer,                              -- dibekukan saat opname diselesaikan
  qty_counted     integer check (qty_counted >= 0),     -- kosong = belum dihitung
  note            text,
  counted_by_name text,
  counted_at      timestamptz,
  unique (opname_id, stock_id)
);

-- riwayat mutasi: setiap perubahan angka stok
create table public.workos_inv_move (
  id              bigint generated always as identity primary key,
  unit            text not null references public.workos_inv_unit(unit),
  stock_id        bigint references public.workos_inv_stock(id) on delete set null,
  opname_id       bigint references public.workos_inv_opname(id) on delete set null,
  kind            text not null check (kind in ('baru', 'masuk', 'keluar', 'koreksi', 'opname')),
  name            text not null,
  location        text not null,
  qty_before      integer,
  qty_after       integer not null,
  move_date       date not null default (now() at time zone 'Asia/Jakarta')::date,
  note            text,
  changed_by      uuid references public.profiles(id),
  changed_by_name text,
  changed_at      timestamptz not null default now(),
  edited_by       uuid references public.profiles(id),
  edited_at       timestamptz
);
create index workos_inv_move_unit_idx on public.workos_inv_move (unit, changed_at desc);

-- saat riwayat diedit, siapa/kapan/apa yang asli tidak bisa dipalsukan
create or replace function public.workos_inv_move_touch()
returns trigger language plpgsql set search_path = public as $$
begin
  -- stock_id/opname_id boleh jadi kosong (barang/opname dihapus); kolom lain tetap
  if (new.unit, new.kind, new.name, new.location, new.qty_before, new.qty_after,
      new.move_date, new.changed_by, new.changed_by_name, new.changed_at)
     is distinct from
     (old.unit, old.kind, old.name, old.location, old.qty_before, old.qty_after,
      old.move_date, old.changed_by, old.changed_by_name, old.changed_at) then
    raise exception 'Hanya catatan riwayat yang boleh diubah';
  end if;
  if new.note is distinct from old.note then
    new.edited_at := now();
    new.edited_by := auth.uid();
  end if;
  return new;
end $$;
create trigger workos_inv_move_touch before update on public.workos_inv_move
  for each row execute function public.workos_inv_move_touch();

-- ================================================================ fungsi internal
create or replace function public.workos_inv_log(s public.workos_inv_stock, p_kind text, p_before integer,
                                                 p_after integer, p_date date, p_note text, p_opname bigint default null)
returns void language sql security definer set search_path = public as $$
  insert into public.workos_inv_move
    (unit, stock_id, opname_id, kind, name, location, qty_before, qty_after, move_date, note, changed_by, changed_by_name)
  values (s.unit, s.id, p_opname, p_kind, s.name, s.location, p_before, p_after,
          coalesce(p_date, (now() at time zone 'Asia/Jakarta')::date),
          nullif(trim(p_note), ''), auth.uid(), public.workos_inv_my_name());
$$;
revoke all on function public.workos_inv_log(public.workos_inv_stock, text, integer, integer, date, text, bigint) from public, anon, authenticated;

create or replace function public.workos_inv_lock(p_stock_id bigint)
returns public.workos_inv_stock language plpgsql security definer set search_path = public as $$
declare s public.workos_inv_stock;
begin
  select * into s from public.workos_inv_stock where id = p_stock_id for update;
  if not found then raise exception 'Barang tidak ditemukan'; end if;
  if not public.workos_inv_can_record(s.unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  return s;
end $$;
revoke all on function public.workos_inv_lock(bigint) from public, anon, authenticated;

-- ================================================================ fungsi stok
-- Tambah barang (atau lokasi baru untuk barang yang sudah ada) dengan jumlah awal.
create or replace function public.workos_inv_add(p_unit text, p_name text, p_category text, p_location text,
                                                 p_qty integer default 0, p_date date default null, p_note text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare s public.workos_inv_stock; v_sort integer; v_draft bigint; v_cat text; v_name text;
begin
  if not public.workos_inv_can_record(p_unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  p_name := trim(regexp_replace(p_name, '\s+', ' ', 'g'));
  p_location := trim(regexp_replace(p_location, '\s+', ' ', 'g'));
  if coalesce(p_name, '') = '' or coalesce(p_location, '') = '' then raise exception 'Isi nama barang dan lokasi'; end if;
  if p_qty is null or p_qty < 0 then raise exception 'Jumlah harus bilangan bulat >= 0'; end if;
  if exists (select 1 from public.workos_inv_stock where unit = p_unit and lower(name) = lower(p_name) and lower(location) = lower(p_location)) then
    raise exception '% di % sudah ada. Pakai Barang masuk untuk menambah jumlahnya.', p_name, p_location;
  end if;
  -- barang yang sudah ada: ikuti ejaan nama, kategori & urutannya
  select name, category, max(sort) over () + 1 into v_name, v_cat, v_sort
    from public.workos_inv_stock where unit = p_unit and lower(name) = lower(p_name) limit 1;
  if v_sort is not null then
    p_name := v_name;
  else
    select coalesce(max(sort), 0) + 100 into v_sort from public.workos_inv_stock where unit = p_unit;
    v_cat := nullif(trim(p_category), '');
  end if;
  insert into public.workos_inv_stock (unit, name, category, location, qty, sort)
    values (p_unit, p_name, v_cat, p_location, p_qty, v_sort) returning * into s;
  perform public.workos_inv_log(s, 'baru', null, p_qty, p_date, coalesce(nullif(trim(p_note), ''), 'Barang/lokasi baru'));
  select id into v_draft from public.workos_inv_opname where unit = p_unit and status = 'draft';
  if v_draft is not null then
    insert into public.workos_inv_opname_item (opname_id, stock_id, name, location, sort)
      values (v_draft, s.id, s.name, s.location, s.sort);
  end if;
  return s.id;
end $$;

-- Barang masuk (p_delta > 0) atau keluar (p_delta < 0).
create or replace function public.workos_inv_move_qty(p_stock_id bigint, p_delta integer, p_date date default null, p_note text default null)
returns integer language plpgsql security definer set search_path = public as $$
declare s public.workos_inv_stock;
begin
  s := public.workos_inv_lock(p_stock_id);
  if p_delta is null or p_delta = 0 then raise exception 'Jumlah tidak boleh 0'; end if;
  if s.qty + p_delta < 0 then raise exception 'Stok % di % hanya %', s.name, s.location, s.qty; end if;
  update public.workos_inv_stock set qty = qty + p_delta, updated_at = now() where id = s.id;
  perform public.workos_inv_log(s, case when p_delta > 0 then 'masuk' else 'keluar' end, s.qty, s.qty + p_delta, p_date, p_note);
  return s.qty + p_delta;
end $$;

-- Koreksi: ganti angka langsung (mis. salah catat).
create or replace function public.workos_inv_set_qty(p_stock_id bigint, p_qty integer, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.workos_inv_stock;
begin
  s := public.workos_inv_lock(p_stock_id);
  if p_qty is null or p_qty < 0 then raise exception 'Jumlah harus bilangan bulat >= 0'; end if;
  if coalesce(trim(p_note), '') = '' then raise exception 'Isi alasan koreksi'; end if;
  if s.qty = p_qty then return; end if;
  update public.workos_inv_stock set qty = p_qty, updated_at = now() where id = s.id;
  perform public.workos_inv_log(s, 'koreksi', s.qty, p_qty, null, p_note);
end $$;

-- Ubah nama barang (semua lokasinya) dan kategorinya.
create or replace function public.workos_inv_rename(p_unit text, p_old_name text, p_name text, p_category text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.workos_inv_can_record(p_unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  p_name := trim(regexp_replace(p_name, '\s+', ' ', 'g'));
  if coalesce(p_name, '') = '' then raise exception 'Isi nama barang'; end if;
  if lower(p_name) <> lower(p_old_name) and exists (select 1 from public.workos_inv_stock where unit = p_unit and lower(name) = lower(p_name)) then
    raise exception 'Barang % sudah ada', p_name;
  end if;
  update public.workos_inv_stock set name = p_name, category = nullif(trim(p_category), ''), updated_at = now()
   where unit = p_unit and name = p_old_name;
  if not found then raise exception 'Barang tidak ditemukan'; end if;
end $$;

-- Hapus satu lokasi barang (hanya master). Riwayatnya tetap tersimpan.
create or replace function public.workos_inv_delete(p_stock_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.workos_inv_is_master() then raise exception 'Hanya master yang bisa menghapus barang'; end if;
  delete from public.workos_inv_stock where id = p_stock_id;
  if not found then raise exception 'Barang tidak ditemukan'; end if;
end $$;

create or replace function public.workos_inv_set_limit(p_unit text, p_limit integer)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.workos_inv_can_record(p_unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  if p_limit is null or p_limit < 0 then raise exception 'Batas harus bilangan bulat >= 0'; end if;
  update public.workos_inv_unit set low_limit = p_limit where unit = p_unit;
end $$;

-- ================================================================ fungsi opname
create or replace function public.workos_inv_opname_start(p_unit text, p_note text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.workos_inv_can_record(p_unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  if exists (select 1 from public.workos_inv_opname where unit = p_unit and status = 'draft') then
    raise exception 'Masih ada opname yang sedang berjalan di unit ini';
  end if;
  if not exists (select 1 from public.workos_inv_stock where unit = p_unit) then
    raise exception 'Belum ada barang. Tambahkan barang dulu.';
  end if;
  insert into public.workos_inv_opname (unit, note, started_by, started_by_name)
    values (p_unit, nullif(trim(p_note), ''), auth.uid(), public.workos_inv_my_name()) returning id into v_id;
  insert into public.workos_inv_opname_item (opname_id, stock_id, name, location, sort)
    select v_id, id, name, location, sort from public.workos_inv_stock where unit = p_unit;
  return v_id;
end $$;

-- Simpan hasil hitung satu baris (p_qty kosong = tandai belum dihitung).
create or replace function public.workos_inv_opname_count(p_item_id bigint, p_qty integer, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_unit text;
begin
  select o.unit into v_unit from public.workos_inv_opname_item i join public.workos_inv_opname o on o.id = i.opname_id
   where i.id = p_item_id and o.status = 'draft';
  if v_unit is null then raise exception 'Opname sudah selesai atau baris tidak ditemukan'; end if;
  if not public.workos_inv_can_record(v_unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  if p_qty is not null and p_qty < 0 then raise exception 'Jumlah harus bilangan bulat >= 0'; end if;
  update public.workos_inv_opname_item
     set qty_counted = p_qty, note = nullif(trim(p_note), ''),
         counted_by_name = case when p_qty is null then null else public.workos_inv_my_name() end,
         counted_at = case when p_qty is null then null else now() end
   where id = p_item_id;
end $$;

-- Selesaikan: angka stok diganti hasil hitung (yang belum dihitung tidak diubah), sekaligus.
create or replace function public.workos_inv_opname_finish(p_opname_id bigint)
returns integer language plpgsql security definer set search_path = public as $$
declare o public.workos_inv_opname; it record; s public.workos_inv_stock; v_changed integer := 0;
begin
  select * into o from public.workos_inv_opname where id = p_opname_id for update;
  if not found or o.status <> 'draft' then raise exception 'Opname tidak ditemukan atau sudah selesai'; end if;
  if not public.workos_inv_can_record(o.unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  for it in
    select i.id, i.qty_counted, i.note, i.stock_id from public.workos_inv_opname_item i
     where i.opname_id = o.id and i.stock_id is not null order by i.stock_id
  loop
    select * into s from public.workos_inv_stock where id = it.stock_id for update;
    update public.workos_inv_opname_item set qty_system = s.qty where id = it.id;
    if it.qty_counted is not null and it.qty_counted <> s.qty then
      update public.workos_inv_stock set qty = it.qty_counted, updated_at = now() where id = s.id;
      perform public.workos_inv_log(s, 'opname', s.qty, it.qty_counted, null,
        concat_ws(' – ', 'Stok opname ' || to_char(o.started_at at time zone 'Asia/Jakarta', 'DD-MM-YYYY'), it.note), o.id);
      v_changed := v_changed + 1;
    end if;
  end loop;
  update public.workos_inv_opname
     set status = 'selesai', finished_by = auth.uid(), finished_by_name = public.workos_inv_my_name(), finished_at = now()
   where id = o.id;
  return v_changed;
end $$;

create or replace function public.workos_inv_opname_cancel(p_opname_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v_unit text;
begin
  select unit into v_unit from public.workos_inv_opname where id = p_opname_id and status = 'draft';
  if v_unit is null then raise exception 'Opname tidak ditemukan atau sudah selesai'; end if;
  if not public.workos_inv_can_record(v_unit) then raise exception 'Anda bukan operator stok unit ini'; end if;
  delete from public.workos_inv_opname where id = p_opname_id;
end $$;

-- ================================================================ operator (dibuat ulang)
-- Sama seperti sebelumnya: dipanggil dengan revisi terakhir, mengembalikan revisi baru.
create function public.workos_set_stock_unit_operators(p_unit text, p_revision integer, p_operators uuid[])
returns integer language plpgsql security definer set search_path = public as $$
declare v_rev integer;
begin
  if not public.workos_inv_is_manager() then raise exception 'Hanya master/manager yang bisa mengatur operator'; end if;
  if exists (select 1 from unnest(coalesce(p_operators, '{}')) u(id)
              where not exists (select 1 from public.profiles p where p.id = u.id and p.active)) then
    raise exception 'Ada akun yang tidak aktif';
  end if;
  update public.workos_stock_unit_operators
     set operator_ids = (select coalesce(array_agg(distinct x), '{}') from unnest(coalesce(p_operators, '{}')) x),
         revision = revision + 1
   where unit = p_unit and revision = p_revision
  returning revision into v_rev;
  if v_rev is null then raise exception 'Daftar operator baru saja diubah orang lain. Muat ulang lalu coba lagi.'; end if;
  return v_rev;
end $$;

-- ================================================================ ringkasan (kartu "Stok semua unit")
create view public.workos_inv_dashboard with (security_invoker = true) as
  with per_item as (
    select s.unit, lower(s.name) as item, sum(s.qty) as qty from public.workos_inv_stock s group by s.unit, lower(s.name)
  )
  select u.unit, u.name, u.sort, u.low_limit,
         coalesce((select sum(p.qty) from per_item p where p.unit = u.unit), 0)::integer as units,
         (select count(*) from per_item p where p.unit = u.unit)::integer as kinds,
         (select count(*) from per_item p where p.unit = u.unit and p.qty > 0 and p.qty <= u.low_limit)::integer as low,
         (select count(*) from per_item p where p.unit = u.unit and p.qty = 0)::integer as empty,
         (select count(*) from public.workos_inv_opname o where o.unit = u.unit and o.status = 'selesai')::integer as sessions,
         exists (select 1 from public.workos_inv_opname o where o.unit = u.unit and o.status = 'draft') as opname_running
    from public.workos_inv_unit u;

-- ================================================================ RLS & hak
alter table public.workos_inv_unit enable row level security;
alter table public.workos_inv_stock enable row level security;
alter table public.workos_inv_move enable row level security;
alter table public.workos_inv_opname enable row level security;
alter table public.workos_inv_opname_item enable row level security;
alter table public.workos_stock_unit_operators enable row level security;

create policy workos_inv_unit_select on public.workos_inv_unit for select to authenticated using (public.workos_inv_is_member());
create policy workos_inv_stock_select on public.workos_inv_stock for select to authenticated using (public.workos_inv_is_member());
create policy workos_inv_move_select on public.workos_inv_move for select to authenticated using (public.workos_inv_is_member());
create policy workos_inv_opname_select on public.workos_inv_opname for select to authenticated using (public.workos_inv_is_member());
create policy workos_inv_opname_item_select on public.workos_inv_opname_item for select to authenticated using (public.workos_inv_is_member());
create policy workos_stock_unit_operators_select on public.workos_stock_unit_operators for select to authenticated using (public.workos_inv_is_member());
-- riwayat mutasi: hanya Ari Armadi boleh mengubah catatan & menghapus baris (angka stok tidak ikut berubah)
create policy workos_inv_move_update on public.workos_inv_move for update to authenticated
  using (public.workos_inv_is_history_admin()) with check (public.workos_inv_is_history_admin());
create policy workos_inv_move_delete on public.workos_inv_move for delete to authenticated using (public.workos_inv_is_history_admin());

revoke all on public.workos_inv_unit, public.workos_inv_stock, public.workos_inv_move, public.workos_inv_opname,
              public.workos_inv_opname_item, public.workos_stock_unit_operators, public.workos_inv_dashboard
  from anon, authenticated;
grant select on public.workos_inv_unit, public.workos_inv_stock, public.workos_inv_opname, public.workos_inv_opname_item,
                public.workos_stock_unit_operators, public.workos_inv_dashboard to authenticated;
grant select, update (note), delete on public.workos_inv_move to authenticated;

do $$
declare f text;
begin
  foreach f in array array[
    'workos_inv_add(text,text,text,text,integer,date,text)', 'workos_inv_move_qty(bigint,integer,date,text)',
    'workos_inv_set_qty(bigint,integer,text)', 'workos_inv_rename(text,text,text,text)', 'workos_inv_delete(bigint)',
    'workos_inv_set_limit(text,integer)', 'workos_inv_opname_start(text,text)', 'workos_inv_opname_count(bigint,integer,text)',
    'workos_inv_opname_finish(bigint)', 'workos_inv_opname_cancel(bigint)', 'workos_set_stock_unit_operators(text,integer,uuid[])']
  loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ================================================================ realtime (halaman ikut ter-update)
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['workos_inv_stock', 'workos_inv_move', 'workos_inv_opname', 'workos_inv_opname_item', 'workos_inv_unit', 'workos_stock_unit_operators'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

commit;

notify pgrst, 'reload schema';
