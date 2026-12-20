// bridgework file storage: hands out one-time Backblaze B2 links so the B2 keys never reach the app.
// Paste all of this into Supabase: Edge Functions, Deploy a new function, Via Editor. Name the function "files".
// Needs these secrets (Edge Functions, Secrets): B2_KEY_ID, B2_APP_KEY, B2_BUCKET, B2_ENDPOINT, APP_ORIGIN

const env = (k: string) => Deno.env.get(k) || '';
const B2_KEY_ID = env('B2_KEY_ID'), B2_APP_KEY = env('B2_APP_KEY'), BUCKET = env('B2_BUCKET');
const ENDPOINT = env('B2_ENDPOINT').replace(/^https?:\/\//, '').replace(/\/+$/, '');
const REGION = env('B2_REGION') || (ENDPOINT.match(/^s3\.([a-z0-9-]+)\./) || [])[1] || 'us-east-005';
const ORIGINS = (env('APP_ORIGIN') || 'https://jonahwolk.github.io').split(',').map(s => s.trim().replace(/\/+$/, '')).filter(Boolean);
const SB_URL = env('SUPABASE_URL'), SERVICE = env('SUPABASE_SERVICE_ROLE_KEY');
const MB = 1024 * 1024;
const LIMITS: Record<string, number> = {demo: 250 * MB, clip: 25 * MB, project: 4096 * MB};
const PART = 16 * MB, SINGLE_MAX = 48 * MB;

function corsHeaders(req: Request): Record<string, string> {
  return {
    'Access-Control-Allow-Origin': req.headers.get('Origin') || '*',
    'Access-Control-Allow-Headers': req.headers.get('Access-Control-Request-Headers') || 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Vary': 'Origin'
  };
}
const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map(x => x.toString(16).padStart(2, '0')).join('');
const sha256 = async (d: string) => hex(await crypto.subtle.digest('SHA-256', enc.encode(d)));
async function hmac(key: string | ArrayBuffer, msg: string) {
  const k = await crypto.subtle.importKey('raw', typeof key === 'string' ? enc.encode(key) : key, {name: 'HMAC', hash: 'SHA-256'}, false, ['sign']);
  return crypto.subtle.sign('HMAC', k, enc.encode(msg));
}
async function signingKey(date: string) {
  let k = await hmac('AWS4' + B2_APP_KEY, date);
  k = await hmac(k, REGION); k = await hmac(k, 's3'); return hmac(k, 'aws4_request');
}
const uriEnc = (s: string) => encodeURIComponent(s).replace(/[!'()*]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase());
const pathFor = (key: string) => '/' + BUCKET + '/' + key.split('/').map(uriEnc).join('/');
const stamps = () => { const iso = new Date().toISOString().replace(/[:-]|\.\d{3}/g, ''); return [iso, iso.slice(0, 8)]; };
const queryString = (q: Record<string, string>) => Object.keys(q).sort().map(k => `${uriEnc(k)}=${uriEnc(q[k])}`).join('&');

async function presign(method: string, key: string, query: Record<string, string> = {}, expires = 3600) {
  const [stamp, date] = stamps(), scope = `${date}/${REGION}/s3/aws4_request`;
  const q = {...query, 'X-Amz-Algorithm': 'AWS4-HMAC-SHA256', 'X-Amz-Credential': `${B2_KEY_ID}/${scope}`, 'X-Amz-Date': stamp, 'X-Amz-Expires': String(expires), 'X-Amz-SignedHeaders': 'host'};
  const qs = queryString(q);
  const canon = [method, pathFor(key), qs, `host:${ENDPOINT}\n`, 'host', 'UNSIGNED-PAYLOAD'].join('\n');
  const sig = hex(await hmac(await signingKey(date), ['AWS4-HMAC-SHA256', stamp, scope, await sha256(canon)].join('\n')));
  return `https://${ENDPOINT}${pathFor(key)}?${qs}&X-Amz-Signature=${sig}`;
}
async function s3(method: string, key: string, query: Record<string, string> = {}, body = '') {
  const [stamp, date] = stamps(), scope = `${date}/${REGION}/s3/aws4_request`;
  const hash = await sha256(body), qs = queryString(query);
  const h: Record<string, string> = {host: ENDPOINT, 'x-amz-content-sha256': hash, 'x-amz-date': stamp};
  const names = Object.keys(h).sort();
  const canon = [method, pathFor(key), qs, names.map(n => `${n}:${h[n]}\n`).join(''), names.join(';'), hash].join('\n');
  const sig = hex(await hmac(await signingKey(date), ['AWS4-HMAC-SHA256', stamp, scope, await sha256(canon)].join('\n')));
  return fetch(`https://${ENDPOINT}${pathFor(key)}${qs ? '?' + qs : ''}`, {
    method, body: body || undefined,
    headers: {'x-amz-content-sha256': hash, 'x-amz-date': stamp, Authorization: `AWS4-HMAC-SHA256 Credential=${B2_KEY_ID}/${scope}, SignedHeaders=${names.join(';')}, Signature=${sig}`}
  });
}
async function rest(path: string, init: RequestInit = {}) {
  const r = await fetch(`${SB_URL}/rest/v1/${path}`, {...init, headers: {apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, 'Content-Type': 'application/json', Prefer: 'return=representation', ...(init.headers || {})}});
  const t = await r.text(); const d = t ? JSON.parse(t) : null;
  if (!r.ok) throw new Error((d && (d.message || d.error)) || r.statusText);
  return d;
}
const rpc = (fn: string, args: unknown) => rest('rpc/' + fn, {method: 'POST', body: JSON.stringify(args)});
async function currentUser(req: Request) {
  const r = await fetch(`${SB_URL}/auth/v1/user`, {headers: {apikey: SERVICE, Authorization: req.headers.get('Authorization') || ''}});
  if (!r.ok) return null; const u = await r.json(); return u && u.id ? u : null;
}

Deno.serve(async (req) => {
  const cors = corsHeaders(req);
  const reply = (o: unknown, status = 200) => new Response(JSON.stringify(o), {status, headers: {...cors, 'Content-Type': 'application/json'}});
  if (req.method === 'OPTIONS') return new Response('ok', {headers: cors});
  try {
    if (!B2_KEY_ID || !B2_APP_KEY || !BUCKET || !ENDPOINT) return reply({error: 'Cloud storage isn’t set up yet: the Backblaze secrets are missing in Supabase.'}, 500);
    const user = await currentUser(req); if (!user) return reply({error: 'Sign in first'}, 401);
    const uid = user.id, body = await req.json().catch(() => ({})), action = body.action;

    if (action === 'usage') { const [u] = await rpc('storage_usage', {uid}); return reply(u); }

    if (action === 'sign-upload') {
      const kind = String(body.kind), size = Math.max(1, Math.floor(Number(body.size) || 0));
      if (!LIMITS[kind]) return reply({error: 'Unknown file type'}, 400);
      if (size > LIMITS[kind]) return reply({error: `That file is too big. The limit is ${Math.round(LIMITS[kind] / MB)} MB.`}, 400);
      if (kind === 'project') {
        const [p] = await rest(`profiles?id=eq.${uid}&select=per_label_unlocked`);
        if (!p || !p.per_label_unlocked) return reply({error: 'Project files need extended access. Enter an unlock code in Account and settings.', code: 'locked'}, 403);
      }
      const [u] = await rpc('storage_usage', {uid});
      if (Number(u.used) + size > Number(u.limit_bytes)) return reply({error: 'Your cloud storage is full', code: 'full', used: u.used, limit: u.limit_bytes}, 403);
      const id = crypto.randomUUID();
      const ext = ((String(body.name || '').match(/\.([A-Za-z0-9]{1,8})$/) || [])[1] || 'bin').toLowerCase();
      const key = `${uid}/${id}.${ext}`;
      const row: Record<string, unknown> = {id, owner: uid, object_key: key, kind, name: String(body.name || '').slice(0, 300), mime: String(body.mime || '').slice(0, 100), size, status: 'pending'};
      if (size <= SINGLE_MAX) {
        await rest('stored_files', {method: 'POST', body: JSON.stringify(row)});
        return reply({fileId: id, url: await presign('PUT', key, {}, 3 * 3600)});
      }
      const r = await s3('POST', key, {uploads: ''}); const x = await r.text();
      const uploadId = (x.match(/<UploadId>([^<]+)<\/UploadId>/) || [])[1];
      if (!r.ok || !uploadId) throw new Error('Backblaze wouldn’t start the upload: ' + x.slice(0, 200));
      row.upload_id = uploadId;
      await rest('stored_files', {method: 'POST', body: JSON.stringify(row)});
      const parts: string[] = [];
      for (let i = 1; i <= Math.ceil(size / PART); i++) parts.push(await presign('PUT', key, {partNumber: String(i), uploadId}, 12 * 3600));
      return reply({fileId: id, partSize: PART, parts});
    }

    if (action === 'complete-upload') {
      const [f] = await rest(`stored_files?id=eq.${encodeURIComponent(body.fileId)}&owner=eq.${uid}&select=*`);
      if (!f) return reply({error: 'That upload wasn’t found'}, 404);
      if (f.upload_id) {
        const lr = await s3('GET', f.object_key, {uploadId: f.upload_id, 'max-parts': '1000'}); const lx = await lr.text();
        if (!lr.ok) throw new Error('Backblaze couldn’t list the uploaded parts');
        const parts = [...lx.matchAll(/<Part>[\s\S]*?<PartNumber>(\d+)<\/PartNumber>[\s\S]*?<ETag>([^<]+)<\/ETag>[\s\S]*?<\/Part>/g)].map(m => ({n: +m[1], etag: m[2]})).sort((p, q) => p.n - q.n);
        const xml = `<CompleteMultipartUpload>${parts.map(p => `<Part><PartNumber>${p.n}</PartNumber><ETag>${p.etag}</ETag></Part>`).join('')}</CompleteMultipartUpload>`;
        const cr = await s3('POST', f.object_key, {uploadId: f.upload_id}, xml); const ct = await cr.text();
        if (!cr.ok || /<Error>/.test(ct)) throw new Error('Backblaze couldn’t put the upload together: ' + ct.slice(0, 200));
      }
      const hr = await s3('HEAD', f.object_key);
      if (!hr.ok) return reply({error: 'The file didn’t arrive. Try uploading it again.'}, 400);
      const size = Number(hr.headers.get('content-length')) || f.size;
      await rest(`stored_files?id=eq.${f.id}`, {method: 'PATCH', body: JSON.stringify({status: 'ready', size, upload_id: null})});
      return reply({ok: true, size});
    }

    if (action === 'sign-download') {
      const ids: string[] = (body.fileIds || [body.fileId]).filter(Boolean).slice(0, 60);
      const urls: Record<string, string> = {};
      for (const id of ids) {
        if (!/^[0-9a-f-]{36}$/i.test(id)) continue;
        if (!(await rpc('can_read_file', {uid, file_id: id}))) continue;
        const [f] = await rest(`stored_files?id=eq.${id}&select=object_key,name,status`);
        if (!f || f.status !== 'ready') continue;
        const q: Record<string, string> = body.download && f.name ? {'response-content-disposition': `attachment; filename="${String(f.name).replace(/["\\\r\n]/g, '')}"`} : {};
        urls[id] = await presign('GET', f.object_key, q, 3600);
      }
      return reply({urls});
    }

    if (action === 'delete') {
      for (const id of (body.fileIds || []).slice(0, 100)) {
        if (!/^[0-9a-f-]{36}$/i.test(id)) continue;
        const [f] = await rest(`stored_files?id=eq.${id}&owner=eq.${uid}&select=object_key,upload_id`);
        if (!f) continue;
        if (f.upload_id) await s3('DELETE', f.object_key, {uploadId: f.upload_id});
        await s3('DELETE', f.object_key);
        await rest(`stored_files?id=eq.${id}`, {method: 'DELETE'});
      }
      return reply({ok: true});
    }

    if (action === 'setup') {
      const keyId = env('B2_SETUP_KEY_ID') || B2_KEY_ID, appKey = env('B2_SETUP_KEY') || B2_APP_KEY;
      const ar = await fetch('https://api.backblazeb2.com/b2api/v3/b2_authorize_account', {headers: {Authorization: 'Basic ' + btoa(keyId + ':' + appKey)}});
      const au = await ar.json();
      if (!ar.ok) return reply({error: 'Backblaze didn’t accept the key: ' + (au.message || ar.status)}, 400);
      const api = au.apiInfo.storageApi; let bucketId = api.bucketId;
      if (!bucketId) {
        const lr = await fetch(`${api.apiUrl}/b2api/v3/b2_list_buckets`, {method: 'POST', headers: {Authorization: au.authorizationToken}, body: JSON.stringify({accountId: au.accountId, bucketName: BUCKET})});
        const lb = await lr.json(); bucketId = lb.buckets && lb.buckets[0] && lb.buckets[0].bucketId;
      }
      if (!bucketId) return reply({error: `Backblaze has no bucket named ${BUCKET} for this key`}, 400);
      const ur = await fetch(`${api.apiUrl}/b2api/v3/b2_update_bucket`, {method: 'POST', headers: {Authorization: au.authorizationToken}, body: JSON.stringify({
        accountId: au.accountId, bucketId,
        corsRules: [{corsRuleName: 'bridgeworkApp', allowedOrigins: ORIGINS, allowedOperations: ['s3_get', 's3_head', 's3_put'], allowedHeaders: ['*'], exposeHeaders: ['ETag'], maxAgeSeconds: 3600}],
        lifecycleRules: [{fileNamePrefix: '', daysFromHidingToDeleting: 1, daysFromUploadingToHiding: null}]
      })});
      const ud = await ur.json();
      if (!ur.ok) return reply({error: ur.status === 401 ? 'needs-setup-key' : 'Backblaze said: ' + (ud.message || ur.status)}, 400);
      return reply({ok: true});
    }

    return reply({error: 'Unknown action'}, 400);
  } catch (e) {
    console.error(e);
    return reply({error: String((e as Error).message || e)}, 500);
  }
});
