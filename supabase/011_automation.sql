-- Applied <date>. The league runs itself: one hourly job (pg_cron) that
--   * approves lone result reports after seasons.auto_approve_hours (009)
--   * chases missing results: reps at kickoff + 90 min + 2 h, again the next morning at 9:00, notify_email at 48 h
--   * emails each playing team's rep on game-day morning (opponent, time, roster count, who can't play)
--   * sends the league manager a weekly summary on Monday at 9:00 (notify_email, and manager_email when set)
-- Every automatic email is recorded in sent_notices (009), so nobody is emailed twice. All mail goes through outbox.

alter table leagues add column if not exists manager_email text;
create extension if not exists pg_cron;

create or replace function vnow() returns timestamp
language sql stable as $$ select now() at time zone 'America/Vancouver' $$;

create or replace function rep_link(p_team uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((league_row()).site_url, '') || '?c=' || tt.token || '#captain' from team_tokens tt where tt.team_id = p_team
$$;

create or replace function tname_of(p_team uuid) returns text
language sql stable set search_path = public as $$ select coalesce((select name from teams where id = p_team), 'TBD') $$;

-- ---------- missing results ----------
create or replace function chase_results() returns int
language plpgsql security definer set search_path = public as $$
declare f fixtures; t uuid; tm teams; l leagues := league_row(); n int := 0; body text;
begin
  for f in select * from fixtures
           where season_id = current_season() and status = 'scheduled'
             and kickoff <= now() - interval '210 minutes' and kickoff > now() - interval '14 days'
           order by kickoff
  loop
    foreach t in array array[f.home_team_id, f.away_team_id] loop
      continue when t is null or exists (select 1 from submissions where fixture_id = f.id and team_id = t and status in ('pending','approved'));
      select * into tm from teams where id = t;
      continue when tm.rep_email is null;
      body := 'Hi ' || coalesce(tm.rep_name, 'there') || E',\n\n' ||
              'We don''t have a score yet for ' || tname_of(f.home_team_id) || ' v ' || tname_of(f.away_team_id) || ' (' || vtime(f.kickoff) || ').' || E'\n\n' ||
              'Report it here (takes about 2 minutes): ' || coalesce(rep_link(t), '') || E'\n\n' ||
              'When both captains report the same score, the table updates by itself.';
      if notice_once('chase1|' || f.id || '|' || t, 'chase1', f.id, t, tm.rep_email) then
        perform queue_mail(tm.rep_email, 'Score needed: ' || tname_of(f.home_team_id) || ' v ' || tname_of(f.away_team_id), body, 'chase'); n := n + 1;
      elsif vnow()::date > (f.kickoff at time zone 'America/Vancouver')::date and extract(hour from vnow()) >= 9
            and exists (select 1 from sent_notices where key = 'chase1|' || f.id || '|' || t and sent_at < now() - interval '6 hours')
            and notice_once('chase2|' || f.id || '|' || t, 'chase2', f.id, t, tm.rep_email) then
        perform queue_mail(tm.rep_email, 'Reminder: score needed for ' || tname_of(f.home_team_id) || ' v ' || tname_of(f.away_team_id), body, 'chase'); n := n + 1;
      end if;
    end loop;
    if f.kickoff <= now() - interval '48 hours' and l.notify_email is not null
       and notice_once('chase48|' || f.id, 'chase48', f.id, null, l.notify_email) then
      perform queue_mail(l.notify_email, 'No result after 48 hours: ' || tname_of(f.home_team_id) || ' v ' || tname_of(f.away_team_id),
        tname_of(f.home_team_id) || ' v ' || tname_of(f.away_team_id) || ' (' || vtime(f.kickoff) || ') still has no final score.' || E'\n\n' ||
        coalesce((select string_agg(tname_of(s.team_id) || ' reported ' || s.home_goals || '-' || s.away_goals || ' (waiting)', E'\n')
                  from submissions s where s.fixture_id = f.id and s.status = 'pending'), 'Neither captain has reported.') || E'\n\n' ||
        'Enter or approve it in Admin: ' || coalesce(l.site_url, '') || '#admin', 'chase'); n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- ---------- game-day emails to reps ----------
create or replace function game_day_emails() returns int
language plpgsql security definer set search_path = public as $$
declare f fixtures; t uuid; opp uuid; tm teams; l leagues := league_row(); n int := 0; outs text; cnt int;
begin
  if extract(hour from vnow()) < 9 then return 0; end if;
  for f in select * from fixtures
           where season_id = current_season() and status = 'scheduled'
             and (kickoff at time zone 'America/Vancouver')::date = vnow()::date and kickoff > now()
           order by kickoff
  loop
    foreach t in array array[f.home_team_id, f.away_team_id] loop
      continue when t is null;
      select * into tm from teams where id = t;
      continue when tm.rep_email is null;
      opp := case when t = f.home_team_id then f.away_team_id else f.home_team_id end;
      select count(*) into cnt from players where team_id = t and active and not is_placeholder;
      select string_agg('- ' || p.display_name || ': ' || o.why ||
                        case when o.unpaid then ' (unpaid $' || trim(to_char(o.fine_amount, 'FM999990.##')) || ' fine)' else '' end, E'\n' order by p.display_name)
        into outs
        from players_out(f.id) o join players p on p.id = o.player_id where o.team_id = t;
      if notice_once('gameday|' || f.id || '|' || t, 'gameday', f.id, t, tm.rep_email) then
        perform queue_mail(tm.rep_email, 'Game day: ' || tm.name || ' v ' || tname_of(opp) || ' at ' || to_char(f.kickoff at time zone 'America/Vancouver', 'FMHH12:MI AM'),
          'Hi ' || coalesce(tm.rep_name, 'there') || E',\n\n' ||
          tm.name || ' plays ' || tname_of(opp) || ' tonight at ' || to_char(f.kickoff at time zone 'America/Vancouver', 'FMHH12:MI AM') ||
          coalesce(' at ' || l.venue, '') || '.' || E'\n\n' ||
          'Players on your roster: ' || cnt || E'\n\n' ||
          coalesce('Can''t play tonight:' || E'\n' || outs || case when outs like '%unpaid%' then E'\n\n' || 'A player with an unpaid fine can play again once it''s paid.' else '' end, 'Everyone on your roster is cleared to play.') || E'\n\n' ||
          'Your team page: ' || coalesce(l.site_url, '') || '#team-' || tm.slug || E'\n' ||
          'Report the score after the game: ' || coalesce(rep_link(t), ''), 'gameday');
        n := n + 1;
      end if;
    end loop;
  end loop;
  return n;
end $$;

-- ---------- weekly summary for the league manager ----------
create or replace function weekly_summary_text() returns text
language sql stable security definer set search_path = public as $$
  select 'Weekly summary, ' || to_char(vnow(), 'FMDay, Mon DD') || E'\n\n' ||
  'RESULTS (last 7 days)' || E'\n' ||
  coalesce((select string_agg(tname_of(f.home_team_id) || ' ' || f.home_goals || '-' || f.away_goals || ' ' || tname_of(f.away_team_id), E'\n' order by f.kickoff)
            from fixtures f where f.season_id = current_season() and f.status = 'final' and f.kickoff > now() - interval '7 days'), 'No results this week.') ||
  coalesce(E'\nStill missing: ' || (select string_agg(tname_of(f.home_team_id) || ' v ' || tname_of(f.away_team_id), ', ' order by f.kickoff)
            from fixtures f where f.season_id = current_season() and f.status = 'scheduled' and f.kickoff < now() - interval '3 hours'), '') || E'\n\n' ||
  'TABLE' || E'\n' ||
  coalesce((select string_agg(r.pos || '. ' || r.name || ' ' || r.pts || ' pts (' || r.gp || ' GP, GD ' || r.gd || ')', E'\n' order by r.pos)
            from (select st.*, row_number() over (order by st.pts desc, st.gd desc, st.gf desc, st.name) as pos
                  from standings st where st.season_id = current_season()) r), '') || E'\n\n' ||
  'TOP SCORERS' || E'\n' ||
  coalesce((select string_agg(x.display_name || ' (' || tname_of(x.team_id) || ') ' || x.goals, E'\n' order by x.goals desc, x.display_name)
            from (select p.display_name, p.team_id, ld.goals from leaders ld join players p on p.id = ld.player_id join teams t on t.id = p.team_id
                  where t.season_id = current_season() and ld.goals > 0 order by ld.goals desc, p.display_name limit 5) x), 'None yet.') || E'\n\n' ||
  'TOP ASSISTS' || E'\n' ||
  coalesce((select string_agg(x.display_name || ' (' || tname_of(x.team_id) || ') ' || x.assists, E'\n' order by x.assists desc, x.display_name)
            from (select p.display_name, p.team_id, ld.assists from leaders ld join players p on p.id = ld.player_id join teams t on t.id = p.team_id
                  where t.season_id = current_season() and ld.assists > 0 order by ld.assists desc, p.display_name limit 5) x), 'None yet.') || E'\n\n' ||
  'NEW BANS THIS WEEK' || E'\n' ||
  coalesce((select string_agg(p.display_name || ' (' || tname_of(b.team_id) || '): ' || b.why || ', ' ||
                    coalesce(b.games::text || ' game' || case when b.games = 1 then '' else 's' end, 'until further notice'), E'\n')
            from active_bans b join players p on p.id = b.player_id where b.kind <> 'fine' and b.starts_at > now() - interval '7 days'), 'None.') || E'\n\n' ||
  'UNPAID FINES' || E'\n' ||
  coalesce((select string_agg(p.display_name || ' (' || tname_of(b.team_id) || '): $' || trim(to_char(b.fine_amount, 'FM999990.##')) || ', ' || b.why, E'\n')
            from active_bans b join players p on p.id = b.player_id where b.unpaid), 'None.') || E'\n\n' ||
  'OPEN INCIDENT REPORTS: ' || (select count(*) from incidents where season_id = current_season() and status = 'open') || E'\n' ||
  coalesce((select string_agg('- ' || to_char(created_at at time zone 'America/Vancouver', 'Mon DD') || ' ' || kind || ': ' || left(details, 120), E'\n')
            from incidents where season_id = current_season() and status = 'open'), '') || E'\n\n' ||
  'OPEN MESSAGES: ' || (select count(*) from messages where season_id = current_season() and status = 'open') || E'\n' ||
  coalesce((select string_agg('- ' || name || ' (' || topic || '): ' || left(body, 120), E'\n')
            from messages where season_id = current_season() and status = 'open'), '') || E'\n\n' ||
  'Admin: ' || coalesce((league_row()).site_url, '') || '#admin'
$$;

create or replace function weekly_summary() returns int
language plpgsql security definer set search_path = public as $$
declare l leagues := league_row(); n int := 0; body text; wk text := to_char(vnow(), 'IYYY-IW'); e text;
begin
  if extract(isodow from vnow()) <> 1 or extract(hour from vnow()) < 9 then return 0; end if;
  body := weekly_summary_text();
  foreach e in array array[l.notify_email, l.manager_email] loop
    continue when e is null;
    if notice_once('weekly|' || wk || '|' || lower(e), 'weekly', null, null, e) then
      perform queue_mail(e, l.name || ': weekly summary', body, 'weekly'); n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- ---------- the hourly job ----------
create or replace function league_hourly() returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb := '{}';
begin
  perform set_actor('system');
  begin r := r || jsonb_build_object('approved', auto_approve_stale()); exception when others then r := r || jsonb_build_object('approve_error', sqlerrm); end;
  begin r := r || jsonb_build_object('chased', chase_results());        exception when others then r := r || jsonb_build_object('chase_error', sqlerrm); end;
  begin r := r || jsonb_build_object('gameday', game_day_emails());     exception when others then r := r || jsonb_build_object('gameday_error', sqlerrm); end;
  begin r := r || jsonb_build_object('weekly', weekly_summary());       exception when others then r := r || jsonb_build_object('weekly_error', sqlerrm); end;
  return r;
end $$;

revoke execute on function chase_results(), game_day_emails(), weekly_summary(), weekly_summary_text(), league_hourly(), rep_link(uuid)
  from public, anon, authenticated;

select cron.schedule('league-hourly', '5 * * * *', $$select public.league_hourly()$$);
