// A token of the device sign-in from a TEST Matgate, for the live tests of MatRemote (MatgateScreen) and the MatGate app:
//   node scripts/matgate-test-token.mjs [http://<test-matgate>:<port>] [--seed]       (default: the throwaway http://10.10.238.204:14850)
// Signs in with the test account admin@example.com / Start12345 (the cookie sign-in of Matgate's /login), starts a device sign-in of
// `matgate-ios` (/app/api/device/start), allows it on /app/device like a person, polls /app/api/device/poll and prints ONLY the token. With --seed
// it first adds the connections to the test desktop of the compose project matgate-mobile-test (host "desktop" seen from Matgate: 3389 xrdp,
// 3390 FreeRDP with NLA, 5901 TigerVNC) and to the throwaway SSH server in the folder "Labor", through the admin form (/admin/servers) with the passwords stored in Matgate –
// skipped when one of that name is there. Node 20+, no packages. Only for test servers: it types the password of the test account and the
// demo passwords of the test desktop. Keep the token in a scratchpad; never print it into a log or commit it.
const args = process.argv.slice(2);
const seedFlag = args.includes('--seed');
const base = (args.find((a) => !a.startsWith('--')) ?? 'http://10.10.238.204:14850').replace(/\/+$/, '');

const user = process.env.MATGATE_TEST_USER ?? 'admin@example.com';
const password = process.env.MATGATE_TEST_PASSWORD ?? 'Start12345';
const deviceName = process.env.MATGATE_TEST_DEVICE ?? 'MatGate-Test (Mac)';
const cookies = new Map();

const [sshHost, sshPort] = (() => {
  const [host, port] = (process.env.MATGATE_TEST_SSH ?? '10.10.238.204:14854').split(':');
  return [host, Number(port || 22)];
})();

const connections = [
  { name: 'Test RDP', protocol: 'Rdp', host: 'desktop', port: 3389, userName: 'demo', password: 'demo-only-pw' },
  { name: 'Test RDP NLA', protocol: 'Rdp', host: 'desktop', port: 3390, userName: 'demo', password: 'demo-only-pw' },
  { name: 'Test VNC', protocol: 'Vnc', host: 'desktop', port: 5901, userName: '', password: 'demo-pw1' },
  { name: 'Test RDP ohne Passwort', protocol: 'Rdp', host: 'desktop', port: 3389, userName: 'demo', password: '' },
  // The throwaway SSH server (docs/MATGATE.md › 16; MATGATE_TEST_SSH = host:port as Matgate reaches it): a terminal on Matgate for the app.
  { name: 'Test SSH', protocol: 'Ssh', host: sshHost, port: sshPort, userName: 'demo', password: 'demo-ssh-pw' },
  { name: 'Test SSH ohne Passwort', protocol: 'Ssh', host: sshHost, port: sshPort, userName: '', password: '' },
];
const folder = 'Labor';

async function request(path, options = {}) {
  const headers = { ...(options.headers ?? {}), cookie: [...cookies].map(([k, v]) => `${k}=${v}`).join('; ') };
  const response = await fetch(base + path, { ...options, headers, redirect: 'manual' });
  for (const line of response.headers.getSetCookie?.() ?? []) {
    const [pair] = line.split(';');
    const index = pair.indexOf('=');
    cookies.set(pair.slice(0, index), pair.slice(index + 1));
  }
  return response;
}

const decode = (text) => text.replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');

/** The value of the hidden field `name` of a page (Matgate's `_csrf` is in every page of a signed-in user). */
function hidden(html, name) {
  for (const input of html.match(/<input[^>]*>/g) ?? []) {
    if (new RegExp(`name="${name}"`).test(input)) {
      return decode(input.match(/value="([^"]*)"/)?.[1] ?? '');
    }
  }
  return null;
}

/** The hidden fields of the form posting to `action`. */
function formFields(html, action) {
  const form = html.match(new RegExp(`<form[^>]*action="${action.replace(/[/?]/g, '\\$&')}"[\\s\\S]*?</form>`))?.[0] ?? '';
  const fields = {};
  for (const input of form.match(/<input[^>]*>/g) ?? []) {
    if (!/type="hidden"/.test(input)) continue;
    const name = input.match(/name="([^"]+)"/)?.[1];
    if (name) fields[name] = decode(input.match(/value="([^"]*)"/)?.[1] ?? '');
  }
  return fields;
}

const form = (fields) => ({
  method: 'POST',
  body: new URLSearchParams(fields),
  headers: { 'content-type': 'application/x-www-form-urlencoded' },
});

const signedIn = async () => (await request('/account')).status === 200;

// ---- the cookie sign-in ----
const loginPage = await (await request('/login?local=1')).text();
const loginFields = formFields(loginPage, '/login');
await request('/login', form({ ...loginFields, username: user, password, returnUrl: '/' }));
if (!(await signedIn())) {
  throw new Error(`cannot sign in as ${user} at ${base}`);
}

// ---- the device sign-in, allowed in the web ----
const startResponse = await request('/app/api/device/start', {
  method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ client: 'matgate-ios', deviceName }),
});
if (startResponse.status !== 200) {
  throw new Error(`device/start answered ${startResponse.status}: ${await startResponse.text()}`);
}
const start = await startResponse.json();
const approval = await (await request(`/app/device?code=${encodeURIComponent(start.userCode)}`)).text();
const approvalFields = formFields(approval, '/app/device');
if (!approvalFields._csrf) {
  approvalFields._csrf = hidden(approval, '_csrf') ?? '';
}
approvalFields.code ??= start.userCode;
const answered = await request('/app/device', form({ ...approvalFields, decision: 'allow' }));
if (answered.status >= 400) {
  throw new Error(`allowing the device failed (${answered.status})`);
}

let token = null;
for (let attempt = 0; attempt < 10 && !token; attempt++) {
  const poll = await request('/app/api/device/poll', {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ deviceCode: start.deviceCode }),
  });
  if (poll.status === 200) {
    token = (await poll.json()).token;
  } else if (poll.status === 428) {
    await new Promise((resolve) => setTimeout(resolve, 1000));
  } else {
    throw new Error(`no token (${poll.status}: ${await poll.text()})`);
  }
}
if (!token) {
  throw new Error('the device sign-in was not allowed in time');
}

if (seedFlag) {
  await seed(token);
}
console.log(token);

// ---------------------------------------------------------------------------------------------------------------------------------------------

/** The connections to the test desktop, each once (by name), with their passwords stored in Matgate. */
async function seed(deviceToken) {
  const library = await (await request('/app/api/library', { headers: { authorization: `Bearer ${deviceToken}` } })).json();
  const existing = new Set((library.connections ?? []).map((c) => c.name));
  const page = await (await request('/admin/servers/new')).text();
  const csrf = hidden(page, '_csrf');
  if (!csrf) {
    throw new Error('no _csrf on /admin/servers/new (is the test account an administrator?)');
  }
  for (const c of connections) {
    if (existing.has(c.name)) {
      console.error(`kept: ${c.name}`);
      continue;
    }
    const created = await request('/admin/servers', form({
      _csrf: csrf,
      name: c.name,
      protocol: c.protocol,
      scope: 'shared',
      folderName: folder,
      host: c.host,
      port: String(c.port),
      targetUserName: c.userName,
      targetPassword: c.password,
      keyboardLayout: 'de-de-qwertz',
      ignoreCertificate: 'on',
      isEnabled: 'on',
      notes: 'Test desktop of matgate-mobile-test (scripts/matgate-test-token.mjs --seed)',
    }));
    if (created.status !== 302) {
      throw new Error(`creating ${c.name} failed (${created.status}): ${(await created.text()).slice(0, 300)}`);
    }
    console.error(`created: ${c.name}`);
  }
  const after = await (await request('/app/api/library', { headers: { authorization: `Bearer ${deviceToken}` } })).json();
  for (const c of after.connections ?? []) {
    if (connections.some((wanted) => wanted.name === c.name)) {
      console.error(`${c.name}: ${c.id} (${c.protocol} ${c.host}:${c.port}, stored login: ${c.hasStoredLogin})`);
    }
  }
  // Account › Session "Keep running for" 5 minutes: a terminal on Matgate then outlives its socket, and the app gets the same shell back.
  const kept = await request('/account/session', form({ _csrf: csrf, keepSessionMinutes: '5', statusBar: 'on' }));
  console.error(kept.status === 302 ? 'kept: sessions run on for 5 minutes' : `keep session: ${kept.status}`);
}
