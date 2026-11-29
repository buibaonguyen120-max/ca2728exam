-- =====================================================================
-- 22 · Flashcard study history: every answer in every mode (flip, multiple
--      choice, typing, review) and every Match game, grouped by session,
--      so a teacher can see how and when each student studied.
-- Run ONCE in Supabase SQL Editor (after 18–21). Safe to run again.
-- review_card gets two optional arguments (mode, session); calls with the
-- old two arguments keep working.
-- =====================================================================

create table if not exists study_events (
  id         bigint generated always as identity primary key,
  profile_id uuid not null references profiles(id) on delete cascade,
  deck_id    uuid not null references decks(id) on delete cascade,
  card_id    uuid references deck_cards(id) on delete set null,
  session_id uuid not null,
  mode       text not null check (mode in ('flip', 'mcq', 'typing', 'review', 'match')),
  correct    boolean,
  secs       numeric,
  detail     jsonb,
  at         timestamptz not null default now()
);
create index if not exists study_events_who on study_events(profile_id, deck_id, at desc);
alter table study_events enable row level security;

-- Same rules as file 18, plus an event row for the history.
drop function if exists review_card(uuid, boolean);
create or replace function review_card(p_card uuid, p_correct boolean, p_mode text default null, p_session uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_deck uuid; p card_progress;
begin
  select deck_id into v_deck from deck_cards where id = p_card;
  if v_deck is null or not fc_can_see(v_deck) then raise exception 'not allowed'; end if;
  insert into card_progress (profile_id, card_id) values (auth.uid(), p_card) on conflict do nothing;
  select * into p from card_progress where profile_id = auth.uid() and card_id = p_card for update;
  if p_correct then
    if p.box = 0 or p.due_at <= now() then
      p.box := least(5, p.box + 1);
      p.due_at := now() + fc_wait(p.box);
    end if;
    p.right_n := p.right_n + 1;
  else
    p.box := 1; p.due_at := now() + interval '10 minutes'; p.wrong_n := p.wrong_n + 1;
  end if;
  update card_progress set box = p.box, due_at = p.due_at, right_n = p.right_n, wrong_n = p.wrong_n, last_at = now()
   where profile_id = auth.uid() and card_id = p_card;
  insert into study_events (profile_id, deck_id, card_id, session_id, mode, correct)
  values (auth.uid(), v_deck, p_card, coalesce(p_session, gen_random_uuid()),
          case when p_mode in ('flip', 'mcq', 'typing', 'review') then p_mode else 'flip' end, p_correct);
  return jsonb_build_object('box', p.box, 'due_at', p.due_at);
end $$;

-- One finished Match game
create or replace function log_match(p_deck uuid, p_session uuid, p_secs numeric, p_pairs int, p_wrong int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not fc_can_see(p_deck) then raise exception 'not allowed'; end if;
  insert into study_events (profile_id, deck_id, session_id, mode, secs, detail)
  values (auth.uid(), p_deck, coalesce(p_session, gen_random_uuid()), 'match',
          round(greatest(0, least(coalesce(p_secs, 0), 36000))::numeric, 1),
          jsonb_build_object('pairs', greatest(0, least(coalesce(p_pairs, 0), 50)), 'wrong', greatest(0, least(coalesce(p_wrong, 0), 1000))));
end $$;

-- Teacher: one student's sessions on one deck (newest first, at most 60).
-- Allowed for a teacher of a class the deck is assigned to and the student is in, or for the deck owner.
create or replace function student_deck_history(p_deck uuid, p_student uuid, p_class uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not (exists (select 1 from decks where id = p_deck and owner_id = auth.uid())
          or (p_class is not null and teaches_class(p_class)
              and exists (select 1 from deck_assignments where class_id = p_class and deck_id = p_deck)
              and exists (select 1 from class_students where class_id = p_class and profile_id = p_student))) then
    raise exception 'not allowed';
  end if;
  return coalesce((select jsonb_agg(s order by s->>'started_at' desc) from (
    select jsonb_build_object(
      'session_id', e.session_id,
      'started_at', min(e.at), 'ended_at', max(e.at),
      'modes', (select jsonb_agg(distinct m.mode) from study_events m where m.session_id = e.session_id and m.profile_id = p_student),
      'answers', count(e.card_id),
      'correct', count(*) filter (where e.correct),
      'cards', count(distinct e.card_id),
      'by_mode', (select jsonb_object_agg(x.mode, jsonb_build_object('answers', x.n, 'correct', x.c)) from (
                    select m.mode, count(*) n, count(*) filter (where m.correct) c from study_events m
                     where m.session_id = e.session_id and m.profile_id = p_student and m.card_id is not null group by m.mode) x),
      'match', (select jsonb_agg(jsonb_build_object('secs', m.secs, 'pairs', m.detail->'pairs', 'wrong', m.detail->'wrong') order by m.at)
                  from study_events m where m.session_id = e.session_id and m.profile_id = p_student and m.mode = 'match')) s
      from study_events e
     where e.profile_id = p_student and e.deck_id = p_deck
     group by e.session_id
     order by min(e.at) desc
     limit 60) q), '[]'::jsonb);
end $$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
revoke execute on function class_status(uuid) from authenticated;
revoke execute on function class_deck_status(uuid) from authenticated;
