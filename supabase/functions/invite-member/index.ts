import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json(405, { error: "Method not allowed." });
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json(401, { error: "Authentication required." });

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const redirectBase = Deno.env.get("APP_INVITE_REDIRECT_URL");
  if (!url || !anon || !service || !redirectBase) return json(500, { error: "Invitation service is not configured." });

  const userClient = createClient(url, anon, { global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false } });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) return json(401, { error: "Invalid authentication session." });

  let payload: { email?: string; organization_id?: string; branch_id?: string | null; role_id?: string; expires_in_hours?: number };
  try { payload = await request.json(); } catch { return json(400, { error: "Invalid JSON body." }); }
  if (typeof payload.email !== "string" || typeof payload.organization_id !== "string" || typeof payload.role_id !== "string")
    return json(400, { error: "Email, organization_id, and role_id are required." });

  const { data: invitationId, error: rpcError } = await userClient.rpc("create_membership_invitation", {
    p_email: payload.email, p_organization_id: payload.organization_id, p_branch_id: payload.branch_id ?? null,
    p_role_id: payload.role_id, p_expires_in_hours: payload.expires_in_hours ?? 72,
  });
  if (rpcError || !invitationId) return json(403, { error: rpcError?.message ?? "Invitation could not be created." });

  const adminClient = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const redirect = new URL(redirectBase);
  redirect.searchParams.set("invitation_id", invitationId);
  const { error: inviteError } = await adminClient.auth.admin.inviteUserByEmail(payload.email.trim().toLowerCase(), {
    redirectTo: redirect.toString(), data: { invitation_id: invitationId },
  });
  if (inviteError) {
    await userClient.rpc("revoke_membership_invitation", { p_invitation_id: invitationId });
    return json(502, { error: "Invitation email failed; the pending invitation was revoked." });
  }
  return json(200, { invitation_id: invitationId, expires_in_hours: payload.expires_in_hours ?? 72 });
});
