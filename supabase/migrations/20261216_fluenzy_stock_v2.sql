-- Stok Fluenzy v2: stok per lokasi + stok opname.
-- MENGHAPUS SEMUA data stok & history lama (versi 20261214), lalu membuat ulang dari nol.
-- Jalankan sekali di Supabase: SQL Editor -> paste -> Run.
--
-- Aturan:
-- * Semua anggota WorkOS yang aktif boleh melihat stok, mengubah angka, menambah
--   barang/lokasi, dan menjalankan stok opname.
-- * Angka stok hanya bisa diubah lewat fungsi di bawah (bukan update tabel langsung),
--   sehingga setiap perubahan PASTI tercatat di history.
-- * Hanya Ari Armadi yang boleh mengubah/menghapus history dan menghapus barang/lokasi.

-- ---------------------------------------------------------------- hapus versi lama
drop table if exists public.fluenzy_opname_item cascade;
drop table if exists public.fluenzy_opname cascade;
drop table if exists public.fluenzy_stock_history cascade;
drop table if exists public.fluenzy_stock cascade;
drop function if exists public.fluenzy_stock_touch() cascade;
drop function if exists public.fluenzy_stock_log() cascade;
drop function if exists public.fluenzy_history_touch() cascade;

-- ---------------------------------------------------------------- helpers
create or replace function public.fluenzy_is_member()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.active);
$$;

-- Ari Armadi (profiles.id). Ganti id ini kalau pemegang hak admin berubah
-- (dan juga historyAdminId di config.js).
create or replace function public.fluenzy_is_history_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.id = '8dda4b83-bb80-4fdd-aa23-a4cfa76811ac'::uuid
      and p.active
  );
$$;

create or replace function public.fluenzy_my_name()
returns text language sql stable security definer set search_path = public as $$
  select full_name from public.profiles where id = auth.uid();
$$;

-- ---------------------------------------------------------------- tabel
create table public.fluenzy_stock (
  id         bigint generated always as identity primary key,
  product    text not null check (trim(product) <> ''),
  location   text not null check (trim(location) <> ''),
  qty        integer not null default 0 check (qty >= 0),
  sort       integer not null default 0,
  updated_at timestamptz not null default now(),
  unique (product, location)
);

create table public.fluenzy_opname (
  id              bigint generated always as identity primary key,
  status          text not null default 'draft' check (status in ('draft', 'selesai')),
  note            text,
  started_by      uuid references public.profiles(id),
  started_by_name text,
  started_at      timestamptz not null default now(),
  finished_by     uuid references public.profiles(id),
  finished_by_name text,
  finished_at     timestamptz
);
-- hanya boleh ada satu opname yang sedang berjalan
create unique index fluenzy_opname_one_draft on public.fluenzy_opname ((true)) where status = 'draft';

create table public.fluenzy_opname_item (
  id           bigint generated always as identity primary key,
  opname_id    bigint not null references public.fluenzy_opname(id) on delete cascade,
  stock_id     bigint references public.fluenzy_stock(id) on delete set null,
  product      text not null,
  location     text not null,
  sort         integer not null default 0,
  qty_system   integer,          -- angka sistem; dibekukan saat opname diselesaikan
  qty_counted  integer check (qty_counted >= 0),   -- hasil hitung fisik; kosong = belum dihitung
  note         text,
  counted_by_name text,
  counted_at   timestamptz,
  unique (opname_id, stock_id)
);

create table public.fluenzy_stock_history (
  id              bigint generated always as identity primary key,
  stock_id        bigint references public.fluenzy_stock(id) on delete set null,
  opname_id       bigint references public.fluenzy_opname(id) on delete set null,
  source          text not null default 'manual' check (source in ('manual', 'baru', 'opname')),
  product         text not null,
  location        text not null,
  qty_before      integer,
  qty_after       integer,
  note            text,
  changed_by      uuid references public.profiles(id),
  changed_by_name text,
  changed_at      timestamptz not null default now(),
  edited_by       uuid references public.profiles(id),
  edited_at       timestamptz
);
create index fluenzy_stock_history_changed_at_idx on public.fluenzy_stock_history (changed_at desc);

-- Siapa & kapan perubahan asli tidak boleh dipalsukan saat history diedit.
create or replace function public.fluenzy_history_touch()
returns trigger language plpgsql set search_path = public as $$
begin
  new.edited_at := now();
  new.edited_by := auth.uid();
  new.changed_by := old.changed_by;
  new.changed_by_name := old.changed_by_name;
  new.changed_at := old.changed_at;
  new.stock_id := old.stock_id;
  new.opname_id := old.opname_id;
  new.source := old.source;
  return new;
end $$;
create trigger fluenzy_history_touch before update on public.fluenzy_stock_history
  for each row execute function public.fluenzy_history_touch();

-- ---------------------------------------------------------------- fungsi stok
-- Ubah angka satu baris stok (input manual di tab Stok).
create or replace function public.fluenzy_stock_set(p_stock_id bigint, p_qty integer, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.fluenzy_stock;
begin
  if not public.fluenzy_is_member() then raise exception 'Bukan anggota aktif'; end if;
  if p_qty is null or p_qty < 0 then raise exception 'Jumlah harus bilangan bulat >= 0'; end if;
  select * into s from public.fluenzy_stock where id = p_stock_id for update;
  if not found then raise exception 'Barang/lokasi tidak ditemukan'; end if;
  if s.qty = p_qty then return; end if;
  update public.fluenzy_stock set qty = p_qty, updated_at = now() where id = s.id;
  insert into public.fluenzy_stock_history
    (stock_id, source, product, location, qty_before, qty_after, note, changed_by, changed_by_name)
  values (s.id, 'manual', s.product, s.location, s.qty, p_qty,
          nullif(trim(p_note), ''), auth.uid(), public.fluenzy_my_name());
end $$;

-- Tambah barang/lokasi baru. Kalau ada opname yang sedang berjalan, ikut masuk daftar hitung.
create or replace function public.fluenzy_stock_add(p_product text, p_location text, p_qty integer default 0)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_sort integer; v_draft bigint;
begin
  if not public.fluenzy_is_member() then raise exception 'Bukan anggota aktif'; end if;
  p_product := trim(p_product); p_location := trim(p_location);
  if coalesce(p_product, '') = '' or coalesce(p_location, '') = '' then raise exception 'Isi barang dan lokasi'; end if;
  if p_qty is null or p_qty < 0 then raise exception 'Jumlah harus bilangan bulat >= 0'; end if;
  if exists (select 1 from public.fluenzy_stock where lower(product) = lower(p_product) and lower(location) = lower(p_location)) then
    raise exception 'Lokasi % untuk % sudah ada', p_location, p_product;
  end if;
  -- urutan: barang yang sudah ada ditaruh di grupnya, barang baru di paling bawah
  select coalesce(max(sort) + 1,
                  (select coalesce(max(sort), 0) + 100 from public.fluenzy_stock))
    into v_sort from public.fluenzy_stock where product = p_product;
  insert into public.fluenzy_stock (product, location, qty, sort)
    values (p_product, p_location, p_qty, v_sort) returning id into v_id;
  insert into public.fluenzy_stock_history
    (stock_id, source, product, location, qty_before, qty_after, note, changed_by, changed_by_name)
  values (v_id, 'baru', p_product, p_location, null, p_qty, 'Barang/lokasi baru', auth.uid(), public.fluenzy_my_name());
  select id into v_draft from public.fluenzy_opname where status = 'draft';
  if v_draft is not null then
    insert into public.fluenzy_opname_item (opname_id, stock_id, product, location, sort)
      values (v_draft, v_id, p_product, p_location, v_sort);
  end if;
  return v_id;
end $$;

-- ---------------------------------------------------------------- fungsi opname
-- Mulai opname: buat daftar hitung dari semua barang/lokasi yang ada.
create or replace function public.fluenzy_opname_start(p_note text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.fluenzy_is_member() then raise exception 'Bukan anggota aktif'; end if;
  if exists (select 1 from public.fluenzy_opname where status = 'draft') then
    raise exception 'Masih ada opname yang sedang berjalan';
  end if;
  if not exists (select 1 from public.fluenzy_stock) then
    raise exception 'Belum ada barang/lokasi. Tambahkan dulu di tab Stok.';
  end if;
  insert into public.fluenzy_opname (note, started_by, started_by_name)
    values (nullif(trim(p_note), ''), auth.uid(), public.fluenzy_my_name()) returning id into v_id;
  insert into public.fluenzy_opname_item (opname_id, stock_id, product, location, sort)
    select v_id, id, product, location, sort from public.fluenzy_stock;
  return v_id;
end $$;

-- Simpan hasil hitung satu baris (kosongkan p_qty untuk menandai belum dihitung).
create or replace function public.fluenzy_opname_count(p_item_id bigint, p_qty integer, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.fluenzy_is_member() then raise exception 'Bukan anggota aktif'; end if;
  if p_qty is not null and p_qty < 0 then raise exception 'Jumlah harus bilangan bulat >= 0'; end if;
  update public.fluenzy_opname_item i
     set qty_counted = p_qty,
         note = nullif(trim(p_note), ''),
         counted_by_name = case when p_qty is null then null else public.fluenzy_my_name() end,
         counted_at = case when p_qty is null then null else now() end
    from public.fluenzy_opname o
   where i.id = p_item_id and o.id = i.opname_id and o.status = 'draft';
  if not found then raise exception 'Opname sudah selesai atau baris tidak ditemukan'; end if;
end $$;

-- Selesaikan opname: angka stok diganti dengan hasil hitung (baris yang belum
-- dihitung tidak diubah). Semua terjadi sekaligus dalam satu transaksi.
create or replace function public.fluenzy_opname_finish(p_opname_id bigint)
returns integer language plpgsql security definer set search_path = public as $$
declare o public.fluenzy_opname; it record; v_changed integer := 0; v_name text := public.fluenzy_my_name();
begin
  if not public.fluenzy_is_member() then raise exception 'Bukan anggota aktif'; end if;
  select * into o from public.fluenzy_opname where id = p_opname_id for update;
  if not found or o.status <> 'draft' then raise exception 'Opname tidak ditemukan atau sudah selesai'; end if;
  for it in
    select i.id, i.qty_counted, i.note, s.id as sid, s.product, s.location, s.qty
      from public.fluenzy_opname_item i
      join public.fluenzy_stock s on s.id = i.stock_id
     where i.opname_id = o.id
     for update of s
  loop
    update public.fluenzy_opname_item set qty_system = it.qty where id = it.id;
    if it.qty_counted is not null and it.qty_counted <> it.qty then
      update public.fluenzy_stock set qty = it.qty_counted, updated_at = now() where id = it.sid;
      insert into public.fluenzy_stock_history
        (stock_id, opname_id, source, product, location, qty_before, qty_after, note, changed_by, changed_by_name)
      values (it.sid, o.id, 'opname', it.product, it.location, it.qty, it.qty_counted,
              concat_ws(' – ', 'Stok opname ' || to_char(o.started_at at time zone 'Asia/Jakarta', 'DD-MM-YYYY'), it.note),
              auth.uid(), v_name);
      v_changed := v_changed + 1;
    end if;
  end loop;
  update public.fluenzy_opname
     set status = 'selesai', finished_by = auth.uid(), finished_by_name = v_name, finished_at = now()
   where id = o.id;
  return v_changed;
end $$;

-- Batalkan opname yang sedang berjalan (tidak ada angka stok yang berubah).
create or replace function public.fluenzy_opname_cancel(p_opname_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.fluenzy_is_member() then raise exception 'Bukan anggota aktif'; end if;
  delete from public.fluenzy_opname where id = p_opname_id and status = 'draft';
  if not found then raise exception 'Opname tidak ditemukan atau sudah selesai'; end if;
end $$;

-- ---------------------------------------------------------------- RLS
alter table public.fluenzy_stock enable row level security;
alter table public.fluenzy_stock_history enable row level security;
alter table public.fluenzy_opname enable row level security;
alter table public.fluenzy_opname_item enable row level security;

-- baca: semua anggota aktif
create policy fluenzy_stock_select on public.fluenzy_stock for select to authenticated using (public.fluenzy_is_member());
create policy fluenzy_history_select on public.fluenzy_stock_history for select to authenticated using (public.fluenzy_is_member());
create policy fluenzy_opname_select on public.fluenzy_opname for select to authenticated using (public.fluenzy_is_member());
create policy fluenzy_opname_item_select on public.fluenzy_opname_item for select to authenticated using (public.fluenzy_is_member());

-- hapus barang/lokasi, ubah & hapus history: hanya Ari Armadi
create policy fluenzy_stock_delete on public.fluenzy_stock for delete to authenticated using (public.fluenzy_is_history_admin());
create policy fluenzy_history_update on public.fluenzy_stock_history for update to authenticated
  using (public.fluenzy_is_history_admin()) with check (public.fluenzy_is_history_admin());
create policy fluenzy_history_delete on public.fluenzy_stock_history for delete to authenticated using (public.fluenzy_is_history_admin());

-- tidak ada insert/update langsung ke stok & opname: semua lewat fungsi di atas
revoke all on public.fluenzy_stock, public.fluenzy_stock_history, public.fluenzy_opname, public.fluenzy_opname_item from anon, authenticated;
grant select, delete on public.fluenzy_stock to authenticated;
grant select, update (qty_before, qty_after, note), delete on public.fluenzy_stock_history to authenticated;
grant select on public.fluenzy_opname, public.fluenzy_opname_item to authenticated;

revoke all on function public.fluenzy_stock_set(bigint, integer, text),
                       public.fluenzy_stock_add(text, text, integer),
                       public.fluenzy_opname_start(text),
                       public.fluenzy_opname_count(bigint, integer, text),
                       public.fluenzy_opname_finish(bigint),
                       public.fluenzy_opname_cancel(bigint) from public, anon;
grant execute on function public.fluenzy_stock_set(bigint, integer, text),
                          public.fluenzy_stock_add(text, text, integer),
                          public.fluenzy_opname_start(text),
                          public.fluenzy_opname_count(bigint, integer, text),
                          public.fluenzy_opname_finish(bigint),
                          public.fluenzy_opname_cancel(bigint) to authenticated;

-- minta API Supabase membaca ulang struktur tabel & fungsi baru
notify pgrst, 'reload schema';
