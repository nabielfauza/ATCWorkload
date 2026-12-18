-- Catatan & link per project: riwayat update supaya progres tidak cuma persentase.
-- Semua PIC/anggota project boleh menulis; penghapusan hanya oleh penulisnya atau PIC.
-- Aman dijalankan ulang.

create table if not exists public.workos_project_notes (
  id         uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.workos_joint_tasks(id) on delete cascade,
  body       text check (body is null or length(body) <= 2000),
  url        text check (url is null or (length(url) <= 1000 and url ~* '^https?://')),
  created_by uuid not null references public.profiles(id) default auth.uid(),
  created_at timestamptz not null default now(),
  check (nullif(btrim(coalesce(body,'')),'') is not null or url is not null)
);
create index if not exists workos_project_notes_project_idx on public.workos_project_notes (project_id, created_at desc);

alter table public.workos_project_notes enable row level security;
drop policy if exists project_notes_select on public.workos_project_notes;
drop policy if exists project_notes_insert on public.workos_project_notes;
drop policy if exists project_notes_delete on public.workos_project_notes;
create policy project_notes_select on public.workos_project_notes for select to authenticated
  using (public.project_is_member(project_id));
create policy project_notes_insert on public.workos_project_notes for insert to authenticated
  with check (public.project_is_member(project_id) and created_by = auth.uid());
create policy project_notes_delete on public.workos_project_notes for delete to authenticated
  using (public.project_is_member(project_id) and (created_by = auth.uid() or exists (
    select 1 from public.workos_joint_tasks t where t.id = project_id and t.pic_id = auth.uid())));
grant select, insert, delete on public.workos_project_notes to authenticated;

-- catatan ikut dikirim ke aplikasi (50 terbaru per project); field lain tidak berubah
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
      left join public.profiles doner on doner.id=t.done_by where t.project_id=j.id),'[]'::jsonb),
    'notes',coalesce((select jsonb_agg(jsonb_build_object(
      'id',n.id,'body',n.body,'url',n.url,'by',n.created_by,'by_name',au.full_name,'at',n.created_at)
      order by n.created_at desc,n.id) from (select * from public.workos_project_notes x
        where x.project_id=j.id order by x.created_at desc,x.id limit 50) n
      join public.profiles au on au.id=n.created_by),'[]'::jsonb)
    ) order by j.created_at desc,j.id),'[]'::jsonb)
  from public.workos_joint_tasks j join public.profiles p on p.id=j.pic_id
  join public.profiles actor on actor.id=auth.uid() and actor.active
  where actor.id=j.pic_id or exists (
    select 1 from public.workos_joint_members m where m.task_id=j.id and m.member_id=actor.id)
$$;
