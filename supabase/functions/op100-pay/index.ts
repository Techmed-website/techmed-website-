// op100-pay: starts a Paystack checkout for Operation 100 (join, upgrade or re-entry).
//
// The signed-in student (website/KAIRO shared login) sends { kind, subjects, return_url? }. The price is worked out
// here, never taken from the browser:
//   - member price for students with an active TECHMED class plan (public.entitlements cohort-*), public otherwise;
//   - Ultimate students pay nothing: we answer { free: true } and KAIRO calls cbt.op100_join_free instead.
// We write cbt.op100_orders (what is being bought) and a pending public.orders row (product_id 'operation-100'),
// then initialise Paystack. pay-verify / pay-webhook mark the order paid, and a database trigger enrols the student.
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });

const SUBJECTS = ["ENG", "MTH", "PHY", "CHM", "BIO"];
const NAMES: Record<string, string> = { ENG: "English", MTH: "Maths", PHY: "Physics", CHM: "Chemistry", BIO: "Biology" };
const ALLOWED_RETURN = [/^https:\/\/kairo\.techmedng\.com\//, /^https:\/\/(www\.)?techmedng\.com\//];
const DEFAULT_RETURN = "https://kairo.techmedng.com/op100/return";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: corsHeaders });
  if (req.method !== "POST") return json({ success: false, message: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const paystackSecret = Deno.env.get("PAYSTACK_SECRET_KEY");
  if (!url || !serviceKey || !paystackSecret) {
    return json({ success: false, message: "Payments are being set up. Please message 07044255045 on WhatsApp." }, 500);
  }
  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });

  // ── Who is paying ──
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: auth } = await admin.auth.getUser(token);
  const user = auth?.user;
  if (!user || user.is_anonymous || !user.email) {
    return json({ success: false, code: "sign_in", message: "Sign in with your TECHMED account to join Operation 100." }, 401);
  }
  const email = user.email.trim().toLowerCase();

  let body: { kind?: string; subjects?: string[]; return_url?: string };
  try { body = await req.json(); } catch { return json({ success: false, message: "Invalid request" }, 400); }
  const kind = body.kind ?? "join";
  if (!["join", "upgrade", "reentry"].includes(kind)) return json({ success: false, message: "Unknown request" }, 400);
  const asked = [...new Set((body.subjects ?? []).map((s) => String(s).toUpperCase()))].filter((s) => SUBJECTS.includes(s));

  const cbt = admin.schema("cbt");
  const [{ data: enrolment }, { data: rules }, { data: cfg }] = await Promise.all([
    cbt.from("op100_enrolments").select("status, subjects").eq("user_id", user.id).maybeSingle(),
    cbt.from("op100_rule_acceptances").select("version").eq("user_id", user.id).order("accepted_at", { ascending: false }).limit(1),
    cbt.from("op100_config").select("rules_version, start_date, end_date, late_join_hour").maybeSingle(),
  ]);
  if (!rules?.length) return json({ success: false, code: "rules", message: "Read and tick every rule first." }, 400);

  // ── Dates (Lagos is UTC+1 all year). Same rule as cbt._op100_first_day(): from late_join_hour the race starts tomorrow. ──
  if (cfg?.end_date) {
    const lagos = new Date(Date.now() + 60 * 60 * 1000);
    const today = lagos.toISOString().slice(0, 10);
    const addDay = (d: string) => new Date(Date.parse(d + "T00:00:00Z") + 86400000).toISOString().slice(0, 10);
    let firstDay = lagos.getUTCHours() >= (cfg.late_join_hour ?? 22) ? addDay(today) : today;
    if (cfg.start_date && firstDay < cfg.start_date) firstDay = cfg.start_date;
    if (today > cfg.end_date || (kind !== "upgrade" && firstDay > cfg.end_date)) {
      return json({ success: false, code: "ended", message: "Operation 100 has ended." }, 400);
    }
  }

  // Current subject codes, for upgrades and re-entry.
  let current: string[] = [];
  if (enrolment?.subjects?.length) {
    const { data: subs } = await cbt.from("subjects").select("id, code").in("id", enrolment.subjects);
    current = (subs ?? []).map((s: { code: string }) => s.code);
  }

  let subjects: string[];
  let count: number;
  let currentCount = 0;
  if (kind === "join") {
    if (enrolment) return json({ success: false, message: "You are already in Operation 100." }, 400);
    if (asked.length < 1 || asked.length > 4) return json({ success: false, message: "Choose 1 to 4 subjects." }, 400);
    subjects = asked; count = asked.length;
  } else if (kind === "upgrade") {
    if (!enrolment || enrolment.status !== "active") return json({ success: false, message: "Only students in the race can add a subject." }, 400);
    const added = asked.filter((s) => !current.includes(s));
    if (!added.length || current.length + added.length > 4) return json({ success: false, message: "Choose a new subject (4 subjects at most)." }, 400);
    subjects = added; count = current.length + added.length; currentCount = current.length;
  } else {
    if (!enrolment || !["removed", "withdrawn"].includes(enrolment.status)) return json({ success: false, message: "Re-entry is for students who left the race." }, 400);
    subjects = current; count = current.length;
  }

  // ── Price ──
  const nowIso = new Date().toISOString();
  const { data: plans } = await admin.from("entitlements")
    .select("resource_id, user_id, customer_email, expires_at")
    .or("resource_id.like.cohort-%,resource_id.eq.ultimate").eq("is_active", true).is("revoked_at", null)
    .or(`user_id.eq.${user.id},customer_email.eq.${email}`);
  const active = (plans ?? []).filter((p: { expires_at: string | null }) => !p.expires_at || p.expires_at > nowIso);
  if (active.some((p: { resource_id: string }) => p.resource_id === "cohort-ultimate" || p.resource_id === "ultimate")) {
    return json({ success: true, free: true, message: "Ultimate students join Operation 100 free." });
  }
  const priceType = active.some((p: { resource_id: string }) => p.resource_id.startsWith("cohort-")) ? "member" : "public";
  const { data: amount, error: priceErr } = await cbt.rpc("op100_price",
    { p_kind: kind, p_price_type: priceType, p_subjects: count, p_current: currentCount });
  if (priceErr || !amount || amount <= 0) {
    console.error("op100 price failed", priceErr);
    return json({ success: false, message: "Could not work out the price. Please try again." }, 500);
  }

  // ── Orders ──
  const reference = `techmed_op100_${kind}_${Date.now()}_${crypto.randomUUID().slice(0, 8)}`;
  const label = kind === "join" ? `${count} subject${count > 1 ? "s" : ""}` : kind === "upgrade" ? `add ${subjects.map((s) => NAMES[s]).join(", ")}` : "re-entry";
  const productName = `Operation 100 (${label})`;
  const name = (user.user_metadata?.full_name ?? user.user_metadata?.name ?? "TECHMED Student") as string;

  const { error: o1 } = await cbt.from("op100_orders").insert({
    reference, user_id: user.id, kind, subjects, price_type: priceType, amount,
  });
  if (o1) {
    console.error("op100_orders insert failed", o1);
    return json({ success: false, message: "Could not start your order. Please try again." }, 500);
  }
  const { error: o2 } = await admin.from("orders").insert({
    reference, product_id: "operation-100", product_name: productName, amount, email,
    customer_name: name, status: "pending",
  });
  if (o2) {
    console.error("orders insert failed", o2);
    return json({ success: false, message: "Could not start your order. Please try again." }, 500);
  }

  const back = body.return_url && ALLOWED_RETURN.some((r) => r.test(body.return_url!)) ? body.return_url : DEFAULT_RETURN;
  const callback = `${back}${back.includes("?") ? "&" : "?"}reference=${encodeURIComponent(reference)}`;

  const res = await fetch("https://api.paystack.co/transaction/initialize", {
    method: "POST",
    headers: { Authorization: `Bearer ${paystackSecret}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      email, amount: amount * 100, reference, callback_url: callback,
      metadata: { product_id: "operation-100", product_name: productName, customer_name: name, op100_kind: kind,
                  op100_subjects: subjects, price_type: priceType },
    }),
  });
  const pj = await res.json().catch(() => ({}));
  if (!res.ok || !pj?.status || !pj?.data?.authorization_url) {
    console.error("Paystack initialize failed", pj);
    await admin.from("orders").update({ status: "failed", rejection_reason: pj?.message ?? "Paystack initialize failed", updated_at: nowIso })
      .eq("reference", reference);
    return json({ success: false, message: pj?.message ?? "Could not reach Paystack. Please try again." }, 502);
  }

  return json({ success: true, authorization_url: pj.data.authorization_url, reference, amount, price_type: priceType, product_name: productName });
});
