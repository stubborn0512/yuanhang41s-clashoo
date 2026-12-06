// 代理 (id clashoo): the app's backend -- Clashoo / Mihomo on the info screen.
//
//   GET  /status     running, mode, the group, the node now, its delay, the nodes
//   POST /toggle     {"on": true|false}  the Clashoo service
//   POST /mode       {"mode": "rule"|"global"|"direct"}
//   POST /node       {"name": "..."}     the group's node now
//   POST /delay      measure the node now, through it
//
// The core's RESTful API is on 127.0.0.1:9090 (Clashoo's dash_port); the service
// state comes from luci.clashoo's ubus object, so the panel and this page agree.
// It is a control panel only: Clashoo itself is installed by install.sh.

'use strict';

const API = 'http://127.0.0.1:9090';
const MODES = [ 'rule', 'global', 'direct' ];
// the node entries that are not nodes
const NOT_A_NODE = [ 'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE' ];

return function(ctx) {

	function shq(s) {
		return `'${replace(sprintf('%s', s), /'/g, "'\\''")}'`;
	}

	// curl to the core's API; the body, if any, as JSON
	function api(method, path, body) {
		let b = '';
		if (body != null)
			b = ` -H 'Content-Type: application/json' -d ${shq(sprintf('%J', body))}`;
		return ctx.sh(sprintf('curl -s -m 4 -X %s%s %s', method, b, shq(API + path)));
	}

	function api_json(method, path, body) {
		let t = api(method, path, body);
		if (!t) return null;
		try { return json(t); } catch (e) { return null; }
	}

	// a node name into one URL path segment
	function urlenc(s) {
		let h = trim(ctx.sh(sprintf("printf '%%s' %s | od -An -tx1 -v | tr -d ' \\n'", shq(s))));
		if (!h) return '';
		let out = '';
		for (let i = 0; i < length(h); i += 2)
			out += '%' + substr(h, i, 2);
		return out;
	}

	function service() {
		return ctx.ubus('luci.clashoo', 'status') ?? {};
	}

	// the policy group the rules use: the first selector that is not GLOBAL
	// (CloudFox, then 自动选择 / 故障转移 / 直连 -- the last hidden)
	function group_of(px) {
		if (!px) return null;
		for (let name, p in px) {
			if (p?.type != 'Selector') continue;
			if (name == 'GLOBAL' || name == 'DIRECT' || name == 'REJECT') continue;
			if (p.hidden) continue;
			return name;
		}
		return null;
	}

	function last_delay(p) {
		let h = p?.history;
		if (type(h) != 'array' || !length(h)) return null;
		let d = h[length(h) - 1]?.delay;
		return (d == null || d <= 0) ? null : d;
	}

	// 组里可能套着子组（CloudFox -> 自动选择 -> 真实节点）：一路下钻到真节点
	function resolve(px, name) {
		let hop = name ?? '';
		for (let i = 0; i < 4; i++) {
			let e = px[hop];
			if (!e || !e.all) break;
			hop = e.now ?? '';
			if (!hop) break;
		}
		return hop;
	}

	function status() {
		let st = service();
		let running = st.running === true;
		let out = {
			running, mode: 'rule', group: null, node: '', nodes: [],
			delay: null, health: st.health_status ?? '', conf: st.conf_path ?? ''
		};
		if (!running) return out;
		let cfg = api_json('GET', '/configs', null);
		if (cfg?.mode && index(MODES, cfg.mode) >= 0) out.mode = cfg.mode;
		let px = api_json('GET', '/proxies', null)?.proxies;
		let g = group_of(px);
		if (!g) return out;
		out.group = g;
		let sel = px[g]?.now ?? '';
		out.node = resolve(px, sel);
		out.sel = sel;
		if (out.node != sel) out.via = sel;
		// 选的是 url-test 组 = 「自动挑最快」；选的是具体节点 = 固定
		let sp = px[sel];
		out.auto = !!(sp && sp.all && (sp.type == 'URLTest' || sp.type == 'Fallback'));
		// 上下键在「当前选中的那个组」里换成员；只有固定在某个节点时才用整张表
		let listGroup = (sp && sp.all) ? sel : g;
		out.list_group = listGroup;
		let all = [];
		for (let n in (px[listGroup]?.all ?? []))
			if (index(NOT_A_NODE, n) < 0) push(all, n);
		out.nodes = all;
		out.delay = last_delay(px[out.node]);
		out.group_type = px[g]?.type ?? '';
		return out;
	}

	// the group now, from the core (the client must not name it)
	function current_group() {
		return group_of(api_json('GET', '/proxies', null)?.proxies);
	}

	return {
		'GET /status': function() {
			return status();
		},

		'POST /toggle': function(req) {
			let on = req?.body?.on === true;
			if (on && ctx.ubus('luci.clashoo', 'status')?.running === true)
				return { ok: true, running: true };
			ctx.run(sprintf('/etc/init.d/clashoo %s >/dev/null 2>&1', on ? 'start' : 'stop'));
			// start takes a few seconds: the page asks again
			return { ok: true, started: on };
		},

		'POST /mode': function(req) {
			let mode = sprintf('%s', req?.body?.mode ?? '');
			if (index(MODES, mode) < 0)
				return { error: 'bad mode' };
			api('PATCH', '/configs', { mode });
			return { ok: true, mode };
		},

		'POST /node': function(req) {
			let name = sprintf('%s', req?.body?.name ?? '');
			if (!name) return { error: 'bad name' };
			let px = api_json('GET', '/proxies', null)?.proxies;
			let g = group_of(px);
			if (!g) return { error: 'no group' };
			// 当前选的是组，就在组内换成员；否则换 CloudFox 本身
			let sel = px[g]?.now ?? '';
			let sp = px[sel];
			let target = (sp && sp.all) ? sel : g;
			api('PUT', `/proxies/${urlenc(target)}`, { name });
			return { ok: true, node: name, group: target };
		},

		// 「自动」：当前已选组 -> 立刻让这个组重测、挑最快（组不变）
		//          固定在某个节点 -> 切回组内的自动组（默认「自动选择」）
		'POST /auto': function(req) {
			let px = api_json('GET', '/proxies', null)?.proxies;
			let g = group_of(px);
			if (!g) return { error: 'no group' };
			let sel = px[g]?.now ?? '';
			let sp = px[sel];
			if (sp && sp.all) {
				let url = urlenc('http://www.gstatic.com/generate_204');
				ctx.sh(sprintf('curl -s -m 25 %s >/dev/null 2>&1',
					shq(`${API}/group/${urlenc(sel)}/delay?timeout=5000&url=${url}`)));
				return { ok: true, node: sel, retest: true };
			}
			let members = px[g]?.all ?? [];
			let want = sprintf('%s', req?.body?.name ?? '自动选择');
			if (index(members, want) < 0) {
				for (let n in members) {
					let e = px[n];
					if (e && e.all && e.type == 'URLTest') { want = n; break; }
				}
			}
			if (index(members, want) < 0) return { error: 'no auto group' };
			api('PUT', `/proxies/${urlenc(g)}`, { name: want });
			return { ok: true, node: want };
		},

		'POST /delay': function() {
			let px = api_json('GET', '/proxies', null)?.proxies;
			let g = group_of(px);
			let n = g ? resolve(px, px[g]?.now ?? '') : '';
			if (!n) return { error: 'no node' };
			let r = api_json('GET',
				`/proxies/${urlenc(n)}/delay?timeout=5000&url=${urlenc('http://www.gstatic.com/generate_204')}`, null);
			let d = r?.delay;
			if (!d) return { error: r?.message ?? 'timeout' };
			return { ok: true, node: n, delay: d };
		}
	};
};
