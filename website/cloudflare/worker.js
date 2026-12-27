// The disk images of Fasty, from R2: a website file on Cloudflare may not be over 25 MB.
// The start page comes by here too, so that nobody gets it, or its download link, unencrypted.
// Everything else on fasty.pixelpathstudio.in is a file of the website and never comes here.
export default {
  async fetch(request, env) {
    const url = new URL(request.url), { pathname } = url;
    if (url.protocol === "http:") { url.protocol = "https:"; return Response.redirect(url, 301); }
    if (pathname === "/" || pathname === "/index.html") return env.ASSETS.fetch(request);
    if (request.method !== "GET" && request.method !== "HEAD") return new Response("Not allowed\n", { status: 405, headers: { allow: "GET, HEAD" } });
    const file = `Fasty-${env.VERSION}.dmg`;
    if (pathname === "/download" || pathname === "/download/") {
      return new Response(null, { status: 302, headers: { location: `/download/${file}`, "cache-control": "no-cache" } });
    }
    const name = pathname.match(/^\/download\/(Fasty-\d+\.\d+\.\d+\.dmg)$/)?.[1];
    if (!name) return new Response("Not found\n", { status: 404 });

    const headers = new Headers({
      "content-type": "application/x-apple-diskimage",
      "content-disposition": `attachment; filename="${name}"`,
      "cache-control": "public, max-age=86400",
      "accept-ranges": "bytes",
      "x-content-type-options": "nosniff",
    });
    if (request.method === "HEAD") {
      const info = await env.FILES.head(name);
      if (!info) return new Response(null, { status: 404 });
      headers.set("etag", info.httpEtag);
      headers.set("content-length", info.size);
      return new Response(null, { headers });
    }
    // A download that broke off goes on where it stopped.
    const range = request.headers.get("range")?.match(/^bytes=(\d+)-(\d*)$/);
    const info = range && await env.FILES.head(name);
    const from = Number(range?.[1] ?? 0), to = info && Math.min(range[2] ? Number(range[2]) : info.size - 1, info.size - 1);
    const part = info && from <= to && (request.headers.get("if-range") ?? info.httpEtag) === info.httpEtag;
    const object = await env.FILES.get(name, part ? { range: { offset: from, length: to - from + 1 } } : {});
    if (!object) return new Response("Not found\n", { status: 404 });
    headers.set("etag", object.httpEtag);
    headers.set("content-length", part ? to - from + 1 : object.size);
    if (part) headers.set("content-range", `bytes ${from}-${to}/${object.size}`);
    return new Response(object.body, { status: part ? 206 : 200, headers });
  },
};
