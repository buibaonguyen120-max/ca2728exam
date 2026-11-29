-- =====================================================================
-- 16 · Fairness fixes found while auditing the exam functions
--  a) Time limit starts when the student presses "Start" (not when they enter the code)
--  b) start_attempt also enforces the invited-email list from file 14
--  c) get_paper tells the page the time limit so the intro screen can explain it
-- Run ONCE in Supabase SQL Editor (after 14). Safe to run again.
-- Attempts already in progress keep their current deadline.
-- =====================================================================

create or replace function start_attempt(p_run uuid)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare r runs; a attempts; used int; dl timestamptz; g_name text; g_mail text;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into r from runs where id = p_run and mode <> 'live' and status = 'open';
  if r.id is null then raise exception 'run is not open'; end if;
  if is_guest() and r.mode <> 'public' then raise exception 'This one needs a signed-in account'; end if;
  if r.allowed_emails is not null and cardinality(r.allowed_emails) > 0 and not is_mentor() then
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

create or replace function begin_attempt(p_attempt uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare a attempts; r runs; dl timestamptz;
begin
  select * into a from attempts where id = p_attempt and student_id = auth.uid() and deleted_at is null;
  if a.id is null then raise exception 'not your attempt'; end if;
  if a.status <> 'in_progress' then raise exception 'attempt already submitted'; end if;
  select * into r from runs where id = a.run_id;
  if a.deadline_at is null and r.mode <> 'live' and r.time_limit_min is not null then
    if r.due_at is not null and r.due_at <= now() then raise exception 'this homework is closed'; end if;
    dl := case when r.due_at is null then now() + make_interval(mins => r.time_limit_min)
               else least(now() + make_interval(mins => r.time_limit_min), r.due_at) end;
    update attempts set deadline_at = dl where id = a.id and deadline_at is null;
  end if;
  select deadline_at into dl from attempts where id = a.id;
  return jsonb_build_object('deadline_at', dl, 'server_now', now());
end $$;

create or replace function get_paper(p_attempt uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare a attempts; r runs; ord uuid[];
begin
  select * into a from attempts where id = p_attempt and student_id = auth.uid() and deleted_at is null;
  if a.id is null then raise exception 'not your attempt'; end if;
  select * into r from runs where id = a.run_id;
  if r.mode = 'live' and r.status <> 'live' then
    return jsonb_build_object('waiting', true, 'run_status', r.status, 'server_now', now());
  end if;
  if a.question_order is null then
    select array_agg(id order by grp_pos, case when r.shuffle_in_sections then random() else pos end)
      into ord
      from (select (q->>'id')::uuid as id, (q->>'pos')::int as pos,
                   min((q->>'pos')::int) over (partition by coalesce(q#>>'{section,id}', q->>'id')) as grp_pos
              from jsonb_array_elements(r.snapshot->'questions') q) x;
    update attempts set question_order = ord where id = a.id;
  else
    ord := a.question_order;
  end if;
  return jsonb_build_object(
    'title', r.snapshot->>'title', 'server_now', now(), 'deadline_at', a.deadline_at,
    'time_limit_min', r.time_limit_min,
    'highlights', a.highlights,
    'questions', (select jsonb_agg(q - 'key' - 'explanation' order by array_position(ord, (q->>'id')::uuid))
                    from jsonb_array_elements(r.snapshot->'questions') q),
    'answers', coalesce((select jsonb_object_agg(question_id, response) from answers
                          where attempt_id = a.id and deleted_at is null), '{}'::jsonb));
end $$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
