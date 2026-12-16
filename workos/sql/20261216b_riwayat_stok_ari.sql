-- WorkOS · Stok & Opname: ubah catatan & hapus riwayat mutasi hanya oleh Ari Armadi.
-- (Sebelumnya: semua master.) Hapus barang/lokasi tetap oleh master.
-- Jalankan sekali di Supabase: SQL Editor -> paste -> Run. Aman dijalankan ulang.

begin;

-- Ari Armadi (profiles.id). Ganti id ini kalau pemegang hak riwayat berubah
-- (dan juga STOCK_HISTORY_ADMIN di workos/index.html).
create or replace function public.workos_inv_is_history_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles
                  where id = auth.uid() and active and id = '8dda4b83-bb80-4fdd-aa23-a4cfa76811ac'::uuid);
$$;

drop policy if exists workos_inv_move_update on public.workos_inv_move;
drop policy if exists workos_inv_move_delete on public.workos_inv_move;
create policy workos_inv_move_update on public.workos_inv_move for update to authenticated
  using (public.workos_inv_is_history_admin()) with check (public.workos_inv_is_history_admin());
create policy workos_inv_move_delete on public.workos_inv_move for delete to authenticated
  using (public.workos_inv_is_history_admin());

commit;

notify pgrst, 'reload schema';
