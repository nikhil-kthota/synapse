// Thin wrapper around fetch for the Synapse backend (Spring Boot on :8080 by default).
//
// Where the API lives:
//  - VITE_API_URL, when set at build time, always wins.
//  - On GitHub Pages (<owner>.github.io/<repo>/) the backend runs on the host's laptop behind a
//    Cloudflare tunnel whose address changes every run. tunnel.ps1 writes the current address to
//    api.json on the repo's `tunnel` branch, and the UI reads it from there at startup.
//  - Otherwise (local dev): http://localhost:8080.
const LOCAL_API = 'http://localhost:8080';
const OFFLINE = 'The Synapse server is offline right now: the host laptop is not running it. Try again later.';

function pagesRepo() {
  const { hostname, pathname } = window.location;
  if (!hostname.endsWith('.github.io')) return null;
  const owner = hostname.slice(0, -'.github.io'.length);
  const repo = pathname.split('/').filter(Boolean)[0];
  return repo ? { owner, repo } : null;
}

async function readTunnelConfig({ owner, repo }) {
  const sources = [
    // The API reflects updates immediately (60 requests/hour per visitor IP without a token)...
    [`https://api.github.com/repos/${owner}/${repo}/contents/api.json?ref=tunnel`,
      { headers: { Accept: 'application/vnd.github.raw+json' }, cache: 'no-store' }],
    // ...raw.githubusercontent.com has no such limit but can lag up to ~5 minutes behind.
    [`https://raw.githubusercontent.com/${owner}/${repo}/tunnel/api.json?t=${Date.now()}`, { cache: 'no-store' }],
  ];
  for (const [url, init] of sources) {
    try {
      const res = await fetch(url, init);
      if (res.ok) return await res.json();
    } catch { /* try the next source */ }
  }
  return null;
}

let apiUrlPromise;
/** Resolves the backend base URL, or null when the hosted server is offline. */
export function getApiUrl() {
  if (!apiUrlPromise) {
    apiUrlPromise = (async () => {
      const configured = import.meta.env.VITE_API_URL;
      if (configured) return configured.replace(/\/$/, '');
      const repo = pagesRepo();
      if (!repo) return LOCAL_API;
      const config = await readTunnelConfig(repo);
      return config?.apiUrl ? config.apiUrl.replace(/\/$/, '') : null;
    })();
  }
  return apiUrlPromise;
}

const TOKEN_KEY = 'synapse-token';

export function getToken() {
  try { return localStorage.getItem(TOKEN_KEY); } catch { return null; }
}

export function setToken(token) {
  try {
    if (token) localStorage.setItem(TOKEN_KEY, token);
    else localStorage.removeItem(TOKEN_KEY);
  } catch { /* storage unavailable: session lasts until reload */ }
}

export class ApiError extends Error {
  constructor(message, status, fields) {
    super(message);
    this.status = status;
    this.fields = fields || {};
  }
}

async function request(path, { method = 'GET', body, form, raw, signal } = {}) {
  const headers = {};
  const token = getToken();
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';

  const apiUrl = await getApiUrl();
  if (!apiUrl) throw new ApiError(OFFLINE, 0);

  let response;
  try {
    response = await fetch(`${apiUrl}${path}`, {
      method,
      headers,
      body: form ?? (body !== undefined ? JSON.stringify(body) : undefined),
      signal,
    });
  } catch (err) {
    if (err.name === 'AbortError') throw err;
    // A stale tunnel address (laptop stopped without updating api.json) also lands here.
    throw new ApiError(apiUrl === LOCAL_API
      ? `Cannot reach the Synapse server. Is the backend running on ${apiUrl}?`
      : OFFLINE, 0);
  }

  if (response.status === 401 && token) {
    setToken(null);
    window.dispatchEvent(new Event('synapse:unauthorized'));
  }
  if (!response.ok) {
    let data = {};
    try { data = await response.json(); } catch { /* not JSON */ }
    throw new ApiError(data.error || `Request failed (${response.status})`, response.status, data.fields);
  }
  if (raw) return response;
  if (response.status === 204) return null;
  return response.json();
}

export const api = {
  register: (data) => request('/api/auth/register', { method: 'POST', body: data }),
  login: (data) => request('/api/auth/login', { method: 'POST', body: data }),
  me: () => request('/api/auth/me'),
  updateProfile: (name) => request('/api/auth/me', { method: 'PATCH', body: { name } }),
  changePassword: (currentPassword, newPassword) =>
    request('/api/auth/me/password', { method: 'POST', body: { currentPassword, newPassword } }),
  deleteAccount: (password) => request('/api/auth/me', { method: 'DELETE', body: { password } }),
  systemStatus: () => request('/api/system/status'),

  projects: () => request('/api/projects'),
  project: (id) => request(`/api/projects/${id}`),
  analyzeGitHub: (data) => request('/api/projects/github', { method: 'POST', body: data }),
  analyzeZip: (file, name, depth) => {
    const form = new FormData();
    form.append('file', file);
    if (name) form.append('name', name);
    if (depth) form.append('depth', depth);
    return request('/api/projects/upload', { method: 'POST', form });
  },
  reanalyze: (id, token) => request(`/api/projects/${id}/reanalyze`, { method: 'POST', body: { token: token || null } }),
  deleteProject: (id) => request(`/api/projects/${id}`, { method: 'DELETE' }),

  graph: (id, kinds) => request(`/api/projects/${id}/graph${kinds ? `?kinds=${kinds.join(',')}` : ''}`),
  node: (id, nodeId) => request(`/api/projects/${id}/nodes/${nodeId}`),
  impact: (id, nodeId, depth = 3) => request(`/api/projects/${id}/nodes/${nodeId}/impact?depth=${depth}`),
  search: (id, q) => request(`/api/projects/${id}/search?q=${encodeURIComponent(q)}`),
  documents: (id) => request(`/api/projects/${id}/documents`),
  /** Streams a chat answer; onEvent receives {type: sources|waiting|token|done|error, ...}. */
  chat: async (id, body, onEvent, signal) => {
    const res = await request(`/api/projects/${id}/chat`, { method: 'POST', body, raw: true, signal });
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buffer = '';
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let newline;
      while ((newline = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        if (line) onEvent(JSON.parse(line));
      }
    }
  },
  exportDocs: async (id) => {
    const res = await request(`/api/projects/${id}/documents/export`, { raw: true });
    const blob = await res.blob();
    const disposition = res.headers.get('Content-Disposition') || '';
    const match = disposition.match(/filename="?([^"]+)"?/);
    return { blob, fileName: match ? match[1] : 'documentation.zip' };
  },
};

export function downloadBlob(blob, fileName) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = fileName;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
