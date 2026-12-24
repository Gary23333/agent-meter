/* ============================================================
   AgentMeter · 2026 年度报告 (year-summary/app.js)
   Reads the JSON in <script id="year-data">, renders the report.
   No external dependencies beyond window.THREE (vendor/three.global.js).
   Every module is defensive: missing fields degrade to placeholders.
   ============================================================ */
(function () {
  'use strict';

  var STATE = { data: null, page: 0 };

  var PAGES = [
    { id: 'cover', label: '封面', chapter: 'PROLOGUE' },
    { id: 'structure', label: '总量与结构', chapter: '01' },
    { id: 'monthly', label: '月度轨迹', chapter: '02' },
    { id: 'calendar', label: '日历热力图', chapter: '03' },
    { id: 'apps', label: '应用排行', chapter: '04' },
    { id: 'models', label: '模型排行', chapter: '05' },
    { id: 'medals', label: '奖章墙', chapter: '06' },
    { id: 'cards', label: '卡牌收藏', chapter: '07' },
    { id: 'share', label: '分享卡', chapter: '08' }
  ];

  /* ------------------------------------------------------------
     Small utilities
     ------------------------------------------------------------ */

  function $(sel, root) { return (root || document).querySelector(sel); }
  function $$(sel, root) { return Array.prototype.slice.call((root || document).querySelectorAll(sel)); }

  function esc(v) {
    return String(v == null ? '' : v).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function toNum(v) {
    var n = typeof v === 'number' ? v : parseFloat(v);
    return isFinite(n) ? n : 0;
  }
  function clamp01(v) { return Math.max(0, Math.min(1, toNum(v))); }
  function pad2(n) { n = String(Math.max(0, Math.round(toNum(n)))); return n.length < 2 ? '0' + n : n; }

  function motionReduce() {
    try { return !!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches); }
    catch (e) { return false; }
  }

  function hasWebGL2() {
    try {
      var c = document.createElement('canvas');
      return !!(window.WebGLRenderingContext && c.getContext('webgl2'));
    } catch (e) { return false; }
  }

  function mulberry32(seed) {
    var a = seed >>> 0;
    return function () {
      a = (a + 0x6D2B79F5) >>> 0;
      var t = a;
      t = Math.imul(t ^ (t >>> 15), t | 1);
      t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  }

  function mixHex(a, b, t) {
    t = clamp01(t);
    function ch(hex, i) { return parseInt(hex.slice(i, i + 2), 16); }
    var r = Math.round(ch(a, 1) + (ch(b, 1) - ch(a, 1)) * t);
    var g = Math.round(ch(a, 3) + (ch(b, 3) - ch(a, 3)) * t);
    var bl = Math.round(ch(a, 5) + (ch(b, 5) - ch(a, 5)) * t);
    return '#' + ((1 << 24) + (r << 16) + (g << 8) + bl).toString(16).slice(1);
  }

  function hashStr(s) {
    var h = 5381, i;
    for (i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) >>> 0;
    return h;
  }

  /* ------------------------------------------------------------
     Formatting (中文数字格式)
     ------------------------------------------------------------ */

  function fmtInt(n) {
    n = toNum(n);
    try { return Math.round(n).toLocaleString('en-US'); }
    catch (e) { return String(Math.round(n)); }
  }

  function fmtTokens(n) {
    n = toNum(n);
    if (!isFinite(n) || n <= 0) return '0';
    if (n >= 1e12) return trimNum(n / 1e12, 2) + ' 万亿';
    if (n >= 1e8) return trimNum(n / 1e8, n >= 1e10 ? 1 : 2, true) + ' 亿';
    if (n >= 1e4) return trimNum(n / 1e4, 1, true) + ' 万';
    return fmtInt(Math.round(n));
  }
  function trimNum(v, digits, grouping) {
    var opts = { minimumFractionDigits: digits, maximumFractionDigits: digits };
    if (grouping) opts.useGrouping = true;
    try { return v.toLocaleString('en-US', opts); }
    catch (e) { return v.toFixed(digits); }
  }

  function fmtCost(n, opts) {
    n = toNum(n);
    var lower = !!(opts && opts.lower) && n > 0;
    var digits = Math.abs(n) >= 1000 ? 0 : 2;
    var s;
    try { s = n.toLocaleString('en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits }); }
    catch (e) { s = n.toFixed(digits); }
    return (lower ? '≥ ' : '') + '¥' + s;
  }

  function fmtCostShort(n, opts) {
    n = toNum(n);
    var lower = !!(opts && opts.lower) && n > 0;
    return (lower ? '≥ ' : '') + '¥' + fmtInt(Math.round(n));
  }

  function fmtPct(x, digits) {
    x = toNum(x);
    if (digits == null) digits = 1;
    return (x * 100).toFixed(digits) + '%';
  }

  /* ------------------------------------------------------------
     Catalog: app names & neon colors
     ------------------------------------------------------------ */

  var APP_META = {
    codex: ['Codex', '#2ee6c4'],
    claude: ['Claude Code', '#ff9a62'],
    kimi: ['Kimi Code', '#7d95ff'],
    kimi_desktop: ['Kimi 桌面端', '#5f86ff'],
    qoder: ['Qoder CN', '#a48cff'],
    workbuddy: ['WorkBuddy', '#38b6ff'],
    trae_cn: ['TRAE CN', '#4df0a8'],
    minimax_code: ['MiniMax Code', '#ff7a45'],
    minimax_design: ['MiniMax Design', '#ff5fb2'],
    dreamina: ['即梦', '#a67cff'],
    deepseek_api: ['DeepSeek API', '#5b7cff'],
    zcode: ['ZCode', '#4d8bff'],
    volcengine: ['火山方舟', '#5aa0ff'],
    doubao: ['豆包', '#3fc0ff'],
    doubao_work: ['豆包工作', '#3fc0ff'],
    mimo: ['MiMo API', '#ff9a3d'],
    stepfun: ['阶跃星辰', '#4aa8ff'],
    imported_history: ['历史导入', '#98a2c2'],
    opencode: ['OpenCode', '#b08cff'],
    gemini: ['Gemini CLI', '#5c9bff'],
    antigravity: ['Antigravity', '#5aa6ff'],
    deepseek_harness: ['DeepSeek Harness', '#6c9cff'],
    mimo_code: ['MiMo Code', '#ffab4d'],
    deveco: ['DevECo', '#4db8e8'],
    kimi_legacy: ['Kimi 旧 CLI', '#7d91c9']
  };
  var FALLBACK_COLORS = ['#22e8ff', '#b388ff', '#ff6ec7', '#4dffb8', '#ffc45c', '#6c9cff', '#ff8f7a', '#7be0ff'];

  function appInfo(id) {
    var key = String(id == null ? '' : id);
    if (Object.prototype.hasOwnProperty.call(APP_META, key)) {
      return { id: key, name: APP_META[key][0], color: APP_META[key][1] };
    }
    if (key.indexOf('codexbar:') === 0) {
      var inner = appInfo(key.slice('codexbar:'.length));
      return { id: key, name: inner.name + ' · CodexBar', color: inner.color };
    }
    return { id: key, name: key || '未知应用', color: FALLBACK_COLORS[hashStr(key) % FALLBACK_COLORS.length] };
  }

  var RARITY = {
    common: { label: '普通', stars: 1, r1: '#2f7a78', r2: '#5fd3cb', tc: '#04161a' },
    rare: { label: '稀有', stars: 2, r1: '#2a58cf', r2: '#5b9bff', tc: '#f2f8ff' },
    epic: { label: '史诗', stars: 3, r1: '#7c4be0', r2: '#c77bff', tc: '#ffffff' },
    legendary: { label: '传说', stars: 4, r1: '#e08a1e', r2: '#ffd166', tc: '#2a1500' },
    faded: { label: '遗憾', stars: 0, r1: '#5a6076', r2: '#8e97b0', tc: '#f0f3fb' }
  };
  function rarityInfo(key) {
    var k = String(key || 'common').toLowerCase();
    return RARITY[k] || { label: k || '普通', stars: 1, r1: '#2a58cf', r2: '#5b9bff', tc: '#f2f8ff' };
  }
  function rarityEmblem(key) {
    return { common: '●', rare: '◆', epic: '✦', legendary: '♛', faded: '○' }[String(key || '').toLowerCase()] || '◆';
  }

  var TIER = {
    bronze: { label: '铜', cls: 'tier-bronze' },
    silver: { label: '银', cls: 'tier-silver' },
    gold: { label: '金', cls: 'tier-gold' },
    platinum: { label: '铂金', cls: 'tier-platinum' }
  };
  function tierInfo(key) {
    var k = String(key || '').toLowerCase();
    return TIER[k] || { label: k || '纪念', cls: 'tier-silver' };
  }

  var SYMBOL_GLYPH = {
    'sun.min.fill': '☀', 'sun.max.fill': '☼', 'sparkles': '✦', 'flame.circle.fill': '⚡',
    'road.lanes': '➤', 'airplane': '✈', 'globe.asia.australia.fill': '◍', 'moon.stars.fill': '☾',
    'calendar': '▦', 'calendar.circle.fill': '◉', 'flame.fill': '✹', 'infinity.circle.fill': '∞',
    'square.stack.3d.up.fill': '❐', 'square.grid.3x3.fill': '▦', 'shippingbox.fill': '⬢',
    'chart.line.uptrend.xyaxis': '↗', 'medal.fill': '✦', 'yensign.circle.fill': '¥',
    'banknote.fill': '▤', 'creditcard.fill': '▭', 'diamond.fill': '◆', 'moon.fill': '☾',
    'sparkles.rectangle.stack.fill': '❖', 'house.fill': '⌂', 'building.2.fill': '▥',
    'building.columns.fill': '⛩', 'crown.fill': '♛', 'gift.fill': '❑', 'giftcard.fill': '▣',
    'pencil.and.scribble': '✎', 'paintbrush.fill': '✎', 'paintpalette.fill': '◑',
    'printer.fill': '▣', 'photo.fill': '▣', 'photo.on.rectangle.angled': '❒', 'photo.stack.fill': '❐',
    'camera.fill': '◎', 'camera.aperture': '◉', 'film.stack.fill': '▤', 'wand.and.stars': '✧',
    'theatermasks.fill': '◈', 'sparkles.tv.fill': '✹', 'laurel.leading': '⚜', 'rosette': '❂',
    'trophy.fill': '♛', 'bolt.fill': '⚡', 'bolt.shield.fill': '⚡', 'hourglass.bottomhalf.filled': '⌛',
    'checklist': '☰', 'calendar.badge.checkmark': '☑', 'ticket.fill': '▭', 'figure.walk': '➤',
    'figure.run': '➤', 'flame': '✹', '7.circle.fill': '⑦', '30.circle.fill': '㉚'
  };
  function glyphFor(symbol) {
    var k = String(symbol || '');
    if (Object.prototype.hasOwnProperty.call(SYMBOL_GLYPH, k)) return SYMBOL_GLYPH[k];
    var head = k.split('.')[0];
    if (Object.prototype.hasOwnProperty.call(SYMBOL_GLYPH, head)) return SYMBOL_GLYPH[head];
    return '✦';
  }

  /* ------------------------------------------------------------
     Date helpers
     ------------------------------------------------------------ */

  function parseIsoDate(iso) {
    var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
    if (!m) return null;
    return { y: +m[1], m: +m[2], d: +m[3] };
  }
  function mdShort(iso) {
    var p = parseIsoDate(iso);
    return p ? pad2(p.m) + '/' + pad2(p.d) : (iso ? String(iso) : '—');
  }
  function mdShortHTML(iso) {
    var p = parseIsoDate(iso);
    if (!p) return esc(iso || '—');
    return pad2(p.m) + '<span class="sep">/</span>' + pad2(p.d);
  }
  function monthCn(key) {
    var m = /^(\d{4})-(\d{2})$/.exec(String(key || ''));
    return m ? (+m[2]) + ' 月' : (key ? String(key) : '—');
  }
  function monthShort(key) {
    var m = /^(\d{2})$/.exec(String(key || '').slice(5, 7));
    return m ? (+m[1]) + '月' : '';
  }
  function scopeCn(scope) {
    if (!scope) return '';
    var s = String(scope).toLowerCase();
    if (s === 'all_devices') return '全部设备';
    if (s === 'device' || s === 'this_device' || s === 'local') return '仅本机';
    return String(scope);
  }
  function basisCn(basis) {
    if (!basis) return '日汇总 · 模型基础价';
    if (basis === 'daily_rollup_base_price_no_peak_split') return '日汇总 · 模型基础价（不含峰谷倍率）';
    return String(basis);
  }
  function fmtTimeDisplay(at) {
    if (!at || typeof at !== 'object') return '';
    var s = typeof at.display === 'string' ? at.display : '';
    if (s) {
      var m = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})/.exec(s);
      return m ? m[2] + '-' + m[3] + ' ' + m[4] + ':' + m[5] : s;
    }
    var u = typeof at.utc === 'string' ? at.utc : '';
    if (u) {
      var m2 = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(u);
      if (m2) return m2[2] + '-' + m2[3] + ' ' + m2[4] + ':' + m2[5];
      return u;
    }
    var ep = toNum(at.epoch_seconds);
    if (ep > 0) {
      try {
        var d = new Date(ep * 1000);
        return pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
      } catch (e) { return ''; }
    }
    return '';
  }

  /* ------------------------------------------------------------
     Data loading & normalization
     ------------------------------------------------------------ */

  function readData() {
    var raw = null;
    var node = document.getElementById('year-data');
    if (node) {
      var text = (node.textContent || '').trim();
      if (text && text.indexOf('__YEAR_DATA__') === -1) {
        try { raw = JSON.parse(text); } catch (e) { raw = null; }
      }
    }
    if (!raw && window.__YEAR_DATA__ && typeof window.__YEAR_DATA__ === 'object') raw = window.__YEAR_DATA__;
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
    return raw;
  }

  function normalize(raw) {
    var M = {};
    M.year = Math.round(toNum(raw.year)) || 2026;
    M.timezone = typeof raw.timezone === 'string' && raw.timezone ? raw.timezone : 'Asia/Shanghai';
    M.through_day = typeof raw.through_day === 'string' ? raw.through_day : '';
    M.scope = typeof raw.scope === 'string' ? raw.scope : 'all_devices';
    M.basis = typeof raw.basis === 'string' ? raw.basis : '';
    var gen = raw.generated_at;
    M.generated_display = typeof gen === 'string' ? gen : (gen && typeof gen === 'object' ? (gen.display || gen.utc || '') : '');
    if (M.generated_display && typeof M.generated_display !== 'string') M.generated_display = '';

    /* daily */
    var daily = [];
    if (Array.isArray(raw.daily)) {
      var seen = {};
      raw.daily.forEach(function (d) {
        if (!d || typeof d !== 'object') return;
        var date = typeof d.date === 'string' ? d.date.slice(0, 10) : '';
        if (!parseIsoDate(date) || seen[date]) return;
        seen[date] = true;
        daily.push({
          date: date,
          tokens: Math.max(0, toNum(d.tokens)),
          requests: Math.max(0, toNum(d.requests)),
          cost_cny: Math.max(0, toNum(d.cost_cny)),
          images: Math.max(0, toNum(d.images))
        });
      });
      daily.sort(function (a, b) { return a.date < b.date ? -1 : a.date > b.date ? 1 : 0; });
    }
    M.daily = daily;

    /* by_app / by_model */
    function normRankList(arr, keyName) {
      var out = [];
      if (!Array.isArray(arr)) return out;
      arr.forEach(function (it) {
        if (!it || typeof it !== 'object') return;
        var key = typeof it[keyName] === 'string' ? it[keyName] : '';
        if (!key) return;
        var tokens = Math.max(0, toNum(it.tokens));
        var share = it.share == null ? null : toNum(it.share);
        if (share != null && share > 1.5) share = share / 100;
        out.push({
          key: key,
          app: keyName === 'app' ? key : (typeof it.app === 'string' ? it.app : ''),
          tokens: tokens,
          requests: Math.max(0, toNum(it.requests)),
          cost_cny: Math.max(0, toNum(it.cost_cny)),
          share: share
        });
      });
      return out;
    }
    M.by_app = normRankList(raw.by_app, 'app');
    M.by_model = normRankList(raw.by_model, 'model');

    /* monthly: merge provided with daily aggregation */
    var agg = {};
    daily.forEach(function (d) {
      var k = d.date.slice(0, 7);
      if (!agg[k]) agg[k] = { month: k, tokens: 0, requests: 0, cost_cny: 0, active_days: 0 };
      agg[k].tokens += d.tokens;
      agg[k].requests += d.requests;
      agg[k].cost_cny += d.cost_cny;
      if (d.tokens > 0) agg[k].active_days += 1;
    });
    var merged = {};
    if (Array.isArray(raw.monthly)) {
      raw.monthly.forEach(function (m) {
        if (!m || typeof m !== 'object') return;
        var k = typeof m.month === 'string' ? m.month.slice(0, 7) : '';
        if (!/^\d{4}-\d{2}$/.test(k)) return;
        var base = agg[k] || { tokens: 0, requests: 0, cost_cny: 0, active_days: 0 };
        merged[k] = {
          month: k,
          tokens: Math.max(0, toNum(m.tokens)),
          requests: m.requests == null ? base.requests : Math.max(0, toNum(m.requests)),
          cost_cny: Math.max(0, toNum(m.cost_cny)),
          active_days: m.active_days == null ? base.active_days : Math.max(0, toNum(m.active_days))
        };
      });
    }
    var monthly = [];
    for (var mi = 1; mi <= 12; mi++) {
      var k = M.year + '-' + pad2(mi);
      var row = merged[k] || agg[k] || { month: k, tokens: 0, requests: 0, cost_cny: 0, active_days: 0 };
      monthly.push({ month: k, tokens: row.tokens, requests: row.requests, cost_cny: row.cost_cny, active_days: row.active_days });
    }
    M.monthly = monthly;

    /* totals */
    var T = raw.totals && typeof raw.totals === 'object' ? raw.totals : {};
    function sumDaily(key) { return daily.reduce(function (s, x) { return s + x[key]; }, 0); }
    var activeFromDaily = daily.filter(function (x) { return x.tokens > 0 || x.requests > 0 || x.cost_cny > 0; }).length;
    var totals = {
      tokens: Math.max(0, toNum(T.tokens)) || sumDaily('tokens'),
      requests: Math.max(0, toNum(T.requests)) || sumDaily('requests'),
      fresh_input: Math.max(0, toNum(T.fresh_input)),
      output: Math.max(0, toNum(T.output)),
      reasoning: Math.max(0, toNum(T.reasoning)),
      cache_read: Math.max(0, toNum(T.cache_read)),
      cache_write: Math.max(0, toNum(T.cache_write)),
      unclassified: Math.max(0, toNum(T.unclassified)),
      cost_cny: Math.max(0, toNum(T.cost_cny)) || sumDaily('cost_cny'),
      cost_is_lower_bound: !!T.cost_is_lower_bound,
      images: Math.max(0, toNum(T.images)) || sumDaily('images'),
      active_days: Math.round(Math.max(0, toNum(T.active_days))) || activeFromDaily,
      days_in_year: Math.round(Math.max(0, toNum(T.days_in_year))) || 365,
      app_count: Math.round(Math.max(0, toNum(T.app_count))) || M.by_app.length,
      model_count: Math.round(Math.max(0, toNum(T.model_count))) || M.by_model.length,
      device_count: Math.round(Math.max(0, toNum(T.device_count))) || 1
    };
    var compSum = totals.fresh_input + totals.output + totals.reasoning + totals.cache_read + totals.cache_write + totals.unclassified;
    var hitRaw = T.cache_hit_rate == null ? null : toNum(T.cache_hit_rate);
    if (hitRaw != null && hitRaw > 1.5) hitRaw = hitRaw / 100;
    if (hitRaw == null && (totals.cache_read + totals.fresh_input + totals.cache_write) > 0) {
      hitRaw = totals.cache_read / (totals.cache_read + totals.fresh_input + totals.cache_write);
    }
    totals.cache_hit_rate = (hitRaw != null && isFinite(hitRaw)) ? clamp01(hitRaw) : null;
    totals.comp_sum = compSum;
    M.totals = totals;

    /* shares fallback for app/model lists */
    function fillShares(list, total) {
      var denom = total > 0 ? total : list.reduce(function (s, x) { return s + x.tokens; }, 0);
      list.forEach(function (x) {
        if (x.share == null) x.share = denom > 0 ? clamp01(x.tokens / denom) : 0;
        else x.share = clamp01(x.share);
      });
      list.sort(function (a, b) { return b.tokens - a.tokens; });
    }
    fillShares(M.by_app, totals.tokens);
    fillShares(M.by_model, totals.tokens);
    M.by_app.forEach(function (x) { var info = appInfo(x.key); x.name = info.name; x.color = info.color; });
    M.by_model.forEach(function (x) { var info = appInfo(x.app); x.app_name = info.name; x.color = info.color; });

    var hasData = totals.tokens > 0 || totals.requests > 0 || totals.cost_cny > 0 || daily.length > 0 || monthly.some(function (m) { return m.tokens > 0; });
    if (!hasData) return null;

    /* peaks */
    var RP = raw.peaks && typeof raw.peaks === 'object' ? raw.peaks : {};
    var activeRows = daily.filter(function (x) { return x.tokens > 0; });
    function maxRow(rows, key) {
      var best = null;
      rows.forEach(function (r) { if (!best || r[key] > best[key]) best = r; });
      return best;
    }
    function numOr(v, fb) { var n = toNum(v); return n > 0 ? n : fb; }

    var bdRaw = RP.best_day && typeof RP.best_day === 'object' ? RP.best_day : null;
    var bdMax = maxRow(activeRows, 'tokens');
    var best_day = null;
    if (bdRaw && typeof bdRaw.date === 'string' && parseIsoDate(bdRaw.date)) {
      var bdRec = findDay(M, bdRaw.date);
      best_day = {
        date: bdRaw.date,
        tokens: numOr(bdRaw.tokens, bdRec ? bdRec.tokens : 0),
        cost_cny: numOr(bdRaw.cost_cny, bdRec ? bdRec.cost_cny : 0),
        requests: bdRec ? bdRec.requests : 0
      };
    } else if (bdMax) {
      best_day = { date: bdMax.date, tokens: bdMax.tokens, cost_cny: bdMax.cost_cny, requests: bdMax.requests };
    }

    var bcRaw = RP.best_cost_day && typeof RP.best_cost_day === 'object' ? RP.best_cost_day : null;
    var bcMax = maxRow(activeRows, 'cost_cny');
    var best_cost_day = null;
    if (bcRaw && typeof bcRaw.date === 'string' && parseIsoDate(bcRaw.date)) {
      var bcRec = findDay(M, bcRaw.date);
      best_cost_day = {
        date: bcRaw.date,
        tokens: numOr(bcRaw.tokens, bcRec ? bcRec.tokens : 0),
        cost_cny: numOr(bcRaw.cost_cny, bcRec ? bcRec.cost_cny : 0),
        requests: bcRec ? bcRec.requests : 0
      };
    } else if (bcMax) {
      best_cost_day = { date: bcMax.date, tokens: bcMax.tokens, cost_cny: bcMax.cost_cny, requests: bcMax.requests };
    }

    var bmRaw = RP.best_month && typeof RP.best_month === 'object' ? RP.best_month : null;
    var bmMax = maxRow(monthly, 'tokens');
    var best_month = null;
    if (bmRaw && typeof bmRaw.month === 'string' && /^\d{4}-\d{2}$/.test(bmRaw.month)) {
      var bmRec = null;
      monthly.forEach(function (m) { if (m.month === bmRaw.month) bmRec = m; });
      best_month = {
        month: bmRaw.month,
        tokens: numOr(bmRaw.tokens, bmRec ? bmRec.tokens : 0),
        cost_cny: numOr(bmRaw.cost_cny, bmRec ? bmRec.cost_cny : 0),
        active_days: bmRec ? bmRec.active_days : 0
      };
    } else if (bmMax && bmMax.tokens > 0) {
      best_month = { month: bmMax.month, tokens: bmMax.tokens, cost_cny: bmMax.cost_cny, active_days: bmMax.active_days };
    }

    var lsRaw = RP.longest_streak && typeof RP.longest_streak === 'object' ? RP.longest_streak : null;
    var longest_streak = null;
    if (lsRaw && toNum(lsRaw.days) > 0) {
      longest_streak = { days: Math.round(toNum(lsRaw.days)), start: typeof lsRaw.start === 'string' ? lsRaw.start : '', end: typeof lsRaw.end === 'string' ? lsRaw.end : '' };
    }
    if (!longest_streak && daily.length) {
      var bestStreak = null, cur = null, prev = null;
      daily.forEach(function (r) {
        if (r.tokens <= 0) { cur = null; prev = null; return; }
        var p = parseIsoDate(r.date);
        if (!p) return;
        var dayNum = Math.round(Date.UTC(p.y, p.m - 1, p.d) / 86400000);
        if (cur && prev != null && dayNum - prev === 1) { cur.end = r.date; cur.days += 1; }
        else { cur = { days: 1, start: r.date, end: r.date }; }
        prev = dayNum;
        if (!bestStreak || cur.days > bestStreak.days) bestStreak = { days: cur.days, start: cur.start, end: cur.end };
      });
      longest_streak = bestStreak;
    }
    if (longest_streak && (!longest_streak.start || !longest_streak.end)) {
      /* try to fill dates by walking back from end / forward from start */
      if (!longest_streak.start && longest_streak.end) longest_streak.start = shiftIso(longest_streak.end, -(longest_streak.days - 1));
      if (!longest_streak.end && longest_streak.start) longest_streak.end = shiftIso(longest_streak.start, longest_streak.days - 1);
    }

    var activeDays = totals.active_days || 1;
    M.peaks = {
      best_day: best_day,
      best_cost_day: best_cost_day,
      best_month: best_month,
      longest_streak: longest_streak,
      avg_tokens_per_active_day: numOr(RP.avg_tokens_per_active_day, totals.tokens / activeDays),
      avg_cost_per_active_day: numOr(RP.avg_cost_per_active_day, totals.cost_cny / activeDays)
    };

    /* collection */
    var C = raw.collection && typeof raw.collection === 'object' ? raw.collection : {};
    var medals = [];
    if (Array.isArray(C.medals_earned_in_year)) {
      C.medals_earned_in_year.forEach(function (m) {
        if (!m || typeof m !== 'object') return;
        medals.push({
          id: typeof m.id === 'string' ? m.id : '',
          name: typeof m.name === 'string' && m.name ? m.name : '未命名奖章',
          category_name: typeof m.category_name === 'string' ? m.category_name : (typeof m.category === 'string' ? m.category : ''),
          tier: String(m.tier || 'bronze').toLowerCase(),
          symbol: typeof m.symbol === 'string' ? m.symbol : '',
          earned_on: typeof m.earned_on === 'string' ? m.earned_on : ''
        });
      });
      medals.sort(function (a, b) { return a.earned_on < b.earned_on ? -1 : a.earned_on > b.earned_on ? 1 : 0; });
    }
    var recent = [];
    if (Array.isArray(C.recent_in_year)) {
      C.recent_in_year.forEach(function (r) {
        if (!r || typeof r !== 'object') return;
        recent.push({
          card: typeof r.card === 'string' ? r.card : '',
          name: typeof r.name === 'string' && r.name ? r.name : '卡牌',
          rarity: String(r.rarity || 'common').toLowerCase(),
          at: r.at && typeof r.at === 'object' ? r.at : null,
          detail: typeof r.detail === 'string' ? r.detail : ''
        });
      });
    }
    var rarityRaw = C.by_rarity_in_year && typeof C.by_rarity_in_year === 'object' ? C.by_rarity_in_year : {};
    var byRarity = {
      common: Math.max(0, Math.round(toNum(rarityRaw.common))),
      rare: Math.max(0, Math.round(toNum(rarityRaw.rare))),
      epic: Math.max(0, Math.round(toNum(rarityRaw.epic))),
      legendary: Math.max(0, Math.round(toNum(rarityRaw.legendary))),
      faded: Math.max(0, Math.round(toNum(rarityRaw.faded)))
    };
    var statsRaw = C.stats && typeof C.stats === 'object' ? C.stats : {};
    M.collection = {
      medals: medals,
      medals_earned_total: Math.max(0, Math.round(toNum(C.medals_earned_total))) || medals.length,
      medals_total: Math.max(0, Math.round(toNum(C.medals_total))),
      cards_collected_in_year: Math.max(0, Math.round(toNum(C.cards_collected_in_year))),
      cards_distinct_in_year: Math.max(0, Math.round(toNum(C.cards_distinct_in_year))),
      cards_total: Math.max(0, Math.round(toNum(C.cards_total))),
      cards_distinct_total: Math.max(0, Math.round(toNum(C.cards_distinct_total))),
      catalog_size: Math.max(0, Math.round(toNum(C.catalog_size))),
      by_rarity: byRarity,
      recent: recent,
      stats: {
        lifetime_tokens: Math.max(0, toNum(statsRaw.lifetime_tokens)),
        lifetime_cost_cny: Math.max(0, toNum(statsRaw.lifetime_cost_cny)),
        longest_streak: Math.max(0, Math.round(toNum(statsRaw.longest_streak))),
        active_days: Math.max(0, Math.round(toNum(statsRaw.active_days)))
      }
    };

    /* notes */
    var N = raw.notes && typeof raw.notes === 'object' ? raw.notes : {};
    function strList(a) {
      if (!Array.isArray(a)) return [];
      return a.filter(function (x) { return typeof x === 'string' && x; });
    }
    M.notes = {
      sources_without_daily_detail: strList(N.sources_without_daily_detail),
      unpriced_models: strList(N.unpriced_models),
      has_synced_devices: !!N.has_synced_devices,
      includes_restored: !!N.includes_restored
    };

    return M;
  }

  function findDay(M, iso) {
    var daily = M.daily || [];
    for (var i = 0; i < daily.length; i++) if (daily[i].date === iso) return daily[i];
    return null;
  }
  function shiftIso(iso, deltaDays) {
    var p = parseIsoDate(iso);
    if (!p) return iso;
    var d = new Date(Date.UTC(p.y, p.m - 1, p.d + deltaDays));
    return d.toISOString().slice(0, 10);
  }

  /* ------------------------------------------------------------
     Ticker: single rAF, paused when page hidden
     ------------------------------------------------------------ */

  var Ticker = (function () {
    var cbs = [];
    var raf = 0;
    var last = 0;
    var running = false;
    function loop(ts) {
      if (!running) return;
      raf = window.requestAnimationFrame(loop);
      var dt = last ? Math.min(0.06, Math.max(0.001, (ts - last) / 1000)) : 0.016;
      last = ts;
      var t = ts / 1000;
      for (var i = 0; i < cbs.length; i++) {
        try { cbs[i](dt, t, ts); } catch (e) { /* keep the loop alive */ }
      }
    }
    function start() {
      if (running) return;
      running = true;
      last = 0;
      raf = window.requestAnimationFrame(loop);
    }
    function stop() {
      running = false;
      if (raf) window.cancelAnimationFrame(raf);
      raf = 0;
    }
    document.addEventListener('visibilitychange', function () {
      if (document.hidden) stop(); else start();
    });
    return {
      add: function (cb) { cbs.push(cb); start(); }
    };
  })();

  /* ------------------------------------------------------------
     Pointer parallax state (shared by CSS hero & WebGL)
     ------------------------------------------------------------ */

  var PAR = { x: 0, y: 0 };

  /* ------------------------------------------------------------
     Tooltip
     ------------------------------------------------------------ */

  var tipEl = null;
  function initTip() {
    tipEl = document.getElementById('tip');
    if (!tipEl) {
      tipEl = document.createElement('div');
      tipEl.id = 'tip';
      tipEl.className = 'tip';
      document.body.appendChild(tipEl);
    }
  }
  function showTip(html, x, y) {
    if (!tipEl) return;
    tipEl.innerHTML = html;
    tipEl.classList.add('on');
    tipEl.setAttribute('aria-hidden', 'false');
    placeTip(x, y);
  }
  function placeTip(x, y) {
    if (!tipEl) return;
    var w = window.innerWidth || 1;
    var h = window.innerHeight || 1;
    var tw = tipEl.offsetWidth || 160;
    var th = tipEl.offsetHeight || 80;
    var cx = Math.max(tw / 2 + 10, Math.min(w - tw / 2 - 10, x));
    var below = y - th - 26 < 0;
    tipEl.classList.toggle('below', below);
    tipEl.style.left = Math.round(cx) + 'px';
    tipEl.style.top = Math.round(Math.max(10, Math.min(h - 10, y))) + 'px';
  }
  function hideTip() {
    if (!tipEl) return;
    tipEl.classList.remove('on');
    tipEl.setAttribute('aria-hidden', 'true');
  }

  function monthTip(m) {
    var lower = STATE.data && STATE.data.totals ? STATE.data.totals.cost_is_lower_bound : false;
    return '<div class="tt"><span>' + esc(monthCn(m.month)) + '</span><span>' + esc(m.month) + '</span></div>' +
      '<div class="tr"><span>Token</span><b>' + esc(fmtTokens(m.tokens)) + '</b></div>' +
      '<div class="tr"><span>估算费用</span><b>' + esc(fmtCost(m.cost_cny, { lower: lower })) + '</b></div>' +
      '<div class="tr"><span>请求</span><b>' + esc(fmtInt(m.requests)) + '</b></div>' +
      '<div class="tr"><span>活跃天数</span><b>' + esc(m.active_days) + ' 天</b></div>';
  }
  function calTip(cell) {
    var date = cell.getAttribute('data-date') || '';
    if (cell.classList.contains('future')) {
      return '<div class="tt"><span>' + esc(date) + '</span><span>未来</span></div><div class="tr">这一天还没到</div>';
    }
    var tok = toNum(cell.getAttribute('data-tokens'));
    var cost = toNum(cell.getAttribute('data-cost'));
    var req = toNum(cell.getAttribute('data-req'));
    var img = toNum(cell.getAttribute('data-img'));
    var lower = STATE.data && STATE.data.totals ? STATE.data.totals.cost_is_lower_bound : false;
    if (tok <= 0 && cost <= 0 && req <= 0) {
      return '<div class="tt"><span>' + esc(date) + '</span><span>休息日</span></div><div class="tr">当天没有用量记录</div>';
    }
    var html = '<div class="tt"><span>' + esc(date) + '</span><span>' + esc(mdShort(date)) + '</span></div>';
    html += '<div class="tr"><span>Token</span><b>' + esc(fmtTokens(tok)) + '</b></div>';
    html += '<div class="tr"><span>估算费用</span><b>' + esc(fmtCost(cost, { lower: lower })) + '</b></div>';
    if (req > 0) html += '<div class="tr"><span>请求</span><b>' + esc(fmtInt(req)) + '</b></div>';
    if (img > 0) html += '<div class="tr"><span>生图</span><b>' + esc(fmtInt(img)) + ' 张</b></div>';
    return html;
  }

  /* ------------------------------------------------------------
     HTML builders
     ------------------------------------------------------------ */

  function secHead(index, eyebrow, title, desc) {
    return '<div class="sec-head reveal">' +
      '<div class="sec-index">' + esc(index) + '</div>' +
      '<div class="sec-head-text">' +
        '<div class="eyebrow">' + esc(eyebrow) + '</div>' +
        '<h2>' + esc(title) + '</h2>' +
        (desc ? '<p>' + esc(desc) + '</p>' : '') +
      '</div>' +
    '</div>';
  }

  var ICON_UP = '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><path d="M5.5 14.5 12 8l6.5 6.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  var ICON_DOWN = '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><path d="M5.5 9.5 12 16l6.5-6.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  function pageHead(idx) {
    var pg = PAGES[idx];
    var yr = STATE.data && STATE.data.year ? STATE.data.year : 2026;
    return '<div class="page-head">' +
      '<div class="ph-brand"><span class="ph-mark">AM</span><span class="ph-name">AgentMeter</span><span class="ph-sep">/</span><span class="ph-sub">' + esc(yr) + ' 年度报告</span></div>' +
      '<div class="ph-right"><span class="ph-chapter">' + esc(pg.chapter) + '</span><span class="ph-label">' + esc(pg.label) + '</span></div>' +
    '</div>';
  }

  function pageOpen(idx) {
    var pg = PAGES[idx];
    return '<section class="page page-' + pg.id + '" id="page-' + pg.id + '" data-page="' + idx + '" aria-label="' + esc(pg.label) + '">' +
      '<div class="page-inner container">' + pageHead(idx);
  }

  function pageFoot(idx) {
    var M = STATE.data || {};
    var bits = [];
    if (M.through_day) bits.push('数据截至 ' + M.through_day);
    return '<footer class="page-foot">' +
      '<span class="pf-brand">AGENTMETER · ' + esc(M.year || 2026) + ' 年度报告</span>' +
      '<span class="pf-mid">' + esc(bits.join(' · ')) + '</span>' +
      '<span class="pf-hint">' + (idx === PAGES.length - 1 ? 'END OF REPORT' : '↑ ↓ 翻页') + '</span>' +
    '</footer></div></section>';
  }

  function pagerHTML() {
    var dots = PAGES.map(function (p, i) {
      return '<button type="button" class="pager-dot" data-goto="' + i + '" aria-label="第 ' + (i + 1) + ' 页 · ' + esc(p.label) + '" title="' + esc(p.label) + '"><i></i></button>';
    }).join('');
    return '<nav class="pager" id="pager" aria-label="报告翻页">' +
      '<button type="button" class="pager-btn" id="pager-prev" aria-label="上一页" title="上一页">' + ICON_UP + '</button>' +
      '<div class="pager-mid">' +
        '<div class="pager-dots" id="pager-dots">' + dots + '</div>' +
        '<div class="pager-count"><b id="pager-cur">01</b><span class="of">/</span><span id="pager-total">' + pad2(PAGES.length) + '</span></div>' +
      '</div>' +
      '<button type="button" class="pager-btn" id="pager-next" aria-label="下一页" title="下一页">' + ICON_DOWN + '</button>' +
    '</nav>';
  }

  function coverHTML(M) {
    var T = M.totals, P = M.peaks;
    var bits = [];
    if (M.through_day) bits.push('数据截至 <b>' + esc(M.through_day) + '</b>');
    var sc = scopeCn(M.scope);
    if (sc) bits.push('<b>' + esc(sc) + '</b>');
    if (T.app_count > 0) bits.push(T.app_count + ' 个应用');
    if (T.model_count > 0) bits.push(T.model_count + ' 个模型');
    if (T.device_count > 1) bits.push(T.device_count + ' 台设备');
    var subHTML = bits.join('<span class="dotsep">·</span>');

    var activePct = T.days_in_year > 0 ? clamp01(T.active_days / T.days_in_year) : 0;
    var perReq = T.requests > 0 ? T.tokens / T.requests : 0;
    var avgDay = P.avg_tokens_per_active_day > 0 ? P.avg_tokens_per_active_day : (T.active_days > 0 ? T.tokens / T.active_days : 0);
    var lower = T.cost_is_lower_bound ? ' data-lower="1"' : '';

    var cards = [
      {
        accent: '#22e8ff', label: '总 Token', attrs: 'data-count="' + T.tokens + '" data-fmt="tokens"',
        sub: avgDay > 0 ? '日均 ' + esc(fmtTokens(avgDay)) + ' / 活跃日' : '全年 Token 消耗'
      },
      {
        accent: '#8b6cff', label: '请求数', attrs: 'data-count="' + T.requests + '" data-fmt="int"',
        sub: perReq > 0 ? '平均每次 ' + esc(fmtTokens(perReq)) + ' Token' : '全年调用次数'
      },
      {
        accent: '#ffc45c', label: '估算费用', attrs: 'data-count="' + T.cost_cny + '" data-fmt="cost"' + lower,
        sub: T.cost_is_lower_bound ? '按基础价估算 · 下界' : '按模型基础价估算'
      },
      {
        accent: '#ff5fb0', label: '活跃天数', attrs: 'data-count="' + T.active_days + '" data-fmt="int" data-suffix=" / ' + T.days_in_year + '"',
        sub: '出勤率 ' + esc(fmtPct(activePct)) + ' · 全年 ' + T.days_in_year + ' 天'
      }
    ];
    var statsHTML = cards.map(function (c, i) {
      return '<div class="stat-card tilt reveal" style="--accent:' + c.accent + ';--d:' + (0.24 + i * 0.06).toFixed(2) + 's">' +
        '<div class="stat-label"><i class="dot"></i>' + esc(c.label) + '</div>' +
        '<div class="stat-value" ' + c.attrs + '>0</div>' +
        '<div class="stat-sub">' + c.sub + '</div>' +
      '</div>';
    }).join('');

    return pageOpen(0) +
      '<div class="hero">' +
        '<div class="hero-css-orb" aria-hidden="true"><i class="o1"></i><i class="o2"></i><i class="o3"></i></div>' +
        '<div class="eyebrow hero-eyebrow reveal"><span class="pulse-dot"></span>AGENTMETER<span class="sep">/</span>' + M.year + ' 年度报告</div>' +
        '<div class="hero-year-wrap reveal" style="--d:.06s">' +
          '<div class="hero-year" aria-label="' + M.year + '">' +
            '<span class="y-extrude" aria-hidden="true">' + M.year + '</span>' +
            '<span class="y-face">' + M.year + '</span>' +
            '<span class="y-shine" aria-hidden="true">' + M.year + '</span>' +
          '</div>' +
          '<div class="hero-year-glow" aria-hidden="true"></div>' +
        '</div>' +
        '<h1 class="hero-title reveal" style="--d:.12s">年度 Agent 用量报告</h1>' +
        '<p class="hero-sub reveal" style="--d:.17s">' + subHTML + '</p>' +
        '<div class="hero-stats">' + statsHTML + '</div>' +
        '<div class="hero-actions reveal" style="--d:.44s">' +
          '<button type="button" class="btn btn-primary" data-goto="' + (PAGES.length - 1) + '"><span class="btn-ico">▣</span>查看竖版分享卡</button>' +
          '<button type="button" class="btn btn-ghost" data-goto="1"><span class="btn-ico">↓</span>开始翻阅</button>' +
        '</div>' +
      '</div>' +
    pageFoot(0);
  }

  function structureHTML(M) {
    var T = M.totals;
    var lower = T.cost_is_lower_bound;
    var comps = [
      { name: '缓存读取', val: T.cache_read, color: '#22e8ff' },
      { name: '缓存写入', val: T.cache_write, color: '#7c6bff' },
      { name: '全新输入', val: T.fresh_input, color: '#4dffb8' },
      { name: '输出', val: T.output, color: '#ffc45c' },
      { name: '推理', val: T.reasoning, color: '#ff5fb0' }
    ];
    if (T.unclassified > 0) comps.push({ name: '未分类', val: T.unclassified, color: '#8a97bd' });
    var positive = comps.filter(function (c) { return c.val > 0; });
    var compSum = positive.reduce(function (s, c) { return s + c.val; }, 0);
    var denom = compSum > 0 ? compSum : (T.tokens > 0 ? T.tokens : 1);

    var stops = [];
    var acc = 0;
    positive.forEach(function (c) {
      var p1 = (acc / denom) * 100;
      acc += c.val;
      var p2 = (acc / denom) * 100;
      stops.push(c.color + ' ' + p1.toFixed(2) + '% ' + p2.toFixed(2) + '%');
    });
    var donutStyle = positive.length
      ? 'background:conic-gradient(from -90deg,' + stops.join(',') + ');'
      : 'background:conic-gradient(from -90deg,#1a2b52 0% 100%);';

    var barsHTML = comps.map(function (c, i) {
      var share = c.val / denom;
      var w = c.val > 0 ? Math.max(share * 100, 1.4) : 0;
      return '<div class="cbar" style="--c:' + c.color + '">' +
        '<div class="cbar-top">' +
          '<span class="cbar-name"><i class="dot"></i>' + esc(c.name) + '</span>' +
          '<span class="cbar-val">' + esc(fmtTokens(c.val)) + '<em>' + esc(fmtPct(share)) + '</em></span>' +
        '</div>' +
        '<div class="cbar-track"><i class="cbar-fill" style="--w:' + w.toFixed(2) + '%;--d:' + (0.1 + i * 0.07).toFixed(2) + 's"></i></div>' +
      '</div>';
    }).join('');

    var minis = [];
    if (T.cache_hit_rate != null) {
      minis.push('<div class="mini-card stat-card tilt reveal" style="--accent:#22e8ff;--d:.04s">' +
        '<div class="stat-label"><i class="dot"></i>缓存命中率</div>' +
        '<div class="stat-value" data-count="' + T.cache_hit_rate + '" data-fmt="pct">0%</div>' +
        '<div class="gauge" style="--w:' + (clamp01(T.cache_hit_rate) * 100).toFixed(1) + '%"><i></i></div>' +
        '<div class="stat-sub">缓存读取 ÷（读取 + 全新输入 + 写入）</div>' +
      '</div>');
    }
    if (M.peaks.avg_tokens_per_active_day > 0) {
      minis.push('<div class="mini-card stat-card tilt reveal" style="--accent:#8b6cff;--d:.09s">' +
        '<div class="stat-label"><i class="dot"></i>平均每活跃日</div>' +
        '<div class="stat-value" data-count="' + M.peaks.avg_tokens_per_active_day + '" data-fmt="tokens">0</div>' +
        '<div class="stat-sub">估算 ' + esc(fmtCost(M.peaks.avg_cost_per_active_day, { lower: lower })) + ' / 活跃日 · 共 ' + T.active_days + ' 天</div>' +
      '</div>');
    }
    if (T.requests > 0) {
      minis.push('<div class="mini-card stat-card tilt reveal" style="--accent:#4dffb8;--d:.14s">' +
        '<div class="stat-label"><i class="dot"></i>平均每次请求</div>' +
        '<div class="stat-value" data-count="' + (T.tokens / T.requests) + '" data-fmt="tokens">0</div>' +
        '<div class="stat-sub">全年 ' + esc(fmtInt(T.requests)) + ' 次调用</div>' +
      '</div>');
    }
    if (T.images > 0) {
      minis.push('<div class="mini-card stat-card tilt reveal" style="--accent:#ffc45c;--d:.19s">' +
        '<div class="stat-label"><i class="dot"></i>年度生图</div>' +
        '<div class="stat-value" data-count="' + T.images + '" data-fmt="int" data-suffix=" 张">0</div>' +
        '<div class="stat-sub">' + (T.active_days > 0 ? '平均每活跃日 ' + (T.images / T.active_days).toFixed(1) + ' 张' : '由 Agent 生成的图片') + '</div>' +
      '</div>');
    }
    if (!minis.length) {
      minis.push('<div class="mini-card stat-card tilt reveal" style="--accent:#22e8ff;--d:.04s">' +
        '<div class="stat-label"><i class="dot"></i>应用与模型</div>' +
        '<div class="stat-value">' + T.app_count + '<span class="dim"> 应用 · </span>' + T.model_count + '<span class="dim"> 模型</span></div>' +
        '<div class="stat-sub">覆盖 ' + T.device_count + ' 台设备</div>' +
      '</div>');
    }

    return pageOpen(1) +
      secHead('01', '总量与结构', 'Token 都流向了哪里', '把全年用量拆开看：输入、输出、推理与缓存各占多少，缓存替你省下了多少成本。') +
      '<div class="page-body">' +
        '<div class="card compose-card tilt reveal">' +
          '<div class="compose-donut">' +
            '<div class="donut-wrap">' +
              '<div class="donut-halo" aria-hidden="true"></div>' +
              '<div class="donut" id="compose-donut" style="' + donutStyle + '"></div>' +
              '<div class="donut-hole">' +
                '<div class="donut-total" data-count="' + T.tokens + '" data-fmt="tokens">0</div>' +
                '<div class="donut-cap">' + M.year + ' 总 Token</div>' +
              '</div>' +
            '</div>' +
          '</div>' +
          '<div class="compose-bars">' + barsHTML + '</div>' +
        '</div>' +
        '<div class="mini-grid">' + minis.join('') + '</div>' +
      '</div>' +
    pageFoot(1);
  }

  function buildCal(M) {
    var year = M.year;
    var dayMap = {};
    M.daily.forEach(function (d) { dayMap[d.date] = d; });
    var vals = M.daily.filter(function (d) { return d.tokens > 0; }).map(function (d) { return d.tokens; })
      .sort(function (a, b) { return a - b; });
    function q(p) { return vals.length ? vals[Math.min(vals.length - 1, Math.floor((vals.length - 1) * p))] : 0; }
    var t1 = q(0.25), t2 = q(0.55), t3 = q(0.8), t4 = q(0.92);
    function level(v) {
      if (v <= 0) return 0;
      if (v <= t1) return 1;
      if (v <= t2) return 2;
      if (v <= t3) return 3;
      return 4;
    }
    var start = new Date(Date.UTC(year, 0, 1));
    var lead = (start.getUTCDay() + 6) % 7; /* Monday first */
    var leap = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
    var daysInYear = leap ? 366 : 365;
    var through = /^\d{4}-\d{2}-\d{2}$/.test(M.through_day) ? M.through_day : '';
    var cells = [];
    var monthStarts = {};
    var i;
    for (i = 0; i < lead; i++) cells.push('<span class="cal-cell future" aria-hidden="true" style="visibility:hidden"></span>');
    for (i = 0; i < daysInYear; i++) {
      var d = new Date(Date.UTC(year, 0, 1 + i));
      var iso = d.toISOString().slice(0, 10);
      if (d.getUTCDate() === 1) monthStarts[d.getUTCMonth()] = Math.floor((lead + i) / 7) + 1;
      var rec = dayMap[iso];
      var tok = rec ? rec.tokens : 0;
      var future = through && iso > through;
      if (future) {
        cells.push('<span class="cal-cell future" data-date="' + iso + '"></span>');
      } else {
        cells.push('<span class="cal-cell lv' + level(tok) + '" data-date="' + iso + '" data-tokens="' + tok + '" data-cost="' + (rec ? rec.cost_cny : 0) + '" data-req="' + (rec ? rec.requests : 0) + '" data-img="' + (rec ? rec.images : 0) + '"></span>');
      }
    }
    var totalCells = lead + daysInYear;
    var weeks = Math.ceil(totalCells / 7);
    var tail = weeks * 7 - totalCells;
    for (i = 0; i < tail; i++) cells.push('<span class="cal-cell future" aria-hidden="true" style="visibility:hidden"></span>');

    var monthsHtml = '';
    for (i = 0; i < 12; i++) {
      if (!monthStarts[i]) continue;
      monthsHtml += '<span class="cal-month" style="grid-column:' + monthStarts[i] + ' / span 2">' + (i + 1) + '月</span>';
    }
    return {
      html: '<div class="card cal-card tilt reveal" style="--d:.06s">' +
        '<div class="card-head">' +
          '<div><h3>' + year + ' 全年日历热力图</h3><p class="card-note">每一格是一天 · 越亮代表当天 Token 越多 · 悬停查看明细</p></div>' +
          '<div class="cal-legend"><span>少</span><i class="lv0"></i><i class="lv1"></i><i class="lv2"></i><i class="lv3"></i><i class="lv4"></i><span>多</span></div>' +
        '</div>' +
        '<div class="cal-scroll">' +
          '<div class="cal-inner" style="--weeks:' + weeks + ';--cal-gap:3px">' +
            '<div class="cal-months">' + monthsHtml + '</div>' +
            '<div class="cal-body">' +
              '<div class="cal-weekdays"><span>一</span><span></span><span>三</span><span></span><span>五</span><span></span><span>日</span></div>' +
              '<div class="cal-grid">' + cells.join('') + '</div>' +
            '</div>' +
          '</div>' +
        '</div>' +
      '</div>',
      hasData: M.daily.length > 0
    };
  }

  function peakCard(o) {
    return '<div class="peak-card tilt reveal" style="--accent:' + o.accent + ';--d:' + o.delay + 's">' +
      '<div class="peak-label"><i class="dot"></i>' + esc(o.label) + '</div>' +
      '<div class="peak-value">' + o.value + '</div>' +
      (o.sub ? '<div class="peak-sub">' + o.sub + '</div>' : '') +
      (o.dim ? '<div class="peak-sub dim">' + o.dim + '</div>' : '') +
      (o.extra || '') +
    '</div>';
  }

  function emptyPeak(accent, label, delay, sub) {
    return peakCard({
      accent: accent, label: label, delay: delay,
      value: '—',
      sub: sub || '暂无记录',
      dim: '今年的用量数据里还没有这一项'
    });
  }

  function monthlyHTML(M) {
    var P = M.peaks, T = M.totals;
    var lower = T.cost_is_lower_bound;

    var bm = P.best_month;
    var badge = bm && bm.tokens > 0 && bm.month
      ? '<div class="month-peak-badge">年度峰值 <b>' + esc(monthCn(bm.month)) + '</b> · ' + esc(fmtTokens(bm.tokens)) + '</div>'
      : '';
    var monthsCard = '<div class="card months-card reveal" id="months-card">' +
      '<div class="card-head">' +
        '<div><h3>逐月 Token 轨迹</h3><p class="card-note">柱高 = 当月 Token 总量 · 悬停查看该月明细</p></div>' +
        badge +
      '</div>' +
      '<div class="months-stage" id="months-stage">' +
        '<canvas id="month-canvas" aria-label="逐月 Token 3D 柱状图"></canvas>' +
        '<div class="months-fallback" id="months-fallback" hidden></div>' +
      '</div>' +
      '<div class="months-labels" id="months-labels"></div>' +
    '</div>';

    var cards = [];
    if (P.best_day && P.best_day.date) {
      cards.push(peakCard({
        accent: '#22e8ff', label: '最卷一天', delay: 0.04,
        value: mdShortHTML(P.best_day.date),
        sub: esc(fmtTokens(P.best_day.tokens)) + ' Token',
        dim: '估算 ' + esc(fmtCost(P.best_day.cost_cny, { lower: lower })) + (P.best_day.requests > 0 ? ' · ' + esc(fmtInt(P.best_day.requests)) + ' 次' : '')
      }));
    } else {
      cards.push(emptyPeak('#22e8ff', '最卷一天', 0.04, '暂无单日峰值'));
    }
    if (P.best_cost_day && P.best_cost_day.date) {
      cards.push(peakCard({
        accent: '#ffc45c', label: '最贵一天', delay: 0.08,
        value: mdShortHTML(P.best_cost_day.date),
        sub: '估算 ' + esc(fmtCost(P.best_cost_day.cost_cny, { lower: lower })),
        dim: esc(fmtTokens(P.best_cost_day.tokens)) + ' Token' + (P.best_cost_day.requests > 0 ? ' · ' + esc(fmtInt(P.best_cost_day.requests)) + ' 次' : '')
      }));
    } else {
      cards.push(emptyPeak('#ffc45c', '最贵一天', 0.08, '暂无单日费用峰值'));
    }
    if (bm && bm.tokens > 0 && bm.month) {
      cards.push(peakCard({
        accent: '#ff5fb0', label: '最佳月份', delay: 0.12,
        value: esc(monthCn(bm.month)),
        sub: esc(fmtTokens(bm.tokens)) + ' Token',
        dim: '估算 ' + esc(fmtCost(bm.cost_cny, { lower: lower })) + (bm.active_days > 0 ? ' · ' + esc(bm.active_days) + ' 天活跃' : '')
      }));
    } else {
      cards.push(emptyPeak('#ff5fb0', '最佳月份', 0.12, '暂无月度峰值'));
    }

    return pageOpen(2) +
      secHead('02', '时间轨迹', '12 个月，一年的长跑', '逐月柱状图看清高峰出现在哪一天、哪一个月：柱高为当月 Token 总量，悬停查看该月明细。') +
      '<div class="page-body">' +
        monthsCard +
        '<div class="peak-grid peak-grid-3">' + cards.join('') + '</div>' +
      '</div>' +
    pageFoot(2);
  }

  function calendarHTML(M) {
    var P = M.peaks, T = M.totals;
    var lower = T.cost_is_lower_bound;
    var cal = buildCal(M);
    var calHTML = cal.hasData ? cal.html :
      '<div class="card cal-card reveal" style="--d:.06s"><div class="card-head"><div><h3>' + M.year + ' 全年日历热力图</h3><p class="card-note">暂无每日明细数据</p></div></div>' +
      '<div class="soft-empty"><div class="big">▦</div>还没有每日明细，无法绘制日历热力图</div></div>';

    var cards = [];
    var activePct = T.days_in_year > 0 ? clamp01(T.active_days / T.days_in_year) : 0;
    cards.push(peakCard({
      accent: '#8b6cff', label: '活跃天数', delay: 0.04,
      value: esc(T.active_days) + '<span class="dim"> / ' + esc(T.days_in_year) + '</span>',
      sub: '出勤率 ' + esc(fmtPct(activePct)),
      dim: '平均 ' + esc(fmtCost(P.avg_cost_per_active_day, { lower: lower })) + ' / 活跃日',
      extra: '<div class="gauge" style="--w:' + (activePct * 100).toFixed(1) + '%"><i></i></div>'
    }));
    if (P.longest_streak && P.longest_streak.days > 0) {
      var ls = P.longest_streak;
      var range = (ls.start && ls.end)
        ? mdShortHTML(ls.start) + '<span class="arrow">→</span>' + mdShortHTML(ls.end)
        : '连续 ' + ls.days + ' 天';
      cards.push(peakCard({
        accent: '#4dffb8', label: '最长连续活跃', delay: 0.08,
        value: esc(ls.days) + ' 天',
        sub: range,
        dim: '年度最长连续纪录'
      }));
    } else {
      cards.push(emptyPeak('#4dffb8', '最长连续活跃', 0.08, '暂无连续记录'));
    }
    cards.push(peakCard({
      accent: '#22e8ff', label: '平均每活跃日', delay: 0.12,
      value: esc(fmtTokens(P.avg_tokens_per_active_day)),
      sub: 'Token / 活跃日',
      dim: T.active_days > 0 ? '全年 ' + esc(T.active_days) + ' 天有记录' : '暂无活跃日记录'
    }));

    return pageOpen(3) +
      secHead('03', '时间轨迹', '全年日历热力图', '每一格是一天，越亮代表当天 Token 越多；悬停任意一格查看明细，看清你坚持了多久。') +
      '<div class="page-body">' +
        calHTML +
        '<div class="peak-grid peak-grid-3">' + cards.join('') + '</div>' +
      '</div>' +
    pageFoot(3);
  }

  function rankRowHTML(o) {
    return '<div class="rank-row" style="--c:' + o.color + ';--w:' + o.width.toFixed(2) + '%;--d:' + o.delay + 's">' +
      '<div class="rank-no">' + pad2(o.rank) + '</div>' +
      '<div class="rank-main">' +
        '<div class="rank-name-line">' +
          '<span class="rank-name">' + esc(o.name) + '</span>' +
          (o.chip || '') +
          '<span class="row-tok-inline">' + esc(o.tokText) + '</span>' +
        '</div>' +
        '<div class="rank-bar"><i></i></div>' +
      '</div>' +
      '<div class="rank-tok">' + esc(o.tokText) + '</div>' +
      '<div class="rank-share">' + esc(o.shareText) + '</div>' +
      '<div class="rank-cost">' + esc(o.costText) + '</div>' +
    '</div>';
  }

  function restRowHTML(a, rank, delay) {
    var lower = STATE.data.totals.cost_is_lower_bound;
    return '<div class="rest-row" style="--c:' + a.color + ';--d:' + delay.toFixed(2) + 's">' +
      '<span class="rest-no">' + pad2(rank) + '</span>' +
      '<div class="rest-main">' +
        '<div class="rest-line">' +
          '<span class="rest-name">' + esc(a.name) + '</span>' +
          '<span class="rest-tok">' + esc(fmtTokens(a.tokens)) + '</span>' +
        '</div>' +
        '<div class="rest-bar-row">' +
          '<div class="rest-bar"><i style="--w:' + Math.max(a.share * 100, 2).toFixed(2) + '%"></i></div>' +
          (a.requests > 0 ? '<span class="rest-req">' + esc(fmtInt(a.requests)) + ' 次</span>' : '') +
        '</div>' +
      '</div>' +
      '<span class="rest-share">' + esc(fmtPct(a.share)) + '</span>' +
      '<span class="rest-cost">' + esc(fmtCost(a.cost_cny, { lower: lower })) + '</span>' +
    '</div>';
  }

  function appsHTML(M) {
    var apps = M.by_app;
    var lower = M.totals.cost_is_lower_bound;
    var head = secHead('04', '应用排行', '谁是你的主力', '按 Token 用量给所有 Agent 应用排个座次，看看这一年谁陪你最多。');
    if (!apps.length) {
      return pageOpen(4) + head +
        '<div class="page-body"><div class="card reveal"><div class="soft-empty"><div class="big">◇</div>暂无应用维度的数据</div></div></div>' +
      pageFoot(4);
    }
    var top = apps.slice(0, 3);
    var maxTok = top[0].tokens > 0 ? top[0].tokens : 1;
    var order = top.length >= 3 ? [top[1], top[0], top[2]] : (top.length === 2 ? [top[1], top[0]] : [top[0]]);
    var podiumCols = order.map(function (a) {
      var rank = apps.indexOf(a) + 1;
      var ratio = clamp01(a.tokens / maxTok);
      return '<div class="podium-col" style="--c:' + a.color + ';--r:' + ratio.toFixed(3) + ';--d:' + (rank * 0.07).toFixed(2) + 's">' +
        '<div class="podium-meta">' +
          '<div class="podium-rank">NO.' + rank + '</div>' +
          '<div class="podium-name">' + esc(a.name) + '</div>' +
          '<div class="podium-tok">' + esc(fmtTokens(a.tokens)) + '</div>' +
          '<div class="podium-share">' + esc(fmtPct(a.share)) + ' · ' + esc(fmtCost(a.cost_cny, { lower: lower })) + '</div>' +
        '</div>' +
        '<div class="podium-block"></div>' +
      '</div>';
    }).join('');

    var rest = apps.slice(3);
    var restHTML = '';
    if (rest.length) {
      restHTML = '<div class="card rest-card reveal" style="--d:.08s">' +
        '<div class="rest-head"><span class="rank-sub">其余应用</span><span class="rest-count">' + rest.length + ' 个 · 按 Token 排序</span></div>' +
        '<div class="rest-grid">' + rest.map(function (a, k) {
          return restRowHTML(a, k + 4, 0.04 + k * 0.03);
        }).join('') + '</div>' +
      '</div>';
    }

    return pageOpen(4) + head +
      '<div class="page-body">' +
        '<div class="card podium-card reveal">' +
          '<div class="podium">' + podiumCols + '</div>' +
        '</div>' +
        restHTML +
      '</div>' +
    pageFoot(4);
  }

  function modelsHTML(M) {
    var models = M.by_model;
    var lower = M.totals.cost_is_lower_bound;
    var head = secHead('05', '模型排行', '模型战力榜', '按 Token 用量排序的年度模型榜，看看你把最多上下文喂给了谁。');
    if (!models.length) {
      return pageOpen(5) + head +
        '<div class="page-body"><div class="card reveal"><div class="soft-empty"><div class="big">◈</div>暂无模型维度的数据</div></div></div>' +
      pageFoot(5);
    }
    var LIMIT = 10;
    var shown = models.slice(0, LIMIT);
    var restTok = 0, restCost = 0, restReq = 0;
    models.slice(LIMIT).forEach(function (m) { restTok += m.tokens; restCost += m.cost_cny; restReq += m.requests; });
    var totalTok = M.totals.tokens || models.reduce(function (s, m) { return s + m.tokens; }, 0) || 1;

    var rows = shown.map(function (m, i) {
      return rankRowHTML({
        rank: i + 1,
        name: m.key,
        chip: '<span class="app-chip" style="--c:' + m.color + '">' + esc(m.app_name) + '</span>',
        color: m.color,
        width: Math.max(m.share * 100, 1.2),
        tokText: fmtTokens(m.tokens),
        shareText: fmtPct(m.share),
        costText: fmtCost(m.cost_cny, { lower: lower }),
        delay: (0.04 + i * 0.045).toFixed(2)
      });
    }).join('');

    var foot = '';
    if (models.length > LIMIT) {
      foot = '<div class="rank-foot">其余 ' + (models.length - LIMIT) + ' 个模型合计 ' + esc(fmtTokens(restTok)) +
        ' · 占比 ' + esc(fmtPct(restTok / totalTok)) + ' · 估算 ' + esc(fmtCost(restCost, { lower: lower })) +
        (restReq > 0 ? ' · ' + esc(fmtInt(restReq)) + ' 次调用' : '') + '</div>';
    } else {
      foot = '<div class="rank-foot">共 ' + models.length + ' 个模型 · 合计 ' + esc(fmtTokens(models.reduce(function (s, m) { return s + m.tokens; }, 0))) + '</div>';
    }

    return pageOpen(5) + head +
      '<div class="page-body">' +
        '<div class="card rank-card models-card reveal">' +
          '<div class="rank-head"><span>#</span><span>模型 · 所属应用</span><span>Token</span><span>占比</span><span>估算费用</span></div>' +
          rows + foot +
        '</div>' +
      '</div>' +
    pageFoot(5);
  }

  function cardsCollectedOf(C) {
    var totalYear = C.by_rarity.common + C.by_rarity.rare + C.by_rarity.epic + C.by_rarity.legendary + C.by_rarity.faded;
    return C.cards_collected_in_year || totalYear;
  }

  function collTilesHTML(M) {
    var C = M.collection;
    var tiles = [];
    tiles.push('<div class="stat-card tilt reveal" style="--accent:#ffc45c;--d:.04s">' +
      '<div class="stat-label"><i class="dot"></i>' + M.year + ' 年度奖章</div>' +
      '<div class="stat-value">' + C.medals.length + '<span class="dim"> 枚</span></div>' +
      '<div class="stat-sub">累计 ' + C.medals_earned_total + (C.medals_total > 0 ? ' / ' + C.medals_total : '') + ' 枚' + (C.medals.length ? ' · 今年新解锁' : '') + '</div>' +
    '</div>');
    tiles.push('<div class="stat-card tilt reveal" style="--accent:#b388ff;--d:.08s">' +
      '<div class="stat-label"><i class="dot"></i>' + M.year + ' 年度卡牌</div>' +
      '<div class="stat-value">' + cardsCollectedOf(C) + '<span class="dim"> 张</span></div>' +
      '<div class="stat-sub">' + C.cards_distinct_in_year + ' 种不同' + (C.cards_total > 0 ? ' · 卡册共 ' + C.cards_total + ' 张' : '') + '</div>' +
    '</div>');
    if (C.stats.lifetime_tokens > 0 || C.stats.active_days > 0) {
      tiles.push('<div class="stat-card tilt reveal" style="--accent:#22e8ff;--d:.12s">' +
        '<div class="stat-label"><i class="dot"></i>生涯累计</div>' +
        '<div class="stat-value" data-count="' + C.stats.lifetime_tokens + '" data-fmt="tokens">0</div>' +
        '<div class="stat-sub">估算 ' + esc(fmtCost(C.stats.lifetime_cost_cny, { lower: M.totals.cost_is_lower_bound })) +
          (C.stats.active_days > 0 ? ' · 活跃 ' + C.stats.active_days + ' 天' : '') + '</div>' +
      '</div>');
    }
    if (C.catalog_size > 0) {
      var collPct = clamp01(C.cards_distinct_total / C.catalog_size);
      tiles.push('<div class="stat-card tilt reveal" style="--accent:#ff5fb2;--d:.16s">' +
        '<div class="stat-label"><i class="dot"></i>图鉴进度</div>' +
        '<div class="stat-value">' + esc(fmtPct(collPct, 0)) + '</div>' +
        '<div class="gauge" style="--w:' + (collPct * 100).toFixed(1) + '%"><i></i></div>' +
        '<div class="stat-sub">' + C.cards_distinct_total + ' / ' + C.catalog_size + ' 种卡牌已点亮</div>' +
      '</div>');
    }
    return '<div class="coll-stats">' + tiles.join('') + '</div>';
  }

  function medalsPageHTML(M) {
    var C = M.collection;
    var head = secHead('06', '收集册 · 奖章墙', '这一年的纪念章', '用奖章纪念那些值得记住的日子：里程碑、连续出勤、单日爆发与额度拉满的瞬间。');
    var medalsHTML;
    if (C.medals.length) {
      medalsHTML = '<div class="medal-grid">' + C.medals.map(function (m, i) {
        var t = tierInfo(m.tier);
        return '<div class="medal-card ' + t.cls + '" style="--d:' + (i * 0.035).toFixed(2) + 's">' +
          '<div class="medal-stage">' +
            '<div class="coin">' +
              '<div class="coin-face coin-edge"></div>' +
              '<div class="coin-face coin-front"><span class="coin-glyph">' + esc(glyphFor(m.symbol)) + '</span><span class="coin-tier">' + esc(t.label) + '</span></div>' +
              '<div class="coin-face coin-back"><span class="coin-back-name">' + esc(m.name) + '</span>' +
                (m.category_name ? '<span class="coin-back-cat">' + esc(m.category_name) + '</span>' : '') +
                (m.earned_on ? '<span class="coin-back-date">' + esc(m.earned_on) + '</span>' : '') +
              '</div>' +
            '</div>' +
          '</div>' +
          '<div class="medal-name">' + esc(m.name) + '</div>' +
          '<div class="medal-meta"><span class="tier-chip">' + esc(t.label) + '</span>' +
            (m.earned_on ? '<span class="medal-date">' + esc(m.earned_on) + '</span>' : (m.category_name ? '<span>' + esc(m.category_name) + '</span>' : '')) +
          '</div>' +
        '</div>';
      }).join('') + '</div>';
    } else {
      medalsHTML = '<div class="soft-empty"><div class="big">✦</div>今年还没有解锁奖章。<br>继续记录用量，下一枚里程碑奖章正在路上。</div>';
    }

    return pageOpen(6) + head +
      '<div class="page-body">' +
        collTilesHTML(M) +
        '<div class="card medals-card reveal">' +
          '<div class="card-head">' +
            '<div><h3>' + M.year + ' 年度奖章墙</h3><p class="card-note">' +
              (C.medals.length ? '今年解锁 ' + C.medals.length + ' 枚 · 悬停可停下旋转查看正面' : '奖章墙') +
            '</p></div>' +
            (C.medals_total > 0 ? '<div class="month-peak-badge">累计 <b>' + C.medals_earned_total + '</b> / ' + C.medals_total + ' 枚</div>' : '') +
          '</div>' +
          medalsHTML +
        '</div>' +
      '</div>' +
    pageFoot(6);
  }

  function cardsPageHTML(M) {
    var C = M.collection;
    var head = secHead('07', '收集册 · 卡牌收藏', '稀有度与最近掉落', '今年入手了多少卡牌、哪一次掉落最耀眼，都记录在这里。');
    var cardsCollected = cardsCollectedOf(C);

    var rarOrder = ['common', 'rare', 'epic', 'legendary'];
    if (C.by_rarity.faded > 0) rarOrder.push('faded');
    var rarTotal = 0;
    rarOrder.forEach(function (k) { rarTotal += C.by_rarity[k] || 0; });
    var rarDenom = rarTotal > 0 ? rarTotal : 1;
    var rarRows = rarOrder.map(function (k, i) {
      var info = rarityInfo(k);
      var count = C.by_rarity[k] || 0;
      var w = Math.max((count / rarDenom) * 100, count > 0 ? 3 : 0);
      return '<div class="rarity-row" style="--r1:' + info.r1 + ';--r2:' + info.r2 + '">' +
        '<span class="rarity-badge" style="--tc:' + info.tc + '">' + esc(info.label) + '</span>' +
        '<div class="rank-bar"><i style="--w:' + w.toFixed(1) + '%;--d:' + (0.08 + i * 0.07).toFixed(2) + 's"></i></div>' +
        '<div class="rarity-count"><b>' + count + '</b><span>张</span></div>' +
      '</div>';
    }).join('');

    var rarityCard = '<div class="card rarity-card tilt reveal" style="--d:.04s">' +
      '<div class="card-head"><div><h3>' + M.year + ' 卡牌 · 稀有度分布</h3><p class="card-note">今年共入手 ' + cardsCollected + ' 张，' + C.cards_distinct_in_year + ' 种不同卡面</p></div></div>' +
      (rarTotal > 0 ? '<div class="rarity-list">' + rarRows + '</div>' : '<div class="soft-empty"><div class="big">▭</div>今年还没有掉落卡牌</div>') +
      '<p class="card-note rarity-note">稀有度越高，掉落条件越苛刻；同一种卡牌可重复掉落并累计张数。</p>' +
    '</div>';

    var recentRows = C.recent.map(function (r) {
      var info = rarityInfo(r.rarity);
      var timeStr = fmtTimeDisplay(r.at);
      return '<div class="recent-row">' +
        '<div class="recent-icon" style="--r1:' + info.r1 + ';--r2:' + info.r2 + '">' + esc(rarityEmblem(r.rarity)) + '</div>' +
        '<div class="recent-main">' +
          '<div class="recent-title"><span class="recent-name">' + esc(r.name) + '</span><span class="rar-tag" style="--r2:' + info.r2 + '">' + esc(info.label) + '</span></div>' +
          (r.detail ? '<div class="recent-detail" title="' + esc(r.detail) + '">' + esc(r.detail) + '</div>' : '') +
        '</div>' +
        '<div class="recent-time">' + esc(timeStr) + '</div>' +
      '</div>';
    }).join('');
    var recentCard = '<div class="card recent-card tilt reveal" style="--d:.09s">' +
      '<div class="card-head"><div><h3>最近掉落</h3><p class="card-note">' + (C.recent.length ? '今年最新的 ' + C.recent.length + ' 次收藏记录' : '掉落记录') + '</p></div></div>' +
      (C.recent.length ? '<div class="recent-list">' + recentRows + '</div>' : '<div class="soft-empty"><div class="big">✧</div>今年还没有掉落的卡牌</div>') +
    '</div>';

    return pageOpen(7) + head +
      '<div class="page-body">' +
        '<div class="coll-two">' + rarityCard + recentCard + '</div>' +
      '</div>' +
    pageFoot(7);
  }

  function shareMetaHTML(M) {
    var T = M.totals, N = M.notes;
    var items = [];
    items.push({ k: '数据范围', v: scopeCn(M.scope) || '全部设备' });
    items.push({ k: '统计口径', v: basisCn(M.basis) });
    if (M.through_day) items.push({ k: '数据截至', v: M.through_day });
    if (M.generated_display) items.push({ k: '生成时间', v: M.generated_display });
    items.push({ k: '时区', v: M.timezone });
    if (N.sources_without_daily_detail.length) {
      items.push({ k: '无每日明细来源', v: N.sources_without_daily_detail.map(function (s) { return appInfo(s).name; }).join('、') + '（计入总量，不计入日历）' });
    }
    if (N.unpriced_models.length) {
      items.push({ k: '未计价模型', v: N.unpriced_models.join('、') + '（费用为下界）', warn: true });
    }
    if (N.has_synced_devices || T.device_count > 1) {
      items.push({ k: '多设备', v: '已合并 ' + T.device_count + ' 台设备的用量' });
    }
    if (N.includes_restored) items.push({ k: '历史恢复', v: '包含从备份恢复的历史数据' });
    items.push({
      k: '费用说明',
      warn: T.cost_is_lower_bound,
      v: T.cost_is_lower_bound
        ? '下界估算：部分模型未计价，实际费用可能更高；按模型基础价折算，不含峰谷倍率'
        : '按模型基础价折算的估算值，不含峰谷倍率，仅供参考'
    });
    return items.map(function (it) {
      return '<div class="sm-item' + (it.warn ? ' sm-warn' : '') + '"><dt>' + esc(it.k) + '</dt><dd>' + esc(it.v) + '</dd></div>';
    }).join('');
  }

  function sharePageHTML(M) {
    var head = secHead('08', '年度图谱', '把这一年，装进一张竖版分享卡', '自动汇总全年核心数字、Top 应用与模型、高光时刻与收藏成就，可保存为 1080×1920 的 PNG。');
    var fileName = 'AgentMeter-' + M.year + '年度分享卡.png';
    return pageOpen(8) + head +
      '<div class="page-body">' +
        '<div class="share-layout">' +
          '<div class="share-preview-wrap reveal">' +
            '<div class="share-preview-glow" aria-hidden="true"></div>' +
            '<canvas id="share-canvas" class="share-canvas" width="1080" height="1920" aria-label="年度图谱竖版分享卡预览"></canvas>' +
            '<div class="share-ratio">9 : 16 · 1080 × 1920 PNG</div>' +
          '</div>' +
          '<div class="share-side reveal" style="--d:.08s">' +
            '<div class="share-side-head">' +
              '<div class="eyebrow">YEAR IN A CARD</div>' +
              '<h3>' + M.year + ' 年度图谱</h3>' +
              '<p>延续深空霓虹风格的年度报告卡片，汇总核心数字、Top 应用与模型、高光时刻和收藏成就，适合保存后分享。</p>' +
            '</div>' +
            '<div class="share-actions">' +
              '<button type="button" class="btn btn-primary btn-lg" id="share-save"><span class="btn-ico">⇩</span>保存竖版分享卡 PNG</button>' +
              '<span class="share-hint">文件名 <b>' + esc(fileName) + '</b></span>' +
            '</div>' +
            '<div class="share-meta-card">' +
              '<div class="share-meta-title"><i class="dot"></i>数据口径</div>' +
              '<dl class="share-meta">' + shareMetaHTML(M) + '</dl>' +
            '</div>' +
            '<p class="share-footnote">所有数字来自 AgentMeter 的本地用量账本与同步汇总，页面不包含任何会话正文或密钥。本报告为离线单文件，可脱离网络直接打开；Token 数以「万 / 亿 / 万亿」为单位四舍五入展示，费用按模型基础价折算。</p>' +
          '</div>' +
        '</div>' +
      '</div>' +
    pageFoot(8);
  }

  /* ------------------------------------------------------------
     Render: full report or empty state
     ------------------------------------------------------------ */

  function renderEmpty() {
    document.body.classList.add('is-empty');
    var app = document.getElementById('app');
    if (!app) return;
    app.innerHTML = '<section class="empty-state">' +
      '<div class="empty-year" aria-hidden="true">2026</div>' +
      '<div class="empty-badge">NO DATA YET</div>' +
      '<h1>年度报告暂无数据</h1>' +
      '<p>还没有读到 2026 年的用量数据。先用 AgentMeter 记录一段时间的 Agent 使用情况，再回来看看这一年的成绩单。</p>' +
      '<div class="empty-hint">如果是从模板文件直接打开的，这是正常的空状态；在 App 内打开并注入年度数据后，即可查看完整的 3D 年度报告。</div>' +
      '<div class="empty-foot">由 AgentMeter 生成</div>' +
    '</section>';
  }

  function renderApp(M) {
    STATE.data = M;
    var app = document.getElementById('app');
    if (!app) return;
    app.innerHTML =
      '<div class="deck" id="deck">' +
        coverHTML(M) +
        structureHTML(M) +
        monthlyHTML(M) +
        calendarHTML(M) +
        appsHTML(M) +
        modelsHTML(M) +
        medalsPageHTML(M) +
        cardsPageHTML(M) +
        sharePageHTML(M) +
      '</div>' +
      pagerHTML() +
      '<div class="toast" id="toast" role="status" aria-live="polite"></div>';

    initTilt();
    Pager.init();
  }

  function fmtValue(el, kind, v) {
    if (kind === 'tokens') return fmtTokens(v);
    if (kind === 'cost') return fmtCost(v, { lower: el.getAttribute('data-lower') === '1' });
    if (kind === 'pct') return fmtPct(v, 1);
    return fmtInt(v) + (el.getAttribute('data-suffix') || '');
  }

  function playCounters(root) {
    if (!root) return;
    var els = $$('[data-count]', root);
    var reduce = motionReduce();
    els.forEach(function (el, idx) {
      var target = toNum(el.getAttribute('data-count'));
      var kind = el.getAttribute('data-fmt') || 'int';
      if (el._raf) { window.cancelAnimationFrame(el._raf); el._raf = 0; }
      el._anim = (el._anim || 0) + 1;
      if (reduce) { el.textContent = fmtValue(el, kind, target); return; }
      el.textContent = fmtValue(el, kind, 0);
      var my = el._anim;
      var t0 = 0;
      var dur = 1300;
      var delay = 120 + idx * 45;
      function step(ts) {
        if (el._anim !== my) return;
        if (!t0) t0 = ts + delay;
        var p = Math.min(1, Math.max(0, (ts - t0) / dur));
        var e = 1 - Math.pow(1 - p, 4);
        el.textContent = fmtValue(el, kind, target * e);
        if (p < 1) el._raf = window.requestAnimationFrame(step);
        else { el._raf = 0; el.textContent = fmtValue(el, kind, target); }
      }
      el._raf = window.requestAnimationFrame(step);
    });
  }

  function stopCounters(root) {
    if (!root) return;
    $$('[data-count]', root).forEach(function (el) {
      if (el._raf) { window.cancelAnimationFrame(el._raf); el._raf = 0; }
      el._anim = (el._anim || 0) + 1;
      var target = toNum(el.getAttribute('data-count'));
      var kind = el.getAttribute('data-fmt') || 'int';
      el.textContent = fmtValue(el, kind, target);
    });
  }

  /* ------------------------------------------------------------
     Pager: one page per screen, scroll-snap + keyboard + wheel
     ------------------------------------------------------------ */

  var Pager = (function () {
    var deck = null, pages = [], dots = [];
    var curEl = null, prevBtn = null, nextBtn = null, barEl = null;
    var cur = -1, ready = false;
    var jumpTarget = null, scrollRaf = 0;
    var animRaf = 0, animTimer = 0, animFrom = 0, animTo = 0, animStart = 0, animDur = 0;
    var wheelAccum = 0, wheelLast = 0, wheelLocked = false, wheelUntil = 0;

    function stopAnim() {
      if (animRaf) window.cancelAnimationFrame(animRaf);
      animRaf = 0;
      if (animTimer) window.clearTimeout(animTimer);
      animTimer = 0;
      if (deck) deck.classList.remove('is-moving');
    }

    function pageTop(i) {
      if (!pages[i] || !deck) return 0;
      return pages[i].getBoundingClientRect().top - deck.getBoundingClientRect().top + deck.scrollTop;
    }
    function nearestIndex() {
      if (!deck) return 0;
      var top = deck.scrollTop, best = 0, bestD = Infinity;
      for (var i = 0; i < pages.length; i++) {
        var d = Math.abs(pageTop(i) - top);
        if (d < bestD) { bestD = d; best = i; }
      }
      return best;
    }
    function updateNav() {
      if (curEl) curEl.textContent = pad2(cur + 1);
      for (var i = 0; i < dots.length; i++) {
        dots[i].classList.toggle('on', i === cur);
        dots[i].setAttribute('aria-current', i === cur ? 'page' : 'false');
      }
      if (prevBtn) prevBtn.disabled = cur <= 0;
      if (nextBtn) nextBtn.disabled = cur >= pages.length - 1;
    }
    function updateBar() {
      if (!barEl || !deck) return;
      var max = deck.scrollHeight - deck.clientHeight;
      var p = max > 0 ? clamp01(deck.scrollTop / max) : 0;
      barEl.style.width = (p * 100).toFixed(2) + '%';
    }
    function enterPage(idx) {
      var id = PAGES[idx] && PAGES[idx].id;
      playCounters(pages[idx]);
      if (id === 'monthly' && STATE.monthChart && STATE.monthChart.enter) {
        try { STATE.monthChart.enter(); } catch (e) { /* chart optional */ }
      }
      if (id === 'share') {
        try { renderShareCard(); } catch (e) { /* share card optional */ }
      }
    }
    function leavePage(idx) {
      var id = PAGES[idx] && PAGES[idx].id;
      stopCounters(pages[idx]);
      if (id === 'monthly' && STATE.monthChart && STATE.monthChart.leave) {
        try { STATE.monthChart.leave(); } catch (e) { /* ignore */ }
      }
      hideTip();
    }
    function setActive(idx, force) {
      if (!pages.length) return;
      idx = Math.max(0, Math.min(pages.length - 1, idx));
      if (idx === cur && !force) return;
      var prev = cur;
      cur = idx;
      STATE.page = idx;
      for (var i = 0; i < pages.length; i++) {
        var p = pages[i];
        var on = i === idx;
        p.classList.toggle('is-active', on);
        p.setAttribute('aria-hidden', on ? 'false' : 'true');
        var revs = $$('.reveal', p);
        for (var r = 0; r < revs.length; r++) revs[r].classList.toggle('in', on);
      }
      updateNav();
      if (prev >= 0 && prev !== idx) leavePage(prev);
      enterPage(idx);
    }
    function go(idx) {
      if (!pages.length || !deck) return;
      idx = Math.max(0, Math.min(pages.length - 1, idx));
      var top = pageTop(idx);
      if (idx === cur && Math.abs(deck.scrollTop - top) < 1) return;
      stopAnim();
      jumpTarget = idx;
      if (motionReduce() || Math.abs(top - deck.scrollTop) < 1) {
        cancelJump();
        deck.scrollTop = top;
        setActive(idx);
        updateBar();
        return;
      }
      animFrom = deck.scrollTop;
      animTo = top;
      animStart = 0;
      animDur = Math.min(560, Math.max(240, 240 + Math.abs(animTo - animFrom) / 12));
      deck.classList.add('is-moving');
      function finish() {
        if (jumpTarget !== idx) return;
        stopAnim();
        jumpTarget = null;
        deck.scrollTop = top;
        setActive(idx);
        updateBar();
      }
      function step(ts) {
        if (jumpTarget !== idx) return;
        if (!animStart) animStart = ts;
        var p = clamp01((ts - animStart) / animDur);
        var e = p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;
        deck.scrollTop = animFrom + (animTo - animFrom) * e;
        if (p < 1) {
          animRaf = window.requestAnimationFrame(step);
        } else {
          animRaf = 0;
          finish();
        }
      }
      animRaf = window.requestAnimationFrame(step);
      /* timer fallback: rAF can be throttled in background / low-power webviews */
      animTimer = window.setTimeout(finish, animDur + 100);
    }
    function cancelJump() {
      if (jumpTarget != null) {
        stopAnim();
        jumpTarget = null;
      }
    }
    function onScroll() {
      if (scrollRaf) return;
      scrollRaf = window.requestAnimationFrame(function () {
        scrollRaf = 0;
        updateBar();
        if (!deck) return;
        if (jumpTarget != null) return;
        var near = nearestIndex();
        if (near !== cur) setActive(near);
      });
    }
    function onResize() {
      if (!pages.length || !deck) return;
      stopAnim();
      jumpTarget = null;
      var idx = cur < 0 ? 0 : cur;
      var top = pageTop(idx);
      if (Math.abs(deck.scrollTop - top) > 1) deck.scrollTop = top;
      updateBar();
    }
    function init() {
      deck = document.getElementById('deck');
      if (!deck) return;
      pages = $$('.page', deck);
      if (!pages.length) return;
      dots = $$('.pager-dot', document);
      curEl = document.getElementById('pager-cur');
      prevBtn = document.getElementById('pager-prev');
      nextBtn = document.getElementById('pager-next');
      barEl = document.getElementById('scroll-bar');
      if (prevBtn) prevBtn.addEventListener('click', function (e) { if (e.detail > 0) prevBtn.blur(); go(cur - 1); });
      if (nextBtn) nextBtn.addEventListener('click', function (e) { if (e.detail > 0) nextBtn.blur(); go(cur + 1); });
      deck.addEventListener('scroll', onScroll, { passive: true });
      deck.addEventListener('touchstart', cancelJump, { passive: true });
      deck.addEventListener('pointerdown', cancelJump, { passive: true });

      /* wheel / trackpad: one gesture advances one page */
      deck.addEventListener('wheel', function (e) {
        if (e.ctrlKey || Math.abs(e.deltaY) < 0.5) return;
        var now = Date.now();
        var dy = e.deltaY;
        if (e.deltaMode === 1) dy *= 32;
        else if (e.deltaMode === 2) dy *= (deck.clientHeight || 600);
        /* narrow screens: let an overflowing page scroll internally first */
        var ap = pages[cur];
        if (ap && ap.scrollHeight > ap.clientHeight + 2) {
          var atTop = ap.scrollTop <= 0;
          var atBottom = ap.scrollTop + ap.clientHeight >= ap.scrollHeight - 2;
          if ((dy > 0 && !atBottom) || (dy < 0 && !atTop)) return;
        }
        if (wheelLocked) {
          if (now < wheelUntil || now - wheelLast < 180) { wheelLast = now; e.preventDefault(); return; }
          wheelLocked = false;
          wheelAccum = 0;
        }
        if (now - wheelLast > 240) wheelAccum = 0;
        wheelLast = now;
        if ((wheelAccum > 0 && dy < 0) || (wheelAccum < 0 && dy > 0)) wheelAccum = 0;
        wheelAccum += dy;
        e.preventDefault();
        if (Math.abs(wheelAccum) >= 28) {
          var dir = wheelAccum > 0 ? 1 : -1;
          wheelAccum = 0;
          wheelLocked = true;
          wheelUntil = now + 520;
          go(cur + dir);
        }
      }, { passive: false });

      window.addEventListener('resize', function () {
        if (scrollRaf) return;
        scrollRaf = window.requestAnimationFrame(function () {
          scrollRaf = 0;
          onResize();
        });
      });

      ready = true;
      setActive(0, true);
      updateBar();
    }
    return {
      init: init,
      go: go,
      ready: function () { return ready; },
      current: function () { return cur; },
      last: function () { return pages.length - 1; }
    };
  })();

  function initTilt() {
    if (motionReduce()) return;
    var fine = true;
    try { fine = window.matchMedia('(hover: hover) and (pointer: fine)').matches; } catch (e) { fine = false; }
    if (!fine) return;
    $$('.tilt').forEach(function (el) {
      var raf = 0, tx = 0, ty = 0;
      el.addEventListener('pointermove', function (e) {
        var r = el.getBoundingClientRect();
        if (!r.width || !r.height) return;
        tx = ((e.clientX - r.left) / r.width - 0.5) * 2;
        ty = ((e.clientY - r.top) / r.height - 0.5) * 2;
        if (raf) return;
        raf = window.requestAnimationFrame(function () {
          raf = 0;
          el.style.setProperty('--ry', (tx * 4).toFixed(2) + 'deg');
          el.style.setProperty('--rx', (-ty * 4).toFixed(2) + 'deg');
        });
      });
      el.addEventListener('pointerleave', function () {
        el.style.removeProperty('--ry');
        el.style.removeProperty('--rx');
      });
    });
  }

  /* ------------------------------------------------------------
     WebGL: cosmic backdrop (stars, energy orb, orbit rings)
     ------------------------------------------------------------ */

  function initCosmic() {
    var T = window.THREE;
    var canvas = document.getElementById('cosmic-canvas');
    if (!T || !canvas || !hasWebGL2()) {
      document.body.classList.add('no-webgl');
      return;
    }
    var renderer;
    try {
      renderer = new T.WebGLRenderer({ canvas: canvas, alpha: true, antialias: false, powerPreference: 'high-performance' });
    } catch (e) {
      document.body.classList.add('no-webgl');
      return;
    }
    var gl = null;
    try { gl = renderer.getContext(); } catch (e) { gl = null; }
    if (!gl) {
      document.body.classList.add('no-webgl');
      return;
    }
    document.body.classList.add('has-webgl');

    var reduce = motionReduce();
    var scene = new T.Scene();
    var camera = new T.PerspectiveCamera(50, 1, 0.1, 140);
    camera.position.set(0, 0, 9);

    var world = new T.Group();
    scene.add(world);
    var orbGroup = new T.Group();
    world.add(orbGroup);

    /* --- lights (only used by the glass shards) --- */
    scene.add(new T.AmbientLight(0x6b86ff, 1.0));
    var key = new T.DirectionalLight(0x9fe8ff, 2.2);
    key.position.set(3, 5, 6);
    scene.add(key);
    var rim = new T.PointLight(0xff4fa8, 26, 20);
    rim.position.set(-3, 1, 3);
    scene.add(rim);

    /* --- energy orb --- */
    var orbMat = new T.ShaderMaterial({
      uniforms: { uTime: { value: 0 }, uFade: { value: 1 } },
      vertexShader: [
        'varying vec3 vN; varying vec3 vV; varying vec3 vP;',
        'void main() {',
        '  vP = position;',
        '  vN = normalize(normalMatrix * normal);',
        '  vec4 mv = modelViewMatrix * vec4(position, 1.0);',
        '  vV = normalize(-mv.xyz);',
        '  gl_Position = projectionMatrix * mv;',
        '}'
      ].join('\n'),
      fragmentShader: [
        'uniform float uTime; uniform float uFade;',
        'varying vec3 vN; varying vec3 vV; varying vec3 vP;',
        'void main() {',
        '  float fres = pow(1.0 - clamp(dot(normalize(vN), normalize(vV)), 0.0, 1.0), 2.6);',
        '  float band = sin(vP.y * 7.0 + uTime * 0.7 + sin(vP.x * 4.0 + uTime * 0.35) * 1.4) * 0.5 + 0.5;',
        '  vec3 cyan = vec3(0.13, 0.86, 1.0);',
        '  vec3 violet = vec3(0.55, 0.36, 1.0);',
        '  vec3 magenta = vec3(1.0, 0.28, 0.68);',
        '  vec3 col = mix(cyan, violet, smoothstep(-0.95, 0.95, vP.y));',
        '  col = mix(col, magenta, fres * 0.65);',
        '  col += vec3(0.05, 0.1, 0.22) * band;',
        '  float alpha = (0.03 + 0.52 * fres + 0.03 * band) * uFade;',
        '  gl_FragColor = vec4(col * (0.3 + 1.55 * fres + 0.16 * band), alpha);',
        '}'
      ].join('\n'),
      transparent: true,
      depthWrite: false,
      blending: T.AdditiveBlending
    });
    var orb = new T.Mesh(new T.SphereGeometry(0.96, 48, 48), orbMat);
    orbGroup.add(orb);

    /* --- wireframe shell --- */
    var wireMat = new T.MeshBasicMaterial({ color: 0x4fd8ff, wireframe: true, transparent: true, opacity: 0.065, blending: T.AdditiveBlending, depthWrite: false });
    var wire = new T.Mesh(new T.SphereGeometry(1.36, 20, 14), wireMat);
    orbGroup.add(wire);

    /* --- orbit rings + satellites --- */
    var ringDefs = [
      { r: 2.15, tube: 0.013, color: 0x38e6ff, op: 0.85, rx: 1.16, rz: 0.18, speed: 0.42 },
      { r: 2.7, tube: 0.010, color: 0x8b6cff, op: 0.62, rx: 1.32, rz: -0.34, speed: -0.28 },
      { r: 3.25, tube: 0.008, color: 0xff4fa8, op: 0.48, rx: 1.05, rz: 0.52, speed: 0.2 }
    ];
    var rings = [];
    ringDefs.forEach(function (d) {
      var tiltGroup = new T.Group();
      tiltGroup.rotation.x = d.rx;
      tiltGroup.rotation.z = d.rz;
      var rmat = new T.MeshBasicMaterial({ color: d.color, transparent: true, opacity: d.op, blending: T.AdditiveBlending, depthWrite: false });
      var rmesh = new T.Mesh(new T.TorusGeometry(d.r, d.tube, 6, 160), rmat);
      tiltGroup.add(rmesh);
      var pivot = new T.Group();
      var satMat = new T.MeshBasicMaterial({ color: d.color, transparent: true, opacity: 0.95, blending: T.AdditiveBlending, depthWrite: false });
      var sat = new T.Mesh(new T.SphereGeometry(0.055, 12, 10), satMat);
      sat.position.set(d.r, 0, 0);
      pivot.add(sat);
      tiltGroup.add(pivot);
      orbGroup.add(tiltGroup);
      rings.push({ mat: rmat, satMat: satMat, baseOp: d.op, pivot: pivot, speed: d.speed });
    });

    /* --- glass shards --- */
    var shardMat = new T.MeshStandardMaterial({ color: 0x0c1a3c, emissive: 0x1a4f96, emissiveIntensity: 0.6, metalness: 0.6, roughness: 0.24, transparent: true, opacity: 0.85 });
    var shardGeos = [
      new T.RoundedBoxGeometry(0.42, 0.42, 0.42, 4, 0.1),
      new T.RoundedBoxGeometry(0.3, 0.3, 0.3, 4, 0.08),
      new T.RoundedBoxGeometry(0.24, 0.24, 0.24, 4, 0.07)
    ];
    var shardPos = [[2.75, 1.15, -1.3], [-2.95, -0.95, -0.9], [1.85, -1.55, 0.7]];
    var shards = [];
    for (var si = 0; si < 3; si++) {
      var sh = new T.Mesh(shardGeos[si], shardMat);
      sh.position.set(shardPos[si][0], shardPos[si][1], shardPos[si][2]);
      world.add(sh);
      shards.push({ mesh: sh, baseY: shardPos[si][1], seed: si * 1.7 });
    }

    /* --- particle stars (billboarded quads in one draw call) --- */
    function particleMaterial() {
      return new T.ShaderMaterial({
        uniforms: { uTime: { value: 0 }, uOpacity: { value: 1 } },
        vertexShader: [
          'attribute vec2 aCorner;',
          'attribute float aSize;',
          'attribute float aPhase;',
          'attribute vec3 aColor;',
          'uniform float uTime;',
          'uniform float uOpacity;',
          'varying vec2 vUv;',
          'varying vec3 vColor;',
          'varying float vTw;',
          'void main() {',
          '  vUv = aCorner * 0.5 + 0.5;',
          '  float tw = 0.62 + 0.38 * sin(uTime * 1.25 + aPhase);',
          '  vec4 mv = modelViewMatrix * vec4(position, 1.0);',
          '  mv.xy += aCorner * aSize * (0.82 + 0.42 * tw);',
          '  gl_Position = projectionMatrix * mv;',
          '  vColor = aColor;',
          '  vTw = tw * uOpacity;',
          '}'
        ].join('\n'),
        fragmentShader: [
          'uniform float uOpacity;',
          'varying vec2 vUv;',
          'varying vec3 vColor;',
          'varying float vTw;',
          'void main() {',
          '  float d = length(vUv - 0.5) * 2.0;',
          '  float core = smoothstep(1.0, 0.0, d);',
          '  float a = pow(core, 2.4) * vTw;',
          '  vec3 col = mix(vColor, vec3(1.0), pow(core, 6.0) * 0.8);',
          '  gl_FragColor = vec4(col, a);',
          '}'
        ].join('\n'),
        transparent: true,
        depthWrite: false,
        blending: T.AdditiveBlending
      });
    }

    function buildParticles(count, seed, sizeFn, sampleFn, palette, opacity) {
      var pos = new Float32Array(count * 18);
      var corner = new Float32Array(count * 12);
      var size = new Float32Array(count * 6);
      var phase = new Float32Array(count * 6);
      var color = new Float32Array(count * 18);
      var quad = [[-1, -1], [1, -1], [1, 1], [-1, -1], [1, 1], [-1, 1]];
      var rng = mulberry32(seed);
      for (var i = 0; i < count; i++) {
        var p = sampleFn(rng);
        var s = sizeFn(rng);
        var ph = rng() * Math.PI * 2;
        var c = palette[Math.floor(rng() * palette.length) % palette.length];
        var cr = Math.min(1, ((c >> 16) & 255) / 255 + 0.18);
        var cg = Math.min(1, ((c >> 8) & 255) / 255 + 0.18);
        var cb = Math.min(1, (c & 255) / 255 + 0.18);
        for (var v = 0; v < 6; v++) {
          var vi = i * 6 + v;
          pos[vi * 3] = p[0]; pos[vi * 3 + 1] = p[1]; pos[vi * 3 + 2] = p[2];
          corner[vi * 2] = quad[v][0]; corner[vi * 2 + 1] = quad[v][1];
          size[vi] = s;
          phase[vi] = ph;
          color[vi * 3] = cr; color[vi * 3 + 1] = cg; color[vi * 3 + 2] = cb;
        }
      }
      var geo = new T.BufferGeometry();
      geo.setAttribute('position', new T.BufferAttribute(pos, 3));
      geo.setAttribute('aCorner', new T.BufferAttribute(corner, 2));
      geo.setAttribute('aSize', new T.BufferAttribute(size, 1));
      geo.setAttribute('aPhase', new T.BufferAttribute(phase, 1));
      geo.setAttribute('aColor', new T.BufferAttribute(color, 3));
      var mat = particleMaterial();
      mat.uniforms.uOpacity.value = opacity;
      var mesh = new T.Mesh(geo, mat);
      mesh.frustumCulled = false;
      return mesh;
    }

    var starPalette = [0xbfe6ff, 0x9fd8ff, 0xffffff, 0xc9b8ff, 0xffc2e8, 0x8fe9ff];
    var stars = buildParticles(
      760, 20260101,
      function (rng) { return 0.022 + Math.pow(rng(), 2.4) * 0.085; },
      function (rng) { return [(rng() - 0.5) * 34, (rng() - 0.5) * 22, -26 + rng() * 30]; },
      starPalette, 1
    );
    scene.add(stars);

    var dustPalette = [0x5fe8ff, 0x9a7bff, 0xff6ec2, 0xffffff];
    var dust = buildParticles(
      420, 20261231,
      function (rng) { return 0.014 + rng() * 0.04; },
      function (rng) {
        var ang = rng() * Math.PI * 2;
        var rad = 1.9 + rng() * 3.0;
        return [Math.cos(ang) * rad, (rng() - 0.5) * 0.34, Math.sin(ang) * rad];
      },
      dustPalette, 1
    );
    dust.rotation.x = 0.36;
    dust.rotation.z = -0.12;
    orbGroup.add(dust);

    /* --- sizing --- */
    function resize() {
      var w = window.innerWidth || 1;
      var h = window.innerHeight || 1;
      renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
      renderer.setSize(w, h, false);
      camera.aspect = w / h;
      camera.updateProjectionMatrix();
      dirty = true;
    }
    var dirty = true;
    window.addEventListener('resize', resize);
    var deckEl = document.getElementById('deck');
    if (deckEl) deckEl.addEventListener('scroll', function () { dirty = true; }, { passive: true });
    resize();

    var smoothX = 0, smoothY = 0;
    var frame = 0;

    Ticker.add(function (dt, t) {
      if (reduce && !dirty) return;
      var tt = reduce ? 0 : t;
      var sp = 0;
      if (deckEl && deckEl.clientHeight) {
        sp = clamp01((deckEl.scrollTop || 0) / (deckEl.clientHeight || 1));
      }
      smoothX += (PAR.x - smoothX) * Math.min(1, dt * 2.4);
      smoothY += (PAR.y - smoothY) * Math.min(1, dt * 2.4);

      orbMat.uniforms.uTime.value = tt;
      orbMat.uniforms.uFade.value = 1 - sp * 0.94;
      orb.rotation.y = tt * 0.14;
      wire.rotation.y = -tt * 0.09;
      wire.rotation.x = tt * 0.04;
      stars.material.uniforms.uTime.value = tt;
      dust.material.uniforms.uTime.value = tt;
      dust.material.uniforms.uOpacity.value = 1 - sp * 0.86;
      dust.rotation.y = tt * 0.055;
      stars.rotation.y = tt * 0.008;
      wireMat.opacity = 0.065 * (1 - sp * 0.8);

      for (var i = 0; i < rings.length; i++) {
        var r = rings[i];
        r.pivot.rotation.z = tt * r.speed;
        r.mat.opacity = r.baseOp * (1 - sp * 0.86);
        r.satMat.opacity = 0.95 * (1 - sp * 0.86);
      }
      for (var j = 0; j < shards.length; j++) {
        var s = shards[j];
        s.mesh.position.y = s.baseY + Math.sin(tt * 0.6 + s.seed) * 0.16;
        s.mesh.rotation.x = tt * 0.13 + s.seed;
        s.mesh.rotation.y = tt * 0.17 + s.seed * 2;
      }
      shardMat.opacity = 0.85 * (1 - sp * 0.85);

      orbGroup.position.x = sp * 2.9;
      orbGroup.position.y = 0.6 + sp * 2.1;
      orbGroup.scale.setScalar(1 - sp * 0.28);

      world.rotation.y = smoothX * 0.16;
      world.rotation.x = smoothY * 0.1;
      camera.position.x = smoothX * 0.25;
      camera.position.y = -smoothY * 0.2;
      camera.lookAt(0, 0, 0);

      try { renderer.render(scene, camera); } catch (e) { /* stop rendering errors from breaking the page */ }
      dirty = false;
      frame++;
    });
  }

  /* ------------------------------------------------------------
     WebGL: monthly 3D bar chart (with DOM fallback)
     ------------------------------------------------------------ */

  function initMonthChart(M) {
    var stage = document.getElementById('months-stage');
    var canvas = document.getElementById('month-canvas');
    var labelsEl = document.getElementById('months-labels');
    var fbEl = document.getElementById('months-fallback');
    var card = document.getElementById('months-card');
    if (!stage || !canvas || !labelsEl || !card) return;
    var months = M.monthly;

    labelsEl.innerHTML = '';
    var labels = months.map(function (m, i) {
      var s = document.createElement('span');
      s.className = 'ml';
      s.textContent = monthShort(m.month);
      s.setAttribute('data-i', i);
      labelsEl.appendChild(s);
      return s;
    });

    var chart = null;
    if (window.THREE && hasWebGL2() && !document.body.classList.contains('no-webgl')) {
      try { chart = buildMonthGL(M, stage, canvas, card, labels); } catch (e) { chart = null; }
    }
    if (!chart) {
      canvas.hidden = true;
      buildMonthFallback(M, fbEl, labelsEl, labels, card);
    }
    STATE.monthChart = chart || null;
    if (STATE.page === 2 && chart && chart.enter) {
      try { chart.enter(); } catch (e) { /* ignore */ }
    }
  }

  function buildMonthGL(M, stage, canvas, card, labels) {
    var T = window.THREE;
    var months = M.monthly;
    var reduce = motionReduce();
    var renderer;
    try {
      renderer = new T.WebGLRenderer({ canvas: canvas, antialias: true, alpha: true, powerPreference: 'high-performance' });
    } catch (e) { return null; }
    var gl = null;
    try { gl = renderer.getContext(); } catch (e) { gl = null; }
    if (!gl) return null;
    renderer.setClearColor(0x000000, 0);

    var scene = new T.Scene();
    var camera = new T.PerspectiveCamera(36, 1, 0.1, 100);
    camera.position.set(0, 4.35, 8.6);
    camera.lookAt(0, 1.15, 0);

    scene.add(new T.AmbientLight(0x8fa8ff, 1.05));
    var dl = new T.DirectionalLight(0xb4eaff, 2.1);
    dl.position.set(4, 9, 6);
    scene.add(dl);
    var pl1 = new T.PointLight(0xff4fa8, 30, 26);
    pl1.position.set(-5.5, 2.6, 3);
    scene.add(pl1);
    var pl2 = new T.PointLight(0x5a7bff, 26, 26);
    pl2.position.set(5.5, 2.4, 2);
    scene.add(pl2);

    var maxTok = 1;
    months.forEach(function (m) { if (m.tokens > maxTok) maxTok = m.tokens; });

    var cLow = new T.Color(0x1fb4ff), cMid = new T.Color(0x8b6cff), cHigh = new T.Color(0xff4fa8);
    var cWhite = new T.Color(0xffffff);
    function barColor(r) {
      var c = new T.Color();
      if (r < 0.5) c.copy(cLow).lerp(cMid, r / 0.5);
      else c.copy(cMid).lerp(cHigh, (r - 0.5) / 0.5);
      return c;
    }

    var barGroup = new T.Group();
    scene.add(barGroup);
    var barGeo = new T.RoundedBoxGeometry(0.62, 1, 0.62, 4, 0.09);
    var capGeo = new T.RoundedBoxGeometry(0.68, 0.07, 0.68, 3, 0.03);
    var SPACING = 0.93;
    var bars = [], caps = [], pickables = [];

    months.forEach(function (m, i) {
      var ratio = maxTok > 0 ? m.tokens / maxTok : 0;
      var h = m.tokens > 0 ? 0.4 + 3.0 * ratio : 0.04;
      var col = barColor(clamp01(ratio));
      var mat = new T.MeshStandardMaterial({
        color: col.clone().multiplyScalar(0.42),
        emissive: col.clone(),
        emissiveIntensity: 0.42,
        metalness: 0.45,
        roughness: 0.24
      });
      var bar = new T.Mesh(barGeo, mat);
      bar.position.set((i - 5.5) * SPACING, 0.0005, 0);
      bar.scale.set(1, 0.001, 1);
      bar.userData = { index: i, height: h, baseEmissive: 0.42, hasData: m.tokens > 0 };
      barGroup.add(bar);
      bars.push(bar);
      pickables.push(bar);

      var capMat = new T.MeshBasicMaterial({
        color: col.clone().lerp(cWhite, 0.62),
        transparent: true,
        opacity: 0,
        blending: T.AdditiveBlending,
        depthWrite: false
      });
      var cap = new T.Mesh(capGeo, capMat);
      cap.position.set((i - 5.5) * SPACING, 0.02, 0);
      cap.visible = false;
      cap.userData = { index: i, hasData: m.tokens > 0 };
      barGroup.add(cap);
      caps.push(cap);
      pickables.push(cap);
    });

    /* floor grid */
    var floorMat = new T.ShaderMaterial({
      uniforms: { uColor: { value: new T.Color(0x2f7bff) } },
      vertexShader: 'varying vec2 vUv; void main() { vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }',
      fragmentShader: [
        'uniform vec3 uColor; varying vec2 vUv;',
        'void main() {',
        '  vec2 c = vUv * vec2(30.0, 16.0);',
        '  vec2 f = abs(fract(c - 0.5) - 0.5);',
        '  float line = min(f.x, f.y);',
        '  float grid = 1.0 - smoothstep(0.0, 0.045, line);',
        '  float fade = smoothstep(0.52, 0.10, distance(vUv, vec2(0.5, 0.5)));',
        '  float a = grid * fade * 0.42;',
        '  gl_FragColor = vec4(uColor, a);',
        '}'
      ].join('\n'),
      transparent: true,
      depthWrite: false,
      blending: T.AdditiveBlending
    });
    var floorMesh = new T.Mesh(new T.PlaneGeometry(34, 18), floorMat);
    floorMesh.rotation.x = -Math.PI / 2;
    floorMesh.position.y = -0.002;
    scene.add(floorMesh);

    /* soft glow under the bars */
    var gc = document.createElement('canvas');
    gc.width = 256; gc.height = 128;
    var g2 = gc.getContext('2d');
    if (g2) {
      var grad = g2.createRadialGradient(128, 64, 0, 128, 64, 128);
      grad.addColorStop(0, 'rgba(96,190,255,0.55)');
      grad.addColorStop(0.45, 'rgba(96,110,255,0.2)');
      grad.addColorStop(1, 'rgba(0,0,0,0)');
      g2.fillStyle = grad;
      g2.fillRect(0, 0, 256, 128);
      var glowTex = new T.CanvasTexture(gc);
      glowTex.colorSpace = T.SRGBColorSpace;
      var glowMat = new T.MeshBasicMaterial({ map: glowTex, transparent: true, blending: T.AdditiveBlending, depthWrite: false });
      var glowMesh = new T.Mesh(new T.PlaneGeometry(13.5, 5.4), glowMat);
      glowMesh.rotation.x = -Math.PI / 2;
      glowMesh.position.y = 0.004;
      scene.add(glowMesh);
    }

    var raycaster = new T.Raycaster();
    var pointer = new T.Vector2(-10, -10);
    var hovered = -1;
    var hoverT = months.map(function () { return 0; });
    var visible = false;
    var revealed = false;
    var revealAt = 0;
    var dirty = true;
    var sway = 0;

    function positionLabels() {
      if (!labels.length) return;
      camera.updateMatrixWorld();
      for (var i = 0; i < labels.length; i++) {
        var hMid = bars[i] ? Math.max(0.35, bars[i].userData.height * 0.5) : 0.8;
        var v = new T.Vector3((i - 5.5) * SPACING, hMid, 0);
        v.project(camera);
        var left = (v.x * 0.5 + 0.5) * 100;
        labels[i].style.left = Math.max(2, Math.min(98, left)).toFixed(2) + '%';
      }
    }

    function resize() {
      var w = stage.clientWidth || 0;
      var h = stage.clientHeight || 0;
      if (!w || !h) return;
      renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
      renderer.setSize(w, h, false);
      camera.aspect = w / h;
      camera.updateProjectionMatrix();
      positionLabels();
      dirty = true;
    }

    function setHover(idx, cx, cy) {
      if (idx !== hovered) {
        hovered = idx;
        for (var i = 0; i < labels.length; i++) labels[i].classList.toggle('on', i === idx);
        canvas.style.cursor = idx >= 0 ? 'pointer' : 'default';
      }
      if (idx >= 0 && idx < months.length) {
        showTip(monthTip(months[idx]), cx, cy);
      } else {
        hideTip();
      }
    }

    function onPointerMove(e) {
      var rect = canvas.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      pointer.x = ((e.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((e.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
      var hits = raycaster.intersectObjects(pickables, false);
      var idx = -1;
      for (var i = 0; i < hits.length; i++) {
        var o = hits[i].object;
        if (o && o.userData && typeof o.userData.index === 'number') { idx = o.userData.index; break; }
      }
      setHover(idx, e.clientX, e.clientY);
      dirty = true;
    }
    function onPointerLeave() {
      pointer.set(-10, -10);
      setHover(-1, 0, 0);
      hideTip();
      dirty = true;
    }
    canvas.addEventListener('pointermove', onPointerMove);
    canvas.addEventListener('pointerdown', onPointerMove);
    canvas.addEventListener('pointerleave', onPointerLeave);
    canvas.addEventListener('pointercancel', onPointerLeave);

    function enter() {
      visible = true;
      revealed = true;
      revealAt = performance.now();
      resize();
      dirty = true;
    }
    function leave() {
      visible = false;
      revealed = false;
      if (hovered >= 0) setHover(-1, 0, 0);
      hideTip();
      dirty = true;
    }

    if ('ResizeObserver' in window) {
      try { new ResizeObserver(function () { resize(); }).observe(stage); } catch (e) { /* ignore */ }
    }
    window.addEventListener('resize', resize);
    resize();

    function easeOutCubic(t) { return 1 - Math.pow(1 - t, 3); }

    function applyProgress(now) {
      for (var i = 0; i < bars.length; i++) {
        var bar = bars[i];
        var targetH = bar.userData.height;
        var p = 0;
        if (revealed) {
          if (reduce) p = 1;
          else {
            var local = (now - revealAt - i * 55) / 900;
            p = local <= 0 ? 0 : local >= 1 ? 1 : easeOutCubic(local);
          }
        }
        var h = Math.max(0.001, targetH * p);
        bar.scale.y = h;
        bar.position.y = h / 2;
        var cap = caps[i];
        cap.visible = p > 0.02 && bar.userData.hasData;
        cap.position.y = h + 0.02;
        cap.material.opacity = 0.95 * p;
      }
    }
    function applyHover(dt) {
      var k = Math.min(1, dt * 12);
      for (var i = 0; i < bars.length; i++) {
        var target = hovered === i ? 1 : 0;
        hoverT[i] += (target - hoverT[i]) * k;
        var t = hoverT[i];
        var bar = bars[i];
        bar.scale.x = 1 + 0.09 * t;
        bar.scale.z = 1 + 0.09 * t;
        bar.material.emissiveIntensity = 0.42 + 0.75 * t;
        caps[i].scale.setScalar(1 + 0.14 * t);
      }
    }

    Ticker.add(function (dt, t) {
      if (!visible) return;
      if (reduce && !dirty) return;
      var now = performance.now();
      applyProgress(now);
      applyHover(dt);
      if (reduce) {
        barGroup.rotation.y = 0;
      } else {
        sway += dt;
        var pointerNX = (pointer.x >= -1 && pointer.x <= 1) ? pointer.x : 0;
        barGroup.rotation.y = Math.sin(sway * 0.4) * 0.045 + pointerNX * 0.05;
      }
      try { renderer.render(scene, camera); } catch (e) { /* keep alive */ }
      dirty = false;
    });

    return { resize: resize, enter: enter, leave: leave };
  }

  function buildMonthFallback(M, fbEl, labelsEl, labels, card) {
    if (!fbEl) return;
    fbEl.hidden = false;
    fbEl.innerHTML = '';
    var months = M.monthly;
    var maxTok = 1;
    months.forEach(function (m) { if (m.tokens > maxTok) maxTok = m.tokens; });
    months.forEach(function (m, i) {
      var ratio = clamp01(m.tokens / maxTok);
      var col = ratio < 0.5 ? mixHex('#1fb4ff', '#8b6cff', ratio / 0.5) : mixHex('#8b6cff', '#ff4fa8', (ratio - 0.5) / 0.5);
      var wrap = document.createElement('div');
      wrap.className = 'mf-col';
      wrap.style.setProperty('--d', (i * 0.05).toFixed(2) + 's');
      var bar = document.createElement('div');
      bar.className = 'mf-bar';
      bar.style.setProperty('--h', (m.tokens > 0 ? (10 + 88 * ratio) : 3) + '%');
      bar.style.setProperty('--c', col);
      wrap.appendChild(bar);
      fbEl.appendChild(wrap);
      if (labels[i]) labels[i].style.left = (((i + 0.5) / 12) * 100).toFixed(2) + '%';
      wrap.addEventListener('pointerenter', function (e) {
        wrap.classList.add('on');
        if (labels[i]) labels[i].classList.add('on');
        showTip(monthTip(m), e.clientX, e.clientY);
      });
      wrap.addEventListener('pointermove', function (e) {
        if (labels[i]) labels[i].classList.add('on');
        showTip(monthTip(m), e.clientX, e.clientY);
      });
      wrap.addEventListener('pointerleave', function () {
        wrap.classList.remove('on');
        if (labels[i]) labels[i].classList.remove('on');
        hideTip();
      });
    });
  }

  /* ------------------------------------------------------------
     Share card: 1080×1920 vertical "year in a card" PNG
     ------------------------------------------------------------ */

  var SHARE_W = 1080, SHARE_H = 1920;
  var SHARE_FONT_CN = '"PingFang SC", "Hiragino Sans GB", "Noto Sans SC", "Microsoft YaHei", -apple-system, sans-serif';
  var SHARE_FONT_NUM = '"SF Pro Display", "Helvetica Neue", "PingFang SC", "Noto Sans SC", Arial, sans-serif';

  function showToast(msg, ms) {
    var el = document.getElementById('toast');
    if (!el) {
      el = document.createElement('div');
      el.id = 'toast';
      el.className = 'toast';
      el.setAttribute('role', 'status');
      el.setAttribute('aria-live', 'polite');
      document.body.appendChild(el);
    }
    el.textContent = msg;
    el.classList.add('on');
    clearTimeout(showToast._t);
    showToast._t = setTimeout(function () { el.classList.remove('on'); }, ms || 2600);
  }

  function shareFileName() {
    var y = STATE.data && STATE.data.year ? STATE.data.year : 2026;
    return 'AgentMeter-' + y + '年度分享卡.png';
  }

  function buildShareData(M) {
    M = M && typeof M === 'object' ? M : {};
    var T = M.totals && typeof M.totals === 'object' ? M.totals : {};
    var P = M.peaks && typeof M.peaks === 'object' ? M.peaks : {};
    var C = M.collection && typeof M.collection === 'object' ? M.collection : {};
    var N = M.notes && typeof M.notes === 'object' ? M.notes : {};
    var year = Math.round(toNum(M.year)) || 2026;
    var tokens = Math.max(0, toNum(T.tokens));
    var requests = Math.max(0, toNum(T.requests));
    var cost = Math.max(0, toNum(T.cost_cny));
    var activeDays = Math.max(0, Math.round(toNum(T.active_days)));
    var daysInYear = Math.max(1, Math.round(toNum(T.days_in_year)) || 365);
    var avgDay = toNum(P.avg_tokens_per_active_day);
    if (!(avgDay > 0) && activeDays > 0) avgDay = tokens / activeDays;
    var perReq = requests > 0 ? tokens / requests : 0;
    var activePct = clamp01(activeDays / daysInYear);
    var lower = !!T.cost_is_lower_bound;

    var rawApps = Array.isArray(M.by_app) ? M.by_app : [];
    var apps = rawApps.filter(function (a) { return a && typeof a === 'object'; }).map(function (a) {
      var info = appInfo(a.key || a.app || a.id || '');
      return {
        name: typeof a.name === 'string' && a.name ? a.name : info.name,
        color: typeof a.color === 'string' && a.color ? a.color : info.color,
        tokens: Math.max(0, toNum(a.tokens)),
        share: a.share == null ? null : clamp01(toNum(a.share))
      };
    });
    apps.sort(function (a, b) { return b.tokens - a.tokens; });
    var appSum = apps.reduce(function (s, a) { return s + a.tokens; }, 0);
    var appDenom = tokens > 0 ? tokens : (appSum > 0 ? appSum : 1);
    apps.forEach(function (a) { if (a.share == null) a.share = clamp01(a.tokens / appDenom); });

    var rawModels = Array.isArray(M.by_model) ? M.by_model : [];
    var models = rawModels.filter(function (m) { return m && typeof m === 'object'; }).map(function (m) {
      var info = appInfo(m.app || '');
      return {
        name: typeof m.key === 'string' && m.key ? m.key : (typeof m.model === 'string' && m.model ? m.model : '未知模型'),
        appName: typeof m.app_name === 'string' && m.app_name ? m.app_name : info.name,
        color: typeof m.color === 'string' && m.color ? m.color : info.color,
        tokens: Math.max(0, toNum(m.tokens)),
        share: m.share == null ? null : clamp01(toNum(m.share))
      };
    });
    models.sort(function (a, b) { return b.tokens - a.tokens; });
    var modelSum = models.reduce(function (s, m) { return s + m.tokens; }, 0);
    var modelDenom = tokens > 0 ? tokens : (modelSum > 0 ? modelSum : 1);
    models.forEach(function (m) { if (m.share == null) m.share = clamp01(m.tokens / modelDenom); });

    var bd = P.best_day && typeof P.best_day === 'object' && typeof P.best_day.date === 'string' ? P.best_day : null;
    var bm = P.best_month && typeof P.best_month === 'object' && typeof P.best_month.month === 'string' ? P.best_month : null;
    var ls = P.longest_streak && typeof P.longest_streak === 'object' && toNum(P.longest_streak.days) > 0 ? P.longest_streak : null;
    var medalsCount = Array.isArray(C.medals) ? C.medals.length :
      (Array.isArray(C.medals_earned_in_year) ? C.medals_earned_in_year.length : Math.max(0, Math.round(toNum(C.medals_earned_total))));
    var cardsCollected = Math.max(0, Math.round(toNum(C.cards_collected_in_year)));
    if (!cardsCollected && C.by_rarity && typeof C.by_rarity === 'object') {
      cardsCollected = ['common', 'rare', 'epic', 'legendary', 'faded'].reduce(function (s, k) {
        return s + Math.max(0, Math.round(toNum(C.by_rarity[k])));
      }, 0);
    }
    var cardsDistinct = Math.max(0, Math.round(toNum(C.cards_distinct_in_year)));

    return {
      year: year,
      tokens: tokens,
      requests: requests,
      cost: cost,
      lower: lower,
      activeDays: activeDays,
      daysInYear: daysInYear,
      avgDay: avgDay,
      perReq: perReq,
      activePct: activePct,
      apps: apps,
      models: models,
      appCount: apps.length || Math.max(0, Math.round(toNum(T.app_count))),
      modelCount: models.length || Math.max(0, Math.round(toNum(T.model_count))),
      bestDay: bd && toNum(bd.tokens) >= 0 ? bd : null,
      bestMonth: bm && toNum(bm.tokens) > 0 ? bm : null,
      streak: ls,
      medals: medalsCount,
      cardsCollected: cardsCollected,
      cardsDistinct: cardsDistinct,
      throughDay: typeof M.through_day === 'string' ? M.through_day : '',
      scope: scopeCn(M.scope) || '全部设备',
      basis: basisCn(M.basis),
      deviceCount: Math.max(0, Math.round(toNum(T.device_count))) || 1,
      generated: typeof M.generated_display === 'string' ? M.generated_display : '',
      unpriced: Array.isArray(N.unpriced_models) ? N.unpriced_models : []
    };
  }

  function canvasRoundRect(ctx, x, y, w, h, r) {
    var rr = Math.min(r, w / 2, h / 2);
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.lineTo(x + w - rr, y);
    ctx.quadraticCurveTo(x + w, y, x + w, y + rr);
    ctx.lineTo(x + w, y + h - rr);
    ctx.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
    ctx.lineTo(x + rr, y + h);
    ctx.quadraticCurveTo(x, y + h, x, y + h - rr);
    ctx.lineTo(x, y + rr);
    ctx.quadraticCurveTo(x, y, x + rr, y);
    ctx.closePath();
  }

  function fitCanvasText(ctx, text, maxWidth) {
    text = String(text == null ? '' : text);
    if (ctx.measureText(text).width <= maxWidth) return text;
    var ell = '…';
    var lo = 0, hi = text.length;
    while (lo < hi) {
      var mid = Math.ceil((lo + hi) / 2);
      if (ctx.measureText(text.slice(0, mid) + ell).width <= maxWidth) lo = mid;
      else hi = mid - 1;
    }
    return lo > 0 ? text.slice(0, lo) + ell : ell;
  }

  function drawCanvasFit(ctx, text, x, y, maxWidth) {
    var s = fitCanvasText(ctx, text, maxWidth);
    ctx.fillText(s, x, y);
    return ctx.measureText(s).width;
  }

  function wrapCanvasLines(ctx, text, maxWidth, maxLines) {
    text = String(text == null ? '' : text);
    var lines = [], cur = '';
    for (var i = 0; i < text.length; i++) {
      var ch = text.charAt(i);
      if (ch === '\n') { lines.push(cur); cur = ''; continue; }
      var test = cur + ch;
      if (ctx.measureText(test).width > maxWidth && cur) {
        lines.push(cur);
        cur = ch;
        if (lines.length >= maxLines) break;
      } else {
        cur = test;
      }
    }
    if (lines.length < maxLines && cur) lines.push(cur);
    if (lines.length >= maxLines) {
      var rest = lines.join('').length < text.length;
      if (rest) {
        var last = lines[maxLines - 1];
        while (last.length > 1 && ctx.measureText(last + '…').width > maxWidth) last = last.slice(0, -1);
        lines[maxLines - 1] = last + '…';
      }
    }
    return lines;
  }

  function drawShareGlow(ctx, x, y, r, rgb, alpha) {
    var g = ctx.createRadialGradient(x, y, 0, x, y, r);
    g.addColorStop(0, 'rgba(' + rgb + ',' + alpha + ')');
    g.addColorStop(1, 'rgba(' + rgb + ',0)');
    ctx.fillStyle = g;
    ctx.fillRect(x - r, y - r, r * 2, r * 2);
  }

  function drawShareStars(ctx, w, h) {
    var rng = mulberry32(20261231);
    for (var i = 0; i < 200; i++) {
      var x = rng() * w;
      var y = rng() * h * 0.78;
      var r = 0.6 + rng() * 2.1;
      var a = 0.16 + rng() * 0.58;
      var pick = rng();
      var rgb = pick < 0.25 ? '190,230,255' : (pick < 0.5 ? '210,190,255' : (pick < 0.72 ? '255,200,240' : '255,255,255'));
      ctx.beginPath();
      ctx.fillStyle = 'rgba(' + rgb + ',' + a.toFixed(3) + ')';
      ctx.arc(x, y, r, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  function drawShareYear(ctx, text, cx, baseY) {
    ctx.save();
    ctx.textAlign = 'center';
    ctx.textBaseline = 'alphabetic';
    ctx.font = '800 300px ' + SHARE_FONT_NUM;
    var tw = ctx.measureText(text).width;
    if (tw > 900) {
      var size = Math.max(140, Math.floor(300 * 900 / tw));
      ctx.font = '800 ' + size + 'px ' + SHARE_FONT_NUM;
    }
    for (var k = 14; k >= 1; k--) {
      ctx.fillStyle = k > 9 ? '#050b20' : (k > 5 ? '#08102a' : '#0b1638');
      ctx.fillText(text, cx + k * 0.55, baseY + k * 0.8);
    }
    var grad = ctx.createLinearGradient(0, baseY - 250, 0, baseY + 10);
    grad.addColorStop(0, '#f4fbff');
    grad.addColorStop(0.26, '#9df1ff');
    grad.addColorStop(0.52, '#7e9bff');
    grad.addColorStop(0.72, '#b56cff');
    grad.addColorStop(1, '#ff5fb4');
    ctx.shadowColor = 'rgba(80,200,255,0.55)';
    ctx.shadowBlur = 46;
    ctx.fillStyle = grad;
    ctx.fillText(text, cx, baseY);
    ctx.shadowBlur = 0;
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = 'rgba(255,255,255,0.32)';
    ctx.strokeText(text, cx, baseY);
    ctx.restore();
  }

  function drawShareStatCard(ctx, x, y, w, h, o) {
    ctx.save();
    var g = ctx.createLinearGradient(x, y, x + w, y + h);
    g.addColorStop(0, 'rgba(26,40,86,0.72)');
    g.addColorStop(1, 'rgba(9,13,32,0.66)');
    canvasRoundRect(ctx, x, y, w, h, 26);
    ctx.fillStyle = g;
    ctx.fill();
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = 'rgba(124,170,255,0.22)';
    ctx.stroke();
    /* top highlight */
    var hl = ctx.createLinearGradient(x, y, x + w, y);
    hl.addColorStop(0, 'rgba(120,220,255,0)');
    hl.addColorStop(0.5, 'rgba(120,220,255,0.55)');
    hl.addColorStop(1, 'rgba(180,120,255,0)');
    ctx.fillStyle = hl;
    ctx.fillRect(x + 22, y + 1, w - 44, 1.5);
    /* accent glow */
    var rg = ctx.createRadialGradient(x + w - 12, y + 6, 0, x + w - 12, y + 6, 130);
    rg.addColorStop(0, o.accent + '55');
    rg.addColorStop(1, o.accent + '00');
    ctx.fillStyle = rg;
    ctx.fillRect(x + w - 160, y, 160, 160);

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.beginPath();
    ctx.fillStyle = o.accent;
    ctx.shadowColor = o.accent;
    ctx.shadowBlur = 12;
    ctx.arc(x + 36, y + 38, 6, 0, Math.PI * 2);
    ctx.fill();
    ctx.shadowBlur = 0;
    ctx.fillStyle = '#a8b5d8';
    ctx.font = '600 23px ' + SHARE_FONT_CN;
    ctx.fillText(o.label, x + 50, y + 46);

    ctx.fillStyle = '#f4faff';
    ctx.font = '700 58px ' + SHARE_FONT_NUM;
    ctx.shadowColor = 'rgba(90,200,255,0.32)';
    ctx.shadowBlur = 20;
    drawCanvasFit(ctx, o.value, x + 30, y + 104, w - 60);
    ctx.shadowBlur = 0;

    ctx.fillStyle = '#7c89ad';
    ctx.font = '500 20px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, o.sub, x + 30, y + 132, w - 60);
    ctx.restore();
  }

  function drawShareSectionTitle(ctx, y, title, meta) {
    ctx.save();
    var barGrad = ctx.createLinearGradient(72, y - 18, 72, y + 6);
    barGrad.addColorStop(0, '#22e8ff');
    barGrad.addColorStop(1, '#8b6cff');
    canvasRoundRect(ctx, 72, y - 19, 5, 24, 2.5);
    ctx.fillStyle = barGrad;
    ctx.shadowColor = 'rgba(60,190,255,0.7)';
    ctx.shadowBlur = 14;
    ctx.fill();
    ctx.shadowBlur = 0;
    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#dff7ff';
    ctx.font = '700 23px ' + SHARE_FONT_CN;
    ctx.fillText(title, 90, y);
    ctx.textAlign = 'right';
    ctx.fillStyle = '#7c89ad';
    ctx.font = '500 18px ' + SHARE_FONT_CN;
    ctx.fillText(meta, 1008, y);
    ctx.restore();
  }

  function drawShareCard(ctx, M) {
    var d = buildShareData(M);
    var W = SHARE_W, H = SHARE_H, PAD = 72, CW = W - PAD * 2;

    ctx.save();
    ctx.clearRect(0, 0, W, H);

    /* deep-space background */
    var bg = ctx.createLinearGradient(0, 0, 0, H);
    bg.addColorStop(0, '#0a1028');
    bg.addColorStop(0.38, '#070a1c');
    bg.addColorStop(1, '#04050e');
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, W, H);

    drawShareGlow(ctx, 170, 140, 640, '40,150,255', 0.4);
    drawShareGlow(ctx, 950, 300, 620, '146,78,255', 0.34);
    drawShareGlow(ctx, 540, 1780, 640, '255,58,160', 0.24);
    drawShareGlow(ctx, 850, 990, 500, '34,232,255', 0.09);

    /* subtle grid */
    ctx.save();
    ctx.lineWidth = 1;
    ctx.strokeStyle = 'rgba(96,156,255,0.055)';
    for (var gx = 60; gx < W; gx += 80) {
      ctx.beginPath(); ctx.moveTo(gx, 40); ctx.lineTo(gx, H - 40); ctx.stroke();
    }
    for (var gy = 60; gy < H; gy += 80) {
      ctx.beginPath(); ctx.moveTo(40, gy); ctx.lineTo(W - 40, gy); ctx.stroke();
    }
    ctx.restore();

    drawShareStars(ctx, W, H);

    /* vignette */
    var vg = ctx.createLinearGradient(0, H * 0.68, 0, H);
    vg.addColorStop(0, 'rgba(4,5,14,0)');
    vg.addColorStop(1, 'rgba(4,5,14,0.72)');
    ctx.fillStyle = vg;
    ctx.fillRect(0, H * 0.68, W, H * 0.32);

    /* frame */
    ctx.save();
    var fg = ctx.createLinearGradient(30, 30, W - 30, H - 30);
    fg.addColorStop(0, 'rgba(80,225,255,0.75)');
    fg.addColorStop(0.5, 'rgba(139,108,255,0.5)');
    fg.addColorStop(1, 'rgba(255,95,180,0.62)');
    canvasRoundRect(ctx, 30, 30, W - 60, H - 60, 52);
    ctx.lineWidth = 3;
    ctx.strokeStyle = fg;
    ctx.shadowColor = 'rgba(70,180,255,0.35)';
    ctx.shadowBlur = 28;
    ctx.stroke();
    ctx.shadowBlur = 0;
    canvasRoundRect(ctx, 46, 46, W - 92, H - 92, 40);
    ctx.lineWidth = 1;
    ctx.strokeStyle = 'rgba(140,200,255,0.16)';
    ctx.stroke();
    ctx.restore();

    /* header */
    ctx.save();
    var mx = PAD, my = 86;
    var mg = ctx.createLinearGradient(mx, my, mx + 64, my + 64);
    mg.addColorStop(0, '#5ff2ff');
    mg.addColorStop(0.55, '#8b6cff');
    mg.addColorStop(1, '#ff5fb0');
    canvasRoundRect(ctx, mx, my, 64, 64, 18);
    ctx.fillStyle = mg;
    ctx.shadowColor = 'rgba(110,180,255,0.7)';
    ctx.shadowBlur = 26;
    ctx.fill();
    ctx.shadowBlur = 0;
    ctx.fillStyle = '#05101f';
    ctx.font = '800 26px ' + SHARE_FONT_NUM;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText('AM', mx + 32, my + 34);

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#eef6ff';
    ctx.font = '700 34px ' + SHARE_FONT_CN;
    ctx.fillText('AgentMeter', mx + 84, my + 31);
    ctx.fillStyle = '#8fa0c8';
    ctx.font = '500 19px ' + SHARE_FONT_CN;
    ctx.fillText(d.year + ' 年度报告 · ANNUAL REPORT', mx + 84, my + 60);

    ctx.textAlign = 'right';
    ctx.fillStyle = 'rgba(80,225,255,0.92)';
    ctx.font = '700 20px ' + SHARE_FONT_NUM;
    ctx.fillText('YEAR IN A CARD', W - PAD, my + 30);
    ctx.fillStyle = '#7c89ad';
    ctx.font = '500 19px ' + SHARE_FONT_CN;
    ctx.fillText('年度用量图谱', W - PAD, my + 59);
    ctx.restore();

    /* giant year + title */
    drawShareYear(ctx, String(d.year), W / 2, 452);

    ctx.save();
    ctx.textAlign = 'center';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#eaf4ff';
    ctx.font = '700 44px ' + SHARE_FONT_CN;
    ctx.shadowColor = 'rgba(70,170,255,0.45)';
    ctx.shadowBlur = 24;
    ctx.fillText('年度 Agent 用量报告', W / 2, 526);
    ctx.shadowBlur = 0;

    /* through-day pill */
    var pillBits = [];
    if (d.throughDay) pillBits.push('数据截至 ' + d.throughDay);
    pillBits.push(d.scope);
    if (d.deviceCount > 1) pillBits.push(d.deviceCount + ' 台设备');
    var pillText = pillBits.join(' · ');
    ctx.font = '500 23px ' + SHARE_FONT_CN;
    var pillW = Math.min(CW, ctx.measureText(pillText).width + 64);
    var pillX = (W - pillW) / 2;
    var pillY = 558;
    canvasRoundRect(ctx, pillX, pillY, pillW, 48, 24);
    ctx.fillStyle = 'rgba(8,12,30,0.66)';
    ctx.fill();
    ctx.lineWidth = 1.2;
    ctx.strokeStyle = 'rgba(120,170,255,0.26)';
    ctx.stroke();
    ctx.fillStyle = '#bccbe9';
    ctx.textBaseline = 'middle';
    drawCanvasFit(ctx, pillText, W / 2, pillY + 25, pillW - 40);
    ctx.restore();

    /* four core stats */
    var gy = 650, gap = 22, cw = (CW - gap) / 2, ch = 142;
    var stats = [
      {
        accent: '#22e8ff', label: '总 Token', value: fmtTokens(d.tokens),
        sub: d.avgDay > 0 ? '日均 ' + fmtTokens(d.avgDay) + ' Token / 活跃日' : '全年 Token 消耗'
      },
      {
        accent: '#8b6cff', label: '请求数', value: fmtInt(d.requests),
        sub: d.perReq > 0 ? '平均每次 ' + fmtTokens(d.perReq) + ' Token' : '全年调用次数'
      },
      {
        accent: '#ffc45c', label: '估算费用', value: fmtCost(d.cost, { lower: d.lower }),
        sub: d.lower ? '按模型基础价估算 · 下界' : '按模型基础价估算'
      },
      {
        accent: '#ff5fb0', label: '活跃天数', value: d.activeDays + ' / ' + d.daysInYear,
        sub: '出勤率 ' + fmtPct(d.activePct) + ' · 全年 ' + d.daysInYear + ' 天'
      }
    ];
    stats.forEach(function (s, i) {
      var col = i % 2, row = Math.floor(i / 2);
      drawShareStatCard(ctx, PAD + col * (cw + gap), gy + row * (ch + gap), cw, ch, s);
    });

    /* top apps */
    ctx.save();
    ctx.textBaseline = 'alphabetic';
    drawShareSectionTitle(ctx, 998, 'TOP 应用', 'TOP ' + Math.min(3, d.appCount) + ' / 共 ' + d.appCount + ' 个应用');
    var appRowY = 1016;
    if (!d.apps.length) {
      ctx.textAlign = 'left';
      ctx.fillStyle = '#7c89ad';
      ctx.font = '500 24px ' + SHARE_FONT_CN;
      ctx.fillText('暂无应用维度的数据', 136, appRowY + 24);
    } else {
      d.apps.slice(0, 3).forEach(function (a, i) {
        var ry = appRowY + i * 58;
        ctx.textAlign = 'left';
        ctx.fillStyle = 'rgba(124,137,173,0.9)';
        ctx.font = '700 19px ' + SHARE_FONT_NUM;
        ctx.fillText(pad2(i + 1), PAD, ry + 25);

        ctx.beginPath();
        ctx.fillStyle = a.color;
        ctx.shadowColor = a.color;
        ctx.shadowBlur = 12;
        ctx.arc(PAD + 54, ry + 17, 5, 0, Math.PI * 2);
        ctx.fill();
        ctx.shadowBlur = 0;

        var tokTxt = fmtTokens(a.tokens) + ' · ' + fmtPct(a.share);
        ctx.textAlign = 'right';
        ctx.fillStyle = '#f4faff';
        ctx.font = '700 25px ' + SHARE_FONT_NUM;
        ctx.fillText(tokTxt, W - PAD, ry + 24);
        var tokW = ctx.measureText(tokTxt).width;

        ctx.textAlign = 'left';
        ctx.fillStyle = '#eef6ff';
        ctx.font = '600 27px ' + SHARE_FONT_CN;
        drawCanvasFit(ctx, a.name, PAD + 68, ry + 24, W - PAD - (PAD + 68) - tokW - 26);

        var barX = PAD + 68, barW = W - PAD - barX, barY = ry + 36;
        canvasRoundRect(ctx, barX, barY, barW, 6, 3);
        ctx.fillStyle = 'rgba(110,150,220,0.14)';
        ctx.fill();
        var bw = Math.max(6, Math.min(barW, barW * clamp01(a.share)));
        var bg2 = ctx.createLinearGradient(barX, 0, barX + barW, 0);
        bg2.addColorStop(0, 'rgba(255,255,255,0.18)');
        bg2.addColorStop(0.12, a.color);
        bg2.addColorStop(1, a.color);
        canvasRoundRect(ctx, barX, barY, bw, 6, 3);
        ctx.fillStyle = bg2;
        ctx.shadowColor = a.color;
        ctx.shadowBlur = 10;
        ctx.fill();
        ctx.shadowBlur = 0;
      });
    }
    ctx.restore();

    /* top models */
    ctx.save();
    ctx.textBaseline = 'alphabetic';
    drawShareSectionTitle(ctx, 1232, 'TOP 模型', 'TOP ' + Math.min(3, d.modelCount) + ' / 共 ' + d.modelCount + ' 个模型');
    var modelRowY = 1254;
    if (!d.models.length) {
      ctx.textAlign = 'left';
      ctx.fillStyle = '#7c89ad';
      ctx.font = '500 24px ' + SHARE_FONT_CN;
      ctx.fillText('暂无模型维度的数据', 118, modelRowY + 22);
    } else {
      d.models.slice(0, 3).forEach(function (m, i) {
        var ry = modelRowY + i * 52;
        ctx.textAlign = 'left';
        ctx.fillStyle = 'rgba(124,137,173,0.9)';
        ctx.font = '700 18px ' + SHARE_FONT_NUM;
        ctx.fillText(pad2(i + 1), PAD, ry + 22);

        var tokTxt = fmtTokens(m.tokens) + ' · ' + fmtPct(m.share);
        ctx.textAlign = 'right';
        ctx.fillStyle = '#f4faff';
        ctx.font = '700 24px ' + SHARE_FONT_NUM;
        ctx.fillText(tokTxt, W - PAD, ry + 22);
        var tokW = ctx.measureText(tokTxt).width;

        ctx.textAlign = 'left';
        ctx.fillStyle = '#eef6ff';
        ctx.font = '600 25px ' + SHARE_FONT_NUM;
        drawCanvasFit(ctx, m.name, PAD + 44, ry + 22, W - PAD - (PAD + 44) - tokW - 24);

        ctx.fillStyle = 'rgba(168,181,216,0.78)';
        ctx.font = '500 17px ' + SHARE_FONT_CN;
        drawCanvasFit(ctx, m.appName, PAD + 44, ry + 43, W - PAD - (PAD + 44));
      });
    }
    ctx.restore();

    /* highlights: busiest day / best month / longest streak */
    var hy = 1428, hh = 126, hgap = 18, hw = (CW - hgap * 2) / 3;
    var highlights = [];
    if (d.bestDay) {
      highlights.push({
        accent: '#22e8ff', label: '最卷一天', value: mdShort(d.bestDay.date),
        sub: fmtTokens(d.bestDay.tokens) + ' Token'
      });
    } else {
      highlights.push({ accent: '#22e8ff', label: '最卷一天', value: '—', sub: '暂无单日峰值' });
    }
    if (d.bestMonth) {
      highlights.push({
        accent: '#ff5fb0', label: '最佳月份', value: monthCn(d.bestMonth.month),
        sub: fmtTokens(d.bestMonth.tokens) + ' Token'
      });
    } else {
      highlights.push({ accent: '#ff5fb0', label: '最佳月份', value: '—', sub: '暂无月度峰值' });
    }
    if (d.streak) {
      var st = d.streak;
      var range = (st.start && st.end) ? mdShort(st.start) + ' → ' + mdShort(st.end) : '年度最长连续纪录';
      highlights.push({
        accent: '#4dffb8', label: '最长连续', value: Math.round(toNum(st.days)) + ' 天', sub: range
      });
    } else {
      highlights.push({ accent: '#4dffb8', label: '最长连续', value: '—', sub: '暂无连续记录' });
    }
    highlights.forEach(function (h, i) {
      var x = PAD + i * (hw + hgap);
      ctx.save();
      var g = ctx.createLinearGradient(x, hy, x + hw, hy + hh);
      g.addColorStop(0, 'rgba(24,38,82,0.66)');
      g.addColorStop(1, 'rgba(9,13,32,0.6)');
      canvasRoundRect(ctx, x, hy, hw, hh, 24);
      ctx.fillStyle = g;
      ctx.fill();
      ctx.lineWidth = 1.4;
      ctx.strokeStyle = 'rgba(124,170,255,0.2)';
      ctx.stroke();
      var rg = ctx.createRadialGradient(x + hw - 10, hy + 4, 0, x + hw - 10, hy + 4, 110);
      rg.addColorStop(0, h.accent + '4d');
      rg.addColorStop(1, h.accent + '00');
      ctx.fillStyle = rg;
      ctx.fillRect(x + hw - 130, hy, 130, 130);

      ctx.beginPath();
      ctx.fillStyle = h.accent;
      ctx.shadowColor = h.accent;
      ctx.shadowBlur = 10;
      ctx.arc(x + 28, hy + 33, 5, 0, Math.PI * 2);
      ctx.fill();
      ctx.shadowBlur = 0;
      ctx.textAlign = 'left';
      ctx.textBaseline = 'alphabetic';
      ctx.fillStyle = '#a8b5d8';
      ctx.font = '600 21px ' + SHARE_FONT_CN;
      ctx.fillText(h.label, x + 42, hy + 41);
      ctx.fillStyle = '#f4faff';
      ctx.font = '700 40px ' + SHARE_FONT_NUM;
      ctx.shadowColor = 'rgba(90,200,255,0.25)';
      ctx.shadowBlur = 14;
      drawCanvasFit(ctx, h.value, x + 26, hy + 86, hw - 50);
      ctx.shadowBlur = 0;
      ctx.fillStyle = '#7c89ad';
      ctx.font = '500 18px ' + SHARE_FONT_CN;
      drawCanvasFit(ctx, h.sub, x + 26, hy + 113, hw - 50);
      ctx.restore();
    });

    /* collection bar */
    var cy = 1580, chh = 56;
    ctx.save();
    canvasRoundRect(ctx, PAD, cy, CW, chh, 28);
    ctx.fillStyle = 'rgba(12,18,42,0.68)';
    ctx.fill();
    ctx.lineWidth = 1.4;
    ctx.strokeStyle = 'rgba(124,170,255,0.2)';
    ctx.stroke();
    ctx.beginPath();
    ctx.strokeStyle = 'rgba(124,170,255,0.16)';
    ctx.lineWidth = 1;
    ctx.moveTo(PAD + CW / 2, cy + 14);
    ctx.lineTo(PAD + CW / 2, cy + chh - 14);
    ctx.stroke();

    ctx.textBaseline = 'middle';
    ctx.textAlign = 'left';
    ctx.font = '700 26px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#ffc45c';
    ctx.fillText('♛', PAD + 34, cy + chh / 2 + 1);
    ctx.font = '500 21px ' + SHARE_FONT_CN;
    ctx.fillStyle = '#a8b5d8';
    ctx.fillText('年度奖章', PAD + 72, cy + chh / 2 + 1);
    ctx.font = '700 28px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#fff3d0';
    ctx.fillText(d.medals + ' 枚', PAD + 178, cy + chh / 2 + 1);

    ctx.font = '700 26px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#b388ff';
    ctx.fillText('◆', PAD + CW / 2 + 34, cy + chh / 2 + 1);
    ctx.font = '500 21px ' + SHARE_FONT_CN;
    ctx.fillStyle = '#a8b5d8';
    ctx.fillText('年度卡牌', PAD + CW / 2 + 72, cy + chh / 2 + 1);
    ctx.font = '700 28px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#efe6ff';
    var cardsTxt = d.cardsCollected + ' 张' + (d.cardsDistinct > 0 ? ' · ' + d.cardsDistinct + ' 种' : '');
    drawCanvasFit(ctx, cardsTxt, PAD + CW / 2 + 178, cy + chh / 2 + 1, CW / 2 - 178 - 28);
    ctx.restore();

    /* footer notes */
    ctx.save();
    var sep = ctx.createLinearGradient(PAD, 0, W - PAD, 0);
    sep.addColorStop(0, 'rgba(124,170,255,0)');
    sep.addColorStop(0.5, 'rgba(124,170,255,0.34)');
    sep.addColorStop(1, 'rgba(124,170,255,0)');
    ctx.fillStyle = sep;
    ctx.fillRect(PAD, 1664, CW, 1.2);

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = 'rgba(168,181,216,0.82)';
    ctx.font = '500 19px ' + SHARE_FONT_CN;
    var metaLine = [];
    if (d.throughDay) metaLine.push('数据截至 ' + d.throughDay);
    metaLine.push(d.scope);
    if (d.deviceCount > 1) metaLine.push(d.deviceCount + ' 台设备');
    metaLine.push(d.basis);
    drawCanvasFit(ctx, metaLine.join(' · '), PAD, 1700, CW);

    var costNote = d.lower
      ? '费用说明：下界估算，部分模型未计价，实际费用可能更高；按模型基础价折算，不含峰谷倍率' + (d.unpriced.length ? '（未计价：' + d.unpriced.join('、') + '）' : '')
      : '费用说明：按模型基础价折算的估算值，不含峰谷倍率，仅供参考';
    var noteLines = wrapCanvasLines(ctx, costNote, CW, 2);
    for (var li = 0; li < noteLines.length; li++) {
      drawCanvasFit(ctx, noteLines[li], PAD, 1732 + li * 28, CW);
    }

    ctx.fillStyle = 'rgba(124,137,173,0.85)';
    ctx.font = '500 18px ' + SHARE_FONT_CN;
    var rightFoot = d.generated ? ('生成于 ' + d.generated) : '本地账本 · 离线生成';
    ctx.textAlign = 'right';
    var rightFootW = drawCanvasFit(ctx, rightFoot, W - PAD, 1824, 420);
    ctx.textAlign = 'left';
    drawCanvasFit(ctx, '由 AgentMeter 生成 · 仅包含用量统计，不含会话正文与密钥', PAD, 1824, Math.max(200, CW - rightFootW - 36));
    ctx.restore();

    ctx.restore();
  }

  function renderShareCard() {
    var canvas = document.getElementById('share-canvas');
    if (!canvas) return null;
    var ctx = null;
    try { ctx = canvas.getContext('2d'); } catch (e) { ctx = null; }
    if (!ctx) return null;
    try {
      canvas.width = SHARE_W;
      canvas.height = SHARE_H;
      drawShareCard(ctx, STATE.data);
      canvas.setAttribute('data-ready', '1');
    } catch (e) {
      canvas.removeAttribute('data-ready');
      showToast('分享卡绘制失败，请重试');
    }
    return canvas;
  }

  function saveShareCard() {
    var canvas = document.getElementById('share-canvas');
    if (!canvas) { showToast('分享卡尚未准备好，请稍后重试'); return; }
    if (canvas.getAttribute('data-ready') !== '1') {
      renderShareCard();
      if (canvas.getAttribute('data-ready') !== '1') { showToast('分享卡导出失败，请重试'); return; }
    }
    var fileName = shareFileName();
    var bridge = null;
    try {
      bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.yearSummary;
    } catch (e) { bridge = null; }

    if (bridge && typeof bridge.postMessage === 'function') {
      var dataUrl = '';
      try { dataUrl = canvas.toDataURL('image/png'); }
      catch (e) { showToast('导出失败：无法读取画布内容'); return; }
      var comma = dataUrl.indexOf(',');
      var b64 = comma >= 0 ? dataUrl.slice(comma + 1) : dataUrl;
      if (!b64) { showToast('导出失败：图片内容为空'); return; }
      try {
        bridge.postMessage({ type: 'saveShareCard', fileName: fileName, pngBase64: b64 });
        showToast('请在保存对话框中确认');
      } catch (e) {
        showToast('保存失败，请在 App 中重试');
      }
      return;
    }

    /* regular browser: toBlob + <a download> */
    var downloaded = false;
    try {
      if (typeof canvas.toBlob === 'function') {
        canvas.toBlob(function (blob) {
          if (!blob) { showToast('导出失败，请重试'); return; }
          try {
            var url = URL.createObjectURL(blob);
            var a = document.createElement('a');
            a.href = url;
            a.download = fileName;
            a.style.display = 'none';
            document.body.appendChild(a);
            a.click();
            setTimeout(function () {
              try { URL.revokeObjectURL(url); } catch (e2) { /* ignore */ }
              if (a.parentNode) a.parentNode.removeChild(a);
            }, 1500);
            showToast('分享卡已开始下载');
          } catch (e) { showToast('保存失败，请重试'); }
        }, 'image/png');
        downloaded = true;
      }
    } catch (e) { downloaded = false; }
    if (downloaded) return;

    try {
      var url2 = canvas.toDataURL('image/png');
      var a2 = document.createElement('a');
      a2.href = url2;
      a2.download = fileName;
      a2.style.display = 'none';
      document.body.appendChild(a2);
      a2.click();
      setTimeout(function () { if (a2.parentNode) a2.parentNode.removeChild(a2); }, 1500);
      showToast('分享卡已开始下载');
    } catch (e) { showToast('保存失败，请重试'); }
  }

  /* ------------------------------------------------------------
     Global events
     ------------------------------------------------------------ */

  function initGlobalEvents() {
    /* pointer parallax (rAF throttled) */
    var pRaf = 0;
    window.addEventListener('pointermove', function (e) {
      PAR.x = (e.clientX / (window.innerWidth || 1) - 0.5) * 2;
      PAR.y = (e.clientY / (window.innerHeight || 1) - 0.5) * 2;
      if (pRaf) return;
      pRaf = window.requestAnimationFrame(function () {
        pRaf = 0;
        document.documentElement.style.setProperty('--px', PAR.x.toFixed(3));
        document.documentElement.style.setProperty('--py', PAR.y.toFixed(3));
      });
    }, { passive: true });

    /* heatmap tooltip via delegation */
    document.addEventListener('pointermove', function (e) {
      var t = e.target;
      if (!t || t.id === 'month-canvas') return;
      if (t.closest && t.closest('.months-fallback')) return;
      var cell = t.closest ? t.closest('.cal-cell') : null;
      if (cell && cell.getAttribute('data-date')) {
        showTip(calTip(cell), e.clientX, e.clientY);
      } else {
        hideTip();
      }
    }, { passive: true });
    document.addEventListener('pointerleave', function () { hideTip(); }, { passive: true });

    /* click delegation: page jump buttons + share card save */
    document.addEventListener('click', function (e) {
      var t = e.target;
      if (!t || !t.closest) return;
      var saveBtn = t.closest('#share-save');
      if (saveBtn) {
        if (e.detail > 0) saveBtn.blur();
        saveShareCard();
        return;
      }
      var goEl = t.closest('[data-goto]');
      if (goEl && Pager.ready()) {
        var idx = parseInt(goEl.getAttribute('data-goto'), 10);
        if (isFinite(idx)) Pager.go(idx);
        if (e.detail > 0) goEl.blur();
      }
    });

    /* keyboard paging: arrows / PageUp / PageDown / Space / Home / End */
    document.addEventListener('keydown', function (e) {
      if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey) return;
      if (!Pager.ready()) return;
      var t = e.target;
      var tag = t && t.tagName ? String(t.tagName).toLowerCase() : '';
      if (tag === 'input' || tag === 'textarea' || tag === 'select' || (t && t.isContentEditable)) return;
      var k = e.key || '';
      var isSpace = k === ' ' || k === 'Spacebar' || e.code === 'Space';
      var interactive = tag === 'button' || tag === 'a';
      if (interactive && (isSpace || k === 'Enter')) return;
      if (isSpace && e.shiftKey) {
        Pager.go(Pager.current() - 1);
        e.preventDefault();
      } else if (isSpace || k === 'ArrowDown' || k === 'ArrowRight' || k === 'PageDown') {
        Pager.go(Pager.current() + 1);
        e.preventDefault();
      } else if (k === 'ArrowUp' || k === 'ArrowLeft' || k === 'PageUp') {
        Pager.go(Pager.current() - 1);
        e.preventDefault();
      } else if (k === 'Home') {
        Pager.go(0);
        e.preventDefault();
      } else if (k === 'End') {
        Pager.go(Pager.last());
        e.preventDefault();
      }
    });
  }

  /* ------------------------------------------------------------
     Boot
     ------------------------------------------------------------ */

  function boot() {
    initTip();
    var raw = null;
    try { raw = readData(); } catch (e) { raw = null; }
    var M = null;
    if (raw) {
      try { M = normalize(raw); } catch (e) { M = null; }
    }
    if (M) {
      try {
        renderApp(M);
        try { initMonthChart(M); } catch (e) { /* chart optional */ }
      } catch (e) {
        try { renderEmpty(); } catch (e2) { /* ignore */ }
      }
    } else {
      renderEmpty();
    }
    try { initCosmic(); } catch (e) { document.body.classList.add('no-webgl'); }
    try { initGlobalEvents(); } catch (e) { /* ignore */ }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})();
