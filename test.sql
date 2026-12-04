-- Self-check against a throwaway Postgres (never run this on the real database):
--   createdb t && psql -d t -v ON_ERROR_STOP=1 -c 'create schema extensions' -f supabase.sql -f test.sql
-- Pins "today" to Dec 4 so the result doesn't depend on the real date.
create or replace function advent.unlocked_through() returns int language sql as 'select 4';

do $$
declare c json; msg text; failed boolean; lb json;
begin
  perform public.advent_join('Ada', '1234');

  begin perform public.advent_join(' ada ', '9999'); failed := false;
  exception when others then failed := true; end;
  assert failed, 'duplicate name (case/space-insensitive) must be rejected';

  begin perform public.advent_calendar('Ada', '0000'); failed := false;
  exception when others then failed := true; end;
  assert failed, 'wrong PIN must be rejected';

  begin perform public.advent_open_door('Ada', '1234', 5); failed := false;
  exception when others then failed := true; end;
  assert failed, 'future door must stay locked';

  msg := public.advent_open_door('Ada', '1234', 2)->>'message';
  assert msg is not null, 'new player can open a door right away';
  assert public.advent_open_door('Ada', '1234', 2)->>'message' = msg, 'reopening a door shows the same message';
  assert (public.advent_open_door('Ada', '1234', 2)->>'value')::int > 0, 'door 2 holds a valued object';
  perform public.advent_open_door('Ada', '1234', 1);
  perform public.advent_open_door('Ada', '1234', 3);
  perform public.advent_open_door('Ada', '1234', 4);
  assert (select count(distinct message_id) from advent.openings) = 4, 'no repeated messages per player';

  c := public.advent_calendar('ada', '1234');
  assert (c->>'unlocked_through')::int = 4, 'calendar state';
  assert c->'opened'->'2'->>'message' = msg, 'calendar returns opened messages';

  perform public.advent_join('Bob', '1111');
  lb := public.advent_leaderboard();
  assert json_array_length(lb) = 2 and lb->0->>'name' = 'Ada', 'leaderboard ranks everyone';
  assert (lb->0->>'score')::int = (select sum(i.value) from advent.openings o join advent.items i on i.id = o.item_id)
    and (lb->0->>'found')::int = 4, 'leaderboard score = sum of found object values';
  assert json_array_length(public.advent_items()) = 16, 'catalog lists every object';
  assert abs((select sum((x->>'chance')::numeric) from json_array_elements(public.advent_items()) x) - 100) < 1, 'chances add up to 100%';
  raise notice 'ALL CHECKS PASSED';
end $$;
