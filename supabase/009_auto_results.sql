-- Applied <date>. Results approve themselves.
--  * Both captains report the same score → both approved at once (each team's scorers from its own report).
--  * Reports disagree → both stay pending; notify_email gets one email.
--  * Only one report → approved after seasons.auto_approve_hours (24 by default) unless an admin rejected it.
-- approve_submission / reject_submission keep their signatures and stay admin-only.

alter table seasons add column if not exists auto_approve_hours int not null default 24 check (auto_approve_hours between 1 and 336);
alter table submissions add column if not exists approved_by text;   -- 'admin: Kuda', 'auto: both captains agree', 'auto: 24h, no dispute'

-- One row per automatic email, so nobody is emailed twice (also used by 011).
create table if not exists sent_notices (
  key text primary key,             -- e.g. 'dispute|<fixture id>', 'chase1|<fixture>|<team>'
  kind text not null,
  fixture_id uuid references fixtures on delete cascade,
  team_id uuid references teams on delete cascade,
  to_email text,
  sent_at timestamptz not null default now()
);
alter table sent_notices enable row level security;
drop policy if exists admin_read on sent_notices;
create policy admin_read on sent_notices for select to authenticated using (is_admin());

-- Returns true only the first time a key is seen.
create or replace function notice_once(p_key text, p_kind text, p_fixture uuid, p_team uuid, p_to text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  insert into sent_notices (key, kind, fixture_id, team_id, to_email) values (p_key, p_kind, p_fixture, p_team, p_to);
  return true;
exception when unique_violation then return false;
end $$;

-- The approval itself, with no admin check. Internal only.
create or replace function approve_submission_internal(p_id uuid, p_by text) returns void
language plpgsql security definer set search_path = public as $$
declare s submissions;
begin
  select * into s from submissions where id = p_id for update;
  if s.id is null or s.status <> 'pending' then raise exception 'Nothing to approve.'; end if;
  update fixtures set home_goals = s.home_goals, away_goals = s.away_goals, status = 'final' where id = s.fixture_id;
  delete from goals where fixture_id = s.fixture_id and team_id = s.team_id;
  insert into goals (fixture_id, team_id, scorer_id, assist_id, submission_id)
  select s.fixture_id, s.team_id, nullif(g->>'scorer','')::uuid, nullif(g->>'assist','')::uuid, s.id
  from jsonb_array_elements(s.goals) g;
  update submissions set status = 'approved', reviewed_at = now(), approved_by = p_by where id = s.id;
end $$;

create or replace function approve_submission(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admins only.'; end if;
  perform approve_submission_internal(p_id, 'admin: ' || coalesce((select label from admins where user_id = auth.uid()), 'admin'));
end $$;

-- reject_submission is unchanged (admin-only); kept here for reference:
create or replace function reject_submission(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admins only.'; end if;
  update submissions set status = 'rejected', reviewed_at = now() where id = p_id and status = 'pending';
end $$;

-- Runs after a captain's report is saved.
create or replace function auto_check_report() returns trigger
language plpgsql security definer set search_path = public as $$
declare o submissions; f fixtures; l leagues;
begin
  if new.status <> 'pending' then return null; end if;
  select * into o from submissions
   where fixture_id = new.fixture_id and team_id <> new.team_id and status in ('pending','approved')
   order by created_at desc limit 1;
  if o.id is null then return null; end if;              -- only one report so far: wait (24h rule)
  if o.home_goals = new.home_goals and o.away_goals = new.away_goals then
    perform set_actor('system');
    if o.status = 'pending' then perform approve_submission_internal(o.id, 'auto: both captains agree'); end if;
    perform approve_submission_internal(new.id, 'auto: both captains agree');
  else
    select * into f from fixtures where id = new.fixture_id;
    l := league_row();
    if notice_once('dispute|' || f.id, 'dispute', f.id, null, l.notify_email) then
      perform queue_mail(l.notify_email, 'Scores don''t match: ' || coalesce(f.code, 'a game'),
        'The two captains reported different scores for ' ||
        (select name from teams where id = f.home_team_id) || ' v ' || (select name from teams where id = f.away_team_id) ||
        ' (' || vtime(f.kickoff) || ').' || E'\n\n' ||
        (select name from teams where id = o.team_id) || ' said ' || o.home_goals || '-' || o.away_goals || E'.\n' ||
        (select name from teams where id = new.team_id) || ' said ' || new.home_goals || '-' || new.away_goals || E'.\n\n' ||
        'Both reports are waiting in Admin. Approve the right one there.' || E'\n' || coalesce(l.site_url, '') || '#admin',
        'dispute');
    end if;
  end if;
  return null;
end $$;
-- named zz_ so the activity-log trigger records the captain first (triggers run in name order)
drop trigger if exists zz_auto_check_report on submissions;
create trigger zz_auto_check_report after insert on submissions for each row execute function auto_check_report();

-- Approve lone reports older than the season's limit. Called by the hourly job (011).
create or replace function auto_approve_stale() returns int
language plpgsql security definer set search_path = public as $$
declare s record; n int := 0;
begin
  perform set_actor('system');
  for s in
    select sb.id from submissions sb
    join fixtures f on f.id = sb.fixture_id
    join seasons se on se.id = f.season_id
    where sb.status = 'pending' and f.status <> 'postponed'
      and sb.created_at < now() - make_interval(hours => se.auto_approve_hours)
      -- no other live report with a different score (a dispute waits for an admin)
      and not exists (select 1 from submissions x where x.fixture_id = sb.fixture_id and x.team_id <> sb.team_id
                        and x.status in ('pending','approved')
                        and (x.home_goals, x.away_goals) is distinct from (sb.home_goals, sb.away_goals))
    order by sb.created_at
  loop
    perform approve_submission_internal(s.id, 'auto: ' || (select auto_approve_hours from seasons se join fixtures f on f.season_id = se.id
                                                           join submissions x on x.fixture_id = f.id where x.id = s.id) || 'h, no dispute');
    n := n + 1;
  end loop;
  return n;
end $$;

revoke execute on function approve_submission_internal(uuid, text), auto_check_report(), auto_approve_stale(),
  notice_once(text, text, uuid, uuid, text) from public, anon, authenticated;
revoke execute on function approve_submission(uuid), reject_submission(uuid) from public, anon;
grant execute on function approve_submission(uuid), reject_submission(uuid) to authenticated;
