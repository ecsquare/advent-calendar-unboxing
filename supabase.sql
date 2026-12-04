-- Run once in Supabase: Dashboard -> SQL Editor -> paste -> Run.
-- Everything lives in its own `advent` schema: the Supabase API doesn't expose it, and other
-- apps sharing this database (and their migration tools) never see it. The browser can only
-- call the five public advent_* functions below.

create extension if not exists pgcrypto with schema extensions;
create schema if not exists advent;
revoke all on schema advent from public, anon, authenticated;

create table advent.players (
  id bigint generated always as identity primary key,
  name text not null check (length(trim(name)) between 1 and 40),
  pin_hash text not null,
  created_at timestamptz not null default now()
);
create unique index players_name_key on advent.players (lower(trim(name)));

create table advent.messages (
  id bigint generated always as identity primary key,
  body text not null unique
);

-- Objects hidden behind doors. Rarer = worth more = less likely to drop.
create table advent.items (
  id bigint generated always as identity primary key,
  name text not null unique,
  emoji text not null,
  value int not null check (value > 0),
  rarity text not null check (rarity in ('common', 'uncommon', 'rare', 'epic', 'legendary'))
);

create table advent.openings (
  player_id bigint not null references advent.players on delete cascade,
  day int not null check (day between 1 and 24),
  message_id bigint not null references advent.messages,
  item_id bigint not null references advent.items,
  opened_at timestamptz not null default now(),
  primary key (player_id, day),
  unique (player_id, message_id) -- never the same message twice for one player
);

-- ponytail: year + timezone hardcoded; change both for next December
create function advent.unlocked_through() returns int
language sql stable set search_path = '' as $$
  select greatest(0, least(24, ((now() at time zone 'Europe/Paris')::date - date '2026-11-30')))
$$;

-- Drop weight per rarity: weight 40 is 40x likelier than weight 1.
create function advent.weight(rarity text) returns int
language sql immutable set search_path = '' as $$
  select case rarity when 'common' then 40 when 'uncommon' then 20 when 'rare' then 8 when 'epic' then 3 else 1 end
$$;

create function advent.login(p_name text, p_pin text) returns advent.players
language sql stable set search_path = '' as $$
  select * from advent.players
  where lower(trim(name)) = lower(trim(p_name))
    and pin_hash = extensions.crypt(p_pin, pin_hash)
$$;

-- What one opened door shows: its message and the object found.
create function advent.door(o advent.openings) returns json
language sql stable set search_path = '' as $$
  select json_build_object('message', m.body, 'emoji', i.emoji, 'item', i.name, 'value', i.value, 'rarity', i.rarity)
  from advent.messages m, advent.items i where m.id = o.message_id and i.id = o.item_id
$$;

create function public.advent_join(p_name text, p_pin text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_pin !~ '^\d{4,8}$' then raise exception 'PIN must be 4-8 digits'; end if;
  insert into advent.players (name, pin_hash)
  values (trim(p_name), extensions.crypt(p_pin, extensions.gen_salt('bf')));
exception when unique_violation then
  raise exception 'That name is taken - log in instead';
end $$;

create function public.advent_calendar(p_name text, p_pin text) returns json
language plpgsql security definer set search_path = '' as $$
declare p advent.players;
begin
  p := advent.login(p_name, p_pin);
  if p.id is null then raise exception 'Wrong name or PIN'; end if;
  return json_build_object(
    'name', p.name,
    'unlocked_through', advent.unlocked_through(),
    'opened', coalesce((
      select json_object_agg(o.day, advent.door(o))
      from advent.openings o where o.player_id = p.id), '{}'::json));
end $$;

create function public.advent_open_door(p_name text, p_pin text, p_day int) returns json
language plpgsql security definer set search_path = '' as $$
declare p advent.players; o advent.openings;
begin
  p := advent.login(p_name, p_pin);
  if p.id is null then raise exception 'Wrong name or PIN'; end if;
  if p_day is null or p_day not between 1 and advent.unlocked_through() then
    raise exception 'No peeking! This door is still locked';
  end if;

  select * into o from advent.openings where player_id = p.id and day = p_day;
  if o.day is null then
    insert into advent.openings (player_id, day, message_id, item_id) values (p.id, p_day,
      -- never repeat for this player; among the rest, prefer the least handed-out so far so
      -- coworkers opening the same day get different notes
      (select m.id from advent.messages m
       where not exists (select 1 from advent.openings x where x.player_id = p.id and x.message_id = m.id)
       order by (select count(*) from advent.openings x where x.message_id = m.id), random() limit 1),
      -- weighted pick: smallest -ln(u)/weight wins
      (select i.id from advent.items i order by -ln(1 - random()) / advent.weight(i.rarity) limit 1))
    returning * into o;
  end if;
  return advent.door(o);
end $$;

-- Shared scoreboard, no PIN needed to view.
create function public.advent_leaderboard() returns json
language sql stable security definer set search_path = '' as $$
  select coalesce(json_agg(r order by r.score desc, r.found desc, r.name), '[]'::json) from (
    select p.name, coalesce(sum(i.value), 0)::int as score, count(o.day)::int as found,
           (array_agg(i.emoji order by i.value desc))[1] as best
    from advent.players p
    left join advent.openings o on o.player_id = p.id
    left join advent.items i on i.id = o.item_id
    group by p.id) r
$$;

-- Every object that can be found, with its chance per door (%).
create function public.advent_items() returns json
language sql stable security definer set search_path = '' as $$
  select json_agg(json_build_object('item', name, 'emoji', emoji, 'value', value, 'rarity', rarity,
           'chance', round(100.0 * advent.weight(rarity) / (select sum(advent.weight(rarity)) from advent.items), 1))
         order by value, name)
  from advent.items
$$;

insert into advent.items (name, emoji, value, rarity) values
  ('Fuzzy Sock', '🧦', 5, 'common'),
  ('Gingerbread Cookie', '🍪', 5, 'common'),
  ('Candy Cane', '🍬', 8, 'common'),
  ('Cozy Mitten', '🧤', 8, 'common'),
  ('Little Candle', '🕯️', 10, 'common'),
  ('Hot Cocoa Mug', '☕', 15, 'uncommon'),
  ('Jingle Bell', '🔔', 20, 'uncommon'),
  ('Knitted Scarf', '🧣', 20, 'uncommon'),
  ('Snow Globe', '🔮', 25, 'uncommon'),
  ('Mini Christmas Tree', '🎄', 40, 'rare'),
  ('Reindeer Figurine', '🦌', 50, 'rare'),
  ('Wooden Sled', '🛷', 60, 'rare'),
  ('Elf Crown', '👑', 100, 'epic'),
  ('Ice Crystal', '💎', 150, 'epic'),
  ('Santa''s Hat', '🎅', 300, 'legendary'),
  ('The Christmas Star', '🌟', 500, 'legendary');

insert into advent.messages (body) values
  ('You are the reason the coffee machine has hope. Have a great day!'),
  ('Fun fact: you are 100% more awesome than this chocolate. And this chocolate is pretty awesome.'),
  ('Your next meeting has been mentally cancelled. Enjoy the 30 minutes of peace.'),
  ('Somebody here thinks you are brilliant. Spoiler: it''s everybody.'),
  ('Today''s forecast: 90% chance of you crushing it.'),
  ('This chocolate contains zero calories if eaten during a standup.'),
  ('You have unlocked: one free "I''ll look into it" with no follow-up required.'),
  ('Reminder: the bug was never your fault. Probably.'),
  ('Go compliment a coworker today. Then come back and take credit for being nice.'),
  ('You are officially excused from replying-all for 24 hours.'),
  ('Elves report that your desk is the coziest in the building.'),
  ('A wise person once said: "Ship it." That wise person was you, tomorrow.'),
  ('You make Mondays feel like Thursdays.'),
  ('Your inbox is jealous of how calm you look today.'),
  ('Santa checked the commit history. You''re on the nice list.'),
  ('Challenge: high-five the next person who says "synergy".'),
  ('Today you are allowed one extra biscuit. Doctor''s orders (the doctor is a snowman).'),
  ('If you were a variable, you''d be a constant source of joy.'),
  ('Rudolph has asked to borrow your glow for tonight.'),
  ('You are the human equivalent of a green CI pipeline.'),
  ('Treat yourself: take the long way back from the kitchen.'),
  ('Secret mission: make someone laugh before lunch.'),
  ('This chocolate was hand-delivered by a very tired reindeer. Please clap.'),
  ('Your password is strong, and so is your vibe.'),
  ('Plot twist: the real chocolate was the colleagues we made along the way.'),
  ('You''re doing better than you think. Way better.'),
  ('A tiny elf just updated your status to "legendary".'),
  ('Today''s word is "cozy". Use it in a meeting, unprompted.'),
  ('Even the snow is falling for you.'),
  ('You have been promoted to Chief Chocolate Officer for the day.'),
  ('Go stretch. Your spine sends its warmest holiday wishes.'),
  ('Your energy today: freshly baked gingerbread.'),
  ('The printer is working today, and it''s because of you.'),
  ('This is your sign to finally drink that glass of water.'),
  ('You''ve been gifted one guilt-free "let''s take this offline".'),
  ('Ho ho ho! (That''s Santa for "you''re great".)'),
  ('Somewhere, a spreadsheet is perfectly formatted in your honour.'),
  ('Warning: this chocolate may cause spontaneous smiling.'),
  ('You light up the office more than the Christmas tree does.'),
  ('Last tip from the elves: rest well this holiday, you earned it.');

-- More notes, so 24 doors x many coworkers rarely overlap.
insert into advent.messages (body) values
  ('Your to-do list just looked at you and decided to do itself. Just kidding. But you deserve that.'),
  ('Someone in this office laughs at your jokes on the inside. Many someones.'),
  ('Today''s mission, should you choose to accept it: take a real lunch break.'),
  ('You bring the same energy as the first sip of hot chocolate on a cold morning.'),
  ('This note certifies that you are 100% elf-approved.'),
  ('Rumour has it your calendar has a free slot today. Guard it with your life.'),
  ('The snowman outside asked about you. He says hi.'),
  ('If kindness were a KPI, you''d be off the charts.'),
  ('Your keyboard would like to thank you for all the hard work. It''s tired too.'),
  ('Fact: chocolate eaten at your desk tastes 12% better. Science, probably.'),
  ('Go on, put on the festive playlist. Nobody will judge (much).'),
  ('You are the plot twist this year needed.'),
  ('Small reminder: you''ve achieved a lot this year. Like, a lot.'),
  ('The elves held a vote. You won "Most Likely to Brighten a Meeting".'),
  ('Your vibe today: cinnamon roll fresh out of the oven.'),
  ('Permission granted to wear your coziest jumper tomorrow.'),
  ('Today you are allowed to say "per my last email" with a smile.'),
  ('The reindeer union has requested you as their honorary manager.'),
  ('Your patience with the printer is legendary. Truly heroic.'),
  ('A little bird told me you make this place better. The bird is right.'),
  ('Unlock achievement: opened a door before your first coffee.'),
  ('Psst. The best ideas come on walks. Go find one.'),
  ('You have the rare gift of making hard things look easy.'),
  ('This chocolate is a down payment on all the thank-yous you deserve.'),
  ('Your future self is already proud of what you''ll do today.'),
  ('Santa''s naughty list has a typo. Your name was never on it.'),
  ('You''re the human version of a perfectly toasted marshmallow.'),
  ('Today''s fortune: an unexpected compliment is heading your way.'),
  ('Challenge: send one thank-you message to someone who helped you this year.'),
  ('The office plants grow faster when you walk by. Coincidence? We think not.'),
  ('You''re proof that great teammates exist outside of movies.'),
  ('Even Rudolph would ask you for directions.'),
  ('Rest is productive too. The elves said so, and they work a lot.'),
  ('Hot take: you deserve a second chocolate. Sadly, this door only had one.'),
  ('You make "let''s hop on a quick call" sound fun. Impressive.'),
  ('Your laugh is officially a protected office landmark.'),
  ('It''s okay to close the laptop on time today. We''ll still be here.'),
  ('Somewhere, a spreadsheet is singing carols in your honour.'),
  ('The gingerbread people voted you their favourite human.'),
  ('A secret elf is watching your progress. They are very impressed.'),
  ('You''ve unlocked: one free "it''s Friday somewhere" excuse.'),
  ('Look at you, opening doors and opportunities.'),
  ('Your calm in chaos is a superpower. Use it wisely.'),
  ('There''s a 100% chance someone appreciated you today, even if they forgot to say it.'),
  ('Treat of the day: five minutes of looking out the window, guilt-free.'),
  ('You and this chocolate have something in common: both are a delight.'),
  ('Today''s soundtrack: the jingle of bells and your inbox staying quiet.'),
  ('Remember to hydrate. Hot chocolate counts, emotionally.'),
  ('You are the cozy blanket of this team.'),
  ('A tiny parade of elves marched past your desk last night. They left glitter.'),
  ('Brave move of the day: ask the question everyone else is wondering.'),
  ('If this year was a level, you beat it. Bonus points for style.'),
  ('Your name sounds like a festive cookie flavour. Delicious.'),
  ('The North Pole HR department confirms: you are irreplaceable.'),
  ('This message has been delivered by a slightly lost penguin.'),
  ('You turn "meh" days into "oh, that was nice" days.'),
  ('Go on, take the stairs. Or don''t. You''re doing great either way.'),
  ('Hidden talent alert: you make people feel heard.'),
  ('Every team needs a you. Luckily, we have the original.'),
  ('Today''s weather inside the office: warm, with a chance of good news.'),
  ('You''ve been randomly selected to be wonderful. Oh wait, you already are.'),
  ('A snowflake is unique. So are you. You also melt less.'),
  ('The coffee machine dreams of serving you first.'),
  ('Elf tip: write down three wins from this week. You''ll need more paper.'),
  ('You make collaboration feel like a cozy game night.'),
  ('Today, be the person who brings snacks to the meeting. Legend status awaits.'),
  ('Hey, you. Yes, you. You''re doing amazing.'),
  ('The tree lights flicker a little brighter when you''re around.'),
  ('Unlock: the right to pick the next team lunch spot.'),
  ('Your ideas are like chocolate chips: they make everything better.'),
  ('Today is a great day to finish something small. Victory tastes sweet.'),
  ('You''ve officially earned a "mute notifications for an hour" pass.'),
  ('The elves have rated your teamwork five out of five candy canes.'),
  ('Good things are coming. Some of them are behind future doors.'),
  ('You''re the reason "team" doesn''t feel like a buzzword here.'),
  ('A friendly reminder that your worth isn''t measured in tickets closed.'),
  ('Your desk is now an official stop on Santa''s route.'),
  ('Kindness is contagious, and you''re patient zero.'),
  ('Today''s secret word is "sparkle". Use it in a sentence before 5pm.'),
  ('You''ve got the kind of energy that makes Monday blush.'),
  ('The mistletoe is jealous of how welcome you make people feel.'),
  ('Unlock: a guilt-free afternoon snack. Elves insist.'),
  ('If you were a holiday song, you''d be the one everyone hums all day.'),
  ('Someone is telling a story about how you helped them. True story.'),
  ('Your effort this year did not go unnoticed. Not even a bit.'),
  ('Elf weather report: storms cleared, sunshine in your direction.'),
  ('You are the "you''re on mute" catcher we all need.'),
  ('Take a deep breath. Now another. Okay, back to being brilliant.'),
  ('Today''s challenge: learn one new thing about a coworker.'),
  ('A polar bear just high-fived the air in your honour.'),
  ('You''re the best part of the stand-up. Don''t tell the others.'),
  ('This chocolate comes with a free hug, redeemable from any willing coworker.'),
  ('Your curiosity makes this whole place smarter.'),
  ('The candy cane factory named a stripe after you.'),
  ('Keep going. The best doors are still ahead.'),
  ('You are a walking, talking festive light.'),
  ('Reminder: done is better than perfect. And you''re already close.'),
  ('Your "quick question" never takes just a minute, and we love you for it.'),
  ('The elves checked twice. Still nice.'),
  ('You''ve unlocked: a playlist of your choice in the office today.'),
  ('Every door you open makes the calendar a little happier.'),
  ('Here''s to you: the unsung hero of so many small wins.'),
  ('Your coffee order is now an official North Pole recipe.'),
  ('Somebody needed your help this year, and you showed up. Thank you.'),
  ('Treat yourself to the comfiest chair in the building today.'),
  ('You put the "fun" in "functional requirements".'),
  ('If cheerfulness were snow, you''d cause a blizzard.'),
  ('Sleep well tonight. Tomorrow''s door has a surprise.'),
  ('You''re not just on the nice list. You wrote half of it.'),
  ('Last call from the elves: enjoy every crumb of this one.');
