-- Joint Tasks -> Projects (lanjutan supabase/migrations/20261217_projects.sql).
-- Project dibuat dan anggotanya ditugaskan tetap lewat RPC workos_joint_assign
-- (aturan organisasi/PIC tidak berubah). Yang baru: daftar task per project
-- (workos_project_tasks) yang bisa ditambah/diselesaikan semua anggota + PIC.
-- Aman dijalankan ulang.

-- koreksi: tidak ada auto-anggota dan tidak ada akses langsung ke tabel joint
drop trigger if exists project_add_owner_members on public.workos_joint_tasks;
drop function if exists public.project_add_owner_members();
drop policy if exists project_select on public.workos_joint_tasks;
drop policy if exists project_insert on public.workos_joint_tasks;
drop policy if exists project_update on public.workos_joint_tasks;
drop policy if exists project_members_select on public.workos_joint_members;
drop policy if exists project_members_insert on public.workos_joint_members;
drop policy if exists project_members_delete on public.workos_joint_members;

-- hanya PIC dan anggota (bukan sekadar pembuat) yang boleh mengelola task
create or replace function public.project_is_member(pid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
     and (
       exists (select 1 from public.workos_joint_members m where m.task_id = pid and m.member_id = auth.uid())
       or exists (select 1 from public.workos_joint_tasks t where t.id = pid and t.pic_id = auth.uid())
     );
$$;

-- task ikut dikirim ke aplikasi; field lama tidak berubah
create or replace function public.workos_joint_list()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'title',j.title,'org',j.organization_id,
    'pic',j.pic_id,'pic_name',p.full_name,
    'members',coalesce((select jsonb_agg(jsonb_build_object(
      'id',m.member_id,'name',person.full_name,'part',m.responsibility,'progress',m.progress)
      order by person.full_name,m.member_id) from public.workos_joint_members m join public.profiles person
      on person.id=m.member_id where m.task_id=j.id),'[]'::jsonb),
    'tasks',coalesce((select jsonb_agg(jsonb_build_object(
      'id',t.id,'title',t.title,'done',t.done,'assigned_to',t.assigned_to,
      'assigned_name',asg.full_name,'done_by_name',doner.full_name)
      order by t.created_at,t.id) from public.workos_project_tasks t
      left join public.profiles asg on asg.id=t.assigned_to
      left join public.profiles doner on doner.id=t.done_by where t.project_id=j.id),'[]'::jsonb)
    ) order by j.created_at desc,j.id),'[]'::jsonb)
  from public.workos_joint_tasks j join public.profiles p on p.id=j.pic_id
  join public.profiles actor on actor.id=auth.uid() and actor.active
  where actor.id=j.pic_id or exists (
    select 1 from public.workos_joint_members m where m.task_id=j.id and m.member_id=actor.id)
$$;

-- hapus project: hanya PIC-nya. Task ikut terhapus (cascade), anggota dihapus manual.
create or replace function public.workos_joint_delete(task uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.profiles p where p.id = auth.uid() and p.active) then
    raise exception 'Akun tidak aktif.';
  end if;
  if not exists (select 1 from public.workos_joint_tasks t where t.id = task and t.pic_id = auth.uid()) then
    raise exception 'Hanya PIC project ini yang dapat menghapusnya.';
  end if;
  delete from public.workos_joint_members where task_id = task;
  delete from public.workos_joint_tasks where id = task;
end $$;
revoke all on function public.workos_joint_delete(uuid) from public, anon;
grant execute on function public.workos_joint_delete(uuid) to authenticated;
