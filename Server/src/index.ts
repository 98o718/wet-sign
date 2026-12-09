import qrcode from "qrcode-generator";

export interface Env {
  IPA: R2Bucket;
  UPLOAD_TOKEN?: string;
  READ_TOKEN?: string;
  LINK_TTL_HOURS: string;
  MAX_IPA_BYTES: string;
}

interface LinkRecord {
  status: "uploading" | "live";
  name: string;
  version: string;
  bundleID: string;
  size: number;
  uploadId?: string;
  created: number;
  expires: number;
  permanent?: boolean;
  icon?: boolean;
}

// Stay under the Workers Free plan's 100 MB request body limit.
const CHUNK_LIMIT = 90 * 1024 * 1024;
const ID_PATTERN = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname;
    try {
      if (path === "/genPlist" && request.method === "GET") return genPlist(url);

      if (path === "/api/links" && request.method === "POST") return await createLink(request, env);

      if (path === "/api/apps" && request.method === "GET") {
        if (!readAuthorized(request, env)) return unauthorizedRead();
        return await listApps(env);
      }

      if (path === "/api/records" && request.method === "GET") return await listRecords(request, env);

      const part = path.match(new RegExp(`^/api/links/(${ID_PATTERN})/parts/(\\d+)$`));
      if (part && request.method === "PUT") return await uploadPart(request, env, part[1], Number(part[2]));

      const whole = path.match(new RegExp(`^/api/links/(${ID_PATTERN})/file$`));
      if (whole && request.method === "PUT") return await putWholeFile(request, env, url, whole[1]);

      const iconUpload = path.match(new RegExp(`^/api/links/(${ID_PATTERN})/icon$`));
      if (iconUpload && request.method === "PUT") return await putIcon(request, env, iconUpload[1]);

      const icon = path.match(new RegExp(`^/icon/(${ID_PATTERN})$`));
      if (icon && (request.method === "GET" || request.method === "HEAD")) {
        if (!readAuthorized(request, env)) return unauthorizedRead();
        return await serveIcon(request, env, icon[1]);
      }

      const complete = path.match(new RegExp(`^/api/links/(${ID_PATTERN})/complete$`));
      if (complete && request.method === "POST") return await completeLink(request, env, url, complete[1]);

      const remove = path.match(new RegExp(`^/api/links/(${ID_PATTERN})$`));
      if (remove && request.method === "DELETE") return await deleteLink(request, env, remove[1]);

      const page = path.match(new RegExp(`^/i/(${ID_PATTERN})$`));
      if (page && request.method === "GET") {
        if (!readAuthorized(request, env)) return unauthorizedRead();
        return await installPage(env, url, page[1]);
      }

      const manifest = path.match(new RegExp(`^/m/(${ID_PATTERN})$`));
      if (manifest && request.method === "GET") {
        if (!readAuthorized(request, env)) return unauthorizedRead();
        return await installManifest(env, url, manifest[1]);
      }

      const file = path.match(new RegExp(`^/f/(${ID_PATTERN})$`));
      if (file && (request.method === "GET" || request.method === "HEAD")) {
        if (!readAuthorized(request, env)) return unauthorizedRead();
        return await serveIPA(request, env, file[1]);
      }

      const qr = path.match(new RegExp(`^/q/(${ID_PATTERN})$`));
      if (qr && request.method === "GET") {
        if (!readAuthorized(request, env)) return unauthorizedRead();
        return qrCode(env, url, qr[1]);
      }

      return new Response("Not found", { status: 404 });
    } catch (error) {
      console.error("Unhandled error", error);
      return new Response("Server error", { status: 500 });
    }
  },

  async scheduled(_event: ScheduledEvent, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(cleanup(env));
  },
};

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

function authorized(request: Request, env: Env): boolean {
  return !!env.UPLOAD_TOKEN && request.headers.get("Authorization") === `Bearer ${env.UPLOAD_TOKEN}`;
}

// Reads accept the upload token or the read token via Authorization header, or the
// read token via ?t= query (browsers and the iOS installer cannot send headers).
// The upload token is never accepted in query strings to keep it out of URLs and logs.
function readAuthorized(request: Request, env: Env): boolean {
  if (!env.READ_TOKEN) return true;
  const header = request.headers.get("Authorization");
  if (header === `Bearer ${env.READ_TOKEN}`) return true;
  if (env.UPLOAD_TOKEN && header === `Bearer ${env.UPLOAD_TOKEN}`) return true;
  return new URL(request.url).searchParams.get("t") === env.READ_TOKEN;
}

function readQuery(env: Env): string {
  return env.READ_TOKEN ? `?t=${env.READ_TOKEN}` : "";
}

function unauthorizedRead(): Response {
  return new Response("Unauthorized", { status: 401 });
}

function ttlHours(env: Env): number {
  const hours = Number(env.LINK_TTL_HOURS);
  return Number.isFinite(hours) && hours > 0 ? hours : 24;
}

// Records live in R2 (strongly consistent) under meta/link:<id> and meta/app:<id>.
async function putRecord(env: Env, key: string, link: LinkRecord): Promise<void> {
  await env.IPA.put("meta/" + key, JSON.stringify(link));
}

async function find(env: Env, id: string): Promise<{ key: string; link: LinkRecord } | null> {
  for (const prefix of ["link:", "app:"]) {
    const object = await env.IPA.get("meta/" + prefix + id);
    if (object) return { key: prefix + id, link: JSON.parse(await object.text()) as LinkRecord };
  }
  return null;
}

function esc(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

function manifestXML(bundleID: string, name: string, version: string, ipaURL: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>items</key>
\t<array>
\t\t<dict>
\t\t\t<key>assets</key>
\t\t\t<array>
\t\t\t\t<dict>
\t\t\t\t\t<key>kind</key>
\t\t\t\t\t<string>software-package</string>
\t\t\t\t\t<key>url</key>
\t\t\t\t\t<string>${esc(ipaURL)}</string>
\t\t\t\t</dict>
\t\t\t</array>
\t\t\t<key>metadata</key>
\t\t\t<dict>
\t\t\t\t<key>bundle-identifier</key>
\t\t\t\t<string>${esc(bundleID)}</string>
\t\t\t\t<key>bundle-version</key>
\t\t\t\t<string>${esc(version)}</string>
\t\t\t\t<key>kind</key>
\t\t\t\t<string>software</string>
\t\t\t\t<key>title</key>
\t\t\t\t<string>${esc(name)}</string>
\t\t\t</dict>
\t\t</dict>
\t</array>
</dict>
</plist>
`;
}

// Compatible with the api.palera.in/genPlist contract used for local iOS installs.
function genPlist(url: URL): Response {
  const bundleID = url.searchParams.get("bundleid") ?? "";
  const name = url.searchParams.get("name") ?? "App";
  const version = url.searchParams.get("version") ?? "1.0";
  const fetchURL = url.searchParams.get("fetchurl") ?? "";
  if (!bundleID || !/^https?:\/\//.test(fetchURL)) return new Response("Bad parameters", { status: 400 });
  return new Response(manifestXML(bundleID, name, version, fetchURL), {
    headers: { "Content-Type": "application/xml; charset=utf-8", "Cache-Control": "no-store" },
  });
}

async function createLink(request: Request, env: Env): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  let meta: { name?: string; version?: string; bundleID?: string; size?: number; mode?: string; permanent?: boolean };
  try {
    meta = await request.json();
  } catch {
    return json({ error: "Invalid JSON" }, 400);
  }
  const size = Number(meta.size);
  if (!meta.bundleID || !Number.isFinite(size) || size <= 0 || size > Number(env.MAX_IPA_BYTES)) {
    return json({ error: "Invalid metadata" }, 400);
  }
  const id = crypto.randomUUID();
  const permanent = meta.permanent === true;
  // Small files go through a single PUT; only large files need a multipart upload.
  const upload = meta.mode === "multipart"
    ? await env.IPA.createMultipartUpload(id, { httpMetadata: { contentType: "application/octet-stream" } })
    : null;
  const now = Date.now();
  const link: LinkRecord = {
    status: "uploading",
    name: meta.name || "App",
    version: meta.version || "1.0",
    bundleID: meta.bundleID,
    size,
    uploadId: upload?.uploadId,
    created: now,
    expires: permanent ? Number.MAX_SAFE_INTEGER : now + ttlHours(env) * 3_600_000,
    permanent: permanent || undefined,
  };
  await putRecord(env, (permanent ? "app:" : "link:") + id, link);
  return json({ id, uploadId: upload?.uploadId ?? null, expires: link.expires });
}

function compareVersions(a: string, b: string): number {
  const pa = a.split(".").map((s) => parseInt(s, 10));
  const pb = b.split(".").map((s) => parseInt(s, 10));
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] ?? 0;
    const y = pb[i] ?? 0;
    if (Number.isNaN(x) || Number.isNaN(y)) return a.localeCompare(b);
    if (x !== y) return x < y ? -1 : 1;
  }
  return 0;
}

// Permanent apps are unique per bundle ID: a newer (or equal) upload replaces the
// stored entry; an older upload is discarded so the newer version always stays.
async function dedupeApp(env: Env, key: string, id: string, link: LinkRecord): Promise<string | null> {
  let cursor: string | undefined;
  do {
    const list = await env.IPA.list({ prefix: "meta/app:", cursor });
    for (const entry of list.objects) {
      const otherId = entry.key.slice("meta/app:".length);
      if (otherId === id) continue;
      const object = await env.IPA.get(entry.key);
      if (!object) continue;
      const other = JSON.parse(await object.text()) as LinkRecord;
      if (other.status !== "live" || other.bundleID !== link.bundleID) continue;
      if (compareVersions(link.version, other.version) < 0) {
        await env.IPA.delete(id);
        await env.IPA.delete("icon/" + id);
        await env.IPA.delete(key);
        return other.version;
      }
      await env.IPA.delete(otherId);
      await env.IPA.delete("icon/" + otherId);
      await env.IPA.delete(entry.key);
    }
    cursor = list.truncated ? list.cursor : undefined;
  } while (cursor);
  return null;
}

async function putWholeFile(request: Request, env: Env, url: URL, id: string): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  const found = await find(env, id);
  if (!found || found.link.status !== "uploading") return json({ error: "Unknown link" }, 404);
  const length = Number(request.headers.get("Content-Length"));
  if (!Number.isFinite(length) || length <= 0 || length > CHUNK_LIMIT) {
    return json({ error: "File must be 1 byte to 90 MB; use multipart for larger files" }, 413);
  }
  if (length !== found.link.size) return json({ error: "Size mismatch" }, 400);
  await env.IPA.put(id, request.body as ReadableStream, {
    httpMetadata: { contentType: "application/octet-stream" },
  });
  if (found.link.permanent) {
    const newer = await dedupeApp(env, found.key, id, found.link);
    if (newer) return json({ error: `A newer version (${newer}) is already in Apps.` }, 409);
  }
  found.link.status = "live";
  if (!found.link.permanent) found.link.expires = Date.now() + ttlHours(env) * 3_600_000;
  delete found.link.uploadId;
  await putRecord(env, found.key, found.link);
  return json({ url: `${url.origin}/i/${id}${readQuery(env)}`, expires: found.link.expires });
}

async function putIcon(request: Request, env: Env, id: string): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  const found = await find(env, id);
  if (!found) return json({ error: "Unknown link" }, 404);
  const length = Number(request.headers.get("Content-Length"));
  if (!Number.isFinite(length) || length <= 0 || length > 2 * 1024 * 1024) {
    return json({ error: "Icon must be 1 byte to 2 MB" }, 413);
  }
  await env.IPA.put("icon/" + id, request.body as ReadableStream, {
    httpMetadata: { contentType: "image/png", cacheControl: "public, max-age=86400" },
  });
  found.link.icon = true;
  await putRecord(env, found.key, found.link);
  return json({ ok: true });
}

async function serveIcon(request: Request, env: Env, id: string): Promise<Response> {
  const link = await liveRecord(env, id);
  if (!link || !link.icon) return new Response("Not found", { status: 404 });
  const object = await env.IPA.get("icon/" + id);
  if (!object) return new Response("Not found", { status: 404 });
  const headers = new Headers();
  object.writeHttpMetadata(headers);
  headers.set("Content-Type", "image/png");
  headers.set("Cache-Control", "public, max-age=86400");
  headers.set("Content-Length", String(object.size));
  return new Response(request.method === "HEAD" ? null : object.body, { headers });
}

async function uploadPart(request: Request, env: Env, id: string, partNumber: number): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  const found = await find(env, id);
  if (!found || found.link.status !== "uploading" || !found.link.uploadId) return json({ error: "Unknown link" }, 404);
  if (!Number.isInteger(partNumber) || partNumber < 1 || partNumber > 10_000) {
    return json({ error: "Invalid part number" }, 400);
  }
  const length = Number(request.headers.get("Content-Length"));
  if (!Number.isFinite(length) || length <= 0 || length > CHUNK_LIMIT) {
    return json({ error: "Part must be 1 byte to 90 MB" }, 413);
  }
  const multipart = await env.IPA.resumeMultipartUpload(id, found.link.uploadId);
  const part = await multipart.uploadPart(partNumber, request.body as ReadableStream);
  return json({ partNumber, etag: part.etag });
}

async function completeLink(request: Request, env: Env, url: URL, id: string): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  const found = await find(env, id);
  if (!found || found.link.status !== "uploading" || !found.link.uploadId) return json({ error: "Unknown link" }, 404);
  let body: { parts?: { partNumber: number; etag: string }[] };
  try {
    body = await request.json();
  } catch {
    return json({ error: "Invalid JSON" }, 400);
  }
  const parts = (body.parts ?? [])
    .filter((p) => Number.isInteger(p.partNumber) && p.partNumber >= 1 && typeof p.etag === "string")
    .sort((a, b) => a.partNumber - b.partNumber);
  if (parts.length === 0) return json({ error: "No parts" }, 400);
  const multipart = await env.IPA.resumeMultipartUpload(id, found.link.uploadId);
  await multipart.complete(parts);
  if (found.link.permanent) {
    const newer = await dedupeApp(env, found.key, id, found.link);
    if (newer) return json({ error: `A newer version (${newer}) is already in Apps.` }, 409);
  }
  found.link.status = "live";
  if (!found.link.permanent) found.link.expires = Date.now() + ttlHours(env) * 3_600_000;
  delete found.link.uploadId;
  await putRecord(env, found.key, found.link);
  return json({ url: `${url.origin}/i/${id}${readQuery(env)}`, expires: found.link.expires });
}

async function deleteLink(request: Request, env: Env, id: string): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  const found = await find(env, id);
  if (!found) return new Response(null, { status: 204 });
  if (found.link.status === "uploading" && found.link.uploadId) {
    try {
      const multipart = await env.IPA.resumeMultipartUpload(id, found.link.uploadId);
      await multipart.abort();
    } catch {
      // The multipart upload may already be gone.
    }
  } else {
    await env.IPA.delete(id);
  }
  await env.IPA.delete("icon/" + id);
  await env.IPA.delete("meta/" + found.key);
  return new Response(null, { status: 204 });
}

async function listApps(env: Env): Promise<Response> {
  const apps: { id: string; name: string; version: string; bundleID: string; size: number; created: number; icon: boolean }[] = [];
  let cursor: string | undefined;
  do {
    const list = await env.IPA.list({ prefix: "meta/app:", cursor });
    for (const entry of list.objects) {
      const object = await env.IPA.get(entry.key);
      if (!object) continue;
      const link = JSON.parse(await object.text()) as LinkRecord;
      if (link.status !== "live") continue;
      apps.push({
        id: entry.key.slice("meta/app:".length),
        name: link.name,
        version: link.version,
        bundleID: link.bundleID,
        size: link.size,
        created: link.created,
        icon: link.icon === true,
      });
    }
    cursor = list.truncated ? list.cursor : undefined;
  } while (cursor);
  apps.sort((a, b) => b.created - a.created);
  return json({ apps });
}

async function listRecords(request: Request, env: Env): Promise<Response> {
  if (!authorized(request, env)) return json({ error: "Unauthorized" }, 401);
  const records: unknown[] = [];
  for (const prefix of ["meta/link:", "meta/app:"]) {
    let cursor: string | undefined;
    do {
      const list = await env.IPA.list({ prefix, cursor });
      for (const entry of list.objects) {
        const object = await env.IPA.get(entry.key);
        if (!object) continue;
        const link = JSON.parse(await object.text()) as LinkRecord;
        const iconObject = link.icon ? await env.IPA.head("icon/" + entry.key.slice(prefix.length)) : null;
        records.push({ ...link, key: entry.key, iconObjectPresent: iconObject !== null });
      }
      cursor = list.truncated ? list.cursor : undefined;
    } while (cursor);
  }
  return json({ records });
}

async function liveRecord(env: Env, id: string): Promise<LinkRecord | null> {
  const found = await find(env, id);
  if (!found || found.link.status !== "live" || found.link.expires < Date.now()) return null;
  return found.link;
}

async function installPage(env: Env, url: URL, id: string): Promise<Response> {
  const link = await liveRecord(env, id);
  const headers = { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "X-Robots-Tag": "noindex" };
  if (!link) {
    return new Response(
      `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Link expired</title><body style="font:17px -apple-system,system-ui,sans-serif;background:#F3F5F9;color:#182338;display:grid;min-height:100vh;place-items:center;margin:0">
<main style="text-align:center;padding:32px 24px"><h1 style="font-size:22px">This install link has expired</h1>
<p style="color:#526078">Ask the sender to share a new one.</p></main></body></html>`,
      { status: 410, headers }
    );
  }
  const manifest = `${url.origin}/m/${id}${readQuery(env)}`;
  const allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";
  const encoded = [...manifest].map((c) => (allowed.includes(c) ? c : "%" + c.charCodeAt(0).toString(16).toUpperCase().padStart(2, "0"))).join("");
  const handoff = `itms-services://?action=download-manifest&url=${encoded}`;
  const name = esc(link.name);
  const version = esc(link.version);
  const iconObject = link.icon ? await env.IPA.head("icon/" + id) : null;
  const iconHTML = iconObject ? `<img class="icon" src="/icon/${id}${readQuery(env)}" alt="" onerror="this.style.display='none'">` : "";
  const html = `<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Install ${name}</title>
<style>
body{font:17px -apple-system,system-ui,sans-serif;background:#F3F5F9;color:#182338;margin:0;display:grid;min-height:100vh;place-items:center}
main{text-align:center;padding:32px 24px;max-width:440px}
h1{font-size:24px;margin:0 0 6px}
.version{color:#526078;margin:0 0 26px;font-size:15px}
.install{display:inline-block;background:#1F408F;color:#fff;text-decoration:none;font-weight:600;padding:14px 36px;border-radius:999px}
.qr{margin-top:28px;border-radius:12px}
.icon{width:84px;height:84px;border-radius:19px;margin-bottom:14px}
.scan{color:#526078;font-size:13px;margin:10px 0 0}
.note{color:#526078;font-size:13px;margin-top:24px;line-height:1.5}
</style>
<main>${iconHTML}<h1>${name}</h1><p class="version">Version ${version}</p>
<a class="install" href="${esc(handoff)}">Install</a>
<br><img class="qr" src="/q/${id}${readQuery(env)}" width="164" height="164" alt="QR code linking to this install page">
<p class="scan">Scan to open this page on your iPhone</p>
<p class="note">${link.permanent
    ? "This link stays available until the owner removes it."
    : `This temporary link expires ${new Date(link.expires).toUTCString()}.`} Installation requires a device registered in the app's provisioning profile.</p></main></html>`;
  return new Response(html, { headers });
}

async function installManifest(env: Env, url: URL, id: string): Promise<Response> {
  const link = await liveRecord(env, id);
  if (!link) return new Response("Link expired", { status: 410 });
  return new Response(manifestXML(link.bundleID, link.name, link.version, `${url.origin}/f/${id}${readQuery(env)}`), {
    headers: { "Content-Type": "application/xml; charset=utf-8", "Cache-Control": "no-store" },
  });
}

async function serveIPA(request: Request, env: Env, id: string): Promise<Response> {
  const link = await liveRecord(env, id);
  if (!link) return new Response("Link expired", { status: 410 });
  const rangeHeader = request.headers.get("range");
  const object = await env.IPA.get(id, rangeHeader ? { range: request.headers } : undefined);
  if (!object) return new Response("Not found", { status: 404 });
  const headers = new Headers();
  object.writeHttpMetadata(headers);
  headers.set("Content-Type", "application/octet-stream");
  headers.set("Accept-Ranges", "bytes");
  headers.set("Cache-Control", "no-store");
  headers.set("ETag", object.httpEtag);
  if (rangeHeader && object.range) {
    const offset = "offset" in object.range ? object.range.offset ?? 0 : object.size - (object.range.suffix ?? 0);
    const length = "length" in object.range ? object.range.length ?? object.size - offset : object.range.suffix ?? object.size;
    headers.set("Content-Range", `bytes ${offset}-${offset + length - 1}/${object.size}`);
    headers.set("Content-Length", String(length));
    return new Response(request.method === "HEAD" ? null : object.body, { status: 206, headers });
  }
  headers.set("Content-Length", String(object.size));
  return new Response(request.method === "HEAD" ? null : object.body, { headers });
}

function qrCode(env: Env, url: URL, id: string): Response {
  const qr = qrcode(0, "M");
  qr.addData(`${url.origin}/i/${id}${readQuery(env)}`);
  qr.make();
  const svg = qr.createSvgTag({ cellSize: 4, margin: 2, scalable: true });
  return new Response(svg, { headers: { "Content-Type": "image/svg+xml", "Cache-Control": "no-store" } });
}

async function cleanup(env: Env): Promise<void> {
  const now = Date.now();
  let cursor: string | undefined;
  do {
    const list = await env.IPA.list({ prefix: "meta/link:", cursor });
    for (const entry of list.objects) {
      const object = await env.IPA.get(entry.key);
      if (!object) continue;
      const link = JSON.parse(await object.text()) as LinkRecord;
      const id = entry.key.slice("meta/link:".length);
      const staleUpload = link.status === "uploading" && now - link.created > 3_600_000;
      if (link.expires >= now && !staleUpload) continue;
      if (link.status === "uploading" && link.uploadId) {
        try {
          const multipart = await env.IPA.resumeMultipartUpload(id, link.uploadId);
          await multipart.abort();
        } catch {
          // Already aborted or completed elsewhere.
        }
      } else {
        await env.IPA.delete(id);
      }
      await env.IPA.delete("icon/" + id);
      await env.IPA.delete(entry.key);
    }
    cursor = list.truncated ? list.cursor : undefined;
  } while (cursor);
}
