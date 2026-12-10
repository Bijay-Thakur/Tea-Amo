import { json, readJson } from './http.js';
import { authUser, passwordGrant, rest, rpc } from './supabase.js';

const currencyPattern = /^[A-Z]{3}$/;
const slugPattern = /^[a-z][a-z0-9-]{2,47}$/;

function accessToken(request) {
  const header = request.headers.get('authorization') || '';
  return header.startsWith('Bearer ') ? header.slice(7) : '';
}

async function identity(request, env) {
  const token = accessToken(request);
  if (!token) return null;
  try {
    const user = await authUser(env, token);
    return { user, token };
  } catch {
    return null;
  }
}

async function workspace(request, env) {
  const session = await identity(request, env);
  if (!session) return null;
  const memberships = await rest(env,
    `/rest/v1/memberships?user_id=eq.${session.user.id}&active=eq.true&select=organization_id,role`,
    { token: session.token });
  const member = memberships?.[0];
  if (!member) return { ...session, member: null };
  const [organizations, locations] = await Promise.all([
    rest(env, `/rest/v1/organizations?id=eq.${member.organization_id}&select=id,slug,name,status`, { token: session.token }),
    rest(env, `/rest/v1/locations?organization_id=eq.${member.organization_id}&select=id,organization_id,name,currency_code,locale,timezone,business_day_cutoff,tax_settings,receipt_settings`, { token: session.token })
  ]);
  if (!organizations?.[0] || !locations?.[0]) throw new Error('Cafe setup is incomplete');
  return { ...session, member, organization: organizations[0], location: locations[0] };
}

function deny(status = 401) {
  return json({ error: status === 401 ? 'Sign in required' : 'Not allowed' }, status);
}

async function signup(request, env) {
  const body = await readJson(request, 16 * 1024);
  const email = String(body.email || '').trim().toLowerCase();
  const password = String(body.password || '');
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || password.length < 12 || password.length > 128) {
    return json({ error: 'Enter a valid email and a password of at least 12 characters.' }, 400);
  }
  const response = await fetch(`${env.SUPABASE_URL}/auth/v1/signup`, {
    method: 'POST',
    headers: { apikey: env.SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password })
  });
  if (!response.ok) return json({ error: 'Sign up could not be completed.' }, response.status === 429 ? 429 : 400);
  return json({ ok: true, message: 'Check your email to verify your account, then sign in.' }, 201);
}

async function login(request, env) {
  const body = await readJson(request, 16 * 1024);
  const email = String(body.email || '').trim().toLowerCase();
  const password = String(body.password || '');
  if (!email || !password) return json({ error: 'Enter your email and password.' }, 400);
  try {
    const grant = await passwordGrant(env, email, password);
    const user = await authUser(env, grant.access_token);
    if (!user.email_confirmed_at) return json({ error: 'Verify your email before signing in.' }, 403);
    return json({ access_token: grant.access_token, expires_in: grant.expires_in });
  } catch {
    return json({ error: 'Those credentials were not accepted.' }, 401);
  }
}

async function createCafe(request, env) {
  const session = await workspace(request, env);
  if (!session) return deny();
  if (session.member) return json({ error: 'This account already belongs to a cafe.' }, 409);
  const body = await readJson(request, 16 * 1024);
  const slug = String(body.slug || '').trim().toLowerCase();
  const name = String(body.name || '').trim();
  const currency = String(body.currency_code || '').trim().toUpperCase();
  const locale = String(body.locale || 'en').trim();
  const timezone = String(body.timezone || 'UTC').trim();
  if (!slugPattern.test(slug) || name.length < 2 || name.length > 120 ||
      !currencyPattern.test(currency) || locale.length > 35 || timezone.length > 64) {
    return json({ error: 'Check the cafe name, slug, currency, locale, and timezone.' }, 400);
  }
  try {
    const organizationId = await rpc(env, 'create_cafe', {
      p_slug: slug, p_name: name, p_currency_code: currency, p_locale: locale, p_timezone: timezone
    }, session.token);
    return json({ organization_id: organizationId }, 201);
  } catch (error) {
    if (error.status === 409 || error.data?.code === '23505') return json({ error: 'That cafe address is taken.' }, 409);
    if (error.data?.message === 'invalid_timezone') return json({ error: 'Choose a valid IANA timezone.' }, 400);
    throw error;
  }
}

async function overview(request, env) {
  const session = await workspace(request, env);
  if (!session) return deny();
  if (!session.member) return json({ account: { email: session.user.email }, needs_cafe: true });
  const query = `organization_id=eq.${session.member.organization_id}&location_id=eq.${session.location.id}`;
  const [catalog, tables] = await Promise.all([
    rest(env, `/rest/v1/catalog_items?${query}&archived_at=is.null&select=id,name,category,price_minor,tax_code,available&order=name.asc`, { token: session.token }),
    rest(env, `/rest/v1/dining_tables?${query}&select=id,label,seats,active&order=label.asc`, { token: session.token })
  ]);
  return json({
    account: { email: session.user.email, role: session.member.role },
    organization: session.organization, location: session.location,
    catalog: catalog || [], tables: tables || []
  });
}

async function addRecord(request, env, kind) {
  const session = await workspace(request, env);
  if (!session) return deny();
  if (!session.member || !['owner', 'manager'].includes(session.member.role)) return deny(403);
  const body = await readJson(request, 16 * 1024);
  const scope = { organization_id: session.member.organization_id, location_id: session.location.id };
  let table;
  let record;
  if (kind === 'catalog') {
    const name = String(body.name || '').trim();
    const price = Number(body.price_minor);
    if (!name || name.length > 120 || !Number.isSafeInteger(price) || price < 0) {
      return json({ error: 'Enter a name and a valid price in minor currency units.' }, 400);
    }
    table = 'catalog_items';
    record = { ...scope, name, category: String(body.category || 'Menu').slice(0, 80), price_minor: price };
  } else {
    const label = String(body.label || '').trim();
    const seats = Number(body.seats);
    if (!label || label.length > 40 || !Number.isInteger(seats) || seats < 1 || seats > 100) {
      return json({ error: 'Enter a table label and seat count.' }, 400);
    }
    table = 'dining_tables';
    record = { ...scope, label, seats };
  }
  const rows = await rest(env, `/rest/v1/${table}?select=*`, {
    method: 'POST', body: record, token: session.token, prefer: 'return=representation'
  });
  return json(rows?.[0] || record, 201);
}

export async function handleSaasApi(request, env, path) {
  if (path === '/api/saas/signup' && request.method === 'POST') return signup(request, env);
  if (path === '/api/saas/login' && request.method === 'POST') return login(request, env);
  if (path === '/api/saas/cafe' && request.method === 'POST') return createCafe(request, env);
  if (path === '/api/saas/overview' && request.method === 'GET') return overview(request, env);
  if (path === '/api/saas/catalog' && request.method === 'POST') return addRecord(request, env, 'catalog');
  if (path === '/api/saas/tables' && request.method === 'POST') return addRecord(request, env, 'tables');
  return json({ error: 'Not found' }, 404);
}
