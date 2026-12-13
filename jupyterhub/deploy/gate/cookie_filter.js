// Cookie filter for the hub gate. The hub shares its address with other services,
// and browsers don't separate cookies by port; so only JupyterHub's own cookies pass,
// in both directions, and a user server may only set cookies for its own path.

const ALLOWED = /^(jupyterhub-session-id|jupyterhub-hub-login|oauthenticator-state|_xsrf|jupyterhub-user-[^=;\s]+)$/;
const HUB_PATH_COOKIES = ['jupyterhub-hub-login', 'oauthenticator-state', '_xsrf'];

function cookieName(pair) {
    const i = pair.indexOf('=');
    return i > 0 ? pair.slice(0, i).trim() : '';
}

// js_set $filtered_cookie: the request's cookies, reduced to the allowed names.
function request(r) {
    const headers = r.rawHeadersIn
        .filter((h) => h[0].toLowerCase() === 'cookie')
        .map((h) => h[1]);
    return headers
        .join(';')
        .split(';')
        .map((c) => c.trim())
        .filter((c) => ALLOWED.test(cookieName(c)))
        .join('; ');
}

function parseSetCookie(header) {
    const parts = header.split(';');
    const cookie = { name: cookieName(parts[0]), path: null, domain: false };
    parts.slice(1).forEach((attr) => {
        const i = attr.indexOf('=');
        const key = (i < 0 ? attr : attr.slice(0, i)).trim().toLowerCase();
        if (key === 'path') cookie.path = attr.slice(i + 1).trim();
        if (key === 'domain') cookie.domain = true;
    });
    return cookie;
}

// The /user/<seg>/ segment as sent (raw), or null. If normalising the path would
// change the segment (dot segments), the answer is "no segment" and nothing is kept.
function userSegment(r) {
    const m = /^\/user\/([^/?#]+)\//.exec(r.variables.request_uri);
    if (!m) return null;
    let decoded;
    try {
        decoded = decodeURIComponent(m[1]);
    } catch (e) {
        return undefined;
    }
    return r.uri.startsWith('/user/' + decoded + '/') ? m[1] : undefined;
}

function keep(r, cookie) {
    if (!ALLOWED.test(cookie.name) || cookie.domain || cookie.path === null) return false;
    const seg = userSegment(r);
    if (seg === undefined) return false;
    if (seg !== null) {
        const ownName = cookie.name === '_xsrf' || cookie.name.startsWith('jupyterhub-user-' + seg);
        return ownName && cookie.path.startsWith('/user/' + seg + '/');
    }
    if (r.uri.startsWith('/hub/') && r.variables.request_uri.startsWith('/hub/')) {
        if (cookie.name === 'jupyterhub-session-id') return cookie.path === '/';
        return HUB_PATH_COOKIES.includes(cookie.name) && cookie.path.startsWith('/hub/');
    }
    return false;
}

// js_header_filter: drop every Set-Cookie that the rules above don't keep.
function response(r) {
    let headers = r.headersOut['Set-Cookie'];
    if (!headers) return;
    if (!Array.isArray(headers)) headers = [headers];
    const kept = headers.filter((h) => keep(r, parseSetCookie(h)));
    if (kept.length) {
        r.headersOut['Set-Cookie'] = kept;
    } else {
        delete r.headersOut['Set-Cookie'];
    }
}

export default { request, response };
