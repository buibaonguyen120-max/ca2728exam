-- =====================================================================
-- 19 · Classes: rosters, invites, assigning challenges to classes,
--      who has / has not done each assignment, gradebook.
-- Run ONCE in Supabase SQL Editor (after 18). Safe to run again.
--
-- A class belongs to a teacher group (groups / group_members stay as they
-- are, so import_exam and existing permissions do not change). Students are
-- kept in class_students, NOT in group_members.
-- New tables are locked (RLS on, no policies): use the functions below.
-- Replaces join_run (file 14) and start_attempt (file 16) with one change:
-- students of a class the challenge is assigned to pass the invited-email check.
-- =====================================================================

create table if not exists classes (
  id          uuid primary key default gen_random_uuid(),
  group_id    uuid not null references groups(id) on delete cascade,
  name        text not null check (length(name) between 1 and 120),
  join_code   text not null unique,
  created_by  uuid references profiles(id) on delete set null,
  created_at  timestamptz not null default now(),
  archived_at timestamptz
);

create table if not exists class_students (
  class_id   uuid not null references classes(id) on delete cascade,
  profile_id uuid not null references profiles(id) on delete cascade,
  joined_at  timestamptz not null default now(),
  primary key (class_id, profile_id)
);
create index if not exists class_students_profile on class_students(profile_id);

create table if not exists class_invites (
  class_id   uuid not null references classes(id) on delete cascade,
  email      text not null check (email = lower(email) and email like '%@%'),
  invited_at timestamptz not null default now(),
  primary key (class_id, email)
);
create index if not exists class_invites_email on class_invites(email);

create table if not exists assignments (
  id          uuid primary key default gen_random_uuid(),
  class_id    uuid not null references classes(id) on delete cascade,
  run_id      uuid not null references runs(id) on delete cascade,
  note        text,
  assigned_by uuid references profiles(id) on delete set null,
  assigned_at timestamptz not null default now(),
  unique (class_id, run_id)
);
create index if not exists assignments_run on assignments(run_id);

alter table classes        enable row level security;
alter table class_students enable row level security;
alter table class_invites  enable row level security;
alter table assignments    enable row level security;

-- ---------- helpers ----------
create or replace function teaches_group(p_group uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from group_members where group_id = p_group and profile_id = auth.uid() and member_role = 'teacher')
      or exists (select 1 from profiles where id = auth.uid() and role = 'admin');
$$;

create or replace function teaches_class(p_class uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from classes c where c.id = p_class and teaches_group(c.group_id));
$$;

-- Am I a student of a class this challenge is assigned to?
create or replace function in_assigned_class(p_run uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from assignments a
                   join class_students s on s.class_id = a.class_id and s.profile_id = auth.uid()
                   join classes c on c.id = a.class_id and c.archived_at is null
                  where a.run_id = p_run);
$$;

create or replace function class_new_code()
returns text language plpgsql security definer set search_path = public as $$
declare abc text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; c text; i int;
begin
  loop
    c := '';
    for i in 1..6 loop c := c || substr(abc, 1 + floor(random() * length(abc))::int, 1); end loop;
    exit when not exists (select 1 from classes where join_code = c);
  end loop;
  return c;
end $$;

create or replace function my_email()
returns text language sql stable security definer set search_path = public as $$
  select lower(coalesce(auth.jwt() ->> 'email', (select email from auth.users where id = auth.uid()), ''));
$$;

-- Invites waiting for my email become memberships
create or replace function claim_class_invites()
returns int language plpgsql security definer set search_path = public as $$
declare v_mail text := my_email(); n int := 0;
begin
  if auth.uid() is null or is_guest() or v_mail = '' then return 0; end if;
  insert into class_students (class_id, profile_id)
  select i.class_id, auth.uid() from class_invites i where i.email = v_mail
  on conflict do nothing;
  get diagnostics n = row_count;
  delete from class_invites where email = v_mail;
  return n;
end $$;

-- ---------- teacher: classes ----------
create or replace function create_class(p_name text, p_group uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_g uuid := p_group; v_id uuid;
begin
  if not is_mentor() then raise exception 'not allowed'; end if;
  if trim(coalesce(p_name, '')) = '' then raise exception 'Give the class a name'; end if;
  if v_g is null then
    select group_id into v_g from group_members where profile_id = auth.uid() and member_role = 'teacher' order by group_id limit 1;
  end if;
  if v_g is null or not teaches_group(v_g) then raise exception 'You do not teach any group yet'; end if;
  insert into classes (group_id, name, join_code, created_by)
  values (v_g, left(trim(p_name), 120), class_new_code(), auth.uid()) returning id into v_id;
  return v_id;
end $$;

create or replace function update_class(p_class uuid, p_name text default null, p_archived boolean default null, p_new_code boolean default false)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  if p_name is not null and trim(p_name) = '' then raise exception 'Give the class a name'; end if;
  update classes set
    name        = coalesce(left(trim(p_name), 120), name),
    archived_at = case when p_archived is null then archived_at when p_archived then coalesce(archived_at, now()) else null end,
    join_code   = case when p_new_code then class_new_code() else join_code end
  where id = p_class;
end $$;

-- Teacher: classes I teach (+ counts). Student: classes I am in.
create or replace function my_classes()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'teaching', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'join_code', c.join_code, 'archived', c.archived_at is not null,
        'group_id', c.group_id, 'created_at', c.created_at,
        'students', (select count(*) from class_students s where s.class_id = c.id),
        'invited',  (select count(*) from class_invites i where i.class_id = c.id),
        'assignments', (select count(*) from assignments a where a.class_id = c.id),
        'open', (select count(*) from assignments a join runs r on r.id = a.run_id
                  where a.class_id = c.id and r.status <> 'ended'))
        order by c.archived_at nulls first, c.name)
      from classes c where teaches_group(c.group_id)), '[]'::jsonb),
    'joined', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'joined_at', s.joined_at,
        'teachers', (select string_agg(p.full_name, ', ' order by p.full_name) from group_members m
                       join profiles p on p.id = m.profile_id where m.group_id = c.group_id and m.member_role = 'teacher'))
        order by c.name)
      from class_students s join classes c on c.id = s.class_id
     where s.profile_id = auth.uid() and c.archived_at is null), '[]'::jsonb));
$$;

-- ---------- teacher: roster ----------
create or replace function class_roster(p_class uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c classes;
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  select * into c from classes where id = p_class;
  return jsonb_build_object(
    'id', c.id, 'name', c.name, 'join_code', c.join_code, 'archived', c.archived_at is not null,
    'students', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', coalesce(p.full_name, 'Student'),
        'email', (select email from auth.users u where u.id = p.id), 'joined_at', s.joined_at,
        'done', (select count(distinct a.run_id) from assignments a join attempts t on t.run_id = a.run_id
                  where a.class_id = c.id and t.student_id = p.id and t.status <> 'in_progress' and t.deleted_at is null),
        'last_seen', (select max(t.last_seen_at) from attempts t where t.student_id = p.id))
        order by p.full_name)
      from class_students s join profiles p on p.id = s.profile_id where s.class_id = c.id), '[]'::jsonb),
    'invites', coalesce((select jsonb_agg(i.email order by i.email) from class_invites i where i.class_id = c.id), '[]'::jsonb),
    'assignments', (select count(*) from assignments a where a.class_id = c.id));
end $$;

-- Emails separated by commas, spaces, semicolons or new lines.
-- Someone who has already signed in is added at once; others get an invite that
-- turns into a membership the first time they sign in with that email.
create or replace function invite_students(p_class uuid, p_emails text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text; v_uid uuid; added int := 0; invited int := 0; skipped int := 0;
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  for e in select distinct lower(trim(x)) from regexp_split_to_table(coalesce(p_emails, ''), '[\s,;]+') x loop
    if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      if e <> '' then skipped := skipped + 1; end if;
      continue;
    end if;
    select id into v_uid from auth.users where lower(email) = e limit 1;
    if v_uid is not null and exists (select 1 from profiles where id = v_uid) then
      insert into class_students (class_id, profile_id) values (p_class, v_uid) on conflict do nothing;
      if found then added := added + 1; end if;
    else
      insert into class_invites (class_id, email) values (p_class, e) on conflict do nothing;
      if found then invited := invited + 1; end if;
    end if;
  end loop;
  return jsonb_build_object('added', added, 'invited', invited, 'skipped', skipped);
end $$;

create or replace function remove_student(p_class uuid, p_profile uuid default null, p_email text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  if p_profile is not null then delete from class_students where class_id = p_class and profile_id = p_profile; end if;
  if p_email is not null then delete from class_invites where class_id = p_class and email = lower(trim(p_email)); end if;
end $$;

-- ---------- student: join ----------
create or replace function join_class(p_code text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c classes;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  if is_guest() then raise exception 'Please sign in with Google to join a class'; end if;
  select * into c from classes where join_code = upper(trim(coalesce(p_code, '')));
  if c.id is null or c.archived_at is not null then raise exception 'No class has that code'; end if;
  insert into class_students (class_id, profile_id) values (c.id, auth.uid()) on conflict do nothing;
  return jsonb_build_object('id', c.id, 'name', c.name);
end $$;

-- ---------- teacher: assign ----------
create or replace function assign_run(p_run uuid, p_classes uuid[], p_note text default null)
returns int language plpgsql security definer set search_path = public as $$
declare r runs; k uuid; n int := 0;
begin
  select * into r from runs where id = p_run;
  if r.id is null or not teaches_test(r.test_id) then raise exception 'not allowed'; end if;
  foreach k in array coalesce(p_classes, '{}') loop
    if not teaches_class(k) then raise exception 'not allowed'; end if;
    insert into assignments (class_id, run_id, note, assigned_by)
    values (k, p_run, nullif(trim(coalesce(p_note, '')), ''), auth.uid())
    on conflict (class_id, run_id) do update set note = coalesce(excluded.note, assignments.note);
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function unassign_run(p_run uuid, p_class uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  delete from assignments where run_id = p_run and class_id = p_class;
end $$;

-- Classes a challenge is assigned to (for the challenge page)
create or replace function run_classes(p_run uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r runs;
begin
  select * into r from runs where id = p_run;
  if r.id is null or not teaches_test(r.test_id) then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) order by c.name)
                     from assignments a join classes c on c.id = a.class_id where a.run_id = p_run), '[]'::jsonb);
end $$;

-- ---------- teacher: progress ----------
-- One row per student per assignment: not_started | in_progress | submitted (+ late, best %)
create or replace function class_status(p_class uuid)
returns table (run_id uuid, profile_id uuid, state text, pct numeric, submitted_at timestamptz, late boolean, attempt_id uuid)
language sql stable security definer set search_path = public as $$
  select a.run_id, s.profile_id,
         case when sub.n > 0 then 'submitted' when ip.id is not null then 'in_progress' else 'not_started' end,
         sub.pct, sub.at, coalesce(sub.at > r.due_at, false), coalesce(sub.best_id, ip.id)
    from assignments a
    join runs r on r.id = a.run_id
    join class_students s on s.class_id = a.class_id
    left join lateral (
      select count(*) n, max(t.submitted_at) at,
             round(max(case when t.points_possible > 0 then 100.0 * coalesce(t.points_earned, 0) / t.points_possible end), 1) pct,
             (array_agg(t.id order by case when t.points_possible > 0 then coalesce(t.points_earned, 0) / t.points_possible end desc nulls last))[1] best_id
        from attempts t where t.run_id = a.run_id and t.student_id = s.profile_id and t.deleted_at is null and t.status <> 'in_progress') sub on true
    left join lateral (
      select t.id from attempts t where t.run_id = a.run_id and t.student_id = s.profile_id and t.deleted_at is null and t.status = 'in_progress'
       order by t.started_at desc limit 1) ip on true
   where a.class_id = p_class and teaches_class(p_class);
$$;

create or replace function class_assignments(p_class uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'assigned_at') desc) from (
    select jsonb_build_object(
      'run_id', r.id, 'title', r.snapshot->>'title', 'mode', r.mode, 'status', r.status, 'join_code', r.join_code,
      'due_at', r.due_at, 'note', a.note, 'assigned_at', a.assigned_at,
      'students', (select count(*) from class_students s where s.class_id = p_class),
      'submitted',   (select count(*) from class_status(p_class) st where st.run_id = r.id and st.state = 'submitted'),
      'in_progress', (select count(*) from class_status(p_class) st where st.run_id = r.id and st.state = 'in_progress'),
      'late',        (select count(*) from class_status(p_class) st where st.run_id = r.id and st.late),
      'avg',         (select round(avg(st.pct), 1) from class_status(p_class) st where st.run_id = r.id and st.pct is not null)) x
      from assignments a join runs r on r.id = a.run_id where a.class_id = p_class) q), '[]'::jsonb);
end $$;

-- Who has / has not done one assignment
create or replace function assignment_status(p_class uuid, p_run uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', st.profile_id, 'name', coalesce(p.full_name, 'Student'), 'state', st.state, 'pct', st.pct,
      'submitted_at', st.submitted_at, 'late', st.late, 'attempt_id', st.attempt_id)
      order by case st.state when 'not_started' then 0 when 'in_progress' then 1 else 2 end, p.full_name)
    from class_status(p_class) st join profiles p on p.id = st.profile_id where st.run_id = p_run), '[]'::jsonb);
end $$;

-- Students × assignments (best %), oldest assignment first
create or replace function class_gradebook(p_class uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  return jsonb_build_object(
    'assignments', coalesce((select jsonb_agg(jsonb_build_object('run_id', r.id, 'title', r.snapshot->>'title', 'due_at', r.due_at) order by a.assigned_at)
                               from assignments a join runs r on r.id = a.run_id where a.class_id = p_class), '[]'::jsonb),
    'students', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', coalesce(p.full_name, 'Student'),
        'cells', (select coalesce(jsonb_object_agg(st.run_id, jsonb_build_object('state', st.state, 'pct', st.pct, 'late', st.late)), '{}'::jsonb)
                    from class_status(p_class) st where st.profile_id = p.id))
        order by p.full_name)
      from class_students s join profiles p on p.id = s.profile_id where s.class_id = p_class), '[]'::jsonb));
end $$;

-- ---------- student: what is assigned to me ----------
-- Open work first (soonest due first), then recently closed (last 30 days).
create or replace function my_assignments()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform claim_class_invites();
  return coalesce((select jsonb_agg(x order by (x->>'open')::boolean desc, x->>'due_at' nulls last, x->>'assigned_at' desc) from (
    select distinct on (r.id) jsonb_build_object(
      'run_id', r.id, 'title', r.snapshot->>'title', 'class', c.name, 'mode', r.mode, 'status', r.status,
      'join_code', r.join_code, 'due_at', r.due_at, 'note', a.note, 'assigned_at', a.assigned_at,
      'open', r.status <> 'ended' and (r.due_at is null or r.due_at > now()),
      'state', case when exists (select 1 from attempts t where t.run_id = r.id and t.student_id = auth.uid() and t.deleted_at is null and t.status <> 'in_progress') then 'submitted'
                    when exists (select 1 from attempts t where t.run_id = r.id and t.student_id = auth.uid() and t.deleted_at is null and t.status = 'in_progress') then 'in_progress'
                    else 'not_started' end,
      'attempt_id', (select t.id from attempts t where t.run_id = r.id and t.student_id = auth.uid() and t.deleted_at is null
                      order by (t.status = 'in_progress') desc, t.started_at desc limit 1)) x
      from class_students s
      join classes c on c.id = s.class_id and c.archived_at is null
      join assignments a on a.class_id = c.id
      join runs r on r.id = a.run_id
     where s.profile_id = auth.uid()
       and (r.status <> 'ended' or a.assigned_at > now() - interval '30 days'
            or exists (select 1 from attempts t where t.run_id = r.id and t.student_id = auth.uid() and t.submitted_at > now() - interval '30 days'))
     order by r.id, a.assigned_at desc) q), '[]'::jsonb);
end $$;

-- ---------- join_run / start_attempt: class members pass the invited-email check ----------
create or replace function join_run(p_code text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare r runs; a attempts;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into r from runs where join_code = upper(trim(p_code)) and status <> 'ended';
  if r.id is null then raise exception 'wrong or closed code'; end if;
  if is_guest() and r.mode <> 'public' then raise exception 'This one needs a signed-in account'; end if;
  if r.allowed_emails is not null and cardinality(r.allowed_emails) > 0 and not is_mentor() and not in_assigned_class(r.id) then
    if lower(coalesce(auth.jwt() ->> 'email', '')) <> all (r.allowed_emails) then
      raise exception 'This challenge is only for invited students. Sign in with the email your teacher invited.';
    end if;
  end if;
  if r.due_at is not null and r.due_at <= now() then
    raise exception 'this homework closed on %', to_char(r.due_at, 'YYYY-MM-DD HH24:MI');
  end if;
  if r.mode = 'live' then
    select * into a from attempts where run_id = r.id and student_id = auth.uid() and attempt_no = 1;
    if a.id is null then
      insert into attempts (run_id, student_id, deadline_at)
      values (r.id, auth.uid(),
              case when r.status = 'live' and r.time_limit_min is not null
                   then r.started_at + make_interval(mins => r.time_limit_min) end)
      returning * into a;
    end if;
  end if;
  return jsonb_build_object('run_id', r.id, 'mode', r.mode, 'status', r.status,
                            'title', r.snapshot->>'title', 'attempt_id', a.id);
end $$;

create or replace function start_attempt(p_run uuid)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare r runs; a attempts; used int; dl timestamptz; g_name text; g_mail text;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into r from runs where id = p_run and mode <> 'live' and status = 'open';
  if r.id is null then raise exception 'run is not open'; end if;
  if is_guest() and r.mode <> 'public' then raise exception 'This one needs a signed-in account'; end if;
  if r.allowed_emails is not null and cardinality(r.allowed_emails) > 0 and not is_mentor() and not in_assigned_class(r.id) then
    if lower(coalesce(auth.jwt() ->> 'email', '')) <> all (r.allowed_emails) then
      raise exception 'This challenge is only for invited students. Sign in with the email your teacher invited.';
    end if;
  end if;
  if r.due_at is not null and r.due_at <= now() then raise exception 'this homework is closed'; end if;
  select * into a from attempts where run_id = p_run and student_id = auth.uid()
     and status = 'in_progress' and deleted_at is null;
  if a.id is not null then return a.id; end if;
  select count(*) into used from attempts where run_id = p_run and student_id = auth.uid();
  if r.extra_attempts is not null and used >= r.extra_attempts + 1 then
    raise exception 'no attempts left';
  end if;
  select guest_name, guest_email into g_name, g_mail from attempts
   where run_id = p_run and student_id = auth.uid() and guest_name is not null limit 1;
  -- with a time limit the clock starts later, in begin_attempt()
  dl := case when r.time_limit_min is null then r.due_at else null end;
  insert into attempts (run_id, student_id, attempt_no, deadline_at, guest_name, guest_email)
  values (p_run, auth.uid(), used + 1, dl, g_name, g_mail) returning * into a;
  return a.id;
end $$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
revoke execute on function class_status(uuid) from authenticated;
