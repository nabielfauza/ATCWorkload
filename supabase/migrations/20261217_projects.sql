-- Joint Task -> Projects.
-- Satu project = satu baris workos_joint_tasks (tabel lama dipakai ulang) + anggota
-- (workos_joint_members) + daftar task (workos_project_tasks, baru).
-- Progres project = task selesai / total task. Semua anggota project boleh
-- menambah, mengubah, dan menyelesaikan task. Aman dijalankan ulang.

alter table public.workos_joint_tasks
  add column if not exists description text,
  add column if not exists status text not null default 'active',
  add column if not exists updated_at timestamptz not null default now();

create table if not exists public.workos_project_tasks (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references public.workos_joint_tasks(id) on delete cascade,
  title       text not null check (length(trim(title)) > 0),
  assigned_to uuid references public.profiles(id),
  done        boolean not null default false,
  done_at     timestamptz,
  done_by     uuid references public.profiles(id),
  created_by  uuid references public.profiles(id) default auth.uid(),
  created_at  timestamptz not null default now()
);
create index if not exists workos_project_tasks_project_idx on public.workos_project_tasks (project_id);

-- ---------------------------------------------------------------- helpers
create or replace function public.project_is_member(pid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
     and (
       exists (select 1 from public.workos_joint_members m where m.task_id = pid and m.member_id = auth.uid())
       or exists (select 1 from public.workos_joint_tasks t where t.id = pid and (t.pic_id = auth.uid() or t.created_by = auth.uid()))
     );
$$;

create or replace function public.project_is_active_user()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.active);
$$;

-- ---------------------------------------------------------------- triggers
create or replace function public.project_task_touch()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.done and (tg_op = 'INSERT' or not old.done) then
    new.done_at := now(); new.done_by := auth.uid();
  elsif not new.done then
    new.done_at := null; new.done_by := null;
  end if;
  return new;
end $$;
drop trigger if exists project_task_touch on public.workos_project_tasks;
create trigger project_task_touch before insert or update on public.workos_project_tasks
  for each row execute function public.project_task_touch();

-- pembuat dan PIC otomatis jadi anggota project
create or replace function public.project_add_owner_members()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.workos_joint_members (task_id, member_id, responsibility, progress)
  select new.id, x, '', 0 from unnest(array[new.created_by, new.pic_id]) x where x is not null
  on conflict do nothing;
  return new;
end $$;
drop trigger if exists project_add_owner_members on public.workos_joint_tasks;
create trigger project_add_owner_members after insert on public.workos_joint_tasks
  for each row execute function public.project_add_owner_members();

create or replace function public.project_touch()
returns trigger language plpgsql set search_path = public as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists project_touch on public.workos_joint_tasks;
create trigger project_touch before update on public.workos_joint_tasks
  for each row execute function public.project_touch();

-- ---------------------------------------------------------------- RLS
alter table public.workos_project_tasks enable row level security;
drop policy if exists project_tasks_all on public.workos_project_tasks;
create policy project_tasks_all on public.workos_project_tasks for all to authenticated
  using (public.project_is_member(project_id)) with check (public.project_is_member(project_id));

-- policy tambahan (permissive, ditambahkan ke policy lama yang sudah ada)
drop policy if exists project_select on public.workos_joint_tasks;
drop policy if exists project_insert on public.workos_joint_tasks;
drop policy if exists project_update on public.workos_joint_tasks;
create policy project_select on public.workos_joint_tasks for select to authenticated
  using (public.project_is_member(id));
create policy project_insert on public.workos_joint_tasks for insert to authenticated
  with check (public.project_is_active_user() and created_by = auth.uid());
create policy project_update on public.workos_joint_tasks for update to authenticated
  using (public.project_is_member(id)) with check (public.project_is_member(id));

drop policy if exists project_members_select on public.workos_joint_members;
drop policy if exists project_members_insert on public.workos_joint_members;
drop policy if exists project_members_delete on public.workos_joint_members;
create policy project_members_select on public.workos_joint_members for select to authenticated
  using (public.project_is_member(task_id));
create policy project_members_insert on public.workos_joint_members for insert to authenticated
  with check (public.project_is_member(task_id));
create policy project_members_delete on public.workos_joint_members for delete to authenticated
  using (public.project_is_member(task_id));

grant select, insert, update, delete on public.workos_project_tasks to authenticated;
grant select, insert, update on public.workos_joint_tasks to authenticated;
grant select, insert, delete on public.workos_joint_members to authenticated;
