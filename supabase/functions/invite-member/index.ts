import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json(405, { error: "Method not allowed." });

  const authorization = req.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) {
    return json(401, { error: "Authentication is required." });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return json(500, { error: "Invitation service is not configured." });
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData.user) return json(401, { error: "Invalid or expired session." });

  let body: {
    organization_id?: string;
    branch_id?: string | null;
    email?: string;
    full_name?: string;
    phone?: string | null;
    role_id?: string;
    expires_in_days?: number;
    redirect_to?: string;
  };
  try {
    body = await req.json();
  } catch {
    return json(400, { error: "Invalid JSON body." });
  }

  const { data: invitationId, error: invitationError } = await userClient.rpc(
    "create_membership_invitation",
    {
      p_organization_id: body.organization_id,
      p_branch_id: body.branch_id ?? null,
      p_email: body.email,
      p_full_name: body.full_name,
      p_phone: body.phone ?? null,
      p_role_id: body.role_id,
      p_expires_in_days: body.expires_in_days ?? 7,
    },
  );

  if (invitationError || !invitationId) {
    return json(403, { error: invitationError?.message ?? "Invitation was rejected." });
  }

  const { data: inviteData, error: inviteError } = await adminClient.auth.admin.inviteUserByEmail(
    String(body.email).trim().toLowerCase(),
    {
      data: { membership_invitation_id: invitationId },
      ...(body.redirect_to ? { redirectTo: body.redirect_to } : {}),
    },
  );

  if (inviteError) {
    await userClient.rpc("cancel_membership_invitation", {
      p_invitation_id: invitationId,
    });
    return json(502, { error: "The invitation could not be sent. No active invitation was retained." });
  }

  return json(200, {
    invitation_id: invitationId,
    invited_user_id: inviteData.user?.id ?? null,
    email: String(body.email).trim().toLowerCase(),
    expires_in_days: body.expires_in_days ?? 7,
  });
});
