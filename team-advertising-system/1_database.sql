-- =====================================================================
-- TEAM ADVERTISING – Design Management System
-- Phase 1 (v2): بدون خطوة اعتماد، المصمم يكتب «تم»، المشرف يعدّل كل شيء، دوام 9-5
-- يتشغل في Supabase: SQL Editor > New query > Run
-- لا يلمس جداول جدول المصممين القديم (designers / days)
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- 1) الإعدادات (يضبطها الأدمن قبل الإطلاق) ----------
create table if not exists app_settings(
  key text primary key,
  value jsonb not null,
  updated_at timestamptz default now(),
  updated_by uuid
);
insert into app_settings(key,value) values
  ('work_start','"09:00"'),
  ('work_end','"17:00"'),
  ('grace_minutes','0'),
  ('leave_policy','null'),    -- نص السياسة
  ('timezone','"Africa/Cairo"')
on conflict (key) do nothing;

-- ---------- 2) المستخدمون والأدوار ----------
create table if not exists profiles(
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  email text,
  role text not null default 'designer' check (role in ('admin','manager','supervisor','designer')),
  employee_no text,
  job_title text,
  supervisor_id uuid references profiles(id) on delete set null,
  joined_at date default current_date,
  active boolean not null default true,
  avatar_url text,
  created_at timestamptz default now()
);

create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  insert into profiles(id,email,full_name)
  values(new.id,new.email,coalesce(new.raw_user_meta_data->>'full_name',split_part(new.email,'@',1)))
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

-- دوال مساعدة للصلاحيات (security definer لتفادي الـ recursion)
create or replace function app_role() returns text
language sql stable security definer set search_path=public as
$$ select role from profiles where id=auth.uid() and active $$;

create or replace function is_top() returns boolean
language sql stable security definer set search_path=public as
$$ select coalesce(app_role() in ('admin','manager','supervisor'),false) $$; -- المشرف له صلاحية على النظام كله

create or replace function in_my_team(uid uuid) returns boolean
language sql stable security definer set search_path=public as
$$ select exists(select 1 from profiles p where p.id=uid and p.supervisor_id=auth.uid()) and app_role()='supervisor' $$;

create or replace function task_visible(t_designer uuid, t_supervisor uuid) returns boolean
language sql stable security definer set search_path=public as
$$ select app_role() is not null and (is_top() or t_supervisor=auth.uid() or t_designer=auth.uid() or in_my_team(t_designer)) $$;

-- ---------- 3) المشاريع ----------
create table if not exists projects(
  id uuid primary key default gen_random_uuid(),
  name text not null,
  client text,
  description text,
  start_date date,
  due_date date,
  supervisor_id uuid references profiles(id),
  status text not null default 'new' check (status in ('new','active','paused','completed','archived')),
  created_by uuid references profiles(id) default auth.uid(),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create table if not exists project_members(
  project_id uuid references projects(id) on delete cascade,
  user_id uuid references profiles(id) on delete cascade,
  primary key(project_id,user_id)
);
create or replace function is_project_member(pid uuid) returns boolean
language sql stable security definer set search_path=public as
$$ select exists(select 1 from project_members where project_id=pid and user_id=auth.uid()) $$;
create or replace function is_project_supervisor(pid uuid) returns boolean
language sql stable security definer set search_path=public as
$$ select exists(select 1 from projects where id=pid and supervisor_id=auth.uid()) $$;

-- ---------- 4) المهام ----------
create table if not exists tasks(
  id uuid primary key default gen_random_uuid(),
  task_no bigint generated always as identity,
  title text not null,
  description text,
  project_id uuid references projects(id) on delete set null,
  client text,
  designer_id uuid references profiles(id),
  supervisor_id uuid references profiles(id),
  start_date date,
  due_date timestamptz,
  due_reason text,
  priority text default 'normal' check (priority in ('low','normal','high','urgent')),
  complexity int default 1 check (complexity between 1 and 5),
  est_hours numeric,
  progress int not null default 0 check (progress between 0 and 100),
  status text not null default 'new' check (status in ('new','in_progress','review','revision_required','approved','completed','cancelled')),
  created_by uuid default auth.uid(),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index if not exists tasks_designer_idx on tasks(designer_id);
create index if not exists tasks_supervisor_idx on tasks(supervisor_id);
create index if not exists tasks_status_idx on tasks(status);
create index if not exists tasks_due_idx on tasks(due_date);

create table if not exists task_status_history(
  id bigint generated always as identity primary key,
  task_id uuid references tasks(id) on delete cascade,
  from_status text, to_status text,
  changed_by uuid, reason text,
  at timestamptz default now()
);
create table if not exists task_comments(
  id uuid primary key default gen_random_uuid(),
  task_id uuid references tasks(id) on delete cascade,
  version_id uuid,
  author_id uuid default auth.uid(),
  body text not null,
  created_at timestamptz default now()
);
create table if not exists daily_updates(
  id uuid primary key default gen_random_uuid(),
  task_id uuid references tasks(id) on delete cascade,
  user_id uuid default auth.uid(),
  progress int check (progress between 0 and 100),
  note text,
  created_at timestamptz default now()
);

-- نسخ التصميمات: ملفات لا تُستبدل ولا تُحذف أبدًا (لا policy للتعديل أو الحذف)
create table if not exists design_versions(
  id uuid primary key default gen_random_uuid(),
  task_id uuid references tasks(id) on delete cascade,
  version int not null,
  file_path text not null,
  file_name text,
  file_size bigint,
  mime text,
  note text,
  uploaded_by uuid default auth.uid(),
  created_at timestamptz default now(),
  unique(task_id,version)
);
create or replace function design_versions_number() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  select coalesce(max(version),0)+1 into new.version from design_versions where task_id=new.task_id;
  new.uploaded_by := auth.uid();
  return new;
end $$;
drop trigger if exists design_versions_number_t on design_versions;
create trigger design_versions_number_t before insert on design_versions
  for each row execute function design_versions_number();

create table if not exists reviews(
  id uuid primary key default gen_random_uuid(),
  task_id uuid references tasks(id) on delete cascade,
  version_id uuid references design_versions(id),
  reviewer_id uuid,
  decision text not null check (decision in ('approved','revision')),
  notes text,
  at timestamptz default now()
);

-- ---------- 5) الحضور والانصراف ----------
create table if not exists attendance(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  day date not null,
  check_in timestamptz,
  check_out timestamptz,
  status text not null default 'present' check (status in ('present','late','absent','leave')),
  minutes_late int not null default 0,
  created_at timestamptz default now(),
  unique(user_id,day)
);
create table if not exists attendance_edits(
  id bigint generated always as identity primary key,
  user_id uuid, day date,
  old_check_in timestamptz, old_check_out timestamptz,
  new_check_in timestamptz, new_check_out timestamptz,
  reason text not null,
  edited_by uuid,
  at timestamptz default now()
);
create table if not exists leave_requests(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references profiles(id),
  from_date date not null, to_date date not null,
  type text, reason text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  decided_by uuid, decided_at timestamptz,
  created_at timestamptz default now()
);

-- ---------- 6) الإشعارات وسجل النشاط ----------
create table if not exists notifications(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  type text, title text, body text,
  task_id uuid,
  is_read boolean not null default false,
  created_at timestamptz default now()
);
create table if not exists activity_logs(
  id bigint generated always as identity primary key,
  actor uuid, action text not null, entity text, entity_id uuid,
  details jsonb, at timestamptz default now()
);

-- ---------- 7) Triggers: قواعد العمل على الخادم ----------
create or replace function notify(p_user uuid,p_type text,p_title text,p_body text,p_task uuid) returns void
language sql security definer set search_path=public as
$$ insert into notifications(user_id,type,title,body,task_id) values(p_user,p_type,p_title,p_body,p_task) $$;
revoke all on function notify(uuid,text,text,text,uuid) from public,anon,authenticated;

create or replace function guard_profile() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is not null and coalesce(app_role(),'')<>'admin' then
    new.role:=old.role; new.active:=old.active; new.supervisor_id:=old.supervisor_id;
    new.employee_no:=old.employee_no; new.email:=old.email; new.joined_at:=old.joined_at;
  end if;
  return new;
end $$;
drop trigger if exists guard_profile_t on profiles;
create trigger guard_profile_t before update on profiles for each row execute function guard_profile();

create or replace function tasks_guard() returns trigger
language plpgsql security definer set search_path=public as $$
declare r text := app_role();
begin
  new.updated_at := now();
  if auth.uid() is null then return new; end if;               -- SQL editor / service
  if r is null then raise exception 'الحساب غير نشط'; end if;
  if tg_op='INSERT' then
    if r='designer' then raise exception 'غير مصرح بإنشاء المهام'; end if;
    if r='supervisor' then
      new.supervisor_id := auth.uid();
    end if;
    new.status:='new'; new.progress:=0; new.created_by:=auth.uid();
    return new;
  end if;
  if r='designer' then
    -- المصمم يغيّر الحالة (جارية / تم) ونسبة الإنجاز فقط
    new.title:=old.title; new.description:=old.description; new.project_id:=old.project_id; new.client:=old.client;
    new.designer_id:=old.designer_id; new.supervisor_id:=old.supervisor_id; new.start_date:=old.start_date;
    new.due_date:=old.due_date; new.due_reason:=old.due_reason; new.priority:=old.priority;
    new.complexity:=old.complexity; new.est_hours:=old.est_hours; new.created_by:=old.created_by;
    if new.status<>old.status and not (old.status in ('new','in_progress') and new.status in ('in_progress','completed')) then
      raise exception 'انتقال الحالة غير مسموح للمصمم';
    end if;
    if old.status in ('completed','cancelled') then new.status:=old.status; new.progress:=old.progress; end if;
  end if;
  if new.status='completed' then new.progress:=100; end if;   -- المشرف يعدّل أي شيء بلا قيود
  return new;
end $$;
drop trigger if exists tasks_guard_t on tasks;
create trigger tasks_guard_t before insert or update on tasks for each row execute function tasks_guard();

create or replace function tasks_after() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  if tg_op='INSERT' then
    insert into activity_logs(actor,action,entity,entity_id,details)
      values(auth.uid(),'task_created','task',new.id,jsonb_build_object('title',new.title,'designer',new.designer_id));
    if new.designer_id is not null then perform notify(new.designer_id,'task_assigned','مهمة جديدة',new.title,new.id); end if;
  else
    if new.status<>old.status then
      insert into task_status_history(task_id,from_status,to_status,changed_by) values(new.id,old.status,new.status,auth.uid());
      insert into activity_logs(actor,action,entity,entity_id,details)
        values(auth.uid(),'task_status','task',new.id,jsonb_build_object('from',old.status,'to',new.status));
      if new.status='review' and new.supervisor_id is not null then
        perform notify(new.supervisor_id,'review_requested','تصميم للمراجعة',new.title,new.id);
      elsif new.status in ('approved','revision_required') and new.designer_id is not null then
        perform notify(new.designer_id,'review_'||new.status,case when new.status='approved' then 'تم اعتماد التصميم' else 'مطلوب تعديلات' end,new.title,new.id);
      end if;
    end if;
    if new.designer_id is distinct from old.designer_id and new.designer_id is not null then
      perform notify(new.designer_id,'task_assigned','مهمة جديدة',new.title,new.id);
    end if;
    if new.due_date is distinct from old.due_date and new.designer_id is not null then
      perform notify(new.designer_id,'due_changed','تغيّر موعد التسليم',new.title,new.id);
      insert into activity_logs(actor,action,entity,entity_id,details)
        values(auth.uid(),'due_changed','task',new.id,jsonb_build_object('from',old.due_date,'to',new.due_date,'reason',new.due_reason));
    end if;
  end if;
  return null;
end $$;
drop trigger if exists tasks_after_t on tasks;
create trigger tasks_after_t after insert or update on tasks for each row execute function tasks_after();

create or replace function daily_update_apply() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  if new.progress is not null then
    update tasks set progress=new.progress,
      status=case when status='new' and new.progress>0 then 'in_progress' else status end
    where id=new.task_id and designer_id=new.user_id;
  end if;
  return null;
end $$;
drop trigger if exists daily_update_apply_t on daily_updates;
create trigger daily_update_apply_t after insert on daily_updates for each row execute function daily_update_apply();

-- ---------- 8) دوال RPC: المراجعة والحضور ----------
create or replace function review_task(p_task uuid,p_decision text,p_notes text default null) returns void
language plpgsql security definer set search_path=public as $$
declare t tasks; r text:=app_role(); v uuid;
begin
  if r not in ('admin','manager','supervisor') then raise exception 'غير مصرح'; end if;
  select * into t from tasks where id=p_task;
  if not found then raise exception 'المهمة غير موجودة'; end if;
  if not (r in ('admin','manager') or t.supervisor_id=auth.uid() or in_my_team(t.designer_id)) then raise exception 'غير مصرح'; end if;
  if t.designer_id=auth.uid() then raise exception 'لا يمكنك مراجعة عملك'; end if;
  if t.status<>'review' then raise exception 'المهمة ليست في المراجعة'; end if;
  if p_decision not in ('approved','revision') then raise exception 'قرار غير صحيح'; end if;
  if p_decision='revision' and coalesce(trim(p_notes),'')='' then raise exception 'اكتب ملاحظات التعديل'; end if;
  select id into v from design_versions where task_id=p_task order by version desc limit 1;
  insert into reviews(task_id,version_id,reviewer_id,decision,notes) values(p_task,v,auth.uid(),p_decision,p_notes);
  perform set_config('app.in_review','1',true);
  update tasks set status=case when p_decision='approved' then 'approved' else 'revision_required' end,
                   progress=case when p_decision='approved' then 100 else progress end
  where id=p_task;
  perform set_config('app.in_review','0',true);
end $$;

create or replace function check_in() returns attendance
language plpgsql security definer set search_path=public as $$
declare tz text; d date; ws text; gr int; local_t time; late int:=0; row attendance;
begin
  if app_role() is null then raise exception 'الحساب غير نشط'; end if;
  select value #>> '{}' into tz from app_settings where key='timezone';
  d := (now() at time zone coalesce(tz,'UTC'))::date;
  local_t := (now() at time zone coalesce(tz,'UTC'))::time;
  select value #>> '{}' into ws from app_settings where key='work_start';
  select coalesce((value #>> '{}')::int,0) into gr from app_settings where key='grace_minutes';
  if ws is not null and ws<>'' then
    late := greatest(0, floor(extract(epoch from (local_t - (ws::time + make_interval(mins=>coalesce(gr,0)))))/60)::int);
  end if;
  insert into attendance(user_id,day,check_in,status,minutes_late)
    values(auth.uid(),d,now(),case when late>0 then 'late' else 'present' end,late)
  on conflict (user_id,day) do nothing;          -- يمنع تكرار التسجيل
  select * into row from attendance where user_id=auth.uid() and day=d;
  return row;
end $$;

create or replace function check_out() returns attendance
language plpgsql security definer set search_path=public as $$
declare tz text; d date; row attendance;
begin
  select value #>> '{}' into tz from app_settings where key='timezone';
  d := (now() at time zone coalesce(tz,'UTC'))::date;
  update attendance set check_out=now()
    where user_id=auth.uid() and day=d and check_in is not null and check_out is null;
  select * into row from attendance where user_id=auth.uid() and day=d;
  return row;
end $$;

create or replace function edit_attendance(p_user uuid,p_day date,p_in timestamptz,p_out timestamptz,p_reason text) returns void
language plpgsql security definer set search_path=public as $$
declare o attendance; r text:=app_role();
begin
  if r not in ('admin','manager','supervisor') then raise exception 'غير مصرح'; end if;
  if r='supervisor' and not in_my_team(p_user) then raise exception 'المصمم ليس ضمن فريقك'; end if;
  if coalesce(trim(p_reason),'')='' then raise exception 'سبب التعديل مطلوب'; end if;
  select * into o from attendance where user_id=p_user and day=p_day;
  insert into attendance_edits(user_id,day,old_check_in,old_check_out,new_check_in,new_check_out,reason,edited_by)
    values(p_user,p_day,o.check_in,o.check_out,p_in,p_out,p_reason,auth.uid());
  insert into attendance(user_id,day,check_in,check_out) values(p_user,p_day,p_in,p_out)
    on conflict (user_id,day) do update set check_in=excluded.check_in, check_out=excluded.check_out;
  insert into activity_logs(actor,action,entity,details)
    values(auth.uid(),'attendance_edit','attendance',jsonb_build_object('user',p_user,'day',p_day,'reason',p_reason));
end $$;

revoke all on function review_task(uuid,text,text), check_in(), check_out(), edit_attendance(uuid,date,timestamptz,timestamptz,text) from public,anon;
grant execute on function review_task(uuid,text,text), check_in(), check_out(), edit_attendance(uuid,date,timestamptz,timestamptz,text) to authenticated;

-- ---------- 9) تأمين الجداول (Row Level Security) ----------
do $$ declare r record; begin
  for r in select policyname,tablename from pg_policies where schemaname='public' and tablename in
    ('app_settings','profiles','projects','project_members','tasks','task_status_history','task_comments','daily_updates',
     'design_versions','reviews','attendance','attendance_edits','leave_requests','notifications','activity_logs')
  loop execute format('drop policy %I on public.%I',r.policyname,r.tablename); end loop;
end $$;

alter table app_settings        enable row level security;
alter table profiles            enable row level security;
alter table projects            enable row level security;
alter table project_members     enable row level security;
alter table tasks               enable row level security;
alter table task_status_history enable row level security;
alter table task_comments       enable row level security;
alter table daily_updates       enable row level security;
alter table design_versions     enable row level security;
alter table reviews             enable row level security;
alter table attendance          enable row level security;
alter table attendance_edits    enable row level security;
alter table leave_requests      enable row level security;
alter table notifications       enable row level security;
alter table activity_logs       enable row level security;

-- الإعدادات: الكل يقرأ، الأدمن فقط يعدّل (مواعيد الدوام والسماحية)
create policy settings_read  on app_settings for select to authenticated using (true);
create policy settings_write on app_settings for all to authenticated using (is_top()) with check (is_top());

-- الحسابات
create policy profiles_read on profiles for select to authenticated using (
  id=auth.uid() or is_top() or role in ('admin','manager','supervisor') or (app_role()='supervisor' and supervisor_id=auth.uid()));
create policy profiles_update on profiles for update to authenticated
  using (id=auth.uid() or app_role()='admin') with check (id=auth.uid() or app_role()='admin');

-- المشاريع
create policy projects_read   on projects for select to authenticated using (is_top() or supervisor_id=auth.uid() or is_project_member(id));
create policy projects_insert on projects for insert to authenticated with check (is_top());
create policy projects_update on projects for update to authenticated using (is_top()) with check (is_top());
create policy pm_read  on project_members for select to authenticated using (is_top() or user_id=auth.uid() or is_project_supervisor(project_id));
create policy pm_write on project_members for all to authenticated using (is_top()) with check (is_top());

-- المهام (لا حذف: الإلغاء حالة)
create policy tasks_read   on tasks for select to authenticated using (task_visible(designer_id,supervisor_id));
create policy tasks_insert on tasks for insert to authenticated with check (app_role() in ('admin','manager','supervisor'));
create policy tasks_update on tasks for update to authenticated using (task_visible(designer_id,supervisor_id)) with check (task_visible(designer_id,supervisor_id));

create policy history_read on task_status_history for select to authenticated using (exists(select 1 from tasks t where t.id=task_id));
create policy comments_read   on task_comments for select to authenticated using (exists(select 1 from tasks t where t.id=task_id));
create policy comments_insert on task_comments for insert to authenticated
  with check (author_id=auth.uid() and exists(select 1 from tasks t where t.id=task_id));
create policy du_read   on daily_updates for select to authenticated using (exists(select 1 from tasks t where t.id=task_id));
create policy du_insert on daily_updates for insert to authenticated
  with check (user_id=auth.uid() and exists(select 1 from tasks t where t.id=task_id and (t.designer_id=auth.uid() or app_role() in ('admin','manager','supervisor'))));

-- نسخ التصميمات: قراءة وإضافة فقط (لا تعديل ولا حذف)
create policy dv_read   on design_versions for select to authenticated using (exists(select 1 from tasks t where t.id=task_id));
create policy dv_insert on design_versions for insert to authenticated with check (
  exists(select 1 from tasks t where t.id=task_id and t.status not in ('approved','completed','cancelled')
         and (t.designer_id=auth.uid() or is_top() or t.supervisor_id=auth.uid() or in_my_team(t.designer_id))));
create policy reviews_read on reviews for select to authenticated using (exists(select 1 from tasks t where t.id=task_id));

-- الحضور: قراءة فقط، والتسجيل عبر check_in/check_out من الخادم
create policy att_read on attendance for select to authenticated using (user_id=auth.uid() or is_top() or in_my_team(user_id));
create policy att_edits_read on attendance_edits for select to authenticated using (is_top() or user_id=auth.uid() or in_my_team(user_id));
create policy leave_read   on leave_requests for select to authenticated using (user_id=auth.uid() or is_top() or in_my_team(user_id));
create policy leave_insert on leave_requests for insert to authenticated with check (user_id=auth.uid() and status='pending');
create policy leave_update on leave_requests for update to authenticated
  using (is_top() or in_my_team(user_id)) with check (is_top() or in_my_team(user_id));

-- الإشعارات وسجل النشاط
create policy notif_read   on notifications for select to authenticated using (user_id=auth.uid());
create policy notif_update on notifications for update to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());
revoke update on notifications from authenticated;
grant update(is_read) on notifications to authenticated;
create policy logs_read on activity_logs for select to authenticated using (is_top());

-- عرض المهام مع حساب التأخير تلقائيًا
create or replace view v_tasks with (security_invoker=true) as
  select t.*, (t.due_date < now() and t.status not in ('approved','completed','cancelled')) as is_overdue from tasks t;

create or replace view v_attendance with (security_invoker=true) as
  select a.*, p.full_name,
         round((extract(epoch from (a.check_out-a.check_in))/3600.0)::numeric,2) as worked_hours
  from attendance a join profiles p on p.id=a.user_id;

-- ---------- 10) تخزين الملفات (خاص، بدون استبدال أو حذف) ----------
insert into storage.buckets(id,name,public,file_size_limit)
values('designs','designs',false,52428800)
on conflict (id) do update set public=false, file_size_limit=52428800;

drop policy if exists "designs_read"   on storage.objects;
drop policy if exists "designs_upload" on storage.objects;
create policy "designs_read" on storage.objects for select to authenticated using (
  bucket_id='designs' and exists(select 1 from public.tasks t where t.id::text=(storage.foldername(name))[1]));
create policy "designs_upload" on storage.objects for insert to authenticated with check (
  bucket_id='designs' and exists(select 1 from public.tasks t
    where t.id::text=(storage.foldername(name))[1] and t.status not in ('approved','completed','cancelled')
      and (t.designer_id=auth.uid() or public.is_top() or t.supervisor_id=auth.uid() or public.in_my_team(t.designer_id))));
-- مفيش policy للتعديل أو الحذف، فالنسخ القديمة تفضل محفوظة

update app_settings set value='"09:00"' where key='work_start' and value='null'::jsonb;
update app_settings set value='"17:00"' where key='work_end' and value='null'::jsonb;
update app_settings set value='0' where key='grace_minutes' and value='null'::jsonb;

-- ---------- 11) تعيين الأدمن الأول (غيّري الإيميل لو مختلف) ----------
insert into profiles(id,email,full_name)
  select id,email,split_part(email,'@',1) from auth.users on conflict (id) do nothing;
update profiles set role='admin', full_name=coalesce(nullif(full_name,''),'Admin')
  where email='team4ads1@gmail.com';
