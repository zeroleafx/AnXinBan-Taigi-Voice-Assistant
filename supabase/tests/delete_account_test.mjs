import test from 'node:test';
import assert from 'node:assert/strict';
import { handle } from '../functions/delete-account/handler.mjs';

for (const [name, auth, confirm, expectedUser, session, status, calls] of [
  ['missing bearer', false, 'DELETE', 'me', 'me', 401, 0],
  ['missing confirmation', true, '', 'me', 'me', 400, 0],
  ['another account', true, 'DELETE', 'other', 'me', 409, 1],
  ['expired session', true, 'DELETE', 'me', null, 403, 2],
  ['session mismatch', true, 'DELETE', 'me', 'other', 403, 2],
  ['self deletion', true, 'DELETE', 'me', 'me', 200, 3],
  ['admin failure', true, 'DELETE', 'me', 'me', 502, 3],
]) test(name, async () => {
  const req = new Request('https://example.invalid', {method:'POST',
    headers:auth ? {Authorization:'Bearer token'} : {},
    body: JSON.stringify({expectedUser,confirm})});
  const seen = [];
  const response = await handle(req,{url:'https://db.invalid',key:'public',admin:'private'},
    async (url, options) => {
      seen.push([url,options]);
      if (seen.length === 1) return Response.json({id:'me'});
      if (seen.length === 2) return Response.json(session);
      return new Response(null,{status:status===502 ? 500 : 200});
    });
  assert.equal(response.status,status);
  assert.equal(seen.length,calls);
  for (const [,options] of seen.slice(0,2)) assert.equal(options.headers.authorization,'Bearer token');
  if (calls===3) {
    assert.equal(seen[2][0],'https://db.invalid/auth/v1/admin/users/me');
    assert.equal(seen[2][1].method,'DELETE');
  }
});
