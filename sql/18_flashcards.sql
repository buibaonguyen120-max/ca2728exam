-- =====================================================================
-- 18 · Flashcards: decks of term/definition cards, shared by a 6-letter
--      code, studied with Flashcards / Learn / Match, and reviewed with
--      spaced repetition (Leitner boxes 0-5).
-- Run ONCE in Supabase SQL Editor (after 17). Safe to run again.
-- Tables are locked (RLS on, no policies): everything goes through the
-- SECURITY DEFINER functions below.
-- =====================================================================

create table if not exists decks (
  id          uuid primary key default gen_random_uuid(),
  owner_id    uuid not null references profiles(id) on delete cascade,
  title       text not null check (length(title) between 1 and 200),
  description text,
  share_code  text not null unique,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table if not exists deck_cards (
  id          uuid primary key default gen_random_uuid(),
  deck_id     uuid not null references decks(id) on delete cascade,
  pos         int  not null default 0,
  term        text not null check (length(term) between 1 and 1000),
  definition  text not null check (length(definition) between 1 and 2000),
  example     text check (example is null or length(example) <= 2000),
  created_at  timestamptz not null default now()
);
create index if not exists deck_cards_deck_pos on deck_cards(deck_id, pos);

create table if not exists deck_members (
  deck_id    uuid not null references decks(id) on delete cascade,
  profile_id uuid not null references profiles(id) on delete cascade,
  joined_at  timestamptz not null default now(),
  primary key (deck_id, profile_id)
);

create table if not exists card_progress (
  profile_id uuid not null references profiles(id) on delete cascade,
  card_id    uuid not null references deck_cards(id) on delete cascade,
  box        smallint not null default 0 check (box between 0 and 5),
  due_at     timestamptz not null default now(),
  right_n    int not null default 0,
  wrong_n    int not null default 0,
  starred    boolean not null default false,
  last_at    timestamptz,
  primary key (profile_id, card_id)
);
create index if not exists card_progress_due on card_progress(profile_id, due_at);

alter table decks         enable row level security;
alter table deck_cards    enable row level security;
alter table deck_members  enable row level security;
alter table card_progress enable row level security;

-- ---------- helpers ----------
create or replace function fc_can_see(p_deck uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from decks d where d.id = p_deck and d.deleted_at is null
                   and (d.owner_id = auth.uid()
                        or exists (select 1 from deck_members m where m.deck_id = d.id and m.profile_id = auth.uid())));
$$;

create or replace function fc_new_code()
returns text language plpgsql security definer set search_path = public as $$
declare abc text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; c text; i int;
begin
  loop
    c := '';
    for i in 1..6 loop c := c || substr(abc, 1 + floor(random() * length(abc))::int, 1); end loop;
    exit when not exists (select 1 from decks where share_code = c);
  end loop;
  return c;
end $$;

-- Leitner wait per box: 0 new, 1 → 1 day, 2 → 3 days, 3 → 7 days, 4 → 16 days, 5 → 35 days
create or replace function fc_wait(p_box int)
returns interval language sql immutable as $$
  select (array['0 minutes','1 day','3 days','7 days','16 days','35 days'])[greatest(0, least(5, p_box)) + 1]::interval;
$$;

-- ---------- create / edit / delete ----------
-- p_cards: [{id?, term, definition, example?}] in display order.
-- Cards keep their id (and everyone's progress) when edited; cards left out are removed.
create or replace function save_deck(p_id uuid, p_title text, p_description text, p_cards jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare d decks; v_keep uuid[] := '{}'; c jsonb; n int := 0; v_id uuid;
begin
  if auth.uid() is null or is_guest() then raise exception 'Please sign in to make flashcards'; end if;
  if trim(coalesce(p_title, '')) = '' then raise exception 'Give the deck a title'; end if;
  if jsonb_typeof(p_cards) <> 'array' or jsonb_array_length(p_cards) = 0 then raise exception 'Add at least one card'; end if;
  if jsonb_array_length(p_cards) > 2000 then raise exception 'A deck can have at most 2000 cards'; end if;

  if p_id is null then
    insert into decks (owner_id, title, description, share_code)
    values (auth.uid(), left(trim(p_title), 200), nullif(trim(coalesce(p_description, '')), ''), fc_new_code())
    returning * into d;
  else
    select * into d from decks where id = p_id and deleted_at is null;
    if d.id is null or d.owner_id <> auth.uid() then raise exception 'not allowed'; end if;
    update decks set title = left(trim(p_title), 200), description = nullif(trim(coalesce(p_description, '')), ''),
                     updated_at = now() where id = d.id;
  end if;

  for c in select * from jsonb_array_elements(p_cards) loop
    if trim(coalesce(c->>'term', '')) = '' or trim(coalesce(c->>'definition', '')) = '' then continue; end if;
    n := n + 1; v_id := null;
    if coalesce(c->>'id', '') <> '' then
      update deck_cards set pos = n, term = trim(c->>'term'), definition = trim(c->>'definition'),
                            example = nullif(trim(coalesce(c->>'example', '')), '')
       where id = (c->>'id')::uuid and deck_id = d.id returning id into v_id;
    end if;
    if v_id is null then
      insert into deck_cards (deck_id, pos, term, definition, example)
      values (d.id, n, trim(c->>'term'), trim(c->>'definition'), nullif(trim(coalesce(c->>'example', '')), ''))
      returning id into v_id;
    end if;
    v_keep := v_keep || v_id;
  end loop;
  if n = 0 then raise exception 'Every card needs a term and a definition'; end if;
  delete from deck_cards where deck_id = d.id and not (id = any(v_keep));
  return d.id;
end $$;

create or replace function delete_deck(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update decks set deleted_at = now() where id = p_id and owner_id = auth.uid() and deleted_at is null;
  if not found then raise exception 'not allowed'; end if;
end $$;

-- ---------- join / leave ----------
create or replace function join_deck(p_code text)
returns uuid language plpgsql security definer set search_path = public as $$
declare d decks;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into d from decks where share_code = upper(trim(coalesce(p_code, ''))) and deleted_at is null;
  if d.id is null then raise exception 'No deck has that code'; end if;
  if d.owner_id <> auth.uid() then
    insert into deck_members (deck_id, profile_id) values (d.id, auth.uid()) on conflict do nothing;
  end if;
  return d.id;
end $$;

create or replace function leave_deck(p_id uuid)
returns void language sql security definer set search_path = public as $$
  delete from deck_members where deck_id = p_id and profile_id = auth.uid();
$$;

-- ---------- read ----------
create or replace function my_decks()
returns jsonb language sql stable security definer set search_path = public as $$
  with v as (
    select d.*, (d.owner_id = auth.uid()) as mine
      from decks d
     where d.deleted_at is null
       and (d.owner_id = auth.uid()
            or exists (select 1 from deck_members m where m.deck_id = d.id and m.profile_id = auth.uid()))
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
        'n', s.n, 'seen', s.seen, 'known', s.known, 'due', s.due, 'updated_at', v.updated_at)
        order by v.updated_at desc)
      from v join s on s.id = v.id), '[]'::jsonb));
$$;

create or replace function get_deck(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare d decks;
begin
  if not fc_can_see(p_id) then raise exception 'You do not have this deck. Ask for its code.'; end if;
  select * into d from decks where id = p_id;
  return jsonb_build_object(
    'id', d.id, 'title', d.title, 'description', d.description, 'mine', d.owner_id = auth.uid(),
    'share_code', case when d.owner_id = auth.uid() then d.share_code end,
    'owner', (select full_name from profiles where id = d.owner_id),
    'server_now', now(),
    'cards', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'term', c.term, 'definition', c.definition, 'example', c.example,
        'box', coalesce(p.box, 0), 'seen', coalesce(p.box, 0) >= 1, 'due_at', p.due_at,
        'starred', coalesce(p.starred, false)) order by c.pos)
      from deck_cards c left join card_progress p on p.card_id = c.id and p.profile_id = auth.uid()
     where c.deck_id = d.id), '[]'::jsonb));
end $$;

-- Cards due for review across every deck I can see (oldest first)
create or replace function due_cards(p_limit int default 40)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'due_at'), '[]'::jsonb) from (
    select jsonb_build_object('id', c.id, 'term', c.term, 'definition', c.definition, 'example', c.example,
                              'box', p.box, 'due_at', p.due_at, 'starred', p.starred,
                              'deck_id', d.id, 'deck', d.title) as x
      from card_progress p
      join deck_cards c on c.id = p.card_id
      join decks d on d.id = c.deck_id
     where p.profile_id = auth.uid() and p.box >= 1 and p.due_at <= now() and fc_can_see(d.id)
     order by p.due_at
     limit greatest(1, least(coalesce(p_limit, 40), 200))) t;
$$;

-- ---------- study ----------
-- Right answer on a due (or new) card moves it up one box; right answer on a card that
-- is not due yet only counts. Wrong answer sends it back to box 1, due again in 10 minutes.
create or replace function review_card(p_card uuid, p_correct boolean)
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
  return jsonb_build_object('box', p.box, 'due_at', p.due_at);
end $$;

create or replace function star_card(p_card uuid, p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_deck uuid;
begin
  select deck_id into v_deck from deck_cards where id = p_card;
  if v_deck is null or not fc_can_see(v_deck) then raise exception 'not allowed'; end if;
  insert into card_progress (profile_id, card_id, starred) values (auth.uid(), p_card, p_on)
  on conflict (profile_id, card_id) do update set starred = excluded.starred;
end $$;

-- Owner: how far each member has got
create or replace function deck_progress(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from decks where id = p_id and owner_id = auth.uid() and deleted_at is null) then
    raise exception 'not allowed';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'name', coalesce(pr.full_name, 'Student'), 'joined_at', m.joined_at,
      'seen', (select count(*) from card_progress p join deck_cards c on c.id = p.card_id
                where c.deck_id = p_id and p.profile_id = m.profile_id and p.box >= 1),
      'known', (select count(*) from card_progress p join deck_cards c on c.id = p.card_id
                 where c.deck_id = p_id and p.profile_id = m.profile_id and p.box >= 3),
      'last_at', (select max(p.last_at) from card_progress p join deck_cards c on c.id = p.card_id
                   where c.deck_id = p_id and p.profile_id = m.profile_id))
      order by pr.full_name)
    from deck_members m left join profiles pr on pr.id = m.profile_id where m.deck_id = p_id), '[]'::jsonb);
end $$;

revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;
revoke execute on function test_recordings(uuid) from authenticated;
