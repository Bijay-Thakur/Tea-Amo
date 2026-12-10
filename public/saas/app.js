const $ = (id) => document.getElementById(id);
let token = sessionStorage.getItem('cafe_access_token') || '';

function message(value) { $('message').textContent = value || ''; }
function fields(form) { return Object.fromEntries(new FormData(form)); }

async function api(path, method = 'GET', body) {
  const response = await fetch('/api/saas/' + path, {
    method,
    headers: {
      ...(token ? { Authorization: 'Bearer ' + token } : {}),
      ...(body ? { 'Content-Type': 'application/json' } : {})
    },
    body: body ? JSON.stringify(body) : undefined
  });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || 'Request failed');
  return data;
}

function renderList(id, rows, label) {
  const list = $(id);
  list.replaceChildren();
  if (!rows.length) {
    const empty = document.createElement('li');
    empty.textContent = 'None yet';
    list.append(empty);
  }
  for (const row of rows) {
    const li = document.createElement('li');
    li.textContent = label(row);
    list.append(li);
  }
}

async function refresh() {
  if (!token) {
    $('auth').hidden = false; $('onboard').hidden = true; $('workspace').hidden = true;
    return;
  }
  try {
    const data = await api('overview');
    $('auth').hidden = true;
    $('onboard').hidden = !data.needs_cafe;
    $('workspace').hidden = Boolean(data.needs_cafe);
    if (data.needs_cafe) return;
    $('cafeName').textContent = data.organization.name;
    $('cafeDetails').textContent = [data.account.role, data.location.currency_code,
      data.location.timezone, data.organization.status].join(' · ');
    renderList('catalog', data.catalog, (item) => item.name + ' · ' + item.price_minor + ' minor units');
    renderList('tables', data.tables, (table) => table.label + ' · ' + table.seats + ' seats');
    const canManage = ['owner', 'manager'].includes(data.account.role);
    $('addItem').hidden = !canManage;
    $('addTable').hidden = !canManage;
  } catch (error) {
    token = '';
    sessionStorage.removeItem('cafe_access_token');
    message(error.message);
    refresh();
  }
}

function submit(id, action) {
  $(id).addEventListener('submit', async (event) => {
    event.preventDefault();
    message('Working…');
    try {
      const result = await action(fields(event.currentTarget));
      message(typeof result === 'string' ? result : 'Saved.');
      await refresh();
    } catch (error) {
      message(error.message);
    }
  });
}

submit('signup', async (body) => {
  const result = await api('signup', 'POST', body);
  return result.message;
});
submit('login', async (body) => {
  const result = await api('login', 'POST', body);
  token = result.access_token;
  sessionStorage.setItem('cafe_access_token', token);
});
submit('onboard', async (body) => api('cafe', 'POST', body));
submit('addItem', async (body) => api('catalog', 'POST', body));
submit('addTable', async (body) => api('tables', 'POST', body));
$('signout').addEventListener('click', () => {
  token = '';
  sessionStorage.removeItem('cafe_access_token');
  message('');
  refresh();
});
refresh();
