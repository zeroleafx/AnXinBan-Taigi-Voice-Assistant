// Only explicit bearer tokens are accepted. No cookies or credentials mode.
const cors = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'POST, OPTIONS',
  'access-control-allow-headers': 'authorization, apikey, x-client-info, content-type, x-region',
};
const reply = (status, code) => Response.json({ code }, {
  status, headers: { ...cors, "cache-control": "no-store" },
});

export async function handle(request, {url, key, admin}, send = fetch) {
  if (request.method === 'OPTIONS') return new Response(null,{status:204,headers:cors});
  if (request.method !== "POST") return reply(405, "post_required");
  const authorization = request.headers.get("authorization");
  if (!/^Bearer [^ ]+$/i.test(authorization ?? "")) return reply(401, "login_required");
  const body = await request.json().catch(() => null);
  if (body?.confirm !== "DELETE" || typeof body.expectedUser !== "string")
    return reply(400, "confirmation_required");
  if (!url || !key || !admin) return reply(503, "not_configured");
  try {
    const headers = { apikey: key, authorization };
    const current = await send(url + "/auth/v1/user", { headers });
    if (!current.ok) return reply(401, "login_required");
    const {id} = await current.json();
    if (!id || id !== body.expectedUser) return reply(409, "account_changed");
    const check = await send(url + "/rest/v1/rpc/account_deletion_identity", {
      method: "POST", headers: {...headers, "content-type":"application/json"}, body: "{}",
    });
    if (!check.ok) return reply(503, "verification_failed");
    if ((await check.json()) !== id) return reply(403, "reauthenticate");
    const result = await send(url + "/auth/v1/admin/users/" + encodeURIComponent(id), {
      method: "DELETE", headers: {apikey: admin, authorization: "Bearer " + admin},
    });
    return result.ok ? reply(200, "deleted") : reply(502, "deletion_failed");
  } catch {
    return reply(503, "unavailable");
  }
}
