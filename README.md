# Unbox December

An office advent calendar. Coworkers pick a name and a PIN, open one door a day from December 1 to 24, and find a chocolate, a short note and an object worth points. Everyone shares a leaderboard.

Live: https://advent-calendar-unboxing.vercel.app

## How it works

- **No build step.** The whole frontend is `index.html`. It talks to Supabase with the public publishable key.
- **All game rules live in Postgres.** The `advent_*` functions in `supabase.sql` are the only thing the page can call. The tables sit in a private `advent` schema that the API doesn't expose, so nobody can read or edit them directly.
- **Doors unlock by date.** Door N opens on December N (Europe/Paris time). Missed doors stay open, so players can catch up.
- **Notes don't repeat.** Each door gets one of 150 notes. A player never sees the same note twice, and the least-used notes are picked first, so different players get different notes.
- **Objects are weighted by rarity.** There are 16 objects, from common (Fuzzy Sock, 5 pts) to legendary (Christmas Star, 500 pts). The score is the total value of the objects a player has found.

[`CONTENT.md`](CONTENT.md) lists every note and object.

## Files

| File | What it is |
| --- | --- |
| `index.html` | The game: page, styles and scripts |
| `supabase.sql` | Database setup: tables, notes, objects and API functions |
| `test.sql` | Self-check for the database logic |
| `CONTENT.md` | Read-only list of all notes and objects |

## Set up your own copy

1. Create a Supabase project and run `supabase.sql` in the SQL editor, or with psql:
   ```sh
   psql "$DATABASE_URI" -1 -v ON_ERROR_STOP=1 -f supabase.sql
   ```
2. In `index.html`, replace the project URL and publishable key in `supabase.createClient(...)` with your own (Project Settings → API Keys). The publishable key is meant to be public. Never put the secret key or the database password in the page.
3. Serve the folder locally:
   ```sh
   python3 -m http.server 8080
   ```
4. Deploy by importing the repo in Vercel with the **Other** preset and no build command. No environment variables are needed.

## Test

`test.sql` checks the main rules: duplicate names, wrong PINs, locked doors, no repeated notes, and leaderboard scores. It changes the date function, so **run it only on a throwaway local database, never on the real one**:

```sh
createdb advent_test
psql -d advent_test -v ON_ERROR_STOP=1 -c 'create schema extensions' -f supabase.sql -f test.sql
```

It ends with `ALL CHECKS PASSED`.

## Admin

`supabase.sql` sets up an empty database and can only run once. On a live database, run small SQL changes in the Supabase SQL editor instead, and copy them into `supabase.sql` so the two stay in sync.

- **Add notes:** add new notes without touching the ones players already have. Then add them to `CONTENT.md` too.
  ```sql
  insert into advent.messages (body) values ('Your new note here');
  ```
- **Next December:** change the year, and the timezone if needed:
  ```sql
  create or replace function advent.unlocked_through() returns int
  language sql stable set search_path = '' as $$
    select greatest(0, least(24, ((now() at time zone 'Europe/Paris')::date - date '2027-11-30')))
  $$;
  ```
- **Reset all players:** this deletes everyone and their opened doors.
  ```sql
  delete from advent.players;
  ```
- **Forgotten PIN:** PINs are hashed and can't be recovered. Delete the player so they can join again:
  ```sql
  delete from advent.players where lower(trim(name)) = lower('Name');
  ```
