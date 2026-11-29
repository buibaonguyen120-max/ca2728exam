-- =====================================================================
-- 12 · Fix: audio upload + imported tests show results right after submit
-- Run ONCE in Supabase SQL Editor (after 11). Safe to run again.
-- =====================================================================

-- 1) Audio bucket: force the settings even if the bucket already existed
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('recordings', 'recordings', false, 52428800, null)
on conflict (id) do update
  set public = false, file_size_limit = 52428800, allowed_mime_types = null;

drop policy if exists rec_upload on storage.objects;
drop policy if exists rec_read   on storage.objects;
drop policy if exists rec_delete on storage.objects;
create policy rec_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'recordings' and is_mentor());
create policy rec_read on storage.objects for select to authenticated
  using (bucket_id = 'recordings');
create policy rec_delete on storage.objects for delete to authenticated
  using (bucket_id = 'recordings' and is_mentor());

-- 2) Imported tests: students (and public-link guests) see results right after submit
update tests set reveal_policy = 'after_submit' where reveal_policy = 'after_end';

-- 3) import_exam: new imports default to "immediately after submit"
create or replace function import_exam(p_exam jsonb, p_time int default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_m uuid := auth.uid(); v_g uuid; v_t uuid; v_p uuid; v_s uuid; v_q uuid;
  p jsonb; s jsonb; q jsonb; pos int := 0; sp int; ps int; miss text[] := '{}';
begin
  if not is_mentor() then raise exception 'not allowed'; end if;
  select group_id into v_g from group_members where profile_id = v_m and member_role = 'teacher' order by group_id limit 1;
  if v_g is null then raise exception 'You do not teach any group yet'; end if;

  for q in select qq.value from jsonb_array_elements(p_exam->'parts') pp,
                                jsonb_array_elements(pp.value->'sections') ss,
                                jsonb_array_elements(ss.value->'questions') qq loop
    if q->'key' is null or q->'key' = 'null'::jsonb then miss := miss || coalesce(q->>'title', '?'); end if;
  end loop;
  if array_length(miss, 1) > 0 then
    raise exception 'Questions without an answer key: %', array_to_string(miss, ', ');
  end if;

  insert into tests (group_id, title, default_time_limit_min, default_extra_attempts, reveal_policy, created_by)
  values (v_g, p_exam->>'title', coalesce(p_time, (p_exam->>'time_limit_min')::int), 0, 'after_submit', v_m)
  returning id into v_t;

  for p in select value from jsonb_array_elements(p_exam->'parts') loop
    insert into parts (group_id, owner_id, title, label, instruction)
    values (v_g, v_m, p->>'title', p->>'label', p->>'instruction') returning id into v_p;
    sp := 0;
    for s in select value from jsonb_array_elements(p->'sections') loop
      sp := sp + 1;
      insert into sections (part_id, title, instruction, passage_md, word_bank, position)
      values (v_p, s->>'title', s->>'instruction',
              coalesce(s->>'passage_md', s->>'passage'),
              case when jsonb_typeof(s->'word_bank') = 'array'
                   then array(select jsonb_array_elements_text(s->'word_bank')) end,
              sp) returning id into v_s;
      ps := 0;
      for q in select value from jsonb_array_elements(s->'questions') loop
        ps := ps + 1; pos := pos + 1;
        insert into questions (owner_id, group_id, part_id, section_id, position, type, skill, title, instruction, points, content)
        values (v_m, v_g, v_p, v_s, ps, (q->>'type')::question_type, (q->>'skill')::skill_t,
                q->>'title', q->>'instruction', (q->>'points')::numeric, q->'content')
        returning id into v_q;
        insert into question_keys (question_id, answer_key) values (v_q, q->'key');
        insert into test_questions (test_id, question_id, position) values (v_t, v_q, pos);
      end loop;
    end loop;
  end loop;
  return v_t;
end $$;

grant execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
