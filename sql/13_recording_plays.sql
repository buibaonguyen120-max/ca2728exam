-- =====================================================================
-- 13 · Recordings: choose how many times students may listen
-- Run ONCE in Supabase SQL Editor (after 12). Safe to run again.
-- Existing recordings keep "1 play", so nothing changes until you raise it.
-- =====================================================================

alter table recordings add column if not exists max_plays int not null default 1;
alter table recordings drop constraint if exists recordings_max_plays_chk;
alter table recordings add constraint recordings_max_plays_chk check (max_plays between 1 and 10);
alter table attempt_recording_plays add column if not exists plays int not null default 1;

-- Teacher: change the limit (by id, or by storage path right after upload)
create or replace function set_recording_max_plays(p_recording uuid default null, p_path text default null, p_max int default 1)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_mentor() then raise exception 'not allowed'; end if;
  update recordings set max_plays = greatest(1, least(coalesce(p_max, 1), 10))
   where owner_id = auth.uid()
     and ((p_recording is not null and id = p_recording)
       or (p_recording is null and p_path is not null and storage_path = p_path));
  if not found then raise exception 'Recording not found'; end if;
end $$;

-- Teacher: limits of a test's recordings
create or replace function list_recording_limits(p_test uuid)
returns table(recording_id uuid, max_plays int) language plpgsql security definer set search_path = public as $$
begin
  if not is_mentor() then raise exception 'not allowed'; end if;
  return query select r.id, r.max_plays from recordings r
   where r.owner_id = auth.uid() and r.id in (select x.id from test_recordings(p_test) x);
end $$;

-- Student: how many plays each recording allows / has used in this attempt
create or replace function my_recording_plays(p_attempt uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_test uuid; v_out jsonb;
begin
  select r.test_id into v_test from attempts a join runs r on r.id = a.run_id
   where a.id = p_attempt and a.student_id = auth.uid();
  if v_test is null then raise exception 'not your attempt'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('recording_id', rc.id, 'max_plays', rc.max_plays, 'plays', coalesce(p.plays, 0))), '[]'::jsonb)
    into v_out
    from recordings rc
    left join attempt_recording_plays p on p.recording_id = rc.id and p.attempt_id = p_attempt
   where rc.id in (select x.id from test_recordings(v_test) x);
  return v_out;
end $$;

-- Student: play a finished recording again (homework / public-link modes only)
create or replace function replay_recording(p_attempt uuid, p_recording uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a attempts%rowtype; v_mode text; rc recordings%rowtype; pl attempt_recording_plays%rowtype; v_now timestamptz := now();
begin
  select * into a from attempts where id = p_attempt and student_id = auth.uid();
  if not found then raise exception 'not your attempt'; end if;
  if a.status <> 'in_progress' then raise exception 'This attempt is already submitted'; end if;
  select mode::text into v_mode from runs where id = a.run_id;
  if v_mode = 'live' then raise exception 'In a live session your teacher controls the recording'; end if;
  select * into rc from recordings where id = p_recording;
  if not found then raise exception 'Recording not found'; end if;
  select * into pl from attempt_recording_plays where attempt_id = p_attempt and recording_id = p_recording for update;
  if not found then raise exception 'Play the recording once first'; end if;
  if exists (select 1 from attempt_recording_plays x join recordings rr on rr.id = x.recording_id
              where x.attempt_id = p_attempt and x.recording_id <> p_recording and x.finished_at is null
                and v_now - x.started_at < make_interval(secs => coalesce(rr.duration_sec, 0))) then
    raise exception 'Another recording is still playing';
  end if;
  if pl.plays >= rc.max_plays then raise exception 'No plays left for this recording'; end if;
  if pl.finished_at is null and pl.started_at + make_interval(secs => coalesce(rc.duration_sec, 0) + 1) > v_now then
    raise exception 'Wait until the recording has finished';
  end if;
  update attempt_recording_plays set started_at = v_now, finished_at = null, plays = plays + 1
   where attempt_id = p_attempt and recording_id = p_recording;
  return jsonb_build_object('started_at', v_now, 'finished', false, 'server_now', now());
end $$;

-- finish_play: a late "finished" from the previous play can no longer end a replay early
create or replace function finish_play(p_attempt uuid, p_recording uuid)
returns void language sql security definer set search_path to 'public' as $f$
  update attempt_recording_plays p set finished_at = coalesce(p.finished_at, now())
    from recordings r
   where r.id = p.recording_id and p.attempt_id = p_attempt and p.recording_id = p_recording
     and now() >= p.started_at + make_interval(secs => greatest(coalesce(r.duration_sec, 0) - 2, 0))
     and exists (select 1 from attempts where id = p_attempt and student_id = auth.uid())
$f$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
