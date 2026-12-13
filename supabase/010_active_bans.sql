-- Applied <date>. Bans worked out in the database: one source of truth for the site, the front desk, emails and Gideon.
-- Same rules as bans() in app.js:
--   red card, or 2+ yellows in one game  = red_games ban + red_fine (fine must be paid before playing again)
--   every yellow_limit-th yellow (games with a single yellow) = yellow_games ban
--   a 'red' suspensions row for the same player and game replaces the automatic length;
--   a 'red' fines row for the same player and game records paid/waived or a different amount;
--   other suspensions and fines are added as they are; an unpaid fine keeps the player out.
-- config.js `discipline` must keep the same numbers (Gideon reads it).

alter table seasons add column if not exists red_games int not null default 1 check (red_games >= 0);
alter table seasons add column if not exists red_fine numeric(6,2) not null default 50 check (red_fine >= 0);
alter table seasons add column if not exists yellow_limit int not null default 3 check (yellow_limit >= 0);  -- 0 = no yellow bans
alter table seasons add column if not exists yellow_games int not null default 1 check (yellow_games >= 0);

create or replace view active_bans as
with s as (select * from seasons where id = current_season()),
pl as (select p.id from players p join teams t on t.id = p.team_id join s on s.id = t.season_id where p.active),
fx as (select f.* from fixtures f join s on s.id = f.season_id),
-- cards per player per game
per as (
  select c.fixture_id, c.player_id, min(c.team_id::text)::uuid as team_id,
         count(*) filter (where c.color = 'yellow') as y, count(*) filter (where c.color = 'red') as r, f.kickoff
  from cards c join fx f on f.id = c.fixture_id
  where c.player_id in (select id from pl)
  group by c.fixture_id, c.player_id, f.kickoff
),
red_over as (   -- latest 'red' suspension row per player+game
  select distinct on (player_id, fixture_id) * from suspensions
  where reason = 'red' and fixture_id is not null and season_id = (select id from s)
  order by player_id, fixture_id, created_at desc
),
red_fine as (
  select distinct on (player_id, fixture_id) * from fines
  where reason = 'red' and fixture_id is not null and season_id = (select id from s)
  order by player_id, fixture_id, created_at desc
),
reds as (
  select p.player_id, p.team_id, p.fixture_id, p.kickoff as starts_at, 1 as src, p.kickoff as ord,
         case when p.r > 0 then 'Red card' else 'Two yellows (sent off)' end as why, 'red'::text as kind,
         o.id as suspension_id, o.note,
         case when o.id is null then (select red_games from s) else o.games end as games,
         o.id is null as auto, fr.id as used_fine_id,
         case when coalesce(fr.amount, (select red_fine from s)) > 0 then fr.id end as fine_id,
         case when coalesce(fr.amount, (select red_fine from s)) > 0 then coalesce(fr.amount, (select red_fine from s)) end as fine_amount,
         case when coalesce(fr.amount, (select red_fine from s)) > 0 then coalesce(fr.status, 'unpaid') end as fine_status
  from per p
  left join red_over o on o.player_id = p.player_id and o.fixture_id = p.fixture_id
  left join red_fine fr on fr.player_id = p.player_id and fr.fixture_id = p.fixture_id
  where p.r > 0 or p.y >= 2
),
yel as (
  select *, row_number() over (partition by player_id order by kickoff, fixture_id) as n
  from per where r = 0 and y = 1
),
yellows as (
  select y.player_id, y.team_id, y.fixture_id, y.kickoff as starts_at, 1 as src, y.kickoff as ord,
         (select yellow_limit from s) || ' yellow cards' as why, 'yellow'::text as kind,
         null::uuid as suspension_id, null::text as note, (select yellow_games from s) as games, true as auto, null::uuid as used_fine_id,
         null::uuid as fine_id, null::numeric as fine_amount, null::text as fine_status
  from yel y where (select yellow_limit from s) > 0 and y.n % (select yellow_limit from s) = 0
),
other_susp as (   -- admin bans not used as a red-card override
  select su.player_id, su.team_id, su.fixture_id, coalesce(f.kickoff, su.created_at) as starts_at, 2 as src, su.created_at as ord,
         case su.reason when 'red' then 'Red card' when 'misconduct' then 'Misconduct' when 'altercation' then 'Altercation'
              when 'ban' then 'League ban' when 'season' then 'Banned for the season' else 'Other' end as why,
         su.reason as kind, su.id as suspension_id, su.note,
         case when su.reason = 'season' then null else su.games end as games, false as auto, null::uuid as used_fine_id,
         null::uuid as fine_id, null::numeric as fine_amount, null::text as fine_status
  from suspensions su left join fx f on f.id = su.fixture_id
  where su.season_id = (select id from s) and su.player_id in (select id from pl)
    and not exists (select 1 from reds r where r.suspension_id = su.id)
),
bans0 as (
  select *, row_number() over (partition by player_id, fixture_id order by src, ord) as slot
  from (select * from reds union all select * from yellows union all select * from other_susp) b
),
other_fines as (   -- fines not used for a red card from the match sheet
  select fi.*, coalesce(f.kickoff, fi.created_at) as starts_at,
         row_number() over (partition by fi.player_id, fi.fixture_id order by fi.created_at) as slot
  from fines fi left join fx f on f.id = fi.fixture_id
  where fi.season_id = (select id from s) and fi.player_id in (select id from pl)
    and not exists (select 1 from reds r where r.used_fine_id = fi.id)
),
-- a fine for the same game as a ban without a fine is attached to that ban (first fine → first such ban)
free_bans as (
  select b.*, row_number() over (partition by player_id, fixture_id order by src, ord) as fslot
  from bans0 b where b.fine_id is null and b.fine_amount is null and b.fixture_id is not null and b.fixture_id in (select id from fx)
),
attached as (
  select fb.player_id, fb.fixture_id, fb.slot, ofi.id as fine_id, ofi.amount, ofi.status
  from free_bans fb join other_fines ofi on ofi.player_id = fb.player_id and ofi.fixture_id = fb.fixture_id and ofi.slot = fb.fslot
),
bans as (
  select b.player_id, b.team_id, b.fixture_id, b.starts_at, b.why, b.kind, b.suspension_id, b.note, b.games, b.auto,
         coalesce(b.fine_id, a.fine_id) as fine_id, coalesce(b.fine_amount, a.amount) as fine_amount, coalesce(b.fine_status, a.status) as fine_status
  from bans0 b left join attached a on a.player_id = b.player_id and a.fixture_id is not distinct from b.fixture_id and a.slot = b.slot
  union all
  select ofi.player_id, ofi.team_id, case when ofi.fixture_id in (select id from fx) then ofi.fixture_id end, ofi.starts_at,
         case ofi.reason when 'red' then 'Red card' when 'misconduct' then 'Misconduct' else 'Other' end || ' fine',
         'fine', null, null, 0, false, ofi.id, ofi.amount, ofi.status
  from other_fines ofi where ofi.id not in (select fine_id from attached)
)
select b.player_id, b.team_id, b.fixture_id, b.starts_at, b.kind, b.why, b.note, b.auto, b.suspension_id,
       b.games,                                              -- null = until further notice
       b.fine_id, b.fine_amount, b.fine_status,              -- fine_id null + amount set = automatic fine not recorded yet
       (b.fine_status = 'unpaid') as unpaid,
       case when b.games is null then g.done else least(g.done, b.games) end as served,
       case when b.games is null then null else greatest(0, b.games - g.done) end as games_left,
       (b.games is null or b.games - g.done > 0 or coalesce(b.fine_status = 'unpaid', false)) as is_on,
       coalesce(m.misses, '{}') as misses,                   -- the team's next unplayed games this ban rules the player out of
       case when b.games is null or b.fine_status = 'unpaid' then null else g.ids[b.games + 1] end as back_fixture_id
from bans b
cross join lateral (
  select count(*) filter (where f.kickoff < now()) as done, array_agg(f.id order by f.kickoff) as ids
  from fx f where b.team_id in (f.home_team_id, f.away_team_id) and f.status <> 'postponed' and f.kickoff > b.starts_at
) g
cross join lateral (
  select array_agg(x.id order by x.kickoff) as misses from (
    select f.id, f.kickoff from fx f
    where b.team_id in (f.home_team_id, f.away_team_id) and f.status <> 'postponed' and f.kickoff > b.starts_at and f.kickoff >= now()
    order by f.kickoff
    limit case when b.fine_status = 'unpaid' or b.games is null then 99 else greatest(0, b.games - g.done) end) x
) m;

grant select on active_bans to anon, authenticated;

-- Who can't play in a given game (for the desk, emails and Gideon).
create or replace function players_out(p_fixture uuid) returns table (player_id uuid, team_id uuid, why text, unpaid boolean, fine_amount numeric)
language sql stable security definer set search_path = public as $$
  select player_id, team_id, why, unpaid, fine_amount from active_bans where is_on and p_fixture = any(misses)
$$;
grant execute on function players_out(uuid) to anon, authenticated;
