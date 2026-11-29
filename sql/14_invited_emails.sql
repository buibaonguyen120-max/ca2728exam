-- =====================================================================
-- 14 · Challenges can be limited to invited emails
-- Run ONCE in Supabase SQL Editor (after 13). Safe to run again.
-- Empty list = anyone with the code can join (same as before).
-- Applies to homework and live challenges; public links are unchanged.
-- =====================================================================

alter table runs add column if not exists allowed_emails text[];

-- Teacher sets / clears the list (emails separated by commas, spaces or new lines)
create or replace function set_run_emails(p_run uuid, p_emails text)
returns void language plpgsql security definer set search_path = public as $$
declare v_test uuid; v_mode text;
begin
  select test_id, mode::text into v_test, v_mode from runs where id = p_run;
  if v_test is null or not teaches_test(v_test) then raise exception 'not allowed'; end if;
  if v_mode = 'public' then raise exception 'Public links are open to everyone; use a homework or live challenge'; end if;
  update runs set allowed_emails = (
    select array_agg(distinct e)
      from (select lower(trim(x)) as e from regexp_split_to_table(coalesce(p_emails, ''), '[\s,;]+') x) s
     where e like '%@%')
   where id = p_run;
end $$;

-- join_run: same as before + invited-email check
create or replace function join_run(p_code text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare r runs; a attempts;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into r from runs where join_code = upper(trim(p_code)) and status <> 'ended';
  if r.id is null then raise exception 'wrong or closed code'; end if;
  if is_guest() and r.mode <> 'public' then raise exception 'This one needs a signed-in account'; end if;
  if r.allowed_emails is not null and cardinality(r.allowed_emails) > 0 and not is_mentor() then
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

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;

-- Optional: set the list straight from SQL for one challenge (replace XXXX with its join code)
-- update runs set allowed_emails = array['nhatminhdao1710@gmail.com','trangianhu1172012@gmail.com','buin97002@gmail.com']
--  where join_code = 'XXXX';
