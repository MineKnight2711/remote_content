// Worker phục vụ nội dung từ xa cho nhiều app, đọc từ R2.
//
//   GET /v1/{app}/{env}/manifest.json  -> apps/{app}/manifests/{env}/current.json
//   GET /v1/{app}/o/{sha256}.json      -> apps/{app}/objects/{sha256}.json
//
// Manifest cache ngắn (60s), file nội dung bất biến cache 1 năm. Chỉ có
// GET/HEAD, không liệt kê bucket. Việc ghi do script publish (wrangler) làm.

const APP_RE = /^[a-z0-9_-]{1,64}$/;
const ENV_RE = /^(staging|prod)$/;
const SHA_RE = /^[a-f0-9]{64}$/;

const MANIFEST_CACHE = 'public, max-age=60';
const OBJECT_CACHE = 'public, max-age=31536000, immutable';

export default {
  async fetch(request, env, ctx) {
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return text('Method Not Allowed', 405, { Allow: 'GET, HEAD' });
    }

    const url = new URL(request.url);
    const route = resolve(url.pathname);
    if (!route) {
      return text('Not Found', 404);
    }

    // Cache API của edge chỉ có tác dụng trên custom domain; trên
    // *.workers.dev các lệnh cache là no-op nên mỗi request đọc thẳng R2.
    const cache = caches.default;
    const cacheKey = new Request(url.origin + url.pathname, { method: 'GET' });
    let response = await cache.match(cacheKey);

    if (!response) {
      const object = await env.CONTENT.get(route.key);
      if (!object) {
        return text('Not Found', 404, { 'Cache-Control': 'public, max-age=30' });
      }
      const headers = new Headers({
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': route.cacheControl,
        ETag: object.httpEtag,
        'X-Content-Type-Options': 'nosniff',
        'Access-Control-Allow-Origin': '*',
      });
      response = new Response(object.body, { headers });
      ctx.waitUntil(cache.put(cacheKey, response.clone()));
    }

    const etag = response.headers.get('ETag');
    const ifNoneMatch = request.headers.get('If-None-Match');
    if (etag && ifNoneMatch && matchesEtag(ifNoneMatch, etag)) {
      return new Response(null, { status: 304, headers: response.headers });
    }

    if (request.method === 'HEAD') {
      return new Response(null, { status: response.status, headers: response.headers });
    }
    return response;
  },
};

function resolve(pathname) {
  const parts = pathname.split('/').filter(Boolean);
  if (parts.length !== 4 || parts[0] !== 'v1' || !APP_RE.test(parts[1])) {
    return null;
  }
  const app = parts[1];

  if (ENV_RE.test(parts[2]) && parts[3] === 'manifest.json') {
    return {
      key: `apps/${app}/manifests/${parts[2]}/current.json`,
      cacheControl: MANIFEST_CACHE,
    };
  }

  if (parts[2] === 'o' && parts[3].endsWith('.json')) {
    const sha = parts[3].slice(0, -'.json'.length);
    if (SHA_RE.test(sha)) {
      return { key: `apps/${app}/objects/${sha}.json`, cacheControl: OBJECT_CACHE };
    }
  }
  return null;
}

function matchesEtag(header, etag) {
  const normalize = (value) => value.trim().replace(/^W\//, '');
  const target = normalize(etag);
  return header.split(',').some((value) => {
    const candidate = normalize(value);
    return candidate === '*' || candidate === target;
  });
}

function text(body, status, extraHeaders = {}) {
  return new Response(body, {
    status,
    headers: { 'Content-Type': 'text/plain; charset=utf-8', ...extraHeaders },
  });
}
