-- Booking asesmen speaking ATC.
-- Jalankan di Supabase project rekrutmen: SQL Editor -> paste semua -> Run.
-- Aman dijalankan ulang. Hanya membuat objek berawalan asesmen_,
-- tidak mengubah tabel atau policy yang sudah ada.

begin;

-- ================================================================ TABEL

create table if not exists public.asesmen_pengaturan (
  id             boolean primary key default true check (id),   -- hanya satu baris
  kode_batch     text    not null,
  hari_ke_depan  integer not null default 3  check (hari_ke_depan between 1 and 60),
  min_jam_booking integer not null default 12 check (min_jam_booking between 0 and 168),
  batas_jam_ubah integer not null default 12 check (batas_jam_ubah between 0 and 168),
  jeda_menit     integer not null default 5  check (jeda_menit between 0 and 120),
  lokasi         text    not null default '',
  url_halaman    text    not null default 'https://aliftrainingcentre.com/booking-asesmen/'
);

create table if not exists public.asesmen_staf (
  user_id   uuid primary key references auth.users(id) on delete cascade,
  nama      text,
  dibuat_pada timestamptz not null default now()
);

create table if not exists public.asesmen_slot (
  id        bigint generated always as identity primary key,
  mulai     timestamptz not null unique,
  selesai   timestamptz not null check (selesai > mulai),
  ditutup   boolean not null default false,
  dibuat_pada timestamptz not null default now(),
  -- dua slot yang masih buka tidak boleh bertumpuk jamnya
  constraint asesmen_slot_tidak_tumpuk
    exclude using gist (tstzrange(mulai, selesai) with &&) where (not ditutup)
);

create table if not exists public.asesmen_booking (
  id         bigint generated always as identity primary key,
  slot_id    bigint not null references public.asesmen_slot(id),
  kode       text not null unique,
  batch      text not null,
  nama       text not null,
  wa         text not null,
  email      text,
  status     text not null default 'terjadwal'
             check (status in ('terjadwal','selesai','tidak_hadir','batal')),
  dibuat_pada timestamptz not null default now(),
  diubah_pada timestamptz not null default now()
);

-- Satu slot hanya untuk satu peserta.
create unique index if not exists asesmen_booking_satu_per_slot
  on public.asesmen_booking (slot_id) where status <> 'batal';

-- Satu nomor WA: satu booking per batch. "selesai" tetap terhitung,
-- "tidak_hadir" dan "batal" boleh booking lagi.
create unique index if not exists asesmen_booking_satu_per_wa
  on public.asesmen_booking (batch, wa) where status in ('terjadwal','selesai');

insert into public.asesmen_pengaturan (id, kode_batch)
values (true, upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)))
on conflict (id) do nothing;

-- ================================================================ RLS
-- Tanpa policy = tabel tidak bisa dibaca/ditulis langsung lewat API,
-- baik oleh publik maupun akun yang login. Semua akses lewat function.

alter table public.asesmen_pengaturan enable row level security;
alter table public.asesmen_staf       enable row level security;
alter table public.asesmen_slot       enable row level security;
alter table public.asesmen_booking    enable row level security;

revoke all on public.asesmen_pengaturan, public.asesmen_staf,
              public.asesmen_slot, public.asesmen_booking
  from public, anon, authenticated;

-- ================================================================ HELPER (internal)

create or replace function public.asesmen_normal_wa(p text)
returns text language plpgsql immutable set search_path = pg_catalog, public, pg_temp as $$
declare
  plus boolean := left(btrim(coalesce(p, '')), 1) = '+';
  d text := regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g');
begin
  if d like '620%' then d := '62' || substr(d, 4);
  elsif d like '0%' then d := '62' || substr(d, 2);
  elsif d like '8%' and not plus then d := '62' || d;
  end if;
  if d !~ '^[1-9][0-9]{8,14}$' then return null; end if;
  if d like '62%' and d !~ '^628[0-9]{7,12}$' then return null; end if;
  return d;
end $$;

create or replace function public.asesmen_kode_baru()
returns text language plpgsql volatile set search_path = pg_catalog, public, pg_temp as $$
declare
  huruf constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';  -- 32 karakter
  b bytea := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
  hasil text := '';
  i integer;
begin
  -- byte 6 dan 8 UUID tidak sepenuhnya acak, jadi dilewati
  foreach i in array array[0,1,2,3,4,5,9,10,11,12] loop
    hasil := hasil || substr(huruf, (get_byte(b, i) % 32) + 1, 1);
  end loop;
  return hasil;
end $$;

create or replace function public.asesmen_bersih_kode(p text)
returns text language sql immutable set search_path = pg_catalog, public, pg_temp as $$
  select upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g'));
$$;

-- Slot yang boleh dipilih peserta saat ini.
create or replace function public.asesmen_slot_bisa_dipilih(s public.asesmen_slot)
returns boolean language sql stable set search_path = pg_catalog, public, pg_temp as $$
  select not s.ditutup
     and s.mulai > now()
     and s.mulai >= now() + make_interval(hours => p.min_jam_booking)
     and (s.mulai at time zone 'Asia/Jakarta')::date
         <= (now() at time zone 'Asia/Jakarta')::date + p.hari_ke_depan
  from public.asesmen_pengaturan p;
$$;

create or replace function public.asesmen_slot_tersedia()
returns json language sql stable set search_path = pg_catalog, public, pg_temp as $$
  select coalesce(json_agg(json_build_object('id', s.id, 'mulai', s.mulai, 'selesai', s.selesai)
                           order by s.mulai), '[]'::json)
  from public.asesmen_slot s
  where s.mulai > now()
    and public.asesmen_slot_bisa_dipilih(s)
    and not exists (select 1 from public.asesmen_booking b
                    where b.slot_id = s.id and b.status <> 'batal');
$$;

-- Data satu booking untuk pemegang kode. Sengaja TIDAK memuat WA dan email.
create or replace function public.asesmen_info_booking(p_id bigint)
returns json language sql stable set search_path = pg_catalog, public, pg_temp as $$
  select json_build_object(
    'kode', b.kode,
    'nama', b.nama,
    'status', b.status,
    'mulai', s.mulai,
    'selesai', s.selesai,
    'lokasi', p.lokasi,
    'ditutup_atc', s.ditutup and b.status = 'terjadwal',
    'batas_ubah', s.mulai - make_interval(hours => p.batas_jam_ubah),
    'bisa_ubah', b.status = 'terjadwal'
                 and (s.ditutup or (s.mulai > now()
                      and now() <= s.mulai - make_interval(hours => p.batas_jam_ubah)))
  )
  from public.asesmen_booking b
  join public.asesmen_slot s on s.id = b.slot_id
  cross join public.asesmen_pengaturan p
  where b.id = p_id;
$$;

-- ================================================================ FUNCTION PESERTA

create or replace function public.asesmen_publik_slot(p_batch text)
returns json language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if not exists (select 1 from public.asesmen_pengaturan
                 where upper(kode_batch) = upper(btrim(coalesce(p_batch, '')))) then
    return json_build_object('ok', false, 'error', 'BATCH_SALAH');
  end if;
  return json_build_object('ok', true, 'slot', public.asesmen_slot_tersedia());
end $$;

create or replace function public.asesmen_publik_booking(
  p_batch text, p_slot_id bigint, p_nama text, p_wa text, p_email text default null)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare
  v_set   public.asesmen_pengaturan;
  v_slot  public.asesmen_slot;
  v_nama  text := btrim(regexp_replace(coalesce(p_nama, ''), '[[:cntrl:][:space:]]+', ' ', 'g'));
  v_wa    text := public.asesmen_normal_wa(p_wa);
  v_email text := nullif(btrim(coalesce(p_email, '')), '');
  v_id    bigint;
  v_cons  text;
begin
  select * into v_set from public.asesmen_pengaturan;
  if upper(v_set.kode_batch) <> upper(btrim(coalesce(p_batch, ''))) then
    return json_build_object('ok', false, 'error', 'BATCH_SALAH');
  end if;
  if char_length(v_nama) < 2 or char_length(v_nama) > 100 then
    return json_build_object('ok', false, 'error', 'NAMA_SALAH');
  end if;
  if v_wa is null then
    return json_build_object('ok', false, 'error', 'WA_SALAH');
  end if;
  if v_email is not null and (char_length(v_email) > 200 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$') then
    return json_build_object('ok', false, 'error', 'EMAIL_SALAH');
  end if;

  -- kunci baris slot: dua orang pada slot yang sama antre di sini
  select * into v_slot from public.asesmen_slot where id = p_slot_id for update;
  if not found or not public.asesmen_slot_bisa_dipilih(v_slot) then
    return json_build_object('ok', false, 'error', 'SLOT_TIDAK_TERSEDIA');
  end if;
  if exists (select 1 from public.asesmen_booking where slot_id = p_slot_id and status <> 'batal') then
    return json_build_object('ok', false, 'error', 'SLOT_DIAMBIL');
  end if;

  for i in 1..5 loop
    begin
      insert into public.asesmen_booking (slot_id, kode, batch, nama, wa, email)
      values (p_slot_id, public.asesmen_kode_baru(), upper(v_set.kode_batch), v_nama, v_wa, v_email)
      returning id into v_id;
      return json_build_object('ok', true, 'booking', public.asesmen_info_booking(v_id));
    exception when unique_violation then
      get stacked diagnostics v_cons = constraint_name;
      if v_cons = 'asesmen_booking_satu_per_slot' then
        return json_build_object('ok', false, 'error', 'SLOT_DIAMBIL');
      elsif v_cons = 'asesmen_booking_satu_per_wa' then
        return json_build_object('ok', false, 'error', 'WA_SUDAH_BOOKING');
      end if;
      -- selain itu: kode kebetulan sama, coba kode baru
    end;
  end loop;
  return json_build_object('ok', false, 'error', 'COBA_LAGI');
end $$;

create or replace function public.asesmen_publik_cek(p_kode text)
returns json language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
declare v_id bigint; v_info json;
begin
  select id into v_id from public.asesmen_booking where kode = public.asesmen_bersih_kode(p_kode);
  if v_id is null then return json_build_object('ok', false, 'error', 'KODE_SALAH'); end if;
  v_info := public.asesmen_info_booking(v_id);
  return json_build_object('ok', true, 'booking', v_info,
    'slot', case when (v_info->>'bisa_ubah')::boolean
                 then public.asesmen_slot_tersedia() else '[]'::json end);
end $$;

create or replace function public.asesmen_publik_pindah(p_kode text, p_slot_id bigint)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare
  v_b    public.asesmen_booking;
  v_slot public.asesmen_slot;
begin
  select * into v_b from public.asesmen_booking
   where kode = public.asesmen_bersih_kode(p_kode) for update;
  if not found then return json_build_object('ok', false, 'error', 'KODE_SALAH'); end if;
  if not (public.asesmen_info_booking(v_b.id)->>'bisa_ubah')::boolean then
    return json_build_object('ok', false, 'error', 'LEWAT_BATAS');
  end if;
  if v_b.slot_id = p_slot_id then
    return json_build_object('ok', false, 'error', 'SLOT_SAMA');
  end if;

  select * into v_slot from public.asesmen_slot where id = p_slot_id for update;
  if not found or not public.asesmen_slot_bisa_dipilih(v_slot) then
    return json_build_object('ok', false, 'error', 'SLOT_TIDAK_TERSEDIA');
  end if;
  if exists (select 1 from public.asesmen_booking where slot_id = p_slot_id and status <> 'batal') then
    return json_build_object('ok', false, 'error', 'SLOT_DIAMBIL');
  end if;

  -- satu UPDATE: slot lama lepas hanya kalau slot baru berhasil didapat
  begin
    update public.asesmen_booking set slot_id = p_slot_id, diubah_pada = now() where id = v_b.id;
  exception when unique_violation then
    return json_build_object('ok', false, 'error', 'SLOT_DIAMBIL');
  end;
  return json_build_object('ok', true, 'booking', public.asesmen_info_booking(v_b.id));
end $$;

create or replace function public.asesmen_publik_batal(p_kode text)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare v_b public.asesmen_booking;
begin
  select * into v_b from public.asesmen_booking
   where kode = public.asesmen_bersih_kode(p_kode) for update;
  if not found then return json_build_object('ok', false, 'error', 'KODE_SALAH'); end if;
  if not (public.asesmen_info_booking(v_b.id)->>'bisa_ubah')::boolean then
    return json_build_object('ok', false, 'error', 'LEWAT_BATAS');
  end if;
  update public.asesmen_booking set status = 'batal', diubah_pada = now() where id = v_b.id;
  return json_build_object('ok', true, 'booking', public.asesmen_info_booking(v_b.id));
end $$;

-- ================================================================ FUNCTION ADMIN
-- Semua function di bawah menolak akun yang tidak ada di asesmen_staf.

create or replace function public.asesmen_wajib_staf()
returns void language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if not exists (select 1 from public.asesmen_staf where user_id = auth.uid()) then
    raise exception 'Akses ditolak: akun ini bukan staf asesmen.' using errcode = '42501';
  end if;
end $$;

create or replace function public.asesmen_admin_data()
returns json language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  perform public.asesmen_wajib_staf();
  return json_build_object(
    'pengaturan', (select row_to_json(p) from public.asesmen_pengaturan p),
    'slot', (select coalesce(json_agg(json_build_object(
               'id', s.id, 'mulai', s.mulai, 'selesai', s.selesai, 'ditutup', s.ditutup)
               order by s.mulai), '[]'::json)
             from public.asesmen_slot s),
    'booking', (select coalesce(json_agg(json_build_object(
                  'id', b.id, 'slot_id', b.slot_id, 'kode', b.kode, 'batch', b.batch,
                  'nama', b.nama, 'wa', b.wa, 'email', b.email, 'status', b.status,
                  'mulai', s.mulai, 'selesai', s.selesai, 'ditutup', s.ditutup)
                  order by s.mulai, b.id), '[]'::json)
                from public.asesmen_booking b join public.asesmen_slot s on s.id = b.slot_id));
end $$;

create or replace function public.asesmen_admin_simpan_pengaturan(
  p_kode_batch text, p_hari integer, p_min_jam integer, p_batas_jam integer,
  p_jeda integer, p_lokasi text, p_url text)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  perform public.asesmen_wajib_staf();
  if btrim(coalesce(p_kode_batch, '')) !~ '^[A-Za-z0-9_-]{4,40}$' then
    raise exception 'Kode batch 4-40 karakter: huruf, angka, - atau _ (tanpa spasi).';
  end if;
  if btrim(coalesce(p_url, '')) !~ '^https://' then
    raise exception 'Alamat halaman peserta harus diawali https://';
  end if;
  update public.asesmen_pengaturan set
    kode_batch = upper(btrim(p_kode_batch)),
    hari_ke_depan = p_hari,
    min_jam_booking = p_min_jam,
    batas_jam_ubah = p_batas_jam,
    jeda_menit = p_jeda,
    lokasi = left(btrim(coalesce(p_lokasi, '')), 500),
    url_halaman = btrim(p_url)
  where id;
  return json_build_object('ok', true);
end $$;

create or replace function public.asesmen_admin_buka_slot(
  p_tanggal date, p_jam_mulai time, p_jam_selesai time, p_jeda integer default 5)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare
  v_t timestamptz; v_akhir timestamptz;
  v_dibuat integer := 0; v_sudah_ada integer := 0; v_lewat integer := 0;
begin
  perform public.asesmen_wajib_staf();
  if p_tanggal is null or p_jam_mulai is null or p_jam_selesai is null then
    raise exception 'Tanggal, jam mulai, dan jam selesai wajib diisi.';
  end if;
  if p_jam_selesai <= p_jam_mulai then raise exception 'Jam selesai harus setelah jam mulai.'; end if;
  if p_jeda is null or p_jeda < 0 or p_jeda > 120 then raise exception 'Jeda 0-120 menit.'; end if;

  v_t     := (p_tanggal + p_jam_mulai)   at time zone 'Asia/Jakarta';
  v_akhir := (p_tanggal + p_jam_selesai) at time zone 'Asia/Jakarta';

  while v_t + interval '20 minutes' <= v_akhir loop
    if v_t <= now() then
      v_lewat := v_lewat + 1;
    elsif exists (select 1 from public.asesmen_slot where mulai = v_t) then
      v_sudah_ada := v_sudah_ada + 1;
    else
      begin
        insert into public.asesmen_slot (mulai, selesai) values (v_t, v_t + interval '20 minutes');
        v_dibuat := v_dibuat + 1;
      exception when unique_violation or exclusion_violation then
        v_sudah_ada := v_sudah_ada + 1;
      end;
    end if;
    v_t := v_t + make_interval(mins => 20 + p_jeda);
  end loop;
  return json_build_object('dibuat', v_dibuat, 'bentrok', v_sudah_ada, 'sudah_lewat', v_lewat);
end $$;

-- Tutup/buka slot. p_slot_id untuk satu slot, atau p_tanggal untuk sehari penuh.
-- Menutup slot yang ada pesertanya butuh p_konfirmasi = true. Booking tidak pernah dihapus.
create or replace function public.asesmen_admin_tutup(
  p_slot_id bigint, p_tanggal date, p_tutup boolean, p_konfirmasi boolean default false)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare v_ids bigint[]; v_peserta json;
begin
  perform public.asesmen_wajib_staf();
  if (p_slot_id is null) = (p_tanggal is null) or p_tutup is null then
    raise exception 'Pilih satu slot ATAU satu tanggal.';
  end if;

  -- kunci slot dulu supaya tidak ada booking baru yang menyelip
  select array_agg(x.id) into v_ids from (
    select id from public.asesmen_slot
     where id = p_slot_id
        or (mulai at time zone 'Asia/Jakarta')::date = p_tanggal
     order by id for update) x;
  if v_ids is null then raise exception 'Slot tidak ditemukan.'; end if;

  if p_tutup and not coalesce(p_konfirmasi, false) then
    select json_agg(json_build_object('nama', b.nama, 'wa', b.wa, 'mulai', s.mulai) order by s.mulai)
      into v_peserta
      from public.asesmen_booking b join public.asesmen_slot s on s.id = b.slot_id
     where b.slot_id = any(v_ids) and b.status = 'terjadwal' and not s.ditutup;
    if v_peserta is not null then
      return json_build_object('ok', false, 'perlu_konfirmasi', true, 'peserta', v_peserta);
    end if;
  end if;

  begin
    update public.asesmen_slot set ditutup = p_tutup
     where id = any(v_ids) and (p_tutup or mulai > now());
  exception when exclusion_violation then
    raise exception 'Tidak bisa dibuka: jamnya bertumpuk dengan slot lain yang sedang buka.';
  end;
  return json_build_object('ok', true);
end $$;

create or replace function public.asesmen_admin_status(p_booking_id bigint, p_status text)
returns json language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  perform public.asesmen_wajib_staf();
  if p_status is null or p_status not in ('terjadwal','selesai','tidak_hadir','batal') then
    raise exception 'Status tidak dikenal.';
  end if;
  begin
    update public.asesmen_booking set status = p_status, diubah_pada = now() where id = p_booking_id;
    if not found then raise exception 'Booking tidak ditemukan.'; end if;
  exception when unique_violation then
    raise exception 'Tidak bisa: slot sudah diisi orang lain, atau nomor WA ini sudah punya booking aktif.';
  end;
  return json_build_object('ok', true);
end $$;

-- ================================================================ HAK EXECUTE
-- Cabut semua dulu (Supabase memberi execute otomatis ke anon), lalu beri satu per satu.

revoke all on function
  public.asesmen_normal_wa(text),
  public.asesmen_kode_baru(),
  public.asesmen_bersih_kode(text),
  public.asesmen_slot_bisa_dipilih(public.asesmen_slot),
  public.asesmen_slot_tersedia(),
  public.asesmen_info_booking(bigint),
  public.asesmen_wajib_staf(),
  public.asesmen_publik_slot(text),
  public.asesmen_publik_booking(text, bigint, text, text, text),
  public.asesmen_publik_cek(text),
  public.asesmen_publik_pindah(text, bigint),
  public.asesmen_publik_batal(text),
  public.asesmen_admin_data(),
  public.asesmen_admin_simpan_pengaturan(text, integer, integer, integer, integer, text, text),
  public.asesmen_admin_buka_slot(date, time, time, integer),
  public.asesmen_admin_tutup(bigint, date, boolean, boolean),
  public.asesmen_admin_status(bigint, text)
from public, anon, authenticated;

grant execute on function
  public.asesmen_publik_slot(text),
  public.asesmen_publik_booking(text, bigint, text, text, text),
  public.asesmen_publik_cek(text),
  public.asesmen_publik_pindah(text, bigint),
  public.asesmen_publik_batal(text)
to anon, authenticated;

grant execute on function
  public.asesmen_admin_data(),
  public.asesmen_admin_simpan_pengaturan(text, integer, integer, integer, integer, text, text),
  public.asesmen_admin_buka_slot(date, time, time, integer),
  public.asesmen_admin_tutup(bigint, date, boolean, boolean),
  public.asesmen_admin_status(bigint, text)
to authenticated;

commit;

-- ================================================================ DAFTARKAN STAF
-- Jalankan TERPISAH setelah akunnya dibuat di Authentication -> Users.
-- Ganti email contoh di bawah, hapus tanda -- di depan, lalu Run.
--
-- insert into public.asesmen_staf (user_id, nama)
-- select id, split_part(email, '@', 1) from auth.users
--  where lower(email) in ('staf1@contoh.com', 'staf2@contoh.com')
-- on conflict (user_id) do nothing;
--
-- select s.nama, u.email from public.asesmen_staf s join auth.users u on u.id = s.user_id;
