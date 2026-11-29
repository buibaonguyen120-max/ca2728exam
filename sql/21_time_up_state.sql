-- =====================================================================
-- 21 · "Time up, not submitted": an attempt still marked in_progress after
--      its deadline (or after the challenge ended) is no longer shown as
--      "in progress" in class views or in the student's list.
-- Run ONCE in Supabase SQL Editor (after 19 and 20). Safe to run again.
-- Only changes how attempts are reported; no data is changed.
-- =====================================================================

-- One row per student per assignment: not_started | in_progress | timed_out | submitted (+ late, best %)
create or replace function class_status(p_class uuid)
returns table (run_id uuid, profile_id uuid, state text, pct numeric, submitted_at timestamptz, late boolean, attempt_id uuid)
language sql stable security definer set search_path = public as $$
  select a.run_id, s.profile_id,
         case when sub.n > 0 then 'submitted'
              when ip.id is not null and (ip.deadline_at < now() or r.status = 'ended') then 'timed_out'
              when ip.id is not null then 'in_progress'
              else 'not_started' end,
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
      select t.id, t.deadline_at from attempts t where t.run_id = a.run_id and t.student_id = s.profile_id and t.deleted_at is null and t.status = 'in_progress'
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
      'timed_out',   (select count(*) from class_status(p_class) st where st.run_id = r.id and st.state = 'timed_out'),
      'late',        (select count(*) from class_status(p_class) st where st.run_id = r.id and st.late),
      'avg',         (select round(avg(st.pct), 1) from class_status(p_class) st where st.run_id = r.id and st.pct is not null)) x
      from assignments a join runs r on r.id = a.run_id where a.class_id = p_class) q), '[]'::jsonb);
end $$;

create or replace function assignment_status(p_class uuid, p_run uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', st.profile_id, 'name', coalesce(p.full_name, 'Student'), 'state', st.state, 'pct', st.pct,
      'submitted_at', st.submitted_at, 'late', st.late, 'attempt_id', st.attempt_id)
      order by case st.state when 'not_started' then 0 when 'timed_out' then 1 when 'in_progress' then 2 else 3 end, p.full_name)
    from class_status(p_class) st join profiles p on p.id = st.profile_id where st.run_id = p_run), '[]'::jsonb);
end $$;

-- Student list: same as file 19, plus state 'timed_out'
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
                    when exists (select 1 from attempts t where t.run_id = r.id and t.student_id = auth.uid() and t.deleted_at is null and t.status = 'in_progress'
                                   and (t.deadline_at < now() or r.status = 'ended')) then 'timed_out'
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

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
revoke execute on function class_status(uuid) from authenticated;
revoke execute on function class_deck_status(uuid) from authenticated;
