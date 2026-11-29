-- =====================================================================
-- 17 · Live room (Kahoot-style): lobby with players, 5-second countdown,
--      guests by name (teacher's choice), results options, leaderboard.
-- Run ONCE in Supabase SQL Editor (after 16). Safe to run again.
-- Replaces get_paper (superset of the file-16 version).
-- =====================================================================

alter table runs add column if not exists allow_guests     boolean not null default false;
alter table runs add column if not exists show_leaderboard boolean not null default false;

-- Teacher presses Start: everyone sees a 5-second countdown, the clock starts after it
create or replace function live_start(p_run uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r runs;
begin
  select * into r from runs where id = p_run;
  if r.id is null or not teaches_test(r.test_id) then raise exception 'not allowed'; end if;
  if r.mode <> 'live' then raise exception 'Only live challenges have a waiting room'; end if;
  if r.status <> 'lobby' then raise exception 'This challenge has already started'; end if;
  update runs set status = 'live', started_at = now() + interval '5 seconds' where id = p_run;
  update attempts
     set deadline_at = case when r.time_limit_min is not null
                            then now() + interval '5 seconds' + make_interval(mins => r.time_limit_min) end
   where run_id = p_run and status = 'in_progress';
end $$;

-- Paper stays hidden until the countdown is over
create or replace function get_paper(p_attempt uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare a attempts; r runs; ord uuid[];
begin
  select * into a from attempts where id = p_attempt and student_id = auth.uid() and deleted_at is null;
  if a.id is null then raise exception 'not your attempt'; end if;
  select * into r from runs where id = a.run_id;
  if r.mode = 'live' and (r.status <> 'live' or r.started_at > now()) then
    return jsonb_build_object('waiting', true, 'run_status', r.status, 'server_now', now(),
                              'starts_at', case when r.status = 'live' then r.started_at end);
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

-- Student waiting room: who is here + countdown
create or replace function live_lobby(p_attempt uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a attempts; r runs;
begin
  select * into a from attempts where id = p_attempt and student_id = auth.uid() and deleted_at is null;
  if a.id is null then raise exception 'not your attempt'; end if;
  select * into r from runs where id = a.run_id;
  return jsonb_build_object(
    'status', r.status, 'server_now', now(), 'title', r.snapshot->>'title',
    'starts_at', case when r.status = 'live' then r.started_at end,
    'players', coalesce((select jsonb_agg(coalesce(nullif(x.guest_name, ''), p.full_name, 'Student') order by x.started_at)
                           from attempts x left join profiles p on p.id = x.student_id
                          where x.run_id = r.id and x.attempt_no = 1 and x.deleted_at is null), '[]'::jsonb));
end $$;

-- Guests join a live challenge with a name (only if the teacher allowed it)
create or replace function join_live_guest(p_code text, p_name text, p_email text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r runs; a attempts; v_name text := left(trim(coalesce(p_name, '')), 40);
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into r from runs where join_code = upper(trim(p_code)) and status <> 'ended';
  if r.id is null then raise exception 'wrong or closed code'; end if;
  if r.mode <> 'live' then raise exception 'NOT_LIVE'; end if;
  if not r.allow_guests then
    raise exception 'This live challenge is for signed-in students. Please sign in with Google.';
  end if;
  if v_name = '' then raise exception 'Please enter your name'; end if;
  select * into a from attempts where run_id = r.id and student_id = auth.uid() and attempt_no = 1;
  if a.id is null then
    insert into attempts (run_id, student_id, deadline_at, guest_name, guest_email)
    values (r.id, auth.uid(),
            case when r.status = 'live' and r.time_limit_min is not null
                 then r.started_at + make_interval(mins => r.time_limit_min) end,
            v_name, nullif(trim(coalesce(p_email, '')), ''))
    returning * into a;
  else
    update attempts set guest_name = v_name where id = a.id returning * into a;
  end if;
  return jsonb_build_object('run_id', r.id, 'mode', r.mode, 'status', r.status,
                            'title', r.snapshot->>'title', 'attempt_id', a.id);
end $$;

-- Teacher: access + results options of a live challenge
create or replace function set_live_options(p_run uuid, p_guests boolean default null, p_leaderboard boolean default null,
                                            p_reveal text default null, p_show_correct boolean default null)
returns void language plpgsql security definer set search_path = public as $$
declare r runs;
begin
  select * into r from runs where id = p_run;
  if r.id is null or not teaches_test(r.test_id) then raise exception 'not allowed'; end if;
  update runs set
    allow_guests         = coalesce(p_guests, allow_guests),
    show_leaderboard     = coalesce(p_leaderboard, show_leaderboard),
    show_correct_answers = coalesce(p_show_correct, show_correct_answers),
    reveal_policy        = case when p_reveal is null then reveal_policy
                                when p_reveal = '' then null else p_reveal::reveal_policy end
  where id = p_run;
end $$;

-- Student: leaderboard (only if the teacher turned it on and the challenge has ended)
create or replace function live_leaderboard(p_attempt uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a attempts; r runs; v jsonb;
begin
  select * into a from attempts where id = p_attempt and student_id = auth.uid() and deleted_at is null;
  if a.id is null then raise exception 'not your attempt'; end if;
  select * into r from runs where id = a.run_id;
  if not r.show_leaderboard or r.status <> 'ended' or a.status = 'in_progress' then
    return jsonb_build_object('hidden', true);
  end if;
  with s as (
    select x.id, coalesce(nullif(x.guest_name, ''), p.full_name, 'Student') as nm,
           coalesce(x.points_earned, (select coalesce(sum(w.points), 0) from answers w where w.attempt_id = x.id and w.deleted_at is null)) as pts,
           greatest(0, extract(epoch from (coalesce(x.submitted_at, now()) - coalesce(r.started_at, x.started_at)))) as secs
      from attempts x left join profiles p on p.id = x.student_id
     where x.run_id = r.id and x.attempt_no = 1 and x.deleted_at is null and x.status <> 'in_progress'
  ), k as (select s.*, rank() over (order by pts desc, secs asc) as rk from s)
  select jsonb_build_object(
    'total', (select count(*) from k),
    'me', (select jsonb_build_object('rank', rk, 'points', pts) from k where id = p_attempt),
    'top', (select coalesce(jsonb_agg(jsonb_build_object('rank', rk, 'name', nm, 'points', pts, 'secs', round(secs), 'me', id = p_attempt) order by rk, nm), '[]'::jsonb)
              from k where rk <= 10 or id = p_attempt))
    into v;
  return v;
end $$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
