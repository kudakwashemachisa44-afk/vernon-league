// Sends queued emails from the `outbox` table through Resend.
// Runs automatically: every new outbox row pings this function (database trigger).
// Secrets to set in Supabase > Edge Functions > Secrets:
//   RESEND_API_KEY  – from resend.com > API Keys
//   MAIL_FROM       – e.g. "Vernon Men's Indoor <league@yourdomain.com>" (domain verified in Resend)
//   MAIL_REPLY_TO   – optional, where replies go (e.g. the league inbox)
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const esc = (s: string) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]!));

function html(subject: string, body: string) {
  const text = esc(body).replace(/(https?:\/\/[^\s<]+)/g, '<a href="$1" style="color:#17734a">$1</a>').replace(/\n/g, "<br>");
  return `<!doctype html><html><body style="margin:0;background:#edf1ee;font-family:Arial,Helvetica,sans-serif;color:#13201a">
  <table width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:24px 12px">
  <table width="100%" style="max-width:560px;background:#ffffff;border-radius:12px;border:1px solid #d6dfd9" cellpadding="0" cellspacing="0">
  <tr><td style="padding:18px 24px;border-bottom:1px solid #d6dfd9;font-weight:bold;letter-spacing:.04em;text-transform:uppercase;font-size:13px">Vernon Men's Indoor</td></tr>
  <tr><td style="padding:24px;font-size:15px;line-height:1.55"><h1 style="font-size:18px;margin:0 0 14px">${esc(subject)}</h1>${text}</td></tr>
  <tr><td style="padding:14px 24px;border-top:1px solid #d6dfd9;font-size:12px;color:#5a6a62">Automatic message from the league website, run by KBM Software.</td></tr>
  </table></td></tr></table></body></html>`;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const key = Deno.env.get("RESEND_API_KEY");
  if (!key) return json({ ok: false, reason: "RESEND_API_KEY is not set yet; emails stay queued." });
  const from = Deno.env.get("MAIL_FROM") ?? "Vernon Men's Indoor <onboarding@resend.dev>";
  const replyTo = Deno.env.get("MAIL_REPLY_TO") || undefined;
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  const { data: rows, error } = await db.from("outbox").select("*").eq("status", "pending").lt("attempts", 3)
    .order("created_at").limit(25);
  if (error) return json({ ok: false, error: error.message }, 500);

  let sent = 0, failed = 0;
  for (const m of rows ?? []) {
    // claim the row first so two runs never send the same email twice
    const claim = await db.from("outbox").update({ attempts: m.attempts + 1 }).eq("id", m.id).eq("attempts", m.attempts).select("id");
    if (!claim.data?.length) continue;
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from, to: [m.to_email], subject: m.subject, text: m.body, html: html(m.subject, m.body), reply_to: replyTo }),
    });
    if (r.ok) { sent++; await db.from("outbox").update({ status: "sent", sent_at: new Date().toISOString(), error: null }).eq("id", m.id); }
    else {
      failed++;
      const msg = (await r.text()).slice(0, 500);
      await db.from("outbox").update({ status: m.attempts + 1 >= 3 ? "failed" : "pending", error: msg }).eq("id", m.id);
    }
  }
  return json({ ok: true, sent, failed });
});
