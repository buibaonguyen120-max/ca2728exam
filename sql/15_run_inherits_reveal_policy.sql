-- =====================================================================
-- 15 · A new challenge now inherits the test's "When can students see answers?"
-- Before: create_run never copied tests.reveal_policy, so every run used the
-- column default and the setting on the test page was ignored.
-- Run ONCE in Supabase SQL Editor (after 14). Safe to run again.
-- =====================================================================

create or replace function create_run(p_test uuid, p_mode run_mode, p_session uuid default null, p_options jsonb default null)
returns runs language plpgsql security definer set search_path to 'public' as $$
declare t tests; r runs; o jsonb := coalesce(p_options, '{}'::jsonb);
begin
  if not teaches_test(p_test) then raise exception 'not allowed'; end if;
  select * into t from tests where id = p_test;
  if p_mode = 'public' and not t.public_link_enabled then
    raise exception 'Turn on "Public link" in the test details first';
  end if;
  if p_session is not null and not exists (select 1 from class_sessions where id = p_session and group_id = t.group_id) then
    raise exception 'session not found';
  end if;
  if jsonb_exists(o, 'time_limit_min') and nullif(o->>'time_limit_min', '') is not null and (o->>'time_limit_min')::int <= 0 then
    raise exception 'The time limit must be more than 0 minutes';
  end if;
  if jsonb_exists(o, 'extra_attempts') and nullif(o->>'extra_attempts', '') is not null and (o->>'extra_attempts')::int < 0 then
    raise exception 'Retries cannot be negative';
  end if;
  if p_mode = 'live' and nullif(o->>'due_at', '') is not null then
    raise exception 'A live challenge has no due date';
  end if;
  if nullif(o->>'due_at', '') is not null and (o->>'due_at')::timestamptz <= now() then
    raise exception 'The due date must be in the future';
  end if;
  insert into runs (test_id, class_session_id, created_by, join_code, mode, status,
                    time_limit_min, extra_attempts, shuffle_in_sections, reveal_policy, snapshot)
  values (p_test, p_session, auth.uid(), gen_join_code(), p_mode,
          case when p_mode = 'live' then 'lobby'::run_status else 'open'::run_status end,
          t.default_time_limit_min, t.default_extra_attempts, t.shuffle_in_sections, t.reveal_policy, build_snapshot(p_test))
  returning * into r;
  if o <> '{}'::jsonb then
    update runs set
      time_limit_min       = case when jsonb_exists(o, 'time_limit_min') then nullif(o->>'time_limit_min', '')::int else time_limit_min end,
      extra_attempts       = case when jsonb_exists(o, 'extra_attempts') then nullif(o->>'extra_attempts', '')::int else extra_attempts end,
      counted_policy       = coalesce(nullif(o->>'counted_policy', '')::counted_policy, counted_policy),
      due_at               = case when jsonb_exists(o, 'due_at') then nullif(o->>'due_at', '')::timestamptz else due_at end,
      reveal_policy        = case when jsonb_exists(o, 'reveal_policy') then nullif(o->>'reveal_policy', '')::reveal_policy else reveal_policy end,
      show_correct_answers = coalesce((o->>'show_correct_answers')::boolean, show_correct_answers),
      shuffle_in_sections  = coalesce((o->>'shuffle_in_sections')::boolean, shuffle_in_sections)
     where id = r.id returning * into r;
  end if;
  return r;
end $$;

-- Existing homework / public-link challenges that still hide answers "until the challenge ends"
-- (a challenge that never ends never shows results). Live challenges are left alone.
update runs set reveal_policy = 'after_submit'
 where reveal_policy = 'after_end' and mode::text <> 'live' and status <> 'ended';

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
