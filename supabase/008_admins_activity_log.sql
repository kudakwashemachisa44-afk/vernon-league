-- Applied <date>. Admin labels/roles and an activity log of every change to league data.
-- Who did it: an admin (by label), a captain via the team portal, the front desk, a player signing up, or 'system' (scheduled jobs).

alter table admins add column if not exists label text;
alter table admins add column if not exists role text check (role in ('owner','manager','assistant'));
alter table admins add column if not exists created_at timestamptz not null default now();

create table if not exists admin_log (
  id bigserial primary key,
  at timestamptz not null default now(),
  actor_id uuid,                    -- auth.uid() when an admin made the change
  actor text not null,              -- 'Kuda', 'Gideon', 'captain: Bastion FC', 'desk', 'player sign-up', 'system'
  tbl text not null,
  action text not null check (action in ('insert','update','delete')),
  row_id text,
  summary text,
  old_row jsonb,
  new_row jsonb
);
create index if not exists admin_log_at_idx on admin_log (at desc);
create index if not exists admin_log_actor_idx on admin_log (actor);
alter table admin_log enable row level security;
drop policy if exists admin_read on admin_log;
create policy admin_read on admin_log for select to authenticated using (is_admin());
-- no insert/update/delete policy: only the security-definer trigger below writes rows

-- Internal jobs can name themselves for the rest of the transaction: perform set_actor('system');
create or replace function set_actor(p text) returns void
language sql as $$ select set_config('app.actor', p, true) $$;

create or replace function log_actor(p_team uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare a admins; s text := nullif(current_setting('app.actor', true), ''); path text := coalesce(current_setting('request.path', true), '');
begin
  if s is not null then return s; end if;
  select * into a from admins where user_id = auth.uid();
  if a.user_id is not null then return coalesce(a.label, 'admin'); end if;
  if path like '%/rpc/rep_%' or path like '%/rpc/submit_result%' then
    return 'captain: ' || coalesce((select name from teams where id = p_team), 'unknown team');
  end if;
  if path like '%/rpc/desk_%' or path like '%/rpc/report_incident%' then return 'desk'; end if;
  if path like '%/rpc/register_player%' then return 'player sign-up'; end if;
  if auth.uid() is not null then return 'signed-in user'; end if;
  if path <> '' then return 'public'; end if;
  return 'system';
end $$;

create or replace function log_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb; n jsonb; r jsonb; team uuid; sm text; act text := lower(tg_op);
begin
  o := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r := coalesce(n, o);
  -- players: only status/active changes and deletes; teams: only standing changes
  if tg_table_name = 'players' and tg_op = 'UPDATE'
     and o->>'status' is not distinct from n->>'status' and o->>'active' is not distinct from n->>'active' then return null; end if;
  if tg_table_name = 'teams' and tg_op = 'UPDATE'
     and o->>'standing' is not distinct from n->>'standing' and o->>'standing_note' is not distinct from n->>'standing_note' then return null; end if;
  if tg_table_name = 'teams' and tg_op <> 'UPDATE' then return null; end if;
  -- never copy secrets or private contact details into the log
  o := o - 'token' - 'email' - 'phone'; n := n - 'token' - 'email' - 'phone';
  if tg_table_name = 'players' then
    o := jsonb_build_object('status', o->>'status', 'active', o->'active');
    n := jsonb_build_object('status', n->>'status', 'active', n->'active');
  end if;
  team := case when tg_table_name = 'teams' then (r->>'id')::uuid
               when tg_table_name = 'fixtures' then (r->>'home_team_id')::uuid
               else nullif(r->>'team_id','')::uuid end;
  sm := case tg_table_name
    when 'fixtures' then coalesce(r->>'code','') || ' ' ||
      coalesce((select short_name from teams where id = (r->>'home_team_id')::uuid),'?') || ' v ' ||
      coalesce((select short_name from teams where id = (r->>'away_team_id')::uuid),'?') || ': ' || coalesce(r->>'status','') ||
      case when r->>'home_goals' is not null then ' ' || (r->>'home_goals') || '-' || (r->>'away_goals') else '' end
    when 'goals' then 'goal by ' || coalesce((select display_name from players where id = (r->>'scorer_id')::uuid), 'unknown')
      || coalesce(', assist ' || (select display_name from players where id = (r->>'assist_id')::uuid), '')
    when 'cards' then coalesce(r->>'color','') || ' card: ' || coalesce((select display_name from players where id = (r->>'player_id')::uuid), 'unknown')
    when 'suspensions' then coalesce(r->>'reason','') || ' ban: ' || coalesce((select display_name from players where id = (r->>'player_id')::uuid), '?')
      || ' (' || coalesce(r->>'games', 'until further notice') || ' games)'
    when 'fines' then coalesce(r->>'reason','') || ' fine $' || coalesce(r->>'amount','') || ' ' || coalesce(r->>'status','') || ': '
      || coalesce((select display_name from players where id = (r->>'player_id')::uuid), '?')
    when 'news' then coalesce(r->>'title', r->>'headline', 'news post')
    when 'players' then coalesce(r->>'display_name','') || ': ' || coalesce(o->>'status','new') || ' → ' || coalesce(n->>'status','deleted')
    when 'teams' then coalesce(r->>'name','') || ' standing: ' || coalesce(o->>'standing','') || ' → ' || coalesce(n->>'standing','')
    when 'submissions' then 'result report from ' || coalesce((select name from teams where id = (r->>'team_id')::uuid),'?')
      || ' ' || coalesce(r->>'home_goals','') || '-' || coalesce(r->>'away_goals','') || ': ' || coalesce(r->>'status','')
      || coalesce(' (' || (r->>'approved_by') || ')', '')
    when 'staff_tokens' then coalesce(r->>'label','') || ' link ' || case when (r->>'active')::boolean then 'enabled' else 'disabled' end
    else tg_table_name end;
  if tg_table_name = 'players' and tg_op <> 'DELETE' then n := n || jsonb_build_object('display_name', r->>'display_name'); end if;
  insert into admin_log (actor_id, actor, tbl, action, row_id, summary, old_row, new_row)
  values (auth.uid(), log_actor(team), tg_table_name, act, r->>'id', left(sm, 300), o, n);
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['fixtures','goals','cards','suspensions','fines','news','players','teams','submissions','staff_tokens'] loop
    execute format('drop trigger if exists log_change on %I', t);
    execute format('create trigger log_change after insert or update or delete on %I for each row execute function log_change()', t);
  end loop;
end $$;

revoke execute on function log_actor(uuid), log_change() from public, anon, authenticated;
revoke execute on function set_actor(text) from public, anon, authenticated;

-- If there is exactly one admin today, it's Kuda: label it as the owner.
update admins set label = coalesce(label, 'Kuda'), role = coalesce(role, 'owner')
where (select count(*) from admins) = 1;
