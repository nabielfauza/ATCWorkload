-- Stok Fluenzy per lokasi + history perubahan.
-- Semua anggota WorkOS yang aktif boleh melihat dan mengubah angka stok.
-- History tercatat otomatis setiap kali angka berubah, dan hanya Ardi Firmansyah
-- yang boleh mengubah atau menghapus baris history.
-- Jalankan sekali di Supabase: SQL Editor -> paste -> Run. Aman dijalankan ulang.

-- ---------------------------------------------------------------- helpers
create or replace function public.fluenzy_is_member()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.active);
$$;

-- Ardi Firmansyah (profiles.id). Ganti id ini kalau pemegang hak edit history berubah.
create or replace function public.fluenzy_is_history_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.id = '9d06510e-9032-4863-a99b-fcac5a3c9a97'::uuid
      and p.active
  );
$$;

-- ---------------------------------------------------------------- tables
create table if not exists public.fluenzy_stock (
  id          bigint generated always as identity primary key,
  product     text not null,
  location    text not null,
  qty         integer not null default 0 check (qty >= 0),
  sort        integer not null default 0,
  change_note text,            -- catatan perubahan terakhir, disalin ke history
  updated_at  timestamptz not null default now(),
  updated_by  uuid references public.profiles(id),
  unique (product, location)
);

create table if not exists public.fluenzy_stock_history (
  id              bigint generated always as identity primary key,
  stock_id        bigint references public.fluenzy_stock(id) on delete set null,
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

create index if not exists fluenzy_stock_history_changed_at_idx
  on public.fluenzy_stock_history (changed_at desc);

-- ---------------------------------------------------------------- triggers
create or replace function public.fluenzy_stock_touch()
returns trigger language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  if tg_op = 'UPDATE' and new.change_note is not distinct from old.change_note then
    new.change_note := null;  -- catatan lama tidak ikut ke perubahan berikutnya
  end if;
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  return new;
end $$;

drop trigger if exists fluenzy_stock_touch on public.fluenzy_stock;
create trigger fluenzy_stock_touch before insert or update on public.fluenzy_stock
  for each row execute function public.fluenzy_stock_touch();

-- Catat history otomatis (security definer: bypass RLS, klien tidak bisa insert langsung).
create or replace function public.fluenzy_stock_log()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE'
     and new.qty is not distinct from old.qty
     and new.product = old.product and new.location = old.location then
    return new;
  end if;
  insert into public.fluenzy_stock_history
    (stock_id, product, location, qty_before, qty_after, note, changed_by, changed_by_name)
  values
    (new.id, new.product, new.location,
     case when tg_op = 'UPDATE' then old.qty end, new.qty,
     coalesce(nullif(trim(new.change_note), ''), case when tg_op = 'INSERT' then 'Data awal' end),
     auth.uid(),
     (select full_name from public.profiles where id = auth.uid()));
  return new;
end $$;

drop trigger if exists fluenzy_stock_log on public.fluenzy_stock;
create trigger fluenzy_stock_log after insert or update on public.fluenzy_stock
  for each row execute function public.fluenzy_stock_log();

create or replace function public.fluenzy_history_touch()
returns trigger language plpgsql set search_path = public as $$
begin
  new.edited_at := now();
  new.edited_by := auth.uid();
  -- siapa & kapan perubahan asli tidak boleh dipalsukan
  new.changed_by := old.changed_by;
  new.changed_by_name := old.changed_by_name;
  new.changed_at := old.changed_at;
  return new;
end $$;

drop trigger if exists fluenzy_history_touch on public.fluenzy_stock_history;
create trigger fluenzy_history_touch before update on public.fluenzy_stock_history
  for each row execute function public.fluenzy_history_touch();

-- ---------------------------------------------------------------- RLS
alter table public.fluenzy_stock enable row level security;
alter table public.fluenzy_stock_history enable row level security;

drop policy if exists fluenzy_stock_select on public.fluenzy_stock;
drop policy if exists fluenzy_stock_insert on public.fluenzy_stock;
drop policy if exists fluenzy_stock_update on public.fluenzy_stock;
drop policy if exists fluenzy_stock_delete on public.fluenzy_stock;
create policy fluenzy_stock_select on public.fluenzy_stock for select to authenticated
  using (public.fluenzy_is_member());
create policy fluenzy_stock_insert on public.fluenzy_stock for insert to authenticated
  with check (public.fluenzy_is_member());
create policy fluenzy_stock_update on public.fluenzy_stock for update to authenticated
  using (public.fluenzy_is_member()) with check (public.fluenzy_is_member());
create policy fluenzy_stock_delete on public.fluenzy_stock for delete to authenticated
  using (public.fluenzy_is_history_admin());

drop policy if exists fluenzy_history_select on public.fluenzy_stock_history;
drop policy if exists fluenzy_history_update on public.fluenzy_stock_history;
drop policy if exists fluenzy_history_delete on public.fluenzy_stock_history;
create policy fluenzy_history_select on public.fluenzy_stock_history for select to authenticated
  using (public.fluenzy_is_member());
-- tidak ada policy insert: history hanya ditulis oleh trigger
create policy fluenzy_history_update on public.fluenzy_stock_history for update to authenticated
  using (public.fluenzy_is_history_admin()) with check (public.fluenzy_is_history_admin());
create policy fluenzy_history_delete on public.fluenzy_stock_history for delete to authenticated
  using (public.fluenzy_is_history_admin());

grant select, insert, update, delete on public.fluenzy_stock to authenticated;
grant select, update, delete on public.fluenzy_stock_history to authenticated;

-- ---------------------------------------------------------------- data awal (14 Des 2026)
insert into public.fluenzy_stock (product, location, qty, sort) values
  ('Tas Fluenzy',        'Jombang',      150, 10),
  ('Tas Fluenzy',        'HLC',           50, 11),
  ('Polymailer Fluenzy', 'Jombang',      100, 20),
  ('Polymailer Fluenzy', 'HLC Lantai 2', 800, 21),
  ('Polymailer Fluenzy', 'HLC Lantai 1', 100, 22),
  ('Flashcard Fluenzy',  'Jombang',      189, 30),
  ('Flashcard Fluenzy',  'HLC',           10, 31),
  ('Flashcard Fluenzy',  'Cacat',          1, 32)
on conflict (product, location) do nothing;
