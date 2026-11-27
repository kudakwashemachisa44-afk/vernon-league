# Vernon Men's Indoor Hub

Fixtures, live table, stats, squads and a captain result form for the Vernon Men's Indoor league. Built and run by KB Media. **Concept** until the league signs off.

- **Live site:** `index.html` + `app.js`, data from Supabase (`config.js`).
- **Demo with sample data:** `demo.html` (for the promo video and survey).
- **Database:** `supabase/schema.sql` (tables, security rules, captain and admin functions) and `supabase/seed.sql` (2026-27 schedule, teams, Alba squad).

## How results work
1. Each team's captain gets a private link (`?c=TOKEN#captain`) from the Admin page.
2. Captain reports score and scorers. It lands as *pending*.
3. Admin signs in at `#admin` and approves. The table and stats update.

## Adding another league
Insert a new row in `leagues`, a `season`, its `teams` and `fixtures`, then deploy a copy of the site with a different `league` slug in `config.js`.

## League operations (added Nov 2026)
- **Register** (`?join=TEAMCODE#register`): players sign up under their team; the rep approves. One team per email.
- **Team portal** (`?c=TOKEN#captain`): reps approve/decline/remove players (reason required, player emailed automatically), publish fee and refund terms, invite free agents, report results.
- **Front desk** (`?d=TOKEN#desk`): tonight's rosters, tap to check in; suspended/unpaid/removed players flagged; private incident reports.
- **Rules & policies, Contact, Free agents** pages.
- **Admin > League operations**: incidents, messages, team standing (warning / final warning), roster history, staff links, email log.
- **Email**: queued in `outbox`, sent by the `send-email` edge function through Resend. Set secrets `RESEND_API_KEY`, `MAIL_FROM` (and optional `MAIL_REPLY_TO`) in Supabase.
- Database: `supabase/007_registration_roster_desk.sql`. Nothing in the system handles money.
