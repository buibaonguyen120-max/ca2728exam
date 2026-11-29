-- =====================================================================
-- 20 · Flashcard decks assigned to classes + class progress on decks.
-- Run ONCE in Supabase SQL Editor (after 18 and 19). Safe to run again.
-- Students of an assigned class see the deck without a code.
-- Replaces fc_can_see and my_decks from file 18.
-- =====================================================================

create table if not exists deck_assignments (
  id          uuid primary key default gen_random_uuid(),
  class_id    uuid not null references classes(id) on delete cascade,
  deck_id     uuid not null references decks(id) on delete cascade,
  note        text,
  due_at      timestamptz,
  assigned_by uuid references profiles(id) on delete set null,
  assigned_at timestamptz not null default now(),
  unique (class_id, deck_id)
);
create index if not exists deck_assignments_deck on deck_assignments(deck_id);
alter table deck_assignments enable row level security;

-- A deck is visible to its owner, to anyone who added it with the code,
-- and to students of a (not archived) class it is assigned to.
create or replace function fc_can_see(p_deck uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from decks d where d.id = p_deck and d.deleted_at is null
                   and (d.owner_id = auth.uid()
                        or exists (select 1 from deck_members m where m.deck_id = d.id and m.profile_id = auth.uid())
                        or exists (select 1 from deck_assignments a
                                     join classes c on c.id = a.class_id and c.archived_at is null
                                     join class_students s on s.class_id = a.class_id and s.profile_id = auth.uid()
                                    where a.deck_id = d.id)));
$$;

create or replace function my_decks()
returns jsonb language sql stable security definer set search_path = public as $$
  with v as (
    select d.*, (d.owner_id = auth.uid()) as mine from decks d where d.deleted_at is null and fc_can_see(d.id)
  ), s as (
    select v.id,
           count(c.id)                                              as n,
           count(*) filter (where p.box >= 1)                       as seen,
           count(*) filter (where p.box >= 3)                       as known,
           count(*) filter (where p.box >= 1 and p.due_at <= now()) as due
      from v left join deck_cards c on c.deck_id = v.id
             left join card_progress p on p.card_id = c.id and p.profile_id = auth.uid()
     group by v.id
  )
  select jsonb_build_object(
    'due', coalesce((select sum(due) from s), 0),
    'decks', coalesce((select jsonb_agg(jsonb_build_object(
        'id', v.id, 'title', v.title, 'description', v.description, 'mine', v.mine,
        'share_code', case when v.mine then v.share_code end,
        'owner', (select full_name from profiles where id = v.owner_id),
        'n', s.n, 'seen', s.seen, 'known', s.known, 'due', s.due, 'updated_at', v.updated_at,
        'classes', (select jsonb_agg(c.name order by c.name) from deck_assignments a join classes c on c.id = a.class_id
                     where a.deck_id = v.id and c.archived_at is null
                       and (v.mine or exists (select 1 from class_students x where x.class_id = c.id and x.profile_id = auth.uid()))))
        order by v.updated_at desc)
      from v join s on s.id = v.id), '[]'::jsonb));
$$;

-- ---------- teacher: assign ----------
create or replace function assign_deck(p_deck uuid, p_classes uuid[], p_note text default null, p_due_at timestamptz default null)
returns int language plpgsql security definer set search_path = public as $$
declare k uuid; n int := 0;
begin
  if not exists (select 1 from decks where id = p_deck and deleted_at is null) or not fc_can_see(p_deck) then raise exception 'not allowed'; end if;
  foreach k in array coalesce(p_classes, '{}') loop
    if not teaches_class(k) then raise exception 'not allowed'; end if;
    insert into deck_assignments (class_id, deck_id, note, due_at, assigned_by)
    values (k, p_deck, nullif(trim(coalesce(p_note, '')), ''), p_due_at, auth.uid())
    on conflict (class_id, deck_id) do update set note = coalesce(excluded.note, deck_assignments.note),
                                                  due_at = coalesce(excluded.due_at, deck_assignments.due_at);
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function unassign_deck(p_deck uuid, p_class uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  delete from deck_assignments where deck_id = p_deck and class_id = p_class;
end $$;

-- Classes a deck is assigned to (only the classes I teach)
create or replace function deck_classes(p_deck uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'due_at', a.due_at, 'note', a.note) order by c.name), '[]'::jsonb)
    from deck_assignments a join classes c on c.id = a.class_id
   where a.deck_id = p_deck and teaches_class(c.id);
$$;

-- ---------- teacher: progress ----------
-- One row per student per deck assigned to the class
create or replace function class_deck_status(p_class uuid)
returns table (deck_id uuid, profile_id uuid, n int, seen int, known int, due int, week int, last_at timestamptz)
language sql stable security definer set search_path = public as $$
  select a.deck_id, s.profile_id,
         (select count(*)::int from deck_cards c where c.deck_id = a.deck_id),
         count(p.card_id) filter (where p.box >= 1)::int,
         count(p.card_id) filter (where p.box >= 3)::int,
         count(p.card_id) filter (where p.box >= 1 and p.due_at <= now())::int,
         count(p.card_id) filter (where p.last_at > now() - interval '7 days')::int,
         max(p.last_at)
    from deck_assignments a
    join class_students s on s.class_id = a.class_id
    left join deck_cards c on c.deck_id = a.deck_id
    left join card_progress p on p.card_id = c.id and p.profile_id = s.profile_id
   where a.class_id = p_class and teaches_class(p_class)
   group by a.deck_id, s.profile_id;
$$;

create or replace function class_decks(p_class uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'assigned_at') desc) from (
    select jsonb_build_object(
      'deck_id', d.id, 'title', d.title, 'note', a.note, 'due_at', a.due_at, 'assigned_at', a.assigned_at,
      'n', (select count(*) from deck_cards c where c.deck_id = d.id),
      'students', (select count(*) from class_students s where s.class_id = p_class),
      'started',  (select count(*) from class_deck_status(p_class) st where st.deck_id = d.id and st.seen > 0),
      'mastered', (select count(*) from class_deck_status(p_class) st where st.deck_id = d.id and st.n > 0 and st.known * 10 >= st.n * 8),
      'active_week', (select count(*) from class_deck_status(p_class) st where st.deck_id = d.id and st.week > 0),
      'avg_known', (select round(avg(case when st.n > 0 then 100.0 * st.known / st.n end), 1) from class_deck_status(p_class) st where st.deck_id = d.id)) x
      from deck_assignments a join decks d on d.id = a.deck_id and d.deleted_at is null
     where a.class_id = p_class) q), '[]'::jsonb);
end $$;

create or replace function class_deck_progress(p_class uuid, p_deck uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not teaches_class(p_class) then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', st.profile_id, 'name', coalesce(p.full_name, 'Student'), 'n', st.n, 'seen', st.seen, 'known', st.known,
      'due', st.due, 'week', st.week, 'last_at', st.last_at)
      order by (st.seen > 0), st.known, p.full_name)
    from class_deck_status(p_class) st join profiles p on p.id = st.profile_id where st.deck_id = p_deck), '[]'::jsonb);
end $$;

-- ---------- student: decks assigned to me ----------
create or replace function my_deck_tasks()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'due_at' nulls last, x->>'assigned_at' desc), '[]'::jsonb) from (
    select distinct on (d.id) jsonb_build_object(
      'deck_id', d.id, 'title', d.title, 'class', c.name, 'note', a.note, 'due_at', a.due_at, 'assigned_at', a.assigned_at,
      'n', (select count(*) from deck_cards k where k.deck_id = d.id),
      'seen', (select count(*) from card_progress p join deck_cards k on k.id = p.card_id where k.deck_id = d.id and p.profile_id = auth.uid() and p.box >= 1),
      'known', (select count(*) from card_progress p join deck_cards k on k.id = p.card_id where k.deck_id = d.id and p.profile_id = auth.uid() and p.box >= 3),
      'due', (select count(*) from card_progress p join deck_cards k on k.id = p.card_id where k.deck_id = d.id and p.profile_id = auth.uid() and p.box >= 1 and p.due_at <= now())) x
      from class_students s
      join classes c on c.id = s.class_id and c.archived_at is null
      join deck_assignments a on a.class_id = c.id
      join decks d on d.id = a.deck_id and d.deleted_at is null
     where s.profile_id = auth.uid()
     order by d.id, a.assigned_at desc) q;
$$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
revoke execute on function class_status(uuid) from authenticated;
revoke execute on function class_deck_status(uuid) from authenticated;
