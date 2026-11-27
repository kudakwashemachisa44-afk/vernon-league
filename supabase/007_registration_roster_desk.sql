-- 007 · Player registration, rep portal, roster-change notices, free agents, front desk check-in,
--       private incident reports, contact form, next-season interest list, email outbox.
-- Design rule: the league does no extra work. Reps manage their own rosters; every change is logged
-- and the player is emailed automatically. Nothing here handles money.

-- ---------- league settings ----------
alter table leagues add column if not exists site_url text;
alter table leagues add column if not exists notify_email text;   -- who gets admin alerts (KB Media during the pilot)
alter table leagues add column if not exists contact_email text;  -- shown publicly as the league contact
alter table leagues add column if not exists policies jsonb not null default '[]'::jsonb;

-- ---------- players: private contact details + roster status ----------
alter table players add column if not exists email text;
alter table players add column if not exists phone text;
alter table players add column if not exists status text not null default 'active';
alter table players drop constraint if exists players_status_check;
alter table players add constraint players_status_check check (status in ('pending','active','removed','left','rejected'));
alter table players add column if not exists status_at timestamptz;
alter table players add column if not exists registered_at timestamptz;
alter table players add column if not exists free_agent_ok boolean not null default false;
alter table players add column if not exists agreed_conduct_at timestamptz;
alter table players add column if not exists agreed_refund_terms text;   -- the team's terms, copied at sign-up
create unique index if not exists players_one_team_per_email
  on players (lower(email)) where email is not null and status in ('pending','active');

-- ---------- teams: join code, refund terms, rep agreement, standing ----------
alter table teams add column if not exists join_code text;
alter table teams add column if not exists refund_terms text;
alter table teams add column if not exists rep_agreed_at timestamptz;
alter table teams add column if not exists roster_limit int not null default 20;
alter table teams add column if not exists standing text not null default 'good';
alter table teams drop constraint if exists teams_standing_check;
alter table teams add constraint teams_standing_check check (standing in ('good','warning','final','expelled'));
alter table teams add column if not exists standing_note text;
update teams set join_code = upper(short_name) || '-' || upper(substr(md5(random()::text || id::text), 1, 4)) where join_code is null;
create unique index if not exists teams_join_code_idx on teams (join_code);

-- ---------- new tables (all private: admin reads them, the public only goes through functions) ----------
create table if not exists roster_changes (
  id uuid primary key default gen_random_uuid(),
  player_id uuid references players on delete cascade,
  team_id uuid references teams on delete cascade,
  action text not null check (action in ('registered','approved','rejected','removed','left','invited')),
  reason text,
  by_role text not null check (by_role in ('rep','admin','player','system')),
  created_at timestamptz not null default now()
);
create table if not exists staff_tokens (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references seasons on delete cascade,
  label text not null,                                   -- "Front desk", "Ref: Mike"
  role text not null check (role in ('desk','ref')),
  token uuid not null unique default gen_random_uuid(),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists checkins (
  id uuid primary key default gen_random_uuid(),
  fixture_id uuid not null references fixtures on delete cascade,
  player_id uuid references players on delete cascade,
  team_id uuid references teams,
  result text not null check (result in ('in','denied','override')),
  note text,
  staff_id uuid references staff_tokens on delete set null,
  created_at timestamptz not null default now()
);
create unique index if not exists checkins_one_per_game on checkins (fixture_id, player_id);
create table if not exists incidents (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references seasons on delete cascade,
  fixture_id uuid references fixtures on delete set null,
  team_id uuid references teams on delete set null,
  player_id uuid references players on delete set null,
  kind text not null check (kind in ('conduct','discrimination','threat','safety','injury','other')),
  details text not null,
  staff_id uuid references staff_tokens on delete set null,
  status text not null default 'open' check (status in ('open','reviewed','closed')),
  created_at timestamptz not null default now()
);
create table if not exists messages (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references seasons on delete cascade,
  name text not null, email text not null,
  team_id uuid references teams on delete set null,
  topic text not null check (topic in ('registration','roster','conduct','refund','website','other')),
  body text not null,
  status text not null default 'open' check (status in ('open','closed')),
  created_at timestamptz not null default now()
);
create table if not exists interest (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references seasons on delete cascade,
  kind text not null check (kind in ('free_agent','new_team','next_season')),
  name text not null, email text not null, phone text,
  position text, team_name text, players_count int, note text,
  status text not null default 'open' check (status in ('open','placed','closed')),
  created_at timestamptz not null default now()
);
create table if not exists outbox (
  id uuid primary key default gen_random_uuid(),
  to_email text not null,
  subject text not null,
  body text not null,
  kind text not null,
  status text not null default 'pending' check (status in ('pending','sent','failed')),
  attempts int not null default 0,
  error text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
create table if not exists rate_hits (kind text not null, key text not null, at timestamptz not null default now());
create index if not exists rate_hits_idx on rate_hits (kind, key, at);

do $$
declare t text;
begin
  foreach t in array array['roster_changes','staff_tokens','checkins','incidents','messages','interest','outbox','rate_hits'] loop
    execute format('alter table %I enable row level security', t);
    execute format('drop policy if exists admin_all on %I', t);
    execute format('create policy admin_all on %I for all to authenticated using (is_admin()) with check (is_admin())', t);
  end loop;
end $$;

-- ---------- helpers ----------
create or replace function current_season() returns uuid
language sql stable security definer set search_path = public as $$
  select id from seasons where is_current order by starts_on desc nulls last limit 1
$$;

-- Simple abuse guard: at most p_max calls per key in p_secs seconds (per email AND per IP).
create or replace function guard(p_kind text, p_key text, p_max int, p_secs int) returns void
language plpgsql security definer set search_path = public as $$
declare ip text := coalesce(split_part(current_setting('request.headers', true)::json->>'x-forwarded-for', ',', 1), 'none');
begin
  delete from rate_hits where at < now() - interval '1 day';
  if (select count(*) from rate_hits where kind = p_kind and key in (lower(coalesce(p_key,'')), 'ip:' || ip) and at > now() - make_interval(secs => p_secs)) >= p_max then
    raise exception 'Too many attempts. Please wait a few minutes and try again.';
  end if;
  insert into rate_hits (kind, key) values (p_kind, lower(coalesce(p_key,''))), (p_kind, 'ip:' || ip);
end $$;

create or replace function queue_mail(p_to text, p_subject text, p_body text, p_kind text) returns void
language sql security definer set search_path = public as $$
  insert into outbox (to_email, subject, body, kind)
  select p_to, p_subject, p_body, p_kind where p_to is not null and p_to ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
$$;

create or replace function league_row() returns leagues
language sql stable security definer set search_path = public as $$
  select l.* from leagues l join seasons s on s.league_id = l.id where s.id = current_season()
$$;

create or replace function vtime(t timestamptz) returns text
language sql immutable as $$ select to_char(t at time zone 'America/Vancouver', 'Dy Mon DD, YYYY at HH12:MI AM') $$;

-- ---------- public: registration ----------
create or replace function register_context(p_code text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t teams;
begin
  select * into t from teams where upper(join_code) = upper(trim(p_code)) and season_id = current_season();
  if t.id is null then raise exception 'That team code is not valid. Ask your team rep for the sign-up link.'; end if;
  return jsonb_build_object('id', t.id, 'name', t.name, 'short_name', t.short_name, 'color_primary', t.color_primary,
    'color_secondary', t.color_secondary, 'refund_terms', t.refund_terms, 'rep_name', t.rep_name,
    'open', t.standing <> 'expelled' and (select count(*) from players where team_id = t.id and status in ('pending','active') and not is_placeholder) < t.roster_limit);
end $$;

create or replace function register_player(p_code text, p_name text, p_known_as text, p_email text, p_phone text,
  p_position text, p_public_ok boolean, p_photo_ok boolean, p_free_agent_ok boolean,
  p_conduct boolean, p_terms boolean, p_waiver boolean, p_trap text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare t teams; l leagues := league_row(); v_id uuid; v_name text := trim(p_name); v_email text := lower(trim(p_email)); other text;
begin
  if coalesce(p_trap, '') <> '' then return jsonb_build_object('ok', true); end if;   -- bots fill the hidden field
  perform guard('register', v_email, 4, 3600);
  select * into t from teams where upper(join_code) = upper(trim(p_code)) and season_id = current_season();
  if t.id is null then raise exception 'That team code is not valid. Ask your team rep for the sign-up link.'; end if;
  if t.standing = 'expelled' then raise exception 'This team is not taking new players.'; end if;
  if length(v_name) < 3 or v_name !~ ' ' then raise exception 'Please enter your first and last name.'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Please enter a valid email address.'; end if;
  if not (coalesce(p_conduct,false) and coalesce(p_waiver,false)) then raise exception 'Please accept the code of conduct and confirm you signed the facility waiver.'; end if;
  if t.refund_terms is not null and not coalesce(p_terms,false) then raise exception 'Please read and accept your team''s fee and refund terms.'; end if;
  select tm.name into other from players p join teams tm on tm.id = p.team_id where lower(p.email) = v_email and p.status in ('pending','active') limit 1;
  if other is not null then raise exception 'This email is already registered with %. Ask that team''s rep to remove you first, or contact the league.', other; end if;
  if (select count(*) from players where team_id = t.id and status in ('pending','active') and not is_placeholder) >= t.roster_limit then
    raise exception 'This team''s roster is full. Contact the team rep.'; end if;

  insert into players (team_id, display_name, full_name, email, phone, position, public_ok, photo_ok, free_agent_ok,
                       status, active, registered_at, status_at, agreed_conduct_at, agreed_refund_terms, sort)
  values (t.id, coalesce(nullif(trim(p_known_as),''), split_part(v_name,' ',1)), v_name, v_email, nullif(trim(p_phone),''),
          nullif(p_position,''), coalesce(p_public_ok,true), coalesce(p_photo_ok,false), coalesce(p_free_agent_ok,false),
          'pending', false, now(), now(), now(), t.refund_terms, 50)
  returning id into v_id;
  insert into roster_changes (player_id, team_id, action, by_role) values (v_id, t.id, 'registered', 'player');

  perform queue_mail(v_email, 'You''re registered with ' || t.name || ' – waiting for your rep',
    'Hi ' || split_part(v_name,' ',1) || E',\n\nThanks for registering with ' || t.name || ' in ' || l.name || E'.\n\n'
    || 'Your team rep needs to approve you before you can check in for games. You''ll get an email as soon as they do.' || E'\n\n'
    || coalesce('Your team''s fee and refund terms (you accepted these): ' || t.refund_terms || E'\n\n', '')
    || 'League rules and policies: ' || coalesce(l.site_url,'') || E'#policies\n\nSee you on the field.', 'registered');
  perform queue_mail(t.rep_email, 'New player waiting: ' || v_name,
    v_name || ' just registered for ' || t.name || E'. Approve or decline them in your rep portal (your private link).\n\n'
    || 'Players can''t check in at the front desk until you approve them.', 'rep_alert');
  return jsonb_build_object('ok', true, 'team', t.name);
end $$;

create or replace function contact_league(p_name text, p_email text, p_team uuid, p_topic text, p_body text, p_trap text default '') returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := league_row(); v_email text := lower(trim(p_email));
begin
  if coalesce(p_trap,'') <> '' then return; end if;
  perform guard('contact', v_email, 3, 3600);
  if length(trim(p_name)) < 2 or v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Please add your name and a valid email.'; end if;
  if length(trim(p_body)) < 10 then raise exception 'Please write a little more so the league can help.'; end if;
  insert into messages (season_id, name, email, team_id, topic, body) values (current_season(), trim(p_name), v_email, p_team, p_topic, left(trim(p_body), 3000));
  perform queue_mail(coalesce(l.notify_email, l.contact_email), 'League message (' || p_topic || ') from ' || trim(p_name),
    trim(p_name) || ' <' || v_email || E'>\n\n' || left(trim(p_body), 3000), 'contact');
  perform queue_mail(v_email, 'We got your message – ' || l.name,
    E'Thanks for getting in touch. The league has your message and will reply by email.\n\nYour message:\n' || left(trim(p_body), 3000), 'contact_receipt');
end $$;

create or replace function join_interest(p_kind text, p_name text, p_email text, p_phone text, p_position text,
  p_team_name text, p_count int, p_note text, p_trap text default '') returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := league_row(); v_email text := lower(trim(p_email));
begin
  if coalesce(p_trap,'') <> '' then return; end if;
  perform guard('interest', v_email, 3, 3600);
  if p_kind not in ('free_agent','new_team','next_season') then raise exception 'Choose an option.'; end if;
  if length(trim(p_name)) < 2 or v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Please add your name and a valid email.'; end if;
  insert into interest (season_id, kind, name, email, phone, position, team_name, players_count, note)
  values (current_season(), p_kind, trim(p_name), v_email, nullif(trim(p_phone),''), nullif(p_position,''), nullif(trim(p_team_name),''), p_count, left(nullif(trim(p_note),''), 1000));
  perform queue_mail(coalesce(l.notify_email, l.contact_email), 'New ' || replace(p_kind,'_',' ') || ': ' || trim(p_name),
    trim(p_name) || ' <' || v_email || '>' || coalesce(E'\nTeam: ' || nullif(trim(p_team_name),''), '') || coalesce(E'\nNote: ' || nullif(trim(p_note),''), ''), 'interest');
  perform queue_mail(v_email, 'You''re on the list – ' || l.name,
    case p_kind when 'free_agent' then 'You''re listed as a free agent. Team reps can see your first name, position and note, and can invite you to join. Your email stays private.'
                when 'new_team' then 'Thanks! The league has your team''s details for next season and will be in touch before registration opens.'
                else 'Thanks! You''ll hear from the league before registration opens for next season.' end, 'interest_receipt');
end $$;

-- ---------- reps (private team link ?c=TOKEN) ----------
create or replace function rep_team(p_token uuid) returns teams
language plpgsql stable security definer set search_path = public as $$
declare t teams;
begin
  select tm.* into t from team_tokens tt join teams tm on tm.id = tt.team_id where tt.token = p_token;
  if t.id is null then raise exception 'This team link is not valid. Ask the league for a new one.'; end if;
  return t;
end $$;

create or replace function rep_context(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t teams := rep_team(p_token); l leagues := league_row();
begin
  return jsonb_build_object(
    'team', jsonb_build_object('id', t.id, 'name', t.name, 'short_name', t.short_name, 'join_code', t.join_code,
            'refund_terms', t.refund_terms, 'rep_agreed_at', t.rep_agreed_at, 'roster_limit', t.roster_limit, 'standing', t.standing),
    'site_url', l.site_url,
    'roster', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name, 'full_name', p.full_name, 'email', p.email,
            'phone', p.phone, 'position', p.position, 'status', p.status, 'status_at', p.status_at, 'registered_at', p.registered_at,
            'placeholder', p.is_placeholder) order by p.status, p.display_name)
            from players p where p.team_id = t.id and p.status <> 'rejected'), '[]'),
    'log', coalesce((select jsonb_agg(jsonb_build_object('player', p.display_name, 'action', rc.action, 'reason', rc.reason, 'by', rc.by_role, 'at', rc.created_at) order by rc.created_at desc)
            from (select * from roster_changes where team_id = t.id order by created_at desc limit 30) rc left join players p on p.id = rc.player_id), '[]'),
    'free_agents', coalesce((select jsonb_agg(s.x order by s.x->>'since' desc) from (
            select jsonb_build_object('kind','player','id', p.id, 'name', p.display_name, 'position', p.position, 'since', p.status_at) x
              from players p where p.status in ('removed','left') and p.free_agent_ok and p.team_id <> t.id
                and not exists (select 1 from players q where lower(q.email) = lower(p.email) and q.status in ('pending','active'))
            union all
            select jsonb_build_object('kind','interest','id', i.id, 'name', split_part(i.name,' ',1), 'position', i.position, 'note', i.note, 'since', i.created_at)
              from interest i where i.kind = 'free_agent' and i.status = 'open' and i.season_id = current_season()) s), '[]'),
    'captain', captain_context(p_token)
  );
end $$;

create or replace function rep_update_player(p_token uuid, p_player uuid, p_action text, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare t teams := rep_team(p_token); p players; l leagues := league_row(); r text := nullif(trim(p_reason),'');
begin
  select * into p from players where id = p_player and team_id = t.id;
  if p.id is null then raise exception 'That player is not on your team.'; end if;
  if p_action = 'approve' then
    if p.status <> 'pending' then raise exception 'Only waiting players can be approved.'; end if;
    update players set status = 'active', active = true, status_at = now() where id = p.id;
    insert into roster_changes (player_id, team_id, action, by_role) values (p.id, t.id, 'approved', 'rep');
    perform queue_mail(p.email, 'You''re on the ' || t.name || ' roster',
      'Hi ' || p.display_name || E',\n\n' || t.name || ' approved you. You can now check in at the front desk for your team''s games.' || E'\n\n'
      || 'Fixtures and your team page: ' || coalesce(l.site_url,'') || '#team-' || t.slug, 'approved');
  elsif p_action in ('reject','remove') then
    if r is null or length(r) < 5 then raise exception 'Please give a short reason. The player is sent a copy.'; end if;
    if p_action = 'reject' and p.status <> 'pending' then raise exception 'Only waiting players can be declined.'; end if;
    if p_action = 'remove' and p.status <> 'active' then raise exception 'Only active players can be removed.'; end if;
    update players set status = case p_action when 'reject' then 'rejected' else 'removed' end, active = false, status_at = now(),
      lineup_slot = null where id = p.id;
    insert into roster_changes (player_id, team_id, action, reason, by_role) values (p.id, t.id, case p_action when 'reject' then 'rejected' else 'removed' end, r, 'rep');
    perform queue_mail(p.email,
      case p_action when 'reject' then t.name || ' declined your registration' else 'You''ve been removed from ' || t.name end,
      'Hi ' || p.display_name || E',\n\n'
      || case p_action when 'reject' then t.name || ' declined your registration on ' else t.name || ' removed you from its roster on ' end
      || vtime(now()) || E'.\nReason given by the team rep: "' || r || E'"\n\n'
      || case p_action when 'remove' then E'From now on you can''t check in for ' || t.name || E' games.\n\n' else '' end
      || 'Fees and refunds: teams pay the league in full before the season, and refunds are handled by your team, not the league.'
      || coalesce(E'\nThe team''s terms you accepted when you registered: "' || p.agreed_refund_terms || '"', '') || E'\n\n'
      || case when p.free_agent_ok then 'You chose to be listed as a free agent, so other team reps can now invite you.' else 'Want to join another team? List yourself as a free agent: ' || coalesce(l.site_url,'') || '#join' end
      || E'\n\nLeague rules: ' || coalesce(l.site_url,'') || E'#policies\nQuestions for the league: ' || coalesce(l.site_url,'') || '#contact', 'removed');
  else
    raise exception 'Unknown action.';
  end if;
end $$;

create or replace function rep_save_terms(p_token uuid, p_terms text, p_agree boolean) returns void
language plpgsql security definer set search_path = public as $$
declare t teams := rep_team(p_token);
begin
  if length(trim(coalesce(p_terms,''))) < 20 then raise exception 'Write your team''s fee and refund terms in a sentence or two.'; end if;
  if not coalesce(p_agree,false) then raise exception 'Please accept the team rep responsibilities.'; end if;
  update teams set refund_terms = left(trim(p_terms), 800), rep_agreed_at = coalesce(rep_agreed_at, now()) where id = t.id;
end $$;

create or replace function rep_invite(p_token uuid, p_kind text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t teams := rep_team(p_token); l leagues := league_row(); v_email text; v_name text;
begin
  perform guard('invite', t.id::text, 15, 86400);
  if p_kind = 'player' then select email, display_name into v_email, v_name from players where id = p_id and status in ('removed','left') and free_agent_ok;
  else select email, split_part(name,' ',1) into v_email, v_name from interest where id = p_id and kind = 'free_agent' and status = 'open'; end if;
  if v_email is null then raise exception 'That free agent is no longer available.'; end if;
  perform queue_mail(v_email, t.name || ' would like you to join',
    'Hi ' || v_name || E',\n\n' || t.name || ' saw you''re a free agent in ' || l.name || E' and would like you on the team.\n\n'
    || 'Sign up here (your rep still approves you): ' || coalesce(l.site_url,'') || '?join=' || t.join_code || E'#register\n\n'
    || coalesce('Team fee and refund terms: ' || t.refund_terms, ''), 'invite');
  insert into roster_changes (team_id, action, reason, by_role) values (t.id, 'invited', v_name, 'rep');
end $$;

-- ---------- front desk and refs (private staff link ?d=TOKEN) ----------
create or replace function staff_row(p_token uuid) returns staff_tokens
language plpgsql stable security definer set search_path = public as $$
declare s staff_tokens;
begin
  select * into s from staff_tokens where token = p_token and active;
  if s.id is null then raise exception 'This staff link is not valid.'; end if;
  return s;
end $$;

create or replace function desk_context(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s staff_tokens := staff_row(p_token);
begin
  return jsonb_build_object('label', s.label, 'role', s.role,
    'checkins', coalesce((select jsonb_agg(jsonb_build_object('fixture', c.fixture_id, 'player', c.player_id, 'result', c.result, 'at', c.created_at))
       from checkins c join fixtures f on f.id = c.fixture_id
       where (f.kickoff at time zone 'America/Vancouver')::date between (now() at time zone 'America/Vancouver')::date - 1 and (now() at time zone 'America/Vancouver')::date + 1), '[]'),
    'players', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name, 'full_name', p.full_name, 'team', p.team_id,
        'status', p.status, 'at', p.status_at, 'placeholder', p.is_placeholder) order by p.display_name)
       from players p where p.status in ('active','pending','removed','left')
         and (p.status = 'active' or p.status_at > now() - interval '120 days')), '[]'));
end $$;

create or replace function desk_checkin(p_token uuid, p_fixture uuid, p_player uuid, p_result text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s staff_tokens := staff_row(p_token); tm uuid;
begin
  if p_result not in ('in','denied','override') then raise exception 'Unknown result.'; end if;
  select team_id into tm from players where id = p_player;
  if not exists (select 1 from fixtures where id = p_fixture and tm in (home_team_id, away_team_id)) then raise exception 'That player''s team is not in this game.'; end if;
  insert into checkins (fixture_id, player_id, team_id, result, note, staff_id) values (p_fixture, p_player, tm, p_result, left(p_note, 300), s.id)
  on conflict (fixture_id, player_id) do update set result = excluded.result, note = excluded.note, staff_id = excluded.staff_id, created_at = now();
end $$;

create or replace function desk_undo(p_token uuid, p_fixture uuid, p_player uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s staff_tokens := staff_row(p_token);
begin
  delete from checkins where fixture_id = p_fixture and player_id = p_player;
end $$;

create or replace function report_incident(p_token uuid, p_fixture uuid, p_team uuid, p_player uuid, p_kind text, p_details text) returns void
language plpgsql security definer set search_path = public as $$
declare s staff_tokens := staff_row(p_token); l leagues := league_row();
begin
  if length(trim(coalesce(p_details,''))) < 10 then raise exception 'Please describe what happened.'; end if;
  insert into incidents (season_id, fixture_id, team_id, player_id, kind, details, staff_id)
  values (current_season(), p_fixture, p_team, p_player, p_kind, left(trim(p_details), 4000), s.id);
  perform queue_mail(coalesce(l.notify_email, l.contact_email), 'Incident report (' || p_kind || ') from ' || s.label,
    'Reported by: ' || s.label || ' (' || s.role || E')\nTime: ' || vtime(now())
    || coalesce(E'\nTeam: ' || (select name from teams where id = p_team), '')
    || coalesce(E'\nPlayer: ' || (select coalesce(full_name, display_name) from players where id = p_player), '')
    || E'\n\n' || left(trim(p_details), 4000) || E'\n\nThis report is private. Review it in the admin page.', 'incident');
end $$;

-- ---------- permissions ----------
revoke execute on function guard(text,text,int,int), queue_mail(text,text,text,text), rep_team(uuid), staff_row(uuid), league_row() from public, anon, authenticated;
grant execute on function register_context(text), register_player(text,text,text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,text),
  contact_league(text,text,uuid,text,text,text), join_interest(text,text,text,text,text,text,int,text,text),
  rep_context(uuid), rep_update_player(uuid,uuid,text,text), rep_save_terms(uuid,text,boolean), rep_invite(uuid,text,uuid),
  desk_context(uuid), desk_checkin(uuid,uuid,uuid,text,text), desk_undo(uuid,uuid,uuid), report_incident(uuid,uuid,uuid,uuid,text,text),
  current_season() to anon, authenticated;

-- ---------- automatic email: every new outbox row pings the send-email edge function ----------
create extension if not exists pg_net with schema extensions;
create or replace function outbox_kick() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform net.http_post(url := 'https://rzqggwnfpjregluznhfj.supabase.co/functions/v1/send-email',
    headers := jsonb_build_object('Content-Type','application/json','Authorization','Bearer ' || '<public anon key from config.js>'), body := '{}'::jsonb);
  return null;
end $$;
drop trigger if exists outbox_kick on outbox;
create trigger outbox_kick after insert on outbox for each statement execute function outbox_kick();

-- ---------- this league's settings ----------
update leagues set site_url = 'https://kudakwashemachisa44-afk.github.io/vernon-league/',
  notify_email = coalesce(notify_email, 'kudakwashemachisa44@gmail.com')
where slug = 'vernon-mens-indoor';

alter function vtime(timestamptz) set search_path = public;
