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
     Official logo (inline SVG + exact Canvas geometry) & QR matrix
     ------------------------------------------------------------ */

  var PROJECT_URL = 'https://github.com/Gary23333/agent-meter';
  var PROJECT_LINK_LABEL = 'github.com/Gary23333/agent-meter';
  var QR_URL_TEXT = 'https://github.com/Gary23333/agent-meter';

  /* Matrix pre-generated offline with Python qrcode (ERROR_CORRECT_M) for PROJECT_URL.
     Version 3, 29x29 modules, packed row-major as 4-bit hex. No runtime encoder needed. */
  var QR_N = 29;
  var QR_QUIET = 4;
  var QR_HEX = 'fe5353fc109a106e8094bb741435dba3582ec166e907faaaafe00c280096a7a503cde3525c991d3d391b4164fc46e5dc9d3600e8b2afecad9dca139f6911e0d57a6daf19667adadb3b6fabfa005e7c5ff9dbaa5059951eba72ef85d7f0dfae99863b0446f92fea44fd0';
  var _qrRowsCache = null;

  function qrRows() {
    if (_qrRowsCache) return _qrRowsCache;
    var bits = '';
    for (var i = 0; i < QR_HEX.length; i++) {
      var nib = parseInt(QR_HEX.charAt(i), 16) || 0;
      bits += ((nib >> 3) & 1) + '' + ((nib >> 2) & 1) + ((nib >> 1) & 1) + (nib & 1);
    }
    var rows = [];
    for (var r = 0; r < QR_N; r++) rows.push(bits.substr(r * QR_N, QR_N));
    _qrRowsCache = rows;
    return rows;
  }

  var logoSeq = 0;

  function logoIconSVG(extraClass) {
    var p = 'am-ic-' + (++logoSeq) + '-';
    return '<svg class="am-logo-icon ' + esc(extraClass || '') + '" viewBox="0 0 1024 1024" aria-hidden="true" focusable="false">' +
      '<defs>' +
        '<linearGradient id="' + p + 'bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#5B74FF"/><stop offset="1" stop-color="#B45CFA"/></linearGradient>' +
        '<radialGradient id="' + p + 'glow" cx="0.5" cy="0.3" r="0.75"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.22"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></radialGradient>' +
        '<linearGradient id="' + p + 'inner" x1="0" y1="1" x2="1" y2="0"><stop offset="0" stop-color="#5FF2D6"/><stop offset="1" stop-color="#B8FFF0"/></linearGradient>' +
      '</defs>' +
      '<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#' + p + 'bg)"/>' +
      '<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#' + p + 'glow)"/>' +
      '<g fill="none" stroke-linecap="round">' +
        '<path d="M306.94 760.06 A290 290 0 1 1 717.06 760.06" stroke="#FFFFFF" stroke-opacity="0.2" stroke-width="64"/>' +
        '<path d="M306.94 760.06 A290 290 0 1 1 717.06 760.06" stroke="#FFFFFF" stroke-width="64" pathLength="100" stroke-dasharray="72 100"/>' +
        '<path d="M377.65 689.35 A190 190 0 1 1 646.35 689.35" stroke="#FFFFFF" stroke-opacity="0.16" stroke-width="52"/>' +
        '<path d="M377.65 689.35 A190 190 0 1 1 646.35 689.35" stroke="url(#' + p + 'inner)" stroke-width="52" pathLength="100" stroke-dasharray="46 100"/>' +
      '</g>' +
      '<path d="M512 462 C521 523 544 546 605 555 C544 564 521 587 512 648 C503 587 480 564 419 555 C480 546 503 523 512 462 Z" fill="#FFFFFF"/>' +
    '</svg>';
  }

  function logoLockupSVG(extraClass) {
    var p = 'am-lk-' + (++logoSeq) + '-';
    return '<svg class="am-logo-lockup ' + esc(extraClass || '') + '" viewBox="0 0 760 200" aria-label="AgentMeter · AGENT 用量" role="img" focusable="false">' +
      '<defs>' +
        '<linearGradient id="' + p + 'bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#5B74FF"/><stop offset="1" stop-color="#B45CFA"/></linearGradient>' +
        '<linearGradient id="' + p + 'inner" x1="0" y1="1" x2="1" y2="0"><stop offset="0" stop-color="#5FF2D6"/><stop offset="1" stop-color="#B8FFF0"/></linearGradient>' +
        '<linearGradient id="' + p + 'word" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#8FA5FF"/><stop offset="1" stop-color="#D68CFF"/></linearGradient>' +
      '</defs>' +
      '<g transform="translate(12 12) scale(0.2136) translate(-100 -100)">' +
        '<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#' + p + 'bg)"/>' +
        '<g fill="none" stroke-linecap="round">' +
          '<path d="M306.94 760.06 A290 290 0 1 1 717.06 760.06" stroke="#FFFFFF" stroke-opacity="0.2" stroke-width="64"/>' +
          '<path d="M306.94 760.06 A290 290 0 1 1 717.06 760.06" stroke="#FFFFFF" stroke-width="64" pathLength="100" stroke-dasharray="72 100"/>' +
          '<path d="M377.65 689.35 A190 190 0 1 1 646.35 689.35" stroke="#FFFFFF" stroke-opacity="0.16" stroke-width="52"/>' +
          '<path d="M377.65 689.35 A190 190 0 1 1 646.35 689.35" stroke="url(#' + p + 'inner)" stroke-width="52" pathLength="100" stroke-dasharray="46 100"/>' +
        '</g>' +
        '<path d="M512 462 C521 523 544 546 605 555 C544 564 521 587 512 648 C503 587 480 564 419 555 C480 546 503 523 512 462 Z" fill="#FFFFFF"/>' +
      '</g>' +
      '<g font-family="-apple-system, \'SF Pro Display\', \'Helvetica Neue\', \'PingFang SC\', Arial, sans-serif">' +
        '<text x="222" y="112" font-size="76" font-weight="800" letter-spacing="-1.5" fill="url(#' + p + 'word)">AgentMeter</text>' +
        '<text x="226" y="160" font-size="30" font-weight="500" letter-spacing="6" fill="#A9B5DA">AGENT 用量</text>' +
      '</g>' +
    '</svg>';
  }

  function drawOfficialLogoIcon(ctx, x, y, size) {
    ctx.save();
    ctx.translate(x, y);
    ctx.scale(size / 1024, size / 1024);
    ctx.shadowBlur = 0;

    function platePath() {
      ctx.beginPath();
      ctx.moveTo(285, 100);
      ctx.lineTo(739, 100);
      ctx.quadraticCurveTo(924, 100, 924, 285);
      ctx.lineTo(924, 739);
      ctx.quadraticCurveTo(924, 924, 739, 924);
      ctx.lineTo(285, 924);
      ctx.quadraticCurveTo(100, 924, 100, 739);
      ctx.lineTo(100, 285);
      ctx.quadraticCurveTo(100, 100, 285, 100);
      ctx.closePath();
    }

    var bg = ctx.createLinearGradient(100, 100, 924, 924);
    bg.addColorStop(0, '#5B74FF');
    bg.addColorStop(1, '#B45CFA');
    platePath();
    ctx.fillStyle = bg;
    ctx.fill();

    var glow = ctx.createRadialGradient(512, 347.2, 0, 512, 347.2, 618);
    glow.addColorStop(0, 'rgba(255,255,255,0.22)');
    glow.addColorStop(1, 'rgba(255,255,255,0)');
    platePath();
    ctx.fillStyle = glow;
    ctx.fill();

    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    var a0 = Math.PI * 0.75;       /* 135 deg, bottom-left */
    var sweep = Math.PI * 1.5;     /* 270 deg clockwise, opening at bottom */

    ctx.beginPath();
    ctx.arc(512, 555, 290, a0, a0 + sweep, false);
    ctx.strokeStyle = 'rgba(255,255,255,0.2)';
    ctx.lineWidth = 64;
    ctx.stroke();

    ctx.beginPath();
    ctx.arc(512, 555, 290, a0, a0 + sweep * 0.72, false);
    ctx.strokeStyle = '#FFFFFF';
    ctx.lineWidth = 64;
    ctx.stroke();

    ctx.beginPath();
    ctx.arc(512, 555, 190, a0, a0 + sweep, false);
    ctx.strokeStyle = 'rgba(255,255,255,0.16)';
    ctx.lineWidth = 52;
    ctx.stroke();

    var ig = ctx.createLinearGradient(322, 760.06, 702, 365);
    ig.addColorStop(0, '#5FF2D6');
    ig.addColorStop(1, '#B8FFF0');
    ctx.beginPath();
    ctx.arc(512, 555, 190, a0, a0 + sweep * 0.46, false);
    ctx.strokeStyle = ig;
    ctx.lineWidth = 52;
    ctx.stroke();

    ctx.beginPath();
    ctx.moveTo(512, 462);
    ctx.bezierCurveTo(521, 523, 544, 546, 605, 555);
    ctx.bezierCurveTo(544, 564, 521, 587, 512, 648);
    ctx.bezierCurveTo(503, 587, 480, 564, 419, 555);
    ctx.bezierCurveTo(480, 546, 503, 523, 512, 462);
    ctx.closePath();
    ctx.fillStyle = '#FFFFFF';
    ctx.fill();

    ctx.restore();
  }

  function qrSVG(extraClass) {
    var rows = qrRows();
    var total = QR_N + QR_QUIET * 2;
    var d = '';
    for (var r = 0; r < QR_N; r++) {
      var row = rows[r], c = 0, y = r + QR_QUIET;
      while (c < QR_N) {
        if (row.charAt(c) === '1') {
          var c2 = c + 1;
          while (c2 < QR_N && row.charAt(c2) === '1') c2++;
          var x = c + QR_QUIET, w = c2 - c;
          d += 'M' + x + ' ' + y + 'h' + w + 'v1h-' + w + 'z';
          c = c2;
        } else c++;
      }
    }
    return '<svg class="am-qr-svg ' + esc(extraClass || '') + '" viewBox="0 0 ' + total + ' ' + total + '" shape-rendering="crispEdges" role="img" aria-label="扫码获取 AgentMeter 项目二维码" focusable="false">' +
      '<rect x="0" y="0" width="' + total + '" height="' + total + '" fill="#FFFFFF"/>' +
      '<path d="' + d + '" fill="#000000"/>' +
    '</svg>';
  }

  function drawOfficialQR(ctx, x, y, size) {
    var rows = qrRows();
    var n = QR_N, q = QR_QUIET;
    var totalModules = n + q * 2;
    var cell = Math.max(1, Math.floor(size / totalModules));
    var boxPx = totalModules * cell;
    var x0 = Math.round(x), y0 = Math.round(y), sz = Math.round(size);
    var bx = Math.round(x0 + (sz - boxPx) / 2), by = Math.round(y0 + (sz - boxPx) / 2);
    ctx.save();
    ctx.shadowBlur = 0;
    ctx.shadowColor = 'rgba(0,0,0,0)';
    ctx.shadowOffsetX = 0;
    ctx.shadowOffsetY = 0;
    ctx.fillStyle = '#FFFFFF';
    ctx.beginPath();
    ctx.moveTo(x0 + 20, y0);
    ctx.arcTo(x0 + sz, y0, x0 + sz, y0 + sz, 20);
    ctx.arcTo(x0 + sz, y0 + sz, x0, y0 + sz, 20);
    ctx.arcTo(x0, y0 + sz, x0, y0, 20);
    ctx.arcTo(x0, y0, x0 + sz, y0, 20);
    ctx.closePath();
    ctx.fill();

    ctx.fillStyle = '#000000';
    var ox = bx + q * cell, oy = by + q * cell;
    for (var r = 0; r < n; r++) {
      var row = rows[r], c = 0;
      while (c < n) {
        if (row.charAt(c) === '1') {
          var c2 = c + 1;
          while (c2 < n && row.charAt(c2) === '1') c2++;
          ctx.fillRect(ox + c * cell, oy + r * cell, (c2 - c) * cell, cell);
          c = c2;
        } else c++;
      }
    }
    ctx.restore();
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

    /* by_app / by_model / cross-app model leaderboard */
    function normApps(arr) {
      var out = [];
      if (!Array.isArray(arr)) return out;
      arr.forEach(function (it) {
        if (!it || typeof it !== 'object' || typeof it.app !== 'string' || !it.app) return;
        var info = appInfo(it.app);
        out.push({
          app: it.app,
          name: info.name,
          color: info.color,
          tokens: Math.max(0, toNum(it.tokens)),
          share_of_model: it.share_of_model == null ? null : clamp01(toNum(it.share_of_model))
        });
      });
      return out;
    }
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
        var unpricedTokens = it.unpriced_tokens == null ? null : Math.max(0, toNum(it.unpriced_tokens));
        out.push({
          key: key,
          model: keyName === 'model' ? key : '',
          app: keyName === 'app' ? key : (typeof it.app === 'string' ? it.app : ''),
          tokens: tokens,
          requests: Math.max(0, toNum(it.requests)),
          cost_cny: Math.max(0, toNum(it.cost_cny)),
          share: share,
          unpriced_tokens: unpricedTokens,
          unpriced: unpricedTokens != null ? unpricedTokens > 0 : null,
          app_count: Math.max(0, Math.round(toNum(it.app_count))),
          apps: normApps(it.apps)
        });
      });
      return out;
    }
    M.by_app = normRankList(raw.by_app, 'app');
    M.by_model = normRankList(raw.by_model, 'model');
    var hasModelNameTable = Array.isArray(raw.by_model_name) && raw.by_model_name.length > 0;
    M.models_partial = !hasModelNameTable;
    M.models_ranking = [];
    if (hasModelNameTable) {
      M.models_ranking = normRankList(raw.by_model_name, 'model');
      M.models_ranking.forEach(function (x) {
        x.app_count = x.app_count || Math.max(1, x.apps.length);
      });
    } else {
      /* Legacy fallback: fold the loaded (app, model) rows by model name. */
      var grouped = {};
      M.by_model.forEach(function (m) {
        var g = grouped[m.key];
        if (!g) {
          g = grouped[m.key] = { model: m.key, tokens: 0, requests: 0, cost_cny: 0, unpriced_tokens: 0, appsMap: {} };
        }
        g.tokens += m.tokens;
        g.requests += m.requests;
        g.cost_cny += m.cost_cny;
        g.unpriced_tokens += m.unpriced_tokens != null ? m.unpriced_tokens : (m.tokens > 0 && m.cost_cny === 0 ? m.tokens : 0);
        g.appsMap[m.app] = (g.appsMap[m.app] || 0) + m.tokens;
      });
      Object.keys(grouped).forEach(function (k) {
        var g = grouped[k];
        var apps = Object.keys(g.appsMap).map(function (a) {
          var info = appInfo(a);
          return { app: a, name: info.name, color: info.color, tokens: g.appsMap[a], share_of_model: null };
        }).sort(function (a, b) { return b.tokens - a.tokens; }).slice(0, 3);
        M.models_ranking.push({
          key: k, model: k, tokens: g.tokens, requests: g.requests, cost_cny: g.cost_cny,
          share: null, unpriced_tokens: g.unpriced_tokens, unpriced: g.unpriced_tokens > 0,
          app_count: Object.keys(g.appsMap).length, apps: apps
        });
      });
    }
    M.by_app.forEach(function (x) { var info = appInfo(x.key); x.name = info.name; x.color = info.color; });
    M.by_model.forEach(function (x) { var info = appInfo(x.app); x.app_name = info.name; x.color = info.color; });
    M.models_ranking.forEach(function (x) {
      var info = appInfo(x.apps && x.apps.length ? x.apps[0].app : '');
      x.color = x.apps && x.apps.length ? x.apps[0].color : info.color;
    });

    /* monthly: merge provided with daily aggregation */
    var agg = {};
    daily.forEach(function (d) {
      var k = d.date.slice(0, 7);
      if (!agg[k]) agg[k] = { month: k, tokens: 0, requests: 0, cost_cny: 0, active_days: 0, images: 0 };
      agg[k].tokens += d.tokens;
      agg[k].requests += d.requests;
      agg[k].cost_cny += d.cost_cny;
      agg[k].images += d.images;
      if (d.tokens > 0) agg[k].active_days += 1;
    });
    var merged = {};
    if (Array.isArray(raw.monthly)) {
      raw.monthly.forEach(function (m) {
        if (!m || typeof m !== 'object') return;
        var k = typeof m.month === 'string' ? m.month.slice(0, 7) : '';
        if (!/^\d{4}-\d{2}$/.test(k)) return;
        var base = agg[k] || { tokens: 0, requests: 0, cost_cny: 0, active_days: 0, images: 0 };
        merged[k] = {
          month: k,
          tokens: Math.max(0, toNum(m.tokens)),
          requests: m.requests == null ? base.requests : Math.max(0, toNum(m.requests)),
          cost_cny: Math.max(0, toNum(m.cost_cny)),
          active_days: m.active_days == null ? base.active_days : Math.max(0, toNum(m.active_days)),
          images: m.images == null ? base.images : Math.max(0, toNum(m.images))
        };
      });
    }
    var monthly = [];
    for (var mi = 1; mi <= 12; mi++) {
      var k = M.year + '-' + pad2(mi);
      var row = merged[k] || agg[k] || { month: k, tokens: 0, requests: 0, cost_cny: 0, active_days: 0, images: 0 };
      monthly.push({ month: k, tokens: row.tokens, requests: row.requests, cost_cny: row.cost_cny, active_days: row.active_days, images: Math.max(0, toNum(row.images)) });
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
      model_count: Math.round(Math.max(0, toNum(T.model_count))) || M.models_ranking.length,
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
    M.image_stats = normalizeImageStats(raw.image_stats, M, totals, monthly, daily);

    /* shares fallback for app/model lists */
    function fillShares(list, total) {
      var denom = total > 0 ? total : list.reduce(function (s, x) { return s + x.tokens; }, 0);
      list.forEach(function (x) {
        if (x.share == null) x.share = denom > 0 ? clamp01(x.tokens / denom) : 0;
        else x.share = clamp01(x.share);
        if (x.unpriced == null) x.unpriced = x.unpriced_tokens != null ? x.unpriced_tokens > 0 : (x.tokens > 0 && x.cost_cny === 0 && totals.cost_is_lower_bound);
      });
      list.sort(function (a, b) { return b.tokens - a.tokens; });
    }
    fillShares(M.by_app, totals.tokens);
    fillShares(M.by_model, totals.tokens);
    fillShares(M.models_ranking, totals.tokens);
    M.by_app.forEach(function (x) { var info = appInfo(x.key); x.name = info.name; x.color = info.color; });
    M.by_model.forEach(function (x) { var info = appInfo(x.app); x.app_name = info.name; x.color = info.color; });
    M.models_ranking.forEach(function (x) {
      var info = appInfo(x.apps && x.apps.length ? x.apps[0].app : '');
      x.color = x.apps && x.apps.length ? x.apps[0].color : info.color;
    });

    /* model leaderboard coverage summary */
    var MRS = raw.model_ranking_summary && typeof raw.model_ranking_summary === 'object' ? raw.model_ranking_summary : {};
    var listedTokens = M.models_ranking.reduce(function (s, x) { return s + x.tokens; }, 0);
    var totalModels = Math.round(Math.max(0, toNum(MRS.total_models))) || totals.model_count || M.models_ranking.length;
    var listedModels = Math.round(Math.max(0, toNum(MRS.listed_models))) || M.models_ranking.length;
    M.model_summary = {
      total_models: Math.max(totalModels, listedModels),
      listed_models: listedModels,
      omitted_models: MRS.omitted_models != null ? Math.max(0, Math.round(toNum(MRS.omitted_models))) : Math.max(0, totalModels - listedModels),
      omitted_tokens: MRS.omitted_tokens != null ? Math.max(0, toNum(MRS.omitted_tokens)) : Math.max(0, totals.tokens - listedTokens),
      listed_tokens: MRS.listed_tokens != null ? Math.max(0, toNum(MRS.listed_tokens)) : listedTokens,
      has_full_table: hasModelNameTable
    };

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

    /* Derived narrative insights: weekday rhythm + data-grounded persona */
    deriveInsights(M);

    return M;
  }

  function normalizeImageStats(rawIS, M, totals, monthly, daily) {
    var IS = rawIS && typeof rawIS === 'object' ? rawIS : null;
    var fbDays = 0, fbBest = null, fbMonthly = {};
    for (var m = 1; m <= 12; m++) fbMonthly[M.year + '-' + pad2(m)] = 0;
    daily.forEach(function (d) {
      if (d.images > 0) {
        fbDays += 1;
        if (!fbBest || d.images > fbBest.images) fbBest = { date: d.date, images: Math.round(d.images) };
      }
      var k = d.date.slice(0, 7);
      if (Object.prototype.hasOwnProperty.call(fbMonthly, k)) fbMonthly[k] += d.images;
    });

    var count = IS && IS.count != null ? Math.max(0, Math.round(toNum(IS.count))) : Math.round(Math.max(0, toNum(totals.images)));
    var cost = null;
    if (IS && IS.cost_cny !== undefined && IS.cost_cny !== null && IS.cost_cny !== '') {
      var cn = Number(IS.cost_cny);
      if (isFinite(cn) && cn >= 0) cost = cn;
    }
    var days = IS && IS.days != null ? Math.max(0, Math.round(toNum(IS.days))) : fbDays;
    var avgPerActive = IS && IS.avg_per_active_day != null && isFinite(Number(IS.avg_per_active_day))
      ? Math.max(0, toNum(IS.avg_per_active_day))
      : (totals.active_days > 0 ? count / totals.active_days : 0);

    var bestDay = null;
    if (IS && IS.best_day && typeof IS.best_day === 'object' && parseIsoDate(IS.best_day.date) && toNum(IS.best_day.images) > 0) {
      bestDay = { date: String(IS.best_day.date).slice(0, 10), images: Math.max(0, Math.round(toNum(IS.best_day.images))) };
    } else if (fbBest && fbBest.images > 0) {
      bestDay = fbBest;
    }

    var mMap = {};
    if (IS && Array.isArray(IS.monthly)) {
      IS.monthly.forEach(function (it) {
        if (!it || typeof it !== 'object') return;
        var k = String(it.month || '').slice(0, 7);
        if (/^\d{4}-\d{2}$/.test(k)) mMap[k] = Math.max(0, toNum(it.images));
      });
    }
    var mList = [];
    for (var i = 1; i <= 12; i++) {
      var key = M.year + '-' + pad2(i);
      var v;
      if (Object.prototype.hasOwnProperty.call(mMap, key)) v = mMap[key];
      else if (monthly[i - 1] && monthly[i - 1].images != null) v = monthly[i - 1].images;
      else v = fbMonthly[key] || 0;
      mList.push({ month: key, images: Math.max(0, toNum(v)) });
    }

    return {
      count: count,
      cost_cny: cost,
      days: days,
      avg_per_active_day: avgPerActive,
      best_day: bestDay,
      monthly: mList,
      basis: IS && typeof IS.basis === 'string' ? IS.basis : ''
    };
  }

  function deriveInsights(M) {
    var labels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    var buckets = labels.map(function (l) { return { label: l, tokens: 0, days: 0, avg: 0 }; });
    (M.daily || []).forEach(function (d) {
      if (d.tokens <= 0) return;
      var p = parseIsoDate(d.date);
      if (!p) return;
      var wd = (new Date(Date.UTC(p.y, p.m - 1, p.d)).getUTCDay() + 6) % 7;
      buckets[wd].tokens += d.tokens;
      buckets[wd].days += 1;
    });
    buckets.forEach(function (b) { b.avg = b.days > 0 ? b.tokens / b.days : 0; });
    M.weekday = buckets;
    var bestWd = null;
    buckets.forEach(function (b) { if (b.days > 0 && (!bestWd || b.avg > bestWd.avg)) bestWd = b; });
    M.topWeekday = bestWd;

    var T = M.totals, P = M.peaks || {};
    var streakDays = P.longest_streak && P.longest_streak.days ? toNum(P.longest_streak.days) : 0;
    var activePct = T.days_in_year > 0 ? T.active_days / T.days_in_year : 0;
    var topShare = M.by_app.length ? M.by_app[0].share : 0;
    var persona;
    if (T.cache_hit_rate != null && T.cache_hit_rate >= 0.85) {
      persona = { title: '缓存复用大师', icon: '❖', tone: '#22e8ff', reason: '缓存命中率 ' + fmtPct(T.cache_hit_rate) };
    } else if (streakDays >= 21 || activePct >= 0.75) {
      persona = { title: '全勤长跑派', icon: '⚡', tone: '#4dffb8', reason: (streakDays >= 21 ? '最长连续 ' + streakDays + ' 天' : '出勤率 ' + fmtPct(activePct)) };
    } else if (topShare >= 0.5) {
      persona = { title: '单核极致派', icon: '◆', tone: '#b388ff', reason: '主力应用占 ' + fmtPct(topShare, 0) };
    } else if (T.app_count >= 6) {
      persona = { title: '多线指挥官', icon: '✦', tone: '#ff8ec6', reason: '横跨 ' + T.app_count + ' 个应用' };
    } else {
      persona = { title: '稳定创作派', icon: '✧', tone: '#ffc45c', reason: '全年 ' + T.active_days + ' 天有产出' };
    }
    var tags = [];
    if (T.cache_hit_rate != null && T.cache_hit_rate >= 0.85 && persona.title !== '缓存复用大师') tags.push('缓存复用高手');
    if ((streakDays >= 21 || activePct >= 0.75) && persona.title !== '全勤长跑派') tags.push('长跑全勤');
    if (streakDays >= 50) tags.push('百日磨一剑');
    persona.tags = tags.slice(0, 2);
    M.persona = persona;
  }

  function defaultUI() {
    return {
      structScale: 'share',
      structHover: -1,
      calMetric: 'tokens',
      monthSelected: null,
      appsSort: 'tokens',
      appsExpanded: false,
      modelsSort: 'tokens',
      modelsQuery: '',
      expandedModel: null,
      medalTier: 'all',
      medalsExpanded: false,
      cardsExpanded: false,
      shareTheme: 'nebula',
      shareHideCost: false,
      overlay: null
    };
  }

  function modelDisplayName(rawName) {
    var s = String(rawName || '');
    if (s.indexOf('custom-local:') === 0) return s.slice('custom-local:'.length) + '（自带 Key）';
    var slash = s.lastIndexOf('/');
    if (slash >= 0 && slash < s.length - 1 && slash < 40) return s.slice(slash + 1);
    return s;
  }

  function costLabel(value, unpricedTokens, lowerFallback, short) {
    var u = unpricedTokens != null ? toNum(unpricedTokens) : (lowerFallback ? 1 : 0);
    if (u > 0 && toNum(value) <= 0) return short ? '未计价' : '未计价';
    return fmtCost(value, { lower: u > 0 });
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
      '<div class="tr"><span>活跃天数</span><b>' + esc(m.active_days) + ' 天</b></div>' +
      (m.images > 0 ? '<div class="tr"><span>生图</span><b>' + esc(fmtInt(m.images)) + ' 张</b></div>' : '');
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

  function segButtons(group, options, current) {
    return '<div class="seg" role="group" aria-label="视图切换">' + options.map(function (o) {
      var on = o.v === current;
      return '<button type="button" class="seg-btn' + (on ? ' on' : '') + '" data-seg-group="' + esc(group) + '" data-seg-val="' + esc(o.v) + '" aria-pressed="' + (on ? 'true' : 'false') + '">' + esc(o.label) + '</button>';
    }).join('') + '</div>';
  }

  function secHead(index, eyebrow, title, desc, rightHTML) {
    return '<div class="sec-head reveal">' +
      '<div class="sec-index">' + esc(index) + '</div>' +
      '<div class="sec-head-text">' +
        '<div class="eyebrow">' + esc(eyebrow) + '</div>' +
        '<h2>' + esc(title) + '</h2>' +
        (desc ? '<p id="sec-desc-' + esc(index) + '">' + esc(desc) + '</p>' : '') +
      '</div>' +
      (rightHTML ? '<div class="sec-head-right">' + rightHTML + '</div>' : '') +
    '</div>';
  }

  var ICON_CHEV_L = '<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M14.5 5.5 8 12l6.5 6.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  var ICON_CHEV_R = '<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M9.5 5.5 16 12l-6.5 6.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  var ICON_GRID = '<svg viewBox="0 0 24 24" width="14" height="14" aria-hidden="true"><rect x="4" y="4" width="6.5" height="6.5" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.8"/><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.8"/><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.8"/><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.8"/></svg>';

  function pageHead(idx) {
    var pg = PAGES[idx];
    var yr = STATE.data && STATE.data.year ? STATE.data.year : 2026;
    return '<div class="page-head">' +
      '<div class="ph-brand"><span class="ph-mark">' + logoIconSVG('ph-logo') + '</span><span class="ph-name">AgentMeter</span><span class="ph-sep">/</span><span class="ph-sub">' + esc(yr) + ' 年度星图</span></div>' +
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
    if (M.scope) bits.push(scopeCn(M.scope));
    return '<footer class="page-foot">' +
      '<span class="pf-brand">AGENTMETER · ' + esc(M.year || 2026) + '</span>' +
      '<span class="pf-mid">' + esc(bits.join(' · ')) + '</span>' +
      '<span class="pf-hint">' + (idx === PAGES.length - 1 ? 'END OF REPORT' : '↑ ↓ / 滚轮翻页') + '</span>' +
    '</footer></div></section>';
  }

  var RAIL_LABELS = ['封面', '结构', '月度', '热力', '应用', '模型', '奖章', '卡牌', '分享'];

  function pagerHTML() {
    var dots = PAGES.map(function (p, i) {
      return '<button type="button" class="pager-dot" data-goto="' + i + '" aria-label="第 ' + (i + 1) + ' 页 · ' + esc(p.label) + '" title="' + esc(p.label) + '"><i></i></button>';
    }).join('');
    return '<nav class="pager" id="pager" aria-label="报告翻页">' +
      '<button type="button" class="pager-btn" id="pager-prev" aria-label="上一页" title="上一页（↑）">' + ICON_CHEV_L + '</button>' +
      '<div class="pager-mid">' +
        '<button type="button" class="pager-cur-label" id="pager-cur-label" data-open-directory="1" title="打开章节目录"><span id="pager-chapter-name">封面</span><small id="pager-chapter-code">PROLOGUE</small></button>' +
        '<div class="pager-dots" id="pager-dots">' + dots + '</div>' +
        '<div class="pager-count"><b id="pager-cur">01</b><span class="of">/</span><span id="pager-total">' + pad2(PAGES.length) + '</span></div>' +
      '</div>' +
      '<button type="button" class="pager-btn" id="pager-next" aria-label="下一页" title="下一页（↓）">' + ICON_CHEV_R + '</button>' +
      '<span class="pager-sep" aria-hidden="true"></span>' +
      '<button type="button" class="pager-dir-btn" data-open-directory="1" aria-label="章节目录" title="章节目录（G）">' + ICON_GRID + '<span>目录</span></button>' +
    '</nav>';
  }

  function chapterRailHTML() {
    var items = PAGES.map(function (p, i) {
      return '<button type="button" class="rail-item" data-goto="' + i + '" aria-label="跳转到 ' + esc(p.label) + '">' +
        '<span class="ri-dot"></span><span class="ri-label">' + esc(RAIL_LABELS[i] || p.label) + '</span><span class="ri-num">' + pad2(i + 1) + '</span>' +
      '</button>';
    }).join('');
    return '<aside class="chapter-rail" id="chapter-rail" aria-label="章节快速导航"><div class="rail-cap">INDEX</div>' + items + '</aside>';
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

    var cards = [
      {
        accent: '#22e8ff', label: '总 Token', glyph: '◈', attrs: 'data-count="' + T.tokens + '" data-fmt="tokens"',
        sub: avgDay > 0 ? '活跃日均 ' + esc(fmtTokens(avgDay)) : '全年 Token 消耗', tag: '规模'
      },
      {
        accent: '#8b6cff', label: '请求数', glyph: '↗', attrs: 'data-count="' + T.requests + '" data-fmt="int"',
        sub: perReq > 0 ? '均次 ' + esc(fmtTokens(perReq)) + ' Token' : '全年调用次数', tag: '频次'
      },
      {
        accent: '#ffc45c', label: '估算费用', glyph: '¥', attrs: 'data-count="' + T.cost_cny + '" data-fmt="cost"' + (T.cost_is_lower_bound ? ' data-lower="1"' : ''),
        sub: T.cost_is_lower_bound ? '基础价估算 · 含未计价下界' : '按模型基础价估算', tag: '等价'
      },
      {
        accent: '#ff5fb0', label: '活跃天数', glyph: '✦', attrs: 'data-count="' + T.active_days + '" data-fmt="int" data-suffix=" / ' + T.days_in_year + '"',
        sub: '全年出勤率 ' + esc(fmtPct(activePct)), tag: '坚持'
      }
    ];
    var statsHTML = cards.map(function (c, i) {
      return '<div class="stat-card hero-stat tilt reveal" style="--accent:' + c.accent + ';--d:' + (0.22 + i * 0.06).toFixed(2) + 's">' +
        '<div class="stat-label"><span class="stat-glyph">' + esc(c.glyph) + '</span><span>' + esc(c.label) + '</span><span class="stat-tag">' + esc(c.tag) + '</span></div>' +
        '<div class="stat-value" ' + c.attrs + '>0</div>' +
        '<div class="stat-sub">' + c.sub + '</div>' +
      '</div>';
    }).join('');

    var hlMonth = P.best_month && P.best_month.tokens > 0
      ? esc(monthCn(P.best_month.month)) + '<small>' + esc(fmtTokens(P.best_month.tokens)) + '</small>' : '—';
    var topApp = M.by_app.length ? esc(M.by_app[0].name) + '<small>占比 ' + esc(fmtPct(M.by_app[0].share)) + '</small>' : '—';
    var medalsN = M.collection.medals.length;
    var cardsN = cardsCollectedOf(M.collection);
    var persona = M.persona || { title: '年度创造者', icon: '✦', reason: '' };

    return pageOpen(0) +
      '<div class="hero">' +
        '<div class="hero-css-orb" aria-hidden="true"><i class="o1"></i><i class="o2"></i><i class="o3"></i></div>' +
        '<div class="hero-col hero-left">' +
          '<div class="hero-brand reveal" style="--d:.02s">' + logoLockupSVG('hero-lockup') + '</div>' +
          '<div class="eyebrow hero-eyebrow reveal" style="--d:.04s"><span class="pulse-dot"></span>' + M.year + ' ANNUAL STAR MAP</div>' +
          '<div class="hero-year-wrap reveal" style="--d:.06s">' +
            '<div class="hero-astro" aria-hidden="true"><i class="ha-ring ha-r1"></i><i class="ha-ring ha-r2"></i><i class="ha-sat"></i></div>' +
            '<div class="hero-year" aria-label="' + M.year + '">' +
              '<span class="y-extrude" aria-hidden="true">' + M.year + '</span>' +
              '<span class="y-face">' + M.year + '</span>' +
              '<span class="y-shine" aria-hidden="true">' + M.year + '</span>' +
            '</div>' +
            '<div class="hero-year-glow" aria-hidden="true"></div>' +
          '</div>' +
          '<h1 class="hero-title reveal" style="--d:.12s">年度 Agent 用量报告</h1>' +
          '<div class="persona-ribbon reveal" style="--d:.15s;--p-tone:' + persona.tone + '">' +
            '<span class="pr-icon">' + esc(persona.icon) + '</span><span class="pr-label">年度称号</span><b>' + esc(persona.title) + '</b>' +
            '<span class="pr-reason">' + esc(persona.reason) + '</span>' +
            (persona.tags && persona.tags.length ? '<span class="pr-tags">' + persona.tags.map(esc).join(' · ') + '</span>' : '') +
          '</div>' +
          '<p class="hero-sub reveal" style="--d:.18s">' + subHTML + '</p>' +
          '<div class="hero-actions reveal" style="--d:.46s">' +
            '<button type="button" class="btn btn-primary btn-lg" data-goto="1"><span class="btn-ico">✦</span>开始翻阅报告</button>' +
            '<button type="button" class="btn btn-ghost btn-lg" data-goto="' + (PAGES.length - 1) + '"><span class="btn-ico">▣</span>生成竖版分享卡</button>' +
          '</div>' +
        '</div>' +
        '<div class="hero-col hero-right">' +
          '<div class="hero-stats">' + statsHTML + '</div>' +
          '<div class="hero-highlights reveal" style="--d:.38s">' +
            '<button type="button" class="hl-item" data-goto="2"><span class="hl-top"><span class="hl-k">峰值月份</span><span class="hl-go">月度轨迹 →</span></span><span class="hl-v">' + hlMonth + '</span></button>' +
            '<button type="button" class="hl-item" data-goto="4"><span class="hl-top"><span class="hl-k">头号主力</span><span class="hl-go">应用排行 →</span></span><span class="hl-v">' + topApp + '</span></button>' +
            '<button type="button" class="hl-item" data-goto="6"><span class="hl-top"><span class="hl-k">年度收藏</span><span class="hl-go">收集册 →</span></span><span class="hl-v">' + medalsN + '<small>枚奖章 · </small>' + cardsN + '<small>张卡牌</small></span></button>' +
          '</div>' +
        '</div>' +
      '</div>' +
    pageFoot(0);
  }

  function structureData(M) {
    var T = M.totals;
    var comps = [
      { name: '缓存读取', val: T.cache_read, color: '#22e8ff', note: '' },
      { name: '缓存写入', val: T.cache_write, color: '#7c6bff', note: '' },
      { name: '全新输入', val: T.fresh_input, color: '#4dffb8', note: '' },
      { name: '输出', val: T.output, color: '#ffc45c', note: '' },
      { name: '推理', val: T.reasoning, color: '#ff5fb0', note: '' }
    ];
    if (T.unclassified > 0) comps.push({ name: '未分类', val: T.unclassified, color: '#8a97bd', note: '仅日总量' });
    var positive = comps.filter(function (c) { return c.val > 0; });
    var compSum = positive.reduce(function (s, c) { return s + c.val; }, 0);
    return { comps: comps, positive: positive, denom: compSum > 0 ? compSum : (T.tokens > 0 ? T.tokens : 1) };
  }

  function donutSVG(sd, activeIdx) {
    var acc = 0;
    var circles = sd.positive.map(function (c, i) {
      var pct = (c.val / sd.denom) * 100;
      var gap = pct > 1.2 ? 0.45 : (pct > 0.3 ? 0.15 : 0);
      var draw = Math.max(pct - gap, 0.18);
      var el = '<circle class="donut-seg' + (activeIdx >= 0 && activeIdx !== i ? ' dim' : '') + (activeIdx === i ? ' on' : '') + '" cx="110" cy="110" r="86" pathLength="100" fill="none" stroke="' + c.color + '" stroke-width="' + (activeIdx === i ? 25 : 22) + '" stroke-dasharray="' + draw.toFixed(3) + ' 100" stroke-dashoffset="' + (-acc).toFixed(3) + '" data-comp-idx="' + i + '" transform="rotate(-90 110 110)" style="--seg-color:' + c.color + '"><title>' + esc(c.name) + ' ' + esc(fmtTokens(c.val)) + '</title></circle>';
      acc += pct;
      return el;
    }).join('');
    return '<svg class="donut-svg" viewBox="0 0 220 220" role="img" aria-label="Token 构成环形图">' +
      '<circle cx="110" cy="110" r="86" fill="none" stroke="rgba(110,150,230,0.09)" stroke-width="22"></circle>' + circles + '</svg>';
  }

  function structureDynamicHTML(M) {
    var T = M.totals;
    var sd = structureData(M);
    var ui = STATE.ui;
    var active = ui.structHover >= 0 && ui.structHover < sd.positive.length ? ui.structHover : -1;
    var centerVal = active >= 0 ? fmtTokens(sd.positive[active].val) : fmtTokens(T.tokens);
    var centerCap = active >= 0 ? sd.positive[active].name + ' · ' + fmtPct(sd.positive[active].val / sd.denom) : '全年总 Token';

    var maxVal = sd.positive.reduce(function (m, c) { return Math.max(m, c.val); }, 0) || 1;
    var barsHTML = sd.comps.map(function (c, i) {
      var pIdx = sd.positive.indexOf(c);
      var share = c.val / sd.denom;
      var w = 0;
      if (c.val > 0) {
        if (ui.structScale === 'sqrt') {
          w = Math.max(Math.sqrt(c.val / maxVal) * 100, 2.5);
        } else {
          w = Math.min(100, Math.max(share * 100, 1.2));
        }
      }
      var hi = (pIdx >= 0 && active === pIdx) ? ' hi' : '';
      return '<div class="cbar cb-item' + hi + '" style="--c:' + c.color + '"' + (pIdx >= 0 ? ' data-hover-comp="' + pIdx + '"' : '') + '>' +
        '<div class="cbar-top">' +
          '<span class="cbar-name"><i class="dot"></i>' + esc(c.name) + (c.note ? '<small class="cbar-note">' + esc(c.note) + '</small>' : '') + '</span>' +
          '<span class="cbar-val">' + esc(fmtTokens(c.val)) + '<em>' + esc(share > 0 && share < 0.0005 ? '<0.1%' : fmtPct(share)) + '</em></span>' +
        '</div>' +
        '<div class="cbar-track"><i class="cb-fill" style="--w:' + w.toFixed(2) + '%;--d:' + (0.06 + i * 0.05).toFixed(2) + 's"></i></div>' +
      '</div>';
    }).join('');

    var nonCache = Math.max(0, T.tokens - T.cache_read - T.cache_write);
    var nonCachePct = T.tokens > 0 ? nonCache / T.tokens : 0;
    var per1M = T.tokens > 0 ? T.cost_cny / (T.tokens / 1e6) : 0;

    return '<div class="card compose-card tilt reveal" style="--d:.04s">' +
        '<div class="compose-donut">' +
          '<div class="donut-wrap">' +
            '<div class="donut-halo" aria-hidden="true"></div>' +
            donutSVG(sd, active) +
            '<div class="donut-hole">' +
              '<div class="donut-total" id="donut-center-val">' + esc(centerVal) + '</div>' +
              '<div class="donut-cap" id="donut-center-cap">' + esc(centerCap) + '</div>' +
            '</div>' +
          '</div>' +
          '<p class="donut-hint">悬停环段或右侧条目聚焦单项</p>' +
        '</div>' +
        '<div class="compose-right">' +
          '<div class="compose-bars">' + barsHTML + '</div>' +
          '<div class="compose-foot-strip">' +
            '<span><i class="dot dot-mint"></i>非缓存 Token（未命中缓存的部分）<b>' + esc(fmtTokens(nonCache)) + '</b><em>' + esc(fmtPct(nonCachePct)) + '</em></span>' +
            '<span class="sep-v"></span>' +
            '<span>每百万 Token 估算<b>' + esc(fmtCost(per1M, { lower: T.cost_is_lower_bound })) + '</b></span>' +
          '</div>' +
        '</div>' +
      '</div>';
  }

  function structureMinisHTML(M) {
    var T = M.totals, lower = T.cost_is_lower_bound;
    var minis = [];
    if (T.cache_hit_rate != null) {
      minis.push({ accent: '#22e8ff', label: '缓存命中率', val: fmtPct(T.cache_hit_rate), w: clamp01(T.cache_hit_rate) * 100, sub: '缓存读 ÷ 输入侧 Token' });
    }
    if (M.peaks.avg_tokens_per_active_day > 0) {
      minis.push({ accent: '#8b6cff', label: '平均每活跃日', val: fmtTokens(M.peaks.avg_tokens_per_active_day), gauge: null, sub: '估算 ' + fmtCost(M.peaks.avg_cost_per_active_day, { lower: lower }) + ' / 活跃日' });
    }
    if (T.requests > 0) {
      minis.push({ accent: '#4dffb8', label: '平均每次请求', val: fmtTokens(T.tokens / T.requests), sub: '全年 ' + fmtInt(T.requests) + ' 次调用' });
    }
    minis.push({ accent: '#ff5fb0', label: '应用与模型', val: T.app_count + '<span class="dim"> 应用</span> · ' + T.model_count + '<span class="dim"> 模型</span>', raw: true, sub: '覆盖 ' + T.device_count + ' 台设备' });
    while (minis.length < 4) {
      minis.push({ accent: '#7c6bff', label: '统计设备', val: T.device_count + '<span class="dim"> 台</span>', raw: true, sub: '本地与已同步设备合并口径' });
    }
    return '<div class="mini-grid">' + minis.slice(0, 4).map(function (m, i) {
      return '<div class="mini-card stat-card tilt reveal" style="--accent:' + m.accent + ';--d:' + (0.05 + i * 0.05).toFixed(2) + 's">' +
        '<div class="stat-label"><i class="dot"></i>' + esc(m.label) + '</div>' +
        '<div class="stat-value">' + (m.raw ? m.val : esc(m.val)) + '</div>' +
        (m.w != null ? '<div class="gauge" style="--w:' + m.w.toFixed(1) + '%"><i></i></div>' : '') +
        '<div class="stat-sub">' + esc(m.sub) + '</div>' +
      '</div>';
    }).join('') + '</div>';
  }

  function fmtImageCost(IS) {
    return IS && IS.cost_cny != null && isFinite(IS.cost_cny) ? fmtCost(IS.cost_cny) : '—';
  }

  function imagePanelHTML(M) {
    var IS = M.image_stats || { count: 0, cost_cny: null, days: 0, avg_per_active_day: 0, best_day: null, monthly: [] };
    var count = Math.max(0, Math.round(toNum(IS.count)));
    if (count <= 0) {
      return '<div class="card image-panel is-zero reveal" style="--accent:#ff9a5c;--d:.1s" data-testid="image-panel">' +
        '<div class="ip-zero-row">' +
          '<span class="ip-ico">❖</span><span class="ip-zero-title">年度生图</span>' +
          '<b class="ip-zero-num">0 <small>张</small></b>' +
          '<span class="ip-zero-note">今年还没有生图记录 · 本机生图估算 ' + esc(fmtImageCost(IS)) + '</span>' +
        '</div>' +
      '</div>';
    }
    var monthly = Array.isArray(IS.monthly) ? IS.monthly : [];
    var maxImg = 1;
    monthly.forEach(function (m) { if (m && m.images > maxImg) maxImg = m.images; });
    var barsHTML = '', axisHTML = '';
    for (var i = 1; i <= 12; i++) {
      var key = M.year + '-' + pad2(i);
      var found = null;
      monthly.forEach(function (m) { if (m && m.month === key) found = m; });
      var v = found ? Math.max(0, toNum(found.images)) : 0;
      var h = v > 0 ? Math.max(8, (v / maxImg) * 100) : 0;
      barsHTML += '<div class="ip-bar-col" data-img-month="' + key + '" data-img-count="' + Math.round(v) + '" aria-label="' + esc(monthCn(key) + ' 生图 ' + fmtInt(v) + ' 张') + '">' +
        '<i class="ip-bar" style="height:' + h.toFixed(2) + '%"></i></div>';
      axisHTML += '<span>' + i + '月</span>';
    }
    var bdHTML = IS.best_day && IS.best_day.date
      ? esc(mdShort(IS.best_day.date)) + ' <em>' + esc(fmtInt(IS.best_day.images)) + ' 张</em>'
      : '—';
    var daysLine = esc(fmtInt(IS.days)) + ' 天 <em>日均 ' + esc(toNum(IS.avg_per_active_day).toFixed(2)) + '</em>';
    return '<div class="card image-panel reveal" style="--accent:#ff9a5c;--d:.1s" data-testid="image-panel">' +
      '<div class="ip-head">' +
        '<div class="ip-title"><span class="ip-ico">❖</span><h3>年度图片生成</h3></div>' +
        '<span class="ip-tag">Agent 生图统计</span>' +
      '</div>' +
      '<div class="ip-main">' +
        '<div class="ip-count-block">' +
          '<div class="ip-count" data-testid="image-count">' + fmtInt(count) + '<span class="ip-unit">张</span></div>' +
          '<div class="ip-count-sub">年度累计生成</div>' +
        '</div>' +
        '<div class="ip-cost-block">' +
          '<small>估算生图费用</small>' +
          '<b data-testid="image-cost">' + esc(fmtImageCost(IS)) + '</b>' +
          '<span class="ip-cost-note">本机 Codex 生图估算</span>' +
        '</div>' +
      '</div>' +
      '<div class="ip-subrow">' +
        '<div class="ip-subitem"><small>最高产一天</small><b>' + bdHTML + '</b></div>' +
        '<div class="ip-subitem"><small>生图天数 · 活跃日均</small><b>' + daysLine + '</b></div>' +
      '</div>' +
      '<div class="ip-chart-wrap">' +
        '<div class="ip-bars">' + barsHTML + '</div>' +
        '<div class="ip-axis">' + axisHTML + '</div>' +
      '</div>' +
    '</div>';
  }

  function structureHTML(M) {
    return pageOpen(1) +
      secHead('01', '总量与结构', 'Token 都流向了哪里', '拆解输入、输出与缓存复用；右侧汇总年度图片生成产出与本机估算费用。', segButtons('structScale', [{ v: 'share', label: '真实占比' }, { v: 'sqrt', label: '均衡对比' }], STATE.ui.structScale)) +
      '<div class="page-body structure-body">' +
        '<div class="structure-grid">' +
          '<div id="structure-dynamic" class="structure-left">' + structureDynamicHTML(M) + '</div>' +
          '<div class="structure-right">' + imagePanelHTML(M) + structureMinisHTML(M) + '</div>' +
        '</div>' +
      '</div>' +
    pageFoot(1);
  }

  var CAL_METRICS = {
    tokens: { label: 'Token', get: function (d) { return d.tokens; } },
    cost_cny: { label: '估算费用', get: function (d) { return d.cost_cny; } },
    requests: { label: '请求数', get: function (d) { return d.requests; } },
    images: { label: '生图', get: function (d) { return d.images; } }
  };

  function calMetricValueText(key, v) {
    if (key === 'cost_cny') return fmtCost(v, { lower: STATE.data.totals.cost_is_lower_bound });
    if (key === 'requests') return fmtInt(v) + ' 次';
    if (key === 'images') return fmtInt(v) + ' 张';
    return fmtTokens(v) + ' Token';
  }

  function buildCalHTML(M, metricKey) {
    var metric = CAL_METRICS[metricKey] || CAL_METRICS.tokens;
    var metricKeySafe = CAL_METRICS[metricKey] ? metricKey : 'tokens';
    var year = M.year;
    var dayMap = {};
    M.daily.forEach(function (d) { dayMap[d.date] = d; });
    var vals = M.daily.map(function (d) { return metric.get(d); }).filter(function (v) { return v > 0; }).sort(function (a, b) { return a - b; });
    function q(p) { return vals.length ? vals[Math.min(vals.length - 1, Math.floor((vals.length - 1) * p))] : 0; }
    var t1 = q(0.20), t2 = q(0.50), t3 = q(0.80);
    var maxV = vals.length ? vals[vals.length - 1] : 0;
    function level(v) {
      if (v <= 0) return 0;
      if (vals.length < 4) return Math.min(4, 1 + Math.floor((v / (maxV || 1)) * 3.99));
      if (v <= t1) return 1;
      if (v <= t2) return 2;
      if (v <= t3) return 3;
      return 4;
    }
    var start = new Date(Date.UTC(year, 0, 1));
    var lead = (start.getUTCDay() + 6) % 7;
    var leap = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
    var daysInYear = leap ? 366 : 365;
    var through = /^\d{4}-\d{2}-\d{2}$/.test(M.through_day) ? M.through_day : '';
    var cells = [];
    var monthStarts = {};
    var i;
    for (i = 0; i < lead; i++) cells.push('<span class="cal-cell future cal-pad" aria-hidden="true" style="visibility:hidden"></span>');
    for (i = 0; i < daysInYear; i++) {
      var d = new Date(Date.UTC(year, 0, 1 + i));
      var iso = d.toISOString().slice(0, 10);
      if (d.getUTCDate() === 1) monthStarts[d.getUTCMonth()] = Math.floor((lead + i) / 7) + 1;
      var rec = dayMap[iso];
      var v = rec ? metric.get(rec) : 0;
      var future = through && iso > through;
      if (future) {
        cells.push('<span class="cal-cell future" data-date="' + iso + '"></span>');
      } else {
        var peakCls = maxV > 0 && v >= maxV ? ' is-peak' : '';
        cells.push('<span class="cal-cell lv' + level(v) + peakCls + '" data-date="' + iso + '" data-tokens="' + (rec ? rec.tokens : 0) + '" data-cost="' + (rec ? rec.cost_cny : 0) + '" data-req="' + (rec ? rec.requests : 0) + '" data-img="' + (rec ? rec.images : 0) + '"></span>');
      }
    }
    var weeks = Math.ceil((lead + daysInYear) / 7);
    for (i = 0; i < weeks * 7 - (lead + daysInYear); i++) cells.push('<span class="cal-cell future" aria-hidden="true" style="visibility:hidden"></span>');

    var monthsHtml = '';
    for (i = 0; i < 12; i++) {
      if (!monthStarts[i]) continue;
      monthsHtml += '<span class="cal-month" style="grid-column:' + monthStarts[i] + ' / span 2">' + (i + 1) + '月</span>';
    }
    var activeDays = M.daily.filter(function (d) { return metric.get(d) > 0; }).length;
    return '<div class="card cal-card reveal" style="--d:.05s">' +
        '<div class="card-head cal-card-head">' +
          '<div><h3>' + year + ' 全年日历 · 按「' + esc(metric.label) + '」着色</h3><p class="card-note">共 ' + activeDays + ' 天有该项记录 · 白圈为全年峰值日 · 悬停查看当天完整明细</p></div>' +
          '<div class="cal-legend"><span>少</span><i class="lv0"></i><i class="lv1"></i><i class="lv2"></i><i class="lv3"></i><i class="lv4"></i><span>多</span><i class="peak-demo"></i><span>峰值</span></div>' +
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
      '</div>';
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
    return peakCard({ accent: accent, label: label, delay: delay, value: '—', sub: sub || '暂无记录', dim: '今年的用量数据里还没有这一项' });
  }

  function monthRangeISO(key) {
    var m = /^(\d{4})-(\d{2})$/.exec(String(key || ''));
    if (!m) return [];
    var y = +m[1], mo = +m[2];
    var days = new Date(Date.UTC(y, mo, 0)).getUTCDate();
    var out = [];
    for (var i = 1; i <= days; i++) out.push(y + '-' + pad2(mo) + '-' + pad2(i));
    return out;
  }

  function monthInspectorHTML(M, idx) {
    idx = Math.max(0, Math.min(11, Math.round(toNum(idx))));
    var m = M.monthly[idx];
    var prev = idx > 0 ? M.monthly[idx - 1] : null;
    var momHTML = '<span class="mom-pill flat">年初首月</span>';
    if (prev) {
      if (m.tokens > 0 && prev.tokens > 0) {
        var diff = (m.tokens - prev.tokens) / prev.tokens;
        var cls = diff >= 0 ? 'up' : 'down';
        momHTML = '<span class="mom-pill ' + cls + '">' + (diff >= 0 ? '环比 ↑ +' : '环比 ↓ ') + esc(fmtPct(Math.abs(diff))) + '</span>';
      } else if (m.tokens > 0 && prev.tokens === 0) {
        momHTML = '<span class="mom-pill up">较上月新开启</span>';
      } else if (m.tokens === 0 && prev.tokens > 0) {
        momHTML = '<span class="mom-pill down">本月暂无记录</span>';
      } else {
        momHTML = '<span class="mom-pill flat">连续未记录</span>';
      }
    }
    var yearShare = M.totals.tokens > 0 ? m.tokens / M.totals.tokens : 0;
    var dayMap = {};
    M.daily.forEach(function (d) { if (d.date.slice(0, 7) === m.month) dayMap[d.date] = d; });
    var days = monthRangeISO(m.month);
    var maxDayTok = 1;
    days.forEach(function (iso) { var r = dayMap[iso]; if (r && r.tokens > maxDayTok) maxDayTok = r.tokens; });
    var bars = days.map(function (iso) {
      var r = dayMap[iso];
      var tok = r ? r.tokens : 0;
      var h = tok > 0 ? Math.max(14, (tok / maxDayTok) * 100) : 3;
      return '<span class="mid-bar lv-' + (tok > 0 ? 'on' : 'off') + (tok >= maxDayTok && tok > 0 ? ' peak' : '') + '" style="height:' + h.toFixed(1) + '%" data-date="' + iso + '" data-tokens="' + tok + '" data-cost="' + (r ? r.cost_cny : 0) + '" data-req="' + (r ? r.requests : 0) + '" data-img="' + (r ? r.images : 0) + '"></span>';
    }).join('');
    var activeRate = M.totals.active_days > 0 ? '' : '';
    return '<div class="mi-left">' +
        '<div class="mi-title-line"><b>' + esc(monthCn(m.month)) + '</b>' + momHTML + '</div>' +
        '<div class="mi-sub">占全年 ' + esc(fmtPct(yearShare)) + ' · 点击查看或悬停上方柱体切换月份</div>' +
      '</div>' +
      '<div class="mi-spark-wrap">' +
        '<div class="mi-spark">' + bars + '</div>' +
        '<div class="mi-spark-axis"><span>1 日</span><span>' + (days.length > 15 ? '15 日' : '') + '</span><span>' + days.length + ' 日</span></div>' +
      '</div>' +
      '<div class="mi-nums">' +
        '<div><small>当月 Token</small><b>' + esc(fmtTokens(m.tokens)) + '</b></div>' +
        '<div><small>估算费用</small><b>' + esc(fmtCost(m.cost_cny, { lower: M.totals.cost_is_lower_bound })) + '</b></div>' +
        '<div><small>活跃天数</small><b>' + esc(m.active_days) + '<em> 天</em></b></div>' +
      '</div>';
  }

  function monthlyHTML(M) {
    var P = M.peaks, T = M.totals;
    var bm = P.best_month;
    var sel = STATE.ui.monthSelected;
    if (sel == null) {
      sel = 0;
      if (bm && bm.month) {
        M.monthly.forEach(function (m, i) { if (m.month === bm.month) sel = i; });
      } else {
        var bestT = -1;
        M.monthly.forEach(function (m, i) { if (m.tokens > bestT) { bestT = m.tokens; sel = i; } });
      }
      STATE.ui.monthSelected = sel;
    }
    var badge = bm && bm.tokens > 0 && bm.month
      ? '<div class="month-peak-badge">峰值月 <b>' + esc(monthCn(bm.month)) + '</b> · ' + esc(fmtTokens(bm.tokens)) + '</div>' : '';
    var costBadge = P.best_cost_day && P.best_cost_day.date
      ? '<div class="month-peak-badge amber">最贵一天 <b>' + esc(mdShort(P.best_cost_day.date)) + '</b> · ' + esc(fmtCost(P.best_cost_day.cost_cny, { lower: T.cost_is_lower_bound })) + '</div>' : '';

    var monthsCard = '<div class="card months-card reveal" id="months-card">' +
      '<div class="card-head months-head">' +
        '<div><h3>逐月 Token 星柱</h3><p class="card-note">柱高与顶部数值 = 当月 Token 总量 · 点击柱体或月份查看当月每日节奏</p></div>' +
        '<div class="months-badges">' + badge + costBadge + '</div>' +
      '</div>' +
      '<div class="months-stage" id="months-stage">' +
        '<canvas id="month-canvas" aria-label="逐月 Token 3D 柱状图"></canvas>' +
        '<div class="months-values" id="months-values" aria-hidden="true"></div>' +
        '<div class="months-fallback" id="months-fallback" hidden></div>' +
      '</div>' +
      '<div class="months-labels" id="months-labels"></div>' +
    '</div>';

    return pageOpen(2) +
      secHead('02', '时间轨迹', '12 个月，一年的长跑', '柱高看当月总量，点选月份展开当月每日分布与环比变化，看清爆发是在哪个月、哪几天发生的。') +
      '<div class="page-body">' +
        monthsCard +
        '<div class="card month-inspector reveal" id="month-inspector">' + monthInspectorHTML(M, sel) + '</div>' +
      '</div>' +
    pageFoot(2);
  }

  function calendarHTML(M) {
    var P = M.peaks, T = M.totals;
    var lower = T.cost_is_lower_bound;
    var cards = [];
    if (P.best_day && P.best_day.date) {
      cards.push(peakCard({
        accent: '#22e8ff', label: '最卷一天', delay: 0.04,
        value: mdShortHTML(P.best_day.date),
        sub: esc(fmtTokens(P.best_day.tokens)) + ' Token',
        dim: (P.best_day.requests > 0 ? esc(fmtInt(P.best_day.requests)) + ' 次调用 · ' : '') + '估算 ' + esc(fmtCost(P.best_day.cost_cny, { lower: lower }))
      }));
    } else {
      cards.push(emptyPeak('#22e8ff', '最卷一天', 0.04, '暂无单日峰值'));
    }
    var activePct = T.days_in_year > 0 ? clamp01(T.active_days / T.days_in_year) : 0;
    cards.push(peakCard({
      accent: '#8b6cff', label: '活跃天数', delay: 0.08,
      value: esc(T.active_days) + '<span class="dim"> / ' + esc(T.days_in_year) + '</span>',
      sub: '全年出勤率 ' + esc(fmtPct(activePct)),
      extra: '<div class="gauge" style="--w:' + (activePct * 100).toFixed(1) + '%"><i></i></div>'
    }));
    if (P.longest_streak && P.longest_streak.days > 0) {
      var ls = P.longest_streak;
      var range = (ls.start && ls.end) ? mdShortHTML(ls.start) + '<span class="arrow">→</span>' + mdShortHTML(ls.end) : '连续 ' + ls.days + ' 天';
      cards.push(peakCard({ accent: '#4dffb8', label: '最长连续活跃', delay: 0.12, value: esc(ls.days) + ' 天', sub: range, dim: '年度最长连续纪录' }));
    } else {
      cards.push(emptyPeak('#4dffb8', '最长连续活跃', 0.12, '暂无连续记录'));
    }
    if (M.topWeekday) {
      var maxWd = M.weekday.reduce(function (m, w) { return Math.max(m, w.avg); }, 1);
      var wdBars = M.weekday.map(function (w, i) {
        var h = w.avg > 0 ? Math.max(12, (w.avg / maxWd) * 100) : 4;
        return '<span class="wd-col' + (w === M.topWeekday ? ' on' : '') + '" title="' + w.label + ' 活跃日均 ' + esc(fmtTokens(w.avg)) + '"><i style="height:' + h.toFixed(1) + '%"></i><small>' + esc(w.label.slice(1)) + '</small></span>';
      }).join('');
      cards.push(peakCard({
        accent: '#ff5fb0', label: '最卷星期（按活跃日均）', delay: 0.16,
        value: esc(M.topWeekday.label),
        sub: '活跃日均 ' + esc(fmtTokens(M.topWeekday.avg)) + ' · ' + M.topWeekday.days + ' 个' + esc(M.topWeekday.label.slice(0, 2)),
        extra: '<div class="wd-mini">' + wdBars + '</div>'
      }));
    }

    return pageOpen(3) +
      secHead('03', '时间轨迹', '全年日历热力图', '每一格是一天；切换 Token、费用、请求或生图视角，看看哪些日子真正拉满了强度。', segButtons('calMetric', [
        { v: 'tokens', label: 'Token' }, { v: 'cost_cny', label: '费用' }, { v: 'requests', label: '请求' }, { v: 'images', label: '生图' }
      ], STATE.ui.calMetric)) +
      '<div class="page-body">' +
        '<div id="cal-dynamic">' + buildCalHTML(M, STATE.ui.calMetric) + '</div>' +
        '<div class="peak-grid peak-grid-4">' + cards.join('') + '</div>' +
      '</div>' +
    pageFoot(3);
  }

  function sortedApps(M) {
    var key = STATE.ui.appsSort;
    var arr = M.by_app.slice();
    arr.sort(function (a, b) {
      return (b[key] - a[key]) || (b.tokens - a.tokens);
    });
    return arr;
  }

  function restRowHTML(a, rank) {
    var sortKey = STATE.ui.appsSort;
    var maxRef = a.tokens > 0 ? a.share : 0;
    var barW = Math.max(maxRef * 100, a.tokens > 0 ? 1.5 : 0);
    var title = a.name + ' · ' + fmtTokens(a.tokens) + ' Token · 占比 ' + fmtPct(a.share) + ' · ' + fmtInt(a.requests) + ' 次请求 · 估算 ' + fmtCost(a.cost_cny, { lower: a.unpriced && a.unpriced_tokens > 0 });
    return '<div class="rest-row" role="button" tabindex="0" data-app-detail="' + esc(a.key) + '" title="' + esc(title) + '" style="--c:' + a.color + '">' +
      '<span class="rest-no">' + pad2(rank) + '</span>' +
      '<div class="rest-main">' +
        '<div class="rest-line"><span class="rest-name">' + esc(a.name) + '</span><span class="rest-share-inline">' + esc(fmtPct(a.share)) + '</span></div>' +
        '<div class="rest-bar"><i style="--w:' + barW.toFixed(2) + '%"></i></div>' +
      '</div>' +
      '<div class="rest-right"><span class="rest-tok">' + esc(fmtTokens(a.tokens)) + '</span><span class="rest-cost">' + esc(costLabel(a.cost_cny, a.unpriced_tokens, STATE.data.totals.cost_is_lower_bound)) + '</span></div>' +
    '</div>';
  }

  function appsDynamicHTML(M) {
    var apps = sortedApps(M);
    var lower = M.totals.cost_is_lower_bound;
    if (!apps.length) return '<div class="card reveal"><div class="soft-empty"><div class="big">◇</div>暂无应用维度的数据</div></div>';
    var top = apps.slice(0, 3);
    var maxTok = top[0].tokens > 0 ? top[0].tokens : 1;
    var order = top.length >= 3 ? [top[1], top[0], top[2]] : (top.length === 2 ? [top[1], top[0]] : [top[0]]);
    var podiumCols = order.map(function (a) {
      var rank = apps.indexOf(a) + 1;
      var ratio = clamp01(a.tokens / maxTok);
      var crown = rank === 1 ? '<span class="podium-crown">♛</span>' : '';
      return '<button type="button" class="podium-col podium-btn rank-' + rank + '" data-app-detail="' + esc(a.key) + '" style="--c:' + a.color + ';--r:' + ratio.toFixed(3) + ';--d:' + (rank * 0.08).toFixed(2) + 's" title="查看 ' + esc(a.name) + ' 详情">' +
        '<div class="podium-meta">' +
          '<div class="podium-rank">' + crown + 'NO.' + rank + '</div>' +
          '<div class="podium-name">' + esc(a.name) + '</div>' +
          '<div class="podium-tok">' + esc(fmtTokens(a.tokens)) + '</div>' +
          '<div class="podium-share">' + esc(fmtPct(a.share)) + ' · ' + esc(costLabel(a.cost_cny, a.unpriced_tokens, lower, true)) + '</div>' +
        '</div>' +
        '<div class="podium-block"><span class="pb-num">' + pad2(rank) + '</span></div>' +
      '</button>';
    }).join('');

    var rest = apps.slice(3);
    var restHTML = '';
    if (rest.length) {
      var expanded = STATE.ui.appsExpanded;
      var shown = expanded ? rest : rest.slice(0, 8);
      var grid = '<div class="rest-grid">' + shown.map(function (a, k) {
        return restRowHTML(a, apps.indexOf(a) + 1);
      }).join('') + '</div>';
      if (expanded && rest.length > 8) grid = '<div class="rest-scroll">' + grid + '</div>';
      var btnHTML = '';
      if (rest.length > 8) {
        btnHTML = '<button type="button" class="rest-toggle" data-action="apps-toggle-expand">' +
          (expanded ? '收起列表，仅看前 8 个 ▴' : '展开全部 ' + rest.length + ' 个其余应用（列表内滚动）▾') + '</button>';
      }
      restHTML = '<div class="card rest-card reveal" style="--d:.08s">' +
        '<div class="rest-head"><span class="rank-sub">其余应用 · TOP ' + (apps.length - 1) + '</span><span class="rest-count">显示 ' + shown.length + ' / ' + rest.length + ' 个 · 点条目看详情</span></div>' +
        grid + btnHTML +
      '</div>';
    }
    return '<div class="card podium-card reveal" style="--d:.04s">' +
        '<div class="podium-head-note"><span>TOP 3 领奖台</span><span>柱高与排序均基于当前所选维度 · 点击查看应用详情</span></div>' +
        '<div class="podium">' + podiumCols + '</div>' +
      '</div>' + restHTML;
  }

  function appsHTML(M) {
    var head = secHead('04', '应用排行', '谁是你的主力', '按 Token、估算费用或请求频次给 Agent 应用排座次；跨设备账本已汇总。', segButtons('appsSort', [
      { v: 'tokens', label: '按 Token' }, { v: 'cost_cny', label: '按费用' }, { v: 'requests', label: '按请求' }
    ], STATE.ui.appsSort));
    return pageOpen(4) + head +
      '<div class="page-body apps-page-body">' +
        '<div id="apps-dynamic" class="apps-dynamic">' + appsDynamicHTML(M) + '</div>' +
      '</div>' +
    pageFoot(4);
  }

  function filteredModels(M) {
    var q = String(STATE.ui.modelsQuery || '').trim().toLowerCase();
    var arr = M.models_ranking.filter(function (m) {
      if (!q) return true;
      var hay = (m.key + ' ' + modelDisplayName(m.key) + ' ' + m.apps.map(function (a) { return a.name + ' ' + a.app; }).join(' ')).toLowerCase();
      return hay.indexOf(q) !== -1;
    });
    var key = STATE.ui.modelsSort;
    arr.sort(function (a, b) { return (b[key] - a[key]) || (b.tokens - a.tokens); });
    return arr;
  }

  function modelRowDetailHTML(m, lower) {
    var appRows = m.apps.map(function (a) {
      var sh = a.share_of_model != null ? a.share_of_model : (m.tokens > 0 ? a.tokens / m.tokens : 0);
      return '<div class="m-detail-app"><span class="app-chip" style="--c:' + a.color + '">' + esc(a.name) + '</span>' +
        '<span class="m-detail-bar"><i style="width:' + Math.max(clamp01(sh) * 100, 1).toFixed(1) + '%;background:' + a.color + '"></i></span>' +
        '<b>' + esc(fmtTokens(a.tokens)) + '</b><em>' + esc(fmtPct(sh)) + '</em></div>';
    }).join('');
    var perReq = m.requests > 0 ? fmtTokens(m.tokens / m.requests) : '—';
    var extraApps = m.app_count > m.apps.length ? '<span class="m-detail-more">另有 ' + (m.app_count - m.apps.length) + ' 个应用</span>' : '';
    var unpricedNote = m.unpriced_tokens > 0 ? '<span class="m-detail-warn">其中 ' + esc(fmtTokens(m.unpriced_tokens)) + ' Token 未匹配价格表</span>' : '';
    return '<div class="model-detail-box">' +
      '<div class="m-detail-apps">' + (appRows || '<span class="row-note">暂无应用拆分</span>') + extraApps + '</div>' +
      '<div class="m-detail-meta"><span>原始 ID：<b>' + esc(m.key) + '</b></span><span>平均每次：<b>' + esc(perReq) + '</b></span><span>调用次数：<b>' + esc(fmtInt(m.requests)) + '</b></span>' +
      '<span>估算费用：<b>' + esc(costLabel(m.cost_cny, m.unpriced_tokens, lower)) + '</b></span>' + unpricedNote + '</div>' +
    '</div>';
  }

  function modelsListInnerHTML(M, list) {
    var lower = M.totals.cost_is_lower_bound;
    var sortKey = STATE.ui.modelsSort;
    var topMetric = list.length && list[0][sortKey] > 0 ? list[0][sortKey] : 1;
    if (!list.length) {
      return '<div class="soft-empty model-empty">没有匹配「' + esc(STATE.ui.modelsQuery) + '」的模型，换个关键词试试。</div>';
    }
    return list.map(function (m, i) {
      var open = STATE.ui.expandedModel === m.key;
      var metricVal = m[sortKey];
      var w = Math.max((metricVal / topMetric) * 100, metricVal > 0 ? 1.2 : 0);
      var chips = m.app_count > 1
        ? '<span class="multi-app-chip" title="该模型跨 ' + m.app_count + ' 个应用使用">跨 ' + m.app_count + ' 应用</span>'
        : (m.apps.length ? '<span class="app-chip" style="--c:' + m.apps[0].color + '">' + esc(m.apps[0].name) + '</span>' : '');
      var primaryVal = sortKey === 'tokens' ? fmtTokens(m.tokens) : (sortKey === 'cost_cny' ? costLabel(m.cost_cny, m.unpriced_tokens, lower) : fmtInt(m.requests));
      var colTok = sortKey === 'requests' ? esc(fmtInt(m.requests) + ' 次') : esc(fmtTokens(m.tokens));
      var costCls = m.unpriced_tokens > 0 && m.cost_cny <= 0 ? 'rank-cost cost-unpriced' : 'rank-cost';
      var row = '<div class="rank-row model-row' + (open ? ' open' : '') + '" role="button" tabindex="0" aria-expanded="' + (open ? 'true' : 'false') + '" data-model-key="' + esc(m.key) + '" title="' + esc(m.key + '（点击展开应用拆分）') + '" style="--c:' + m.color + ';--w:' + w.toFixed(2) + '%;--d:' + (0.02 + Math.min(i, 12) * 0.02).toFixed(2) + 's">' +
        '<div class="rank-no">' + pad2(i + 1) + '</div>' +
        '<div class="rank-main">' +
          '<div class="rank-name-line"><span class="rank-caret">' + (open ? '▾' : '▸') + '</span><span class="rank-name">' + esc(modelDisplayName(m.key)) + '</span>' + chips + '<span class="row-tok-inline">' + esc(primaryVal) + '</span></div>' +
          '<div class="rank-bar model-bar"><i></i></div>' +
        '</div>' +
        '<div class="rank-tok">' + colTok + '</div>' +
        '<div class="rank-share">' + esc(fmtPct(m.share)) + '</div>' +
        '<div class="' + costCls + '">' + esc(sortKey === 'cost_cny' && m.unpriced_tokens > 0 && m.cost_cny <= 0 ? '未计价' : costLabel(m.cost_cny, m.unpriced_tokens, lower)) + '</div>' +
      '</div>';
      return '<div class="mrow-wrap">' + row + (open ? modelRowDetailHTML(m, lower) : '') + '</div>';
    }).join('');
  }

  function modelsHTML(M) {
    var seg = segButtons('modelsSort', [
      { v: 'tokens', label: 'Token' }, { v: 'cost_cny', label: '费用' }, { v: 'requests', label: '请求' }
    ], STATE.ui.modelsSort);
    var searchHTML = '<label class="search-wrap"><span class="search-ico">⌕</span><input type="search" id="model-search" class="search-input" placeholder="筛选模型或应用…" value="' + esc(STATE.ui.modelsQuery) + '" autocomplete="off" aria-label="筛选模型或应用"><button type="button" class="search-clear" data-action="model-search-clear" aria-label="清空搜索">×</button></label>';
    var head = secHead('05', '模型排行', '模型战力榜', '同一模型跨应用合并计算，名次按所选维度实时排序；柱长按榜首归一，占比列才是全年份额。', seg + searchHTML);
    return pageOpen(5) +
      head +
      '<div class="page-body models-page-body">' +
        '<div class="card models-card reveal" id="models-card">' +
          '<div class="models-summary" id="models-summary"></div>' +
          '<div class="rank-head"><span>#</span><span>模型 · 来源应用</span><span>' + (STATE.ui.modelsSort === 'requests' ? '调用次数' : 'Token') + '</span><span>全年占比</span><span>估算费用</span></div>' +
          '<div class="models-scroll" id="models-list-scroll"><div id="models-list-body">' + modelsListInnerHTML(M, filteredModels(M)) + '</div></div>' +
          '<div class="rank-foot" id="models-foot"></div>' +
        '</div>' +
      '</div>' +
    pageFoot(5);
  }

  function updateModelsSummaryAndFoot() {
    var M = STATE.data;
    if (!M) return;
    var list = filteredModels(M);
    var ms = M.model_summary;
    var sumEl = document.getElementById('models-summary');
    var footEl = document.getElementById('models-foot');
    var listedTok = M.models_ranking.reduce(function (s, m) { return s + m.tokens; }, 0);
    var coverPct = M.totals.tokens > 0 ? Math.min(100, (ms.listed_tokens / M.totals.tokens) * 100) : 100;
    if (sumEl) {
      var q = String(STATE.ui.modelsQuery || '').trim();
      sumEl.innerHTML = '<span class="ms-badge">' + (ms.has_full_table ? '全量模型库' : '已加载模型榜') + '</span><span>全年共 <b>' + esc(ms.total_models) + '</b> 个模型 · 当前显示 <b>' + list.length + '</b> 个</span>' +
        '<span class="ms-right">榜单明细覆盖全年 Token 的 <b>' + esc(coverPct >= 99.95 ? '100' : coverPct.toFixed(1)) + '%</b> · 点任意行展开来源应用</span>';
    }
    if (footEl) {
      var sortLabel = STATE.ui.modelsSort === 'cost_cny' ? '估算费用' : (STATE.ui.modelsSort === 'requests' ? '请求次数' : 'Token');
      var note = ms.omitted_models > 0
        ? (ms.has_full_table ? '另有 ' + ms.omitted_models + ' 个极小用量模型未展开（合计 ' + fmtTokens(ms.omitted_tokens) + ' Token）' : '当前数据源仅附部分模型明细，其余约 ' + fmtTokens(ms.omitted_tokens) + ' Token 未逐项列出')
        : '全部模型已收录 · 无截断隐藏项';
      footEl.innerHTML = '<span>当前排序：' + sortLabel + ' · 条形长按榜首归一</span><span>' + esc(note) + '</span>';
    }
    var headThird = document.querySelector('#models-card .rank-head span:nth-child(3)');
    if (headThird) headThird.textContent = STATE.ui.modelsSort === 'requests' ? '调用次数' : 'Token';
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
      '<div class="stat-sub">生涯累计 ' + C.medals_earned_total + (C.medals_total > 0 ? ' / ' + C.medals_total : '') + ' 枚</div>' +
    '</div>');
    tiles.push('<div class="stat-card tilt reveal" style="--accent:#b388ff;--d:.08s">' +
      '<div class="stat-label"><i class="dot"></i>' + M.year + ' 年度卡牌</div>' +
      '<div class="stat-value">' + cardsCollectedOf(C) + '<span class="dim"> 张</span></div>' +
      '<div class="stat-sub">' + C.cards_distinct_in_year + ' 种不同卡面</div>' +
    '</div>');
    tiles.push('<div class="stat-card tilt reveal" style="--accent:#22e8ff;--d:.12s">' +
      '<div class="stat-label"><i class="dot"></i>生涯累计 Token</div>' +
      '<div class="stat-value" data-count="' + C.stats.lifetime_tokens + '" data-fmt="tokens">0</div>' +
      '<div class="stat-sub">估算 ' + esc(fmtCost(C.stats.lifetime_cost_cny, { lower: M.totals.cost_is_lower_bound })) + ' · 活跃 ' + C.stats.active_days + ' 天</div>' +
    '</div>');
    var collPct = C.catalog_size > 0 ? clamp01(C.cards_distinct_total / C.catalog_size) : 0;
    tiles.push('<div class="stat-card tilt reveal" style="--accent:#ff5fb2;--d:.16s">' +
      '<div class="stat-label"><i class="dot"></i>图鉴点亮</div>' +
      '<div class="stat-value">' + (C.catalog_size > 0 ? esc(fmtPct(collPct, 0)) : '—') + '</div>' +
      (C.catalog_size > 0 ? '<div class="gauge" style="--w:' + (collPct * 100).toFixed(1) + '%"><i></i></div>' : '') +
      '<div class="stat-sub">' + C.cards_distinct_total + (C.catalog_size > 0 ? ' / ' + C.catalog_size : '') + ' 种已收集</div>' +
    '</div>');
    return '<div class="coll-stats">' + tiles.join('') + '</div>';
  }

  var TIER_RANK = { platinum: 4, gold: 3, silver: 2, bronze: 1 };

  function filteredMedals(M) {
    var tier = STATE.ui.medalTier || 'all';
    var arr = (M.collection.medals || []).filter(function (m) {
      return tier === 'all' || m.tier === tier;
    });
    arr.sort(function (a, b) {
      var ra = TIER_RANK[a.tier] || 0, rb = TIER_RANK[b.tier] || 0;
      if (ra !== rb) return rb - ra;
      return String(b.earned_on || '').localeCompare(String(a.earned_on || ''));
    });
    return arr;
  }

  function medalCardHTML(m, i) {
    var t = tierInfo(m.tier);
    return '<div class="medal-card ' + t.cls + '" tabindex="0" role="button" aria-pressed="false" aria-label="奖章 ' + esc(m.name) + '，点击翻面查看详情" style="--d:' + Math.min(i * 0.03, 0.45).toFixed(2) + 's">' +
      '<div class="medal-stage">' +
        '<div class="coin">' +
          '<div class="coin-rotor">' +
            '<div class="coin-face coin-front"><span class="coin-glyph">' + esc(glyphFor(m.symbol)) + '</span><span class="coin-tier">' + esc(t.label) + '</span></div>' +
            '<div class="coin-face coin-back"><span class="coin-back-name">' + esc(m.name) + '</span>' +
              (m.category_name ? '<span class="coin-back-cat">' + esc(m.category_name) + '</span>' : '') +
              (m.earned_on ? '<span class="coin-back-date">' + esc(m.earned_on) + '</span>' : '') +
            '</div>' +
          '</div>' +
        '</div>' +
      '</div>' +
      '<div class="medal-name">' + esc(m.name) + '</div>' +
      '<div class="medal-meta"><span class="tier-chip">' + esc(t.label) + '</span>' +
        (m.earned_on ? '<span class="medal-date">' + esc(m.earned_on).slice(5) + '</span>' : (m.category_name ? '<span>' + esc(m.category_name) + '</span>' : '')) +
      '</div>' +
    '</div>';
  }

  function medalWallAreaHTML(M) {
    var C = M.collection;
    if (!C.medals.length) {
      return '<div class="soft-empty"><div class="big">✦</div>今年还没有解锁奖章。<br>继续记录用量，下一枚里程碑奖章正在路上。</div>';
    }
    var list = filteredMedals(M);
    if (!list.length) {
      return '<div class="soft-empty medal-soft-empty"><div class="big">◇</div>当前等级筛选下今年还没有奖章。<br><small>点击上方「全部」查看完整奖章墙</small></div>';
    }
    var expanded = !!STATE.ui.medalsExpanded;
    var shown = expanded ? list : list.slice(0, 15);
    var grid = '<div class="medal-grid' + (shown.length > 12 ? ' is-dense' : '') + '">' + shown.map(medalCardHTML).join('') + '</div>';
    if (expanded && shown.length > 15) grid = '<div class="medal-scroll">' + grid + '</div>';
    var bar = '';
    if (list.length > 15 || expanded) {
      bar = '<button type="button" class="rest-toggle medal-toggle" data-action="medals-toggle-expand">' +
        (expanded ? '收起为精选 15 枚 ▴（或切换上方等级）' : '展开全部 ' + list.length + ' 枚奖章（奖章墙内滚动）▾') + '</button>';
    }
    return '<div class="medal-wall-meta"><span>显示 <b>' + shown.length + '</b> / 筛选结果 ' + list.length + ' 枚 · 点击奖章翻面看故事</span><span>精选优先展示高等级与近期解锁</span></div>' + grid + bar;
  }

  function medalsPageHTML(M) {
    var C = M.collection;
    var tierOpts = [
      { v: 'all', label: '全部' },
      { v: 'platinum', label: '铂金' },
      { v: 'gold', label: '金' },
      { v: 'silver', label: '银' },
      { v: 'bronze', label: '铜' }
    ].map(function (o) {
      if (o.v === 'all') {
        o.label = '全部 ' + C.medals.length;
      } else {
        var n = C.medals.filter(function (m) { return m.tier === o.v; }).length;
        o.label = o.label + ' ' + n;
      }
      return o;
    });
    var head = secHead('06', '收集册 · 奖章墙', '这一年的纪念章', '里程碑、连续出勤与极限爆发的印记。悬停预览背面，点击锁定翻面。', segButtons('medalTier', tierOpts, STATE.ui.medalTier));
    return pageOpen(6) + head +
      '<div class="page-body medals-page-body">' +
        collTilesHTML(M) +
        '<div class="card medals-card reveal">' +
          '<div class="card-head medals-head">' +
            '<div><h3>' + M.year + ' 年度奖章墙</h3><p class="card-note">今年新解锁 ' + C.medals.length + ' 枚 · 轻柔摆动不侧立</p></div>' +
            (C.medals_total > 0 ? '<div class="month-peak-badge">累计 <b>' + C.medals_earned_total + '</b> / ' + C.medals_total + ' 枚</div>' : '') +
          '</div>' +
          '<div id="medal-wall-area">' + medalWallAreaHTML(M) + '</div>' +
        '</div>' +
      '</div>' +
    pageFoot(6);
  }

  function cardsDynamicHTML(M) {
    var C = M.collection;
    var cardsCollected = cardsCollectedOf(C);
    var rarOrder = ['common', 'rare', 'epic', 'legendary'];
    if (C.by_rarity.faded > 0) rarOrder.push('faded');
    var rarTotal = rarOrder.reduce(function (s, k) { return s + (C.by_rarity[k] || 0); }, 0);
    var rarDenom = rarTotal > 0 ? rarTotal : 1;
    var tiles = rarOrder.map(function (k) {
      var info = rarityInfo(k);
      var count = C.by_rarity[k] || 0;
      var pct = (count / rarDenom) * 100;
      var stars = info.stars > 0 ? new Array(info.stars + 1).join('★') : '○';
      return '<div class="holo-tile" style="--r1:' + info.r1 + ';--r2:' + info.r2 + '">' +
        '<div class="holo-top"><span class="holo-emblem">' + esc(rarityEmblem(k)) + '</span><span class="holo-label">' + esc(info.label) + '</span><span class="holo-stars">' + stars + '</span></div>' +
        '<div class="holo-num">' + count + '<small> 张</small><em>' + esc(fmtPct(pct / 100, 0)) + '</em></div>' +
        '<div class="holo-bar"><i style="width:' + Math.max(pct, count > 0 ? 3 : 0).toFixed(1) + '%"></i></div>' +
      '</div>';
    }).join('');
    var collPct = C.catalog_size > 0 ? clamp01(C.cards_distinct_total / C.catalog_size) : 0;
    var rarityCard = '<div class="card rarity-card holo-card tilt reveal" style="--d:.04s">' +
      '<div class="card-head"><div><h3>' + M.year + ' 卡牌 · 稀有度分布</h3><p class="card-note">今年入手 <b>' + cardsCollected + '</b> 张，点亮 <b>' + C.cards_distinct_in_year + '</b> 种不同卡面</p></div></div>' +
      (rarTotal > 0 ? '<div class="rarity-holo-grid">' + tiles + '</div>' : '<div class="soft-empty"><div class="big">▭</div>今年还没有掉落卡牌</div>') +
      '<div class="dex-progress"><div class="dex-head"><span>全图鉴点亮进度</span><b>' + C.cards_distinct_total + (C.catalog_size > 0 ? ' / ' + C.catalog_size + ' · ' + esc(fmtPct(collPct, 0)) : ' 种') + '</b></div>' +
      '<div class="gauge" style="--w:' + (collPct * 100).toFixed(1) + '%"><i style="width:' + (collPct * 100).toFixed(1) + '%"></i></div></div>' +
    '</div>';

    var recent = C.recent || [];
    var expanded = !!STATE.ui.cardsExpanded;
    var shown = expanded ? recent : recent.slice(0, 8);
    var recentRows = shown.map(function (r, idx) {
      var info = rarityInfo(r.rarity);
      var timeStr = fmtTimeDisplay(r.at);
      return '<div class="recent-row" style="--r1:' + info.r1 + ';--r2:' + info.r2 + '">' +
        '<div class="recent-icon" style="--r1:' + info.r1 + ';--r2:' + info.r2 + '">' + esc(rarityEmblem(r.rarity)) + '</div>' +
        '<div class="recent-main">' +
          '<div class="recent-title"><span class="recent-name" title="' + esc(r.name) + '">' + esc(r.name) + '</span><span class="rar-tag" style="--r2:' + info.r2 + '">' + esc(info.label) + '</span></div>' +
          (r.detail ? '<div class="recent-detail" title="' + esc(r.detail) + '">' + esc(r.detail) + '</div>' : '') +
        '</div>' +
        '<div class="recent-time">' + esc(timeStr) + '</div>' +
      '</div>';
    }).join('');
    var moreBtn = '';
    if (recent.length > 8) {
      moreBtn = '<button type="button" class="rest-toggle recent-toggle" data-action="cards-toggle-expand">' +
        (expanded ? '收起为最近 8 条 ▴' : '展开全部 ' + recent.length + ' 条掉落（列表内滚动）▾') + '</button>';
    }
    var recentCard = '<div class="card recent-card tilt reveal" style="--d:.09s">' +
      '<div class="card-head"><div><h3>最近掉落</h3><p class="card-note">今年共记录 ' + recent.length + ' 条精选掉落 · 最新在前</p></div><span class="recent-badge">' + esc(String(recent.length)) + '</span></div>' +
      (recent.length ? '<div class="recent-scroll' + (expanded ? ' is-expanded' : '') + '"><div class="recent-list">' + recentRows + '</div></div>' + moreBtn : '<div class="soft-empty"><div class="big">✧</div>今年还没有掉落的卡牌</div>') +
    '</div>';

    return '<div class="coll-two">' + rarityCard + recentCard + '</div>';
  }

  function cardsPageHTML(M) {
    var head = secHead('07', '收集册 · 卡牌收藏', '稀有度与最近掉落', '全息卡砖呈现今年各稀有度收获，右侧记录每一次闪耀掉落的时刻。');
    return pageOpen(7) + head +
      '<div class="page-body cards-page-body">' +
        '<div id="cards-dynamic">' + cardsDynamicHTML(M) + '</div>' +
      '</div>' +
    pageFoot(7);
  }

  function shareMetaHTML(M, hideCost) {
    var T = M.totals, N = M.notes;
    var items = [];
    items.push({ k: '数据范围', v: (scopeCn(M.scope) || '全部设备') + (M.through_day ? ' · 截至 ' + M.through_day : '') });
    items.push({ k: '统计口径', v: basisCn(M.basis) });
    if (N.sources_without_daily_detail.length) {
      items.push({ k: '日历口径', v: N.sources_without_daily_detail.map(function (s) { return appInfo(s).name; }).join('、') + ' 仅计入总量' });
    }
    if (N.unpriced_models.length) {
      items.push({ k: '未计价模型', custom: true, html: '<details class="unpriced-details"><summary>未计价模型 ' + N.unpriced_models.length + ' 个（点击展开名单）</summary><div class="unpriced-chips">' + N.unpriced_models.map(function (s) { return '<code>' + esc(s) + '</code>'; }).join('') + '</div></details>', warn: T.cost_is_lower_bound && !hideCost });
    }
    if (N.has_synced_devices || T.device_count > 1) items.push({ k: '设备范围', v: '已合并 ' + T.device_count + ' 台设备' });
    if (!hideCost) {
      items.push({
        k: '费用说明',
        warn: T.cost_is_lower_bound,
        v: T.cost_is_lower_bound ? '下界估算：部分模型未计价；不含峰谷倍率' : '按模型基础价折算，不含峰谷倍率'
      });
    } else {
      items.push({ k: '隐私模式', v: '已隐藏全部费用金额，卡片改用 Token 与缓存指标' });
    }
    return items.map(function (it) {
      return '<div class="sm-item' + (it.warn ? ' sm-warn' : '') + '"><dt>' + esc(it.k) + '</dt><dd>' + (it.custom ? it.html : esc(it.v)) + '</dd></div>';
    }).join('');
  }

  function sharePageHTML(M) {
    var ui = STATE.ui;
    var fileName = shareFileNameFor(M, ui.shareHideCost);
    var head = secHead('08', '年度图谱', '把这一年，装进一张竖版分享卡', '四套主题随心切换，支持隐藏费用保护隐私；导出 1080×1920 高清 PNG 或扫码了解 AgentMeter。');
    return pageOpen(8) + head +
      '<div class="page-body share-page-body">' +
        '<div class="share-layout">' +
          '<div class="share-preview-col reveal">' +
            '<div class="share-preview-wrap" id="share-preview-wrap">' +
              '<div class="share-preview-glow" aria-hidden="true"></div>' +
              '<canvas id="share-canvas" class="share-canvas" width="1080" height="1920" aria-label="年度图谱竖版分享卡预览"></canvas>' +
            '</div>' +
            '<div class="share-preview-cap">9 : 16 · 1080 × 1920 PNG</div>' +
          '</div>' +
          '<div class="share-controls reveal" style="--d:.08s">' +
            '<div class="share-control-group">' +
              '<div class="scg-label">卡片主题</div>' +
              segButtons('shareTheme', [
                { v: 'nebula', label: '深空霓虹' }, { v: 'aurora', label: '极光冰川' },
                { v: 'obsidian', label: '曜石流金' }, { v: 'violet', label: '幻紫星尘' }
              ], ui.shareTheme) +
            '</div>' +
            '<div class="share-privacy-row">' +
              '<button type="button" class="toggle-chip' + (ui.shareHideCost ? ' on' : '') + '" data-action="share-toggle-cost" aria-pressed="' + (ui.shareHideCost ? 'true' : 'false') + '">' +
                '<span class="tc-dot"></span><span class="tc-text">' + (ui.shareHideCost ? '已隐藏费用（纯 Token）' : '隐藏费用（纯 Token 分享）') + '</span>' +
              '</button>' +
            '</div>' +
            '<div class="share-actions">' +
              '<button type="button" class="btn btn-primary btn-lg" id="share-save"><span class="btn-ico">⇩</span>保存 PNG</button>' +
              '<button type="button" class="btn btn-ghost" id="share-copy">复制图片</button>' +
              '<button type="button" class="btn btn-ghost" id="share-copy-text">复制摘要</button>' +
            '</div>' +
            '<div class="share-filename">文件名 <b id="share-file-name">' + esc(fileName) + '</b></div>' +
          '</div>' +
          '<div class="share-qr-card card reveal" style="--d:.14s" data-testid="share-qr-card">' +
            '<div class="qr-card-brand"><span class="qr-brand-icon">' + logoIconSVG('qr-brand') + '</span><b>AgentMeter</b><span class="qr-open-tag">开源 · 免费</span></div>' +
            '<div class="qr-card-box">' + qrSVG('qr-page9') + '</div>' +
            '<div class="qr-card-title">扫码获取 AgentMeter</div>' +
            '<div class="qr-card-url">' + esc(PROJECT_LINK_LABEL) + '</div>' +
          '</div>' +
          '<div class="share-meta-card reveal" style="--d:.18s">' +
            '<div class="share-meta-title"><i class="dot"></i>数据口径</div>' +
            '<dl class="share-meta" id="share-meta-dl">' + shareMetaHTML(M, ui.shareHideCost) + '</dl>' +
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
      '<div class="empty-logo">' + logoLockupSVG('empty-lockup') + '</div>' +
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
    if (!STATE.ui) STATE.ui = defaultUI();
    var app = document.getElementById('app');
    if (!app) return;
    app.innerHTML =
      '<div class="deck" id="deck"><div class="deck-track" id="deck-track">' +
        coverHTML(M) +
        structureHTML(M) +
        monthlyHTML(M) +
        calendarHTML(M) +
        appsHTML(M) +
        modelsHTML(M) +
        medalsPageHTML(M) +
        cardsPageHTML(M) +
        sharePageHTML(M) +
      '</div></div>' +
      chapterRailHTML() +
      pagerHTML() +
      '<div class="toast" id="toast" role="status" aria-live="polite"></div>' +
      '<div id="overlay-root"></div>';

    layoutStages();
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
     Stage scaling: fixed reference stage per layout mode, uniformly
     scaled into the available viewport box above the fixed pager.
     ------------------------------------------------------------ */

  var STAGE_MODES = {
    phone:     { H: 800, Wmin: 380,  Wmax: 460  },
    portrait:  { H: 960, Wmin: 660,  Wmax: 820  },
    short:     { H: 540, Wmin: 1000, Wmax: 1440 },
    ultrawide: { H: 860, Wmin: 1900, Wmax: 2360 },
    wide:      { H: 880, Wmin: 1540, Wmax: 1900 },
    compact:   { H: 650, Wmin: 920,  Wmax: 1080 },
    std:       { H: 780, Wmin: 1040, Wmax: 1360 }
  };
  var STAGE_MODE_NAMES = Object.keys(STAGE_MODES);

  function pickStageMode(vw, vh) {
    var aspect = vw / Math.max(1, vh);
    if (vw < 560 || aspect < 0.62) return 'phone';
    if (aspect < 1.0) return 'portrait';
    if (vh < 560) return 'short';
    if (aspect >= 2.05) return 'ultrawide';
    if (aspect >= 1.66) return 'wide';
    if (vw < 1000) return 'compact';
    return 'std';
  }

  function fitSharePreview() {
    var wrap = document.getElementById('share-preview-wrap');
    var canvas = document.getElementById('share-canvas');
    if (!wrap || !canvas) return;
    var col = wrap.parentNode;
    var body = $('.share-page-body');
    var metaEl = $('.share-meta-card', body || document);
    var capEl = col ? $('.share-preview-cap', col) : null;
    var mode = STATE.stageMode || pickStageMode(window.innerWidth || 1280, window.innerHeight || 800);
    var sideMode = mode !== 'portrait' && mode !== 'phone';
    var bh = body ? body.clientHeight : 0;
    var bw = body ? body.clientWidth : 0;
    if (!bh || !bw) return;

    // 注意：不读 wrap 的高度（它由上一次写入决定），col 已通过 align-self:stretch 绑定在固定行轨道上，
    // 因此 col.clientHeight 与 col.clientWidth 只由轨道决定，不存在 JS <-> CSS 高度正反馈。
    col.style.height = '';
    var actualColH = col.clientHeight || bh;
    if (sideMode) {
      var colW = Math.min(Math.round(actualColH * 9 / 16), Math.round(bw * 0.42));
      col.style.width = colW + 'px';
    } else {
      col.style.width = '';
    }
    var capH = capEl ? (capEl.offsetHeight + 6) : 20;
    wrap.style.flex = 'none';
    var ww = wrap.clientWidth || 0;
    var maxH = Math.max(60, actualColH - capH);
    if (!ww || !maxH) return;
    var h = Math.max(60, Math.min(maxH, ww * 16 / 9));
    var w = h * 9 / 16;
    // wrap 紧贴 9:16 画布，使预览与下方说明居中贴合，不留多余上下空隙
    wrap.style.height = h.toFixed(1) + 'px';
    canvas.style.width = w.toFixed(1) + 'px';
    canvas.style.height = h.toFixed(1) + 'px';
    var glow = $('.share-preview-glow', wrap);
    if (glow) {
      glow.style.width = w.toFixed(1) + 'px';
      glow.style.height = h.toFixed(1) + 'px';
      glow.style.left = ((ww - w) / 2).toFixed(1) + 'px';
      glow.style.top = '0px';
    }
  }

  function layoutStages() {
    var vw = window.innerWidth || document.documentElement.clientWidth || 1280;
    var vh = window.innerHeight || document.documentElement.clientHeight || 800;
    var mode = pickStageMode(vw, vh);
    var root = document.documentElement;
    STAGE_MODE_NAMES.forEach(function (m) { root.classList.remove('mode-' + m); });
    root.classList.add('mode-' + mode);
    STATE.stageMode = mode;

    var deck = document.getElementById('deck');
    if (!deck) return;
    deck.style.height = vh + 'px';
    var track = document.getElementById('deck-track');
    var pageEls = $$('.page', deck);
    if (track) track.style.height = (vh * pageEls.length) + 'px';

    var pagerEl = document.getElementById('pager');
    var pagerTop = vh - 64;
    if (pagerEl) {
      var pr = pagerEl.getBoundingClientRect();
      if (pr && pr.height > 0) pagerTop = pr.top;
    }
    var isShort = mode === 'short';
    var isPhone = mode === 'phone';
    var topMargin = isShort ? 6 : (isPhone ? 8 : 12);
    var bottomGap = isShort ? 6 : 10;
    var sideMargin = mode === 'phone' ? 10 : (mode === 'short' ? 14 : (mode === 'portrait' ? 20 : (vw < 1000 ? 16 : 28)));
    var availW = Math.max(80, vw - sideMargin * 2);
    var availBottom = Math.min(vh - 4, pagerTop - bottomGap);
    var availTop = Math.min(topMargin, availBottom - 60);
    var availH = Math.max(60, availBottom - availTop);
    var centerY = availTop + availH / 2;

    var cfg = STAGE_MODES[mode];
    var W = Math.round(Math.max(cfg.Wmin, Math.min(cfg.Wmax, cfg.H * (availW / availH))));
    var s = Math.min(availW / W, availH / cfg.H);
    STATE.stageScale = s;
    STATE.stageW = W;
    STATE.stageH = cfg.H;

    var pages = pageEls;
    pages.forEach(function (p) {
      p.style.height = vh + 'px';
      p.style.minHeight = vh + 'px';
      p._stageScale = s;
      var inner = $('.page-inner', p);
      if (inner) {
        inner.style.width = W + 'px';
        inner.style.height = cfg.H + 'px';
        inner.style.minHeight = cfg.H + 'px';
        inner.style.left = '50%';
        inner.style.top = centerY.toFixed(2) + 'px';
        inner.style.transform = 'translate(-50%, -50%) scale(' + s.toFixed(5) + ')';
      }
    });
    fitSharePreview();
  }

  /* ------------------------------------------------------------
     Pager: one page per screen, controlled deck scroll + snap + keys
     ------------------------------------------------------------ */

  var Pager = (function () {
    var deck = null, track = null, pages = [], dots = [], railItems = [];
    var curEl = null, prevBtn = null, nextBtn = null, barEl = null;
    var nameEl = null, codeEl = null;
    var cur = -1, ready = false;
    var trackY = 0, animTarget = null;
    var resizeRaf = 0, inResize = false;
    var animRaf = 0, animTimer = 0, animFrom = 0, animTo = 0, animStart = 0, animDur = 0;
    var wheelAccum = 0, wheelLast = 0, wheelLocked = false, wheelUntil = 0;
    var tStartY = 0, tBaseY = 0, tMoved = false, tActive = false, tLastY = 0, tLastT = 0, tVel = 0, tInner = null;
    var INNER_SEL = '.models-scroll, .rest-scroll, .medal-scroll, .recent-scroll, .share-meta';

    function applyY(y) {
      trackY = y;
      if (track) track.style.transform = 'translate3d(0,' + y.toFixed(2) + 'px, 0)';
      var vh = (deck && deck.clientHeight) || window.innerHeight || 1;
      STATE.pageFloat = pages.length > 1 ? Math.max(0, Math.min(pages.length - 1, -y / vh)) : 0;
      STATE.pageY = y;
      updateBar();
    }
    function stopAnim() {
      if (animRaf) window.cancelAnimationFrame(animRaf);
      animRaf = 0;
      if (animTimer) window.clearTimeout(animTimer);
      animTimer = 0;
      animTarget = null;
      if (deck) deck.classList.remove('is-moving');
    }
    function updateNav() {
      var pg = PAGES[cur] || PAGES[0];
      if (curEl) curEl.textContent = pad2(cur + 1);
      if (nameEl) nameEl.textContent = pg.label;
      if (codeEl) codeEl.textContent = pg.chapter;
      for (var i = 0; i < dots.length; i++) {
        dots[i].classList.toggle('on', i === cur);
        dots[i].setAttribute('aria-current', i === cur ? 'page' : 'false');
      }
      for (var r = 0; r < railItems.length; r++) {
        railItems[r].classList.toggle('on', r === cur);
        if (r === cur) railItems[r].setAttribute('aria-current', 'page');
        else railItems[r].removeAttribute('aria-current');
      }
      if (prevBtn) prevBtn.disabled = cur <= 0;
      if (nextBtn) nextBtn.disabled = cur >= pages.length - 1;
    }
    function updateBar() {
      if (!barEl || !deck) return;
      var pf = toNum(STATE.pageFloat);
      var p = pages.length > 1 ? clamp01(pf / (pages.length - 1)) : 0;
      barEl.style.width = (p * 100).toFixed(2) + '%';
    }
    function enterPage(idx) {
      var id = PAGES[idx] && PAGES[idx].id;
      playCounters(pages[idx]);
      if (id === 'monthly' && STATE.monthChart && STATE.monthChart.enter) {
        try { STATE.monthChart.enter(); } catch (e) { /* chart optional */ }
      }
      if (id === 'share') {
        fitSharePreview();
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
      var prev = cur;
      if (idx === cur && !force) return;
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
      if (prev !== idx) {
        if (prev >= 0) leavePage(prev);
        enterPage(idx);
      } else if (force === 'enter') {
        enterPage(idx);
      }
    }
    function go(idx, instant) {
      if (!pages.length || !deck) return;
      idx = Math.max(0, Math.min(pages.length - 1, idx));
      stopAnim();
      var vh = deck.clientHeight || window.innerHeight || 1;
      var toY = -idx * vh, fromY = trackY;
      setActive(idx, false);
      if (instant || motionReduce() || Math.abs(toY - fromY) < 0.5) {
        applyY(toY);
        return;
      }
      animTarget = idx;
      animFrom = fromY;
      animTo = toY;
      animStart = 0;
      animDur = Math.min(460, Math.max(220, 240 + Math.abs(animTo - animFrom) / 40));
      deck.classList.add('is-moving');
      function finish() {
        if (animTarget !== idx) return;
        stopAnim();
        applyY(-idx * (deck.clientHeight || window.innerHeight || 1));
      }
      function step(ts) {
        if (animTarget !== idx) return;
        if (!animStart) animStart = ts;
        var p = clamp01((ts - animStart) / animDur);
        var e = p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;
        applyY(animFrom + (animTo - animFrom) * e);
        if (p < 1) animRaf = window.requestAnimationFrame(step);
        else { animRaf = 0; finish(); }
      }
      animRaf = window.requestAnimationFrame(step);
      animTimer = window.setTimeout(finish, animDur + 90);
    }
    function onResize() {
      if (!pages.length || !deck || inResize) return;
      inResize = true;
      try {
        stopAnim();
        tMoved = false;
        var keepIdx = cur >= 0 ? cur : 0;
        layoutStages();
        var vh = deck.clientHeight || window.innerHeight || 1;
        applyY(-keepIdx * vh);
        setActive(keepIdx, true);
        if (STATE.monthChart && STATE.monthChart.resize) {
          try { STATE.monthChart.resize(); } catch (e) { /* ignore */ }
        }
      } finally {
        inResize = false;
      }
    }
    function canInnerScroll(el, dy) {
      if (!el || el.scrollHeight <= el.clientHeight + 2) return false;
      if (dy > 0) return el.scrollTop + el.clientHeight < el.scrollHeight - 2;
      return el.scrollTop > 0;
    }
    function init() {
      deck = document.getElementById('deck');
      track = document.getElementById('deck-track');
      if (!deck || !track) return;
      pages = $$('.page', deck);
      if (!pages.length) return;
      dots = $$('.pager-dot', document);
      railItems = $$('.rail-item', document);
      curEl = document.getElementById('pager-cur');
      nameEl = document.getElementById('pager-chapter-name');
      codeEl = document.getElementById('pager-chapter-code');
      prevBtn = document.getElementById('pager-prev');
      nextBtn = document.getElementById('pager-next');
      barEl = document.getElementById('scroll-bar');
      if (prevBtn) prevBtn.addEventListener('click', function (e) { if (e.detail > 0) prevBtn.blur(); go(cur - 1); });
      if (nextBtn) nextBtn.addEventListener('click', function (e) { if (e.detail > 0) nextBtn.blur(); go(cur + 1); });

      /* Touch swipe paging with finger tracking & momentum projection */
      deck.addEventListener('touchstart', function (e) {
        if (!e.touches || e.touches.length !== 1) { tActive = false; return; }
        if (STATE.ui && STATE.ui.overlay) { tActive = false; return; }
        var tg = e.target;
        tInner = tg && tg.closest ? tg.closest(INNER_SEL) : null;
        tStartY = e.touches[0].clientY;
        tBaseY = trackY;
        tLastY = tStartY;
        tLastT = Date.now();
        tVel = 0;
        tMoved = false;
        tActive = true;
      }, { passive: true });
      deck.addEventListener('touchmove', function (e) {
        if (!tActive || !e.touches || !e.touches.length) return;
        if (tInner && canInnerScroll(tInner, (tLastY - e.touches[0].clientY))) return;
        var y = e.touches[0].clientY;
        var dy = y - tStartY;
        if (!tMoved) {
          if (Math.abs(dy) < 7) return;
          if (tInner) { tActive = false; return; }
          tMoved = true;
          stopAnim();
          tBaseY = trackY;
          tLastY = y;
          tLastT = Date.now();
        }
        e.preventDefault();
        var vh = deck.clientHeight || window.innerHeight || 1;
        var rawY = tBaseY + dy;
        var minY = -(pages.length - 1) * vh;
        if (rawY > 0) rawY = rawY * 0.32;
        else if (rawY < minY) rawY = minY + (rawY - minY) * 0.32;
        var now = Date.now();
        var dtms = Math.max(1, now - tLastT);
        tVel = tVel * 0.7 + ((y - tLastY) / dtms) * 0.3;
        tLastY = y;
        tLastT = now;
        applyY(rawY);
      }, { passive: false });
      function endTouch() {
        if (!tActive) return;
        tActive = false;
        if (!tMoved) return;
        tMoved = false;
        var vh = deck.clientHeight || window.innerHeight || 1;
        var proj = trackY + tVel * 160;
        var target = Math.round(-proj / vh);
        target = Math.max(0, Math.min(pages.length - 1, target));
        go(target, false);
      }
      deck.addEventListener('touchend', endTouch, { passive: true });
      deck.addEventListener('touchcancel', function () {
        if (!tMoved) { tActive = false; return; }
        tActive = false;
        tMoved = false;
        var vh = deck.clientHeight || window.innerHeight || 1;
        go(Math.round(-trackY / vh), false);
      }, { passive: true });

      deck.addEventListener('wheel', function (e) {
        if (e.ctrlKey || Math.abs(e.deltaY) < 0.5) return;
        if (STATE.ui && STATE.ui.overlay) return;
        var dy = e.deltaY;
        if (e.deltaMode === 1) dy *= 32;
        else if (e.deltaMode === 2) dy *= (deck.clientHeight || 600);

        var inner = e.target && e.target.closest ? e.target.closest(INNER_SEL + ', .unpriced-chips, .overlay-panel') : null;
        if (inner && canInnerScroll(inner, dy)) return;

        var now = Date.now();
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
          wheelUntil = now + 480;
          go(cur + dir);
        }
      }, { passive: false });

      window.addEventListener('resize', function () {
        onResize();
        if (resizeRaf) return;
        resizeRaf = window.requestAnimationFrame(function () {
          resizeRaf = 0;
          onResize();
        });
      });
      window.addEventListener('orientationchange', function () {
        window.setTimeout(onResize, 60);
        window.setTimeout(onResize, 250);
      });

      ready = true;
      cur = -1;
      layoutStages();
      applyY(0);
      setActive(0, 'enter');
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

  /* ------------------------------------------------------------
     Local refreshes & overlays (never rebuild search inputs on typing)
     ------------------------------------------------------------ */

  function revealNow(root) {
    if (!root) return;
    $$('.reveal', root).forEach(function (el) { el.classList.add('in'); });
    $$('.gauge i', root).forEach(function (i) {
      var p = i.parentNode && i.parentNode.style ? i.parentNode.style.getPropertyValue('--w') : '';
      if (p) i.style.width = p;
    });
  }

  function syncSegButtons(group, val) {
    $$('.seg-btn[data-seg-group]').forEach(function (b) {
      if (b.getAttribute('data-seg-group') !== group) return;
      var on = b.getAttribute('data-seg-val') === String(val);
      b.classList.toggle('on', on);
      b.setAttribute('aria-pressed', on ? 'true' : 'false');
    });
  }

  function updateStructureDynamic() {
    var el = document.getElementById('structure-dynamic');
    if (!el || !STATE.data) return;
    el.innerHTML = structureDynamicHTML(STATE.data);
    revealNow(el);
  }

  function applyStructureHover(idx) {
    var M = STATE.data;
    if (!M || !STATE.ui) return;
    STATE.ui.structHover = idx;
    var sd = structureData(M);
    var active = idx >= 0 && idx < sd.positive.length ? idx : -1;
    $$('#structure-dynamic .donut-seg').forEach(function (c) {
      var i = parseInt(c.getAttribute('data-comp-idx'), 10);
      c.classList.toggle('dim', active >= 0 && active !== i);
      c.classList.toggle('on', active === i);
      c.setAttribute('stroke-width', active === i ? '25' : '22');
    });
    $$('#structure-dynamic [data-hover-comp]').forEach(function (row) {
      var i = parseInt(row.getAttribute('data-hover-comp'), 10);
      row.classList.toggle('hi', i === active);
    });
    var valEl = document.getElementById('donut-center-val');
    var capEl = document.getElementById('donut-center-cap');
    if (active >= 0) {
      if (valEl) valEl.textContent = fmtTokens(sd.positive[active].val);
      if (capEl) capEl.textContent = sd.positive[active].name + ' · ' + fmtPct(sd.positive[active].val / sd.denom);
    } else {
      if (valEl) valEl.textContent = fmtTokens(M.totals.tokens);
      if (capEl) capEl.textContent = '全年总 Token';
    }
  }

  function updateCalendarDynamic() {
    var el = document.getElementById('cal-dynamic');
    if (!el || !STATE.data) return;
    el.innerHTML = buildCalHTML(STATE.data, STATE.ui.calMetric);
    revealNow(el);
  }

  function updateMonthSelection(idx) {
    var M = STATE.data;
    if (!M || !STATE.ui) return;
    idx = Math.max(0, Math.min(11, Math.round(toNum(idx))));
    STATE.ui.monthSelected = idx;
    var insp = document.getElementById('month-inspector');
    if (insp) insp.innerHTML = monthInspectorHTML(M, idx);
    $$('#months-labels .ml').forEach(function (b) {
      b.classList.toggle('on', parseInt(b.getAttribute('data-month-idx'), 10) === idx);
    });
    $$('#months-fallback .mf-col').forEach(function (c) {
      c.classList.toggle('selected', parseInt(c.getAttribute('data-i'), 10) === idx);
    });
    if (STATE.monthChart && STATE.monthChart.setSelected) {
      try { STATE.monthChart.setSelected(idx); } catch (e) { /* ignore */ }
    }
  }

  function updateAppsDynamic() {
    var el = document.getElementById('apps-dynamic');
    if (!el || !STATE.data) return;
    el.innerHTML = appsDynamicHTML(STATE.data);
    revealNow(el);
  }

  function updateModelsDynamic(resetScroll) {
    var M = STATE.data;
    if (!M) return;
    var body = document.getElementById('models-list-body');
    var scroller = document.getElementById('models-list-scroll');
    if (!body) return;
    var prevTop = scroller ? scroller.scrollTop : 0;
    body.innerHTML = modelsListInnerHTML(M, filteredModels(M));
    if (scroller) scroller.scrollTop = resetScroll ? 0 : prevTop;
    updateModelsSummaryAndFoot();
  }

  function updateMedalsWall() {
    var el = document.getElementById('medal-wall-area');
    if (!el || !STATE.data) return;
    el.innerHTML = medalWallAreaHTML(STATE.data);
  }

  function updateCardsDynamic() {
    var el = document.getElementById('cards-dynamic');
    if (!el || !STATE.data) return;
    el.innerHTML = cardsDynamicHTML(STATE.data);
    revealNow(el);
  }

  function updateSharePrivacyUI() {
    var M = STATE.data;
    if (!M || !STATE.ui) return;
    var hide = !!STATE.ui.shareHideCost;
    var btn = document.querySelector('[data-action="share-toggle-cost"]');
    if (btn) {
      btn.classList.toggle('on', hide);
      btn.setAttribute('aria-pressed', hide ? 'true' : 'false');
      btn.innerHTML = '<span class="tc-dot"></span><span class="tc-text">' + (hide ? '已隐藏费用（纯 Token）' : '隐藏费用（纯 Token 分享）') + '</span>';
    }
    var dl = document.getElementById('share-meta-dl');
    if (dl) dl.innerHTML = shareMetaHTML(M, hide);
    var fn = document.getElementById('share-file-name');
    if (fn) fn.textContent = shareFileNameFor(M, hide);
    renderShareCard();
  }

  function closeOverlay() {
    var root = document.getElementById('overlay-root');
    if (root) root.innerHTML = '';
    if (STATE.ui) STATE.ui.overlay = null;
    hideTip();
  }

  function overlayShell(title, sub, bodyHTML) {
    return '<div class="overlay-backdrop" data-close-overlay="bg">' +
      '<div class="overlay-panel" role="dialog" aria-modal="true" aria-label="' + esc(title) + '">' +
        '<div class="overlay-head"><div><div class="eyebrow">AGENTMETER · NAVIGATION</div><h3>' + esc(title) + '</h3>' +
        (sub ? '<p>' + esc(sub) + '</p>' : '') + '</div>' +
        '<button type="button" class="overlay-close" data-close-overlay="1" aria-label="关闭浮层">×</button></div>' +
        '<div class="overlay-body">' + bodyHTML + '</div>' +
      '</div>' +
    '</div>';
  }

  function openDirectory() {
    var M = STATE.data;
    if (!M) return;
    var T = M.totals, P = M.peaks || {};
    var metrics = [
      fmtTokens(T.tokens) + ' Token',
      T.cache_hit_rate != null ? '缓存命中 ' + fmtPct(T.cache_hit_rate) : T.app_count + ' 个应用',
      P.best_month ? '峰值 ' + monthCn(P.best_month.month) : '12 个月轨迹',
      P.best_day ? '最卷 ' + mdShort(P.best_day.date) : T.active_days + ' 天活跃',
      M.by_app.length ? M.by_app[0].name + ' 领跑' : T.app_count + ' 个应用',
      '共 ' + M.model_summary.total_models + ' 个模型',
      '今年新得 ' + M.collection.medals.length + ' 枚',
      '今年入手 ' + cardsCollectedOf(M.collection) + ' 张',
      STATE.ui.shareHideCost ? '纯 Token 模式' : '4 套主题可选'
    ];
    var cards = PAGES.map(function (p, i) {
      return '<button type="button" class="dir-card' + (i === STATE.page ? ' current' : '') + '" data-goto="' + i + '">' +
        '<div class="dc-top"><span class="dc-num">' + esc(p.chapter === 'PROLOGUE' ? '00' : p.chapter) + '</span><span class="dc-label">' + esc(p.label) + '</span><span class="dc-arrow">→</span></div>' +
        '<div class="dc-metric">' + esc(metrics[i] || '') + '</div>' +
      '</button>';
    }).join('');
    var root = document.getElementById('overlay-root');
    if (!root) return;
    root.innerHTML = overlayShell('章节目录', '点击任意章节直接跳转；按 Esc 关闭，按 G 键随时呼出目录。', '<div class="dir-grid">' + cards + '</div>');
    STATE.ui.overlay = 'directory';
  }

  function openAppDetail(appKey) {
    var M = STATE.data;
    if (!M) return;
    var a = null;
    M.by_app.forEach(function (x) { if (x.key === appKey) a = x; });
    if (!a) return;
    var maxTok = M.by_app.length && M.by_app[0].tokens > 0 ? M.by_app[0].tokens : 1;
    var relW = Math.max(2, (a.tokens / maxTok) * 100);
    var lower = M.totals.cost_is_lower_bound;
    var rank = 1;
    M.by_app.forEach(function (x, i) { if (x.key === appKey) rank = i + 1; });
    var models = M.by_model.filter(function (m) { return m.app === appKey; }).sort(function (x, y) { return y.tokens - x.tokens; });
    var mHTML = models.length ? models.map(function (m, i) {
      return '<div class="ad-model-row">' +
        '<span class="ad-no">' + pad2(i + 1) + '</span>' +
        '<span class="ad-name" title="' + esc(m.key) + '">' + esc(modelDisplayName(m.key)) + '</span>' +
        '<span class="ad-tok">' + esc(fmtTokens(m.tokens)) + '</span>' +
        '<span class="ad-share">' + (a.tokens > 0 ? esc(fmtPct(m.tokens / a.tokens)) : '—') + '</span>' +
        '<span class="ad-cost">' + esc(costLabel(m.cost_cny, m.unpriced_tokens, lower)) + '</span>' +
      '</div>';
    }).join('') : '<div class="soft-empty ad-empty">该应用暂未有单列的模型明细（模型明细榜仅列出前列组合）。</div>';

    var body = '<div class="ad-hero" style="--c:' + a.color + '">' +
        '<div class="ad-hero-top"><span class="app-chip big" style="--c:' + a.color + '">' + esc(a.name) + '</span><span class="ad-rank">Token 总榜第 <b>' + rank + '</b> 名 · 原始 ID <code>' + esc(a.key) + '</code></span></div>' +
        '<div class="ad-big-row"><div><small>年度 Token</small><b>' + esc(fmtTokens(a.tokens)) + '</b></div><div><small>全年占比</small><b>' + esc(fmtPct(a.share)) + '</b></div><div><small>请求次数</small><b>' + esc(fmtInt(a.requests)) + '</b></div><div><small>估算费用</small><b>' + esc(costLabel(a.cost_cny, a.unpriced_tokens, lower)) + '</b></div></div>' +
        '<div class="ad-bar-track"><i style="width:' + relW.toFixed(1) + '%;background:' + a.color + '"></i></div>' +
        '<div class="ad-bar-note">相对第一名 Token 规模：' + (maxTok > 0 ? (a.tokens / maxTok * 100).toFixed(1) : '0') + '% · 平均每请求 ' + (a.requests > 0 ? esc(fmtTokens(a.tokens / a.requests)) : '—') + ' Token</div>' +
      '</div>' +
      '<div class="ad-section-title">该应用主要模型明细 <span>占比相对该应用自身 · 来自已加载的应用内模型榜</span></div>' +
      '<div class="ad-model-list">' + mHTML + '</div>';

    var root = document.getElementById('overlay-root');
    if (!root) return;
    root.innerHTML = overlayShell(a.name + ' · 应用档案', '指标均来自年度汇总账本，费用为模型基础价口径。', body);
    STATE.ui.overlay = 'app:' + a.key;
  }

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
    resize();

    var smoothX = 0, smoothY = 0;
    var frame = 0;
    var lastSp = -1;

    Ticker.add(function (dt, t) {
      var sp = toNum(STATE.pageFloat);
      if (Math.abs(sp - lastSp) > 0.001) { dirty = true; lastSp = sp; }
      if (reduce && !dirty) return;
      var tt = reduce ? 0 : t;
      var spFade = clamp01(sp);
      smoothX += (PAR.x - smoothX) * Math.min(1, dt * 2.4);
      smoothY += (PAR.y - smoothY) * Math.min(1, dt * 2.4);

      orbMat.uniforms.uTime.value = tt;
      orbMat.uniforms.uFade.value = 1 - spFade * 0.94;
      orb.rotation.y = tt * 0.14;
      wire.rotation.y = -tt * 0.09;
      wire.rotation.x = tt * 0.04;
      stars.material.uniforms.uTime.value = tt;
      dust.material.uniforms.uTime.value = tt;
      dust.material.uniforms.uOpacity.value = 1 - spFade * 0.86;
      dust.rotation.y = tt * 0.055;
      stars.rotation.y = tt * 0.008;
      wireMat.opacity = 0.065 * (1 - spFade * 0.8);

      for (var i = 0; i < rings.length; i++) {
        var r = rings[i];
        r.pivot.rotation.z = tt * r.speed;
        r.mat.opacity = r.baseOp * (1 - spFade * 0.86);
        r.satMat.opacity = 0.95 * (1 - spFade * 0.86);
      }
      for (var j = 0; j < shards.length; j++) {
        var s = shards[j];
        s.mesh.position.y = s.baseY + Math.sin(tt * 0.6 + s.seed) * 0.16;
        s.mesh.rotation.x = tt * 0.13 + s.seed;
        s.mesh.rotation.y = tt * 0.17 + s.seed * 2;
      }
      shardMat.opacity = 0.85 * (1 - spFade * 0.85);

      orbGroup.position.x = spFade * 2.9;
      orbGroup.position.y = 0.6 + spFade * 2.1;
      orbGroup.scale.setScalar(1 - spFade * 0.28);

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

  function monthCapText(n) {
    n = toNum(n);
    if (n <= 0) return '0';
    if (n >= 1e8) return trimNum(n / 1e8, 1, false) + ' 亿';
    if (n >= 1e4) return trimNum(n / 1e4, 1, false) + ' 万';
    return fmtInt(n);
  }

  function initMonthChart(M) {
    var stage = document.getElementById('months-stage');
    var canvas = document.getElementById('month-canvas');
    var labelsEl = document.getElementById('months-labels');
    var valuesEl = document.getElementById('months-values');
    var fbEl = document.getElementById('months-fallback');
    var card = document.getElementById('months-card');
    if (!stage || !canvas || !labelsEl || !card) return;
    var months = M.monthly;

    labelsEl.innerHTML = '';
    var labels = months.map(function (m, i) {
      var s = document.createElement('button');
      s.type = 'button';
      s.className = 'ml';
      s.textContent = monthShort(m.month);
      s.setAttribute('data-month-idx', i);
      s.setAttribute('aria-label', '查看 ' + monthCn(m.month) + ' 详情');
      labelsEl.appendChild(s);
      return s;
    });

    if (valuesEl) {
      valuesEl.innerHTML = '<div class="mvp-pill" id="month-mvp-pill"><small id="mvp-month"></small><b id="mvp-val"></b></div>';
    }

    var sel = STATE.ui.monthSelected;
    if (sel != null && labels[sel]) labels[sel].classList.add('on');

    var chart = null;
    if (window.THREE && hasWebGL2() && !document.body.classList.contains('no-webgl')) {
      try { chart = buildMonthGL(M, stage, canvas, card, labels); } catch (e) { chart = null; }
    }
    if (!chart) {
      canvas.hidden = true;
      chart = buildMonthFallback(M, fbEl, labelsEl, labels, card);
    }
    STATE.monthChart = chart || null;
    if (chart && chart.setSelected) {
      try { chart.setSelected(STATE.ui.monthSelected); } catch (e) { /* ignore */ }
    }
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
    var camera = new T.PerspectiveCamera(34, 1, 0.1, 140);
    var camTarget = new T.Vector3(0, 0.85, 0);
    var camDir = new T.Vector3(0, 3.3, 9.2).normalize();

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
    var barGeo = new T.RoundedBoxGeometry(0.86, 1, 0.86, 4, 0.11);
    var capGeo = new T.RoundedBoxGeometry(0.94, 0.08, 0.94, 3, 0.03);
    var SPACING = 1.24;
    var bars = [], caps = [], pickables = [];

    months.forEach(function (m, i) {
      var ratio = maxTok > 0 ? m.tokens / maxTok : 0;
      var h = m.tokens > 0 ? 0.2 + 1.38 * ratio : 0.04;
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
      bar.userData = { index: i, height: h, hasData: m.tokens > 0 };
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
    var selected = STATE.ui.monthSelected != null ? STATE.ui.monthSelected : -1;
    var hoverT = months.map(function () { return 0; });
    var selT = months.map(function () { return 0; });
    var visible = false;
    var revealed = false;
    var revealAt = 0;
    var dirty = true;
    var sway = 0;
    var mvpPill = document.getElementById('month-mvp-pill');
    var mvpMonth = document.getElementById('mvp-month');
    var mvpVal = document.getElementById('mvp-val');
    var lastPos = labels.map(function () { return ''; });
    var lastPillKey = '';
    var tmpVec = new T.Vector3();
    var maxMonthTok = months.reduce(function (mm, y) { return Math.max(mm, y.tokens); }, 1) || 1;
    var maxBarH = 0;
    months.forEach(function (x) { maxBarH = Math.max(maxBarH, x.tokens > 0 ? 0.2 + 1.38 * (x.tokens / maxMonthTok) : 0.04); });

    function fitCamera() {
      camera.updateProjectionMatrix();
      var target = camTarget.clone();
      function place(d) {
        camera.position.copy(target).addScaledVector(camDir, d);
        camera.lookAt(target);
        camera.updateMatrixWorld();
      }
      var probe = new T.Vector3();
      function ndcOf(x, y, z) {
        probe.set(x, y, z).project(camera);
        return { x: probe.x, y: probe.y };
      }
      var leftX = -5.5 * SPACING - 0.46, rightX = 5.5 * SPACING + 0.46;
      function solveMax(fn, goal) {
        var lo = 2.0, hi = 60;
        place(hi);
        if (fn(ndcOf) > goal) return hi;
        for (var k = 0; k < 24; k++) {
          var mid = (lo + hi) / 2;
          place(mid);
          if (fn(ndcOf) > goal) lo = mid; else hi = mid;
        }
        return hi;
      }
      var dWidth = solveMax(function (proj) {
        var a = proj(leftX, 0, 0), b = proj(rightX, 0, 0);
        return Math.abs(b.x - a.x) * 0.5;
      }, 0.86);
      var dTop = solveMax(function (proj) {
        return proj(0, maxBarH + 0.42, 0).y;
      }, 0.68);
      place(Math.max(dWidth, dTop));
    }

    function positionLabels() {
      camera.updateMatrixWorld();
      barGroup.updateMatrixWorld();
      for (var i = 0; i < labels.length; i++) {
        tmpVec.set((i - 5.5) * SPACING, 0, 0);
        barGroup.localToWorld(tmpVec);
        tmpVec.project(camera);
        var left = Math.max(2, Math.min(98, (tmpVec.x * 0.5 + 0.5) * 100));
        var key = left.toFixed(2);
        if (lastPos[i] !== key) {
          lastPos[i] = key;
          labels[i].style.left = key + '%';
        }
      }
      if (mvpPill) {
        var focusIdx = hovered >= 0 ? hovered : selected;
        if (focusIdx >= 0 && focusIdx < months.length && revealed) {
          var m = months[focusIdx];
          var h = bars[focusIdx] ? Math.max(0.12, bars[focusIdx].scale.y) : 0.4;
          tmpVec.set((focusIdx - 5.5) * SPACING, h + 0.34, 0);
          barGroup.localToWorld(tmpVec);
          tmpVec.project(camera);
          var lx = Math.max(8, Math.min(92, (tmpVec.x * 0.5 + 0.5) * 100));
          var ty = Math.max(8, Math.min(88, (-tmpVec.y * 0.5 + 0.5) * 100));
          mvpPill.style.left = lx.toFixed(2) + '%';
          mvpPill.style.top = ty.toFixed(2) + '%';
          mvpPill.style.opacity = '1';
          var textKey = focusIdx + ':' + monthCapText(m.tokens) + ':' + (hovered >= 0 ? 'h' : 's');
          if (lastPillKey !== textKey) {
            lastPillKey = textKey;
            if (mvpMonth) mvpMonth.textContent = monthShort(m.month);
            if (mvpVal) mvpVal.textContent = monthCapText(m.tokens) + ' Token';
            mvpPill.classList.toggle('is-hover', hovered >= 0);
          }
        } else {
          mvpPill.style.opacity = '0';
          lastPillKey = '';
        }
      }
    }

    function resize() {
      var w = stage.clientWidth || 0;
      var h = stage.clientHeight || 0;
      if (!w || !h) return;
      var ss = STATE.stageScale > 0 ? STATE.stageScale : 1;
      renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2) * ss);
      renderer.setSize(w, h, false);
      camera.aspect = w / h;
      fitCamera();
      applyProgress(performance.now());
      applyHover(0);
      positionLabels();
      dirty = true;
      try { renderer.render(scene, camera); } catch (e) { /* ignore */ }
    }

    function setHover(idx, cx, cy) {
      if (idx !== hovered) {
        hovered = idx;
        for (var i = 0; i < labels.length; i++) {
          var on = i === idx || (idx < 0 && i === selected);
          labels[i].classList.toggle('on', on);
        }
        canvas.style.cursor = idx >= 0 ? 'pointer' : 'default';
      }
      if (idx >= 0 && idx < months.length) {
        showTip(monthTip(months[idx]), cx, cy);
      } else {
        hideTip();
      }
    }

    function pickIndex(e) {
      var rect = canvas.getBoundingClientRect();
      if (!rect.width || !rect.height) return -1;
      pointer.x = ((e.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((e.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
      var hits = raycaster.intersectObjects(pickables, false);
      for (var i = 0; i < hits.length; i++) {
        var o = hits[i].object;
        if (o && o.userData && typeof o.userData.index === 'number') return o.userData.index;
      }
      return -1;
    }

    function onPointerMove(e) {
      var idx = pickIndex(e);
      setHover(idx, e.clientX, e.clientY);
      dirty = true;
    }
    function onPointerLeave() {
      pointer.set(-10, -10);
      setHover(-1, 0, 0);
      for (var i = 0; i < labels.length; i++) labels[i].classList.toggle('on', i === selected);
      hideTip();
      dirty = true;
    }
    function onClick(e) {
      var idx = pickIndex(e);
      if (idx >= 0) updateMonthSelection(idx);
    }
    canvas.addEventListener('pointermove', onPointerMove);
    canvas.addEventListener('pointerdown', onPointerMove);
    canvas.addEventListener('pointerleave', onPointerLeave);
    canvas.addEventListener('pointercancel', onPointerLeave);
    canvas.addEventListener('click', onClick);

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
      for (var i = 0; i < labels.length; i++) labels[i].classList.toggle('on', i === selected);
      hideTip();
      positionLabels();
      dirty = true;
    }
    function setSelected(i) {
      selected = (i == null || i < 0) ? -1 : i;
      for (var k = 0; k < labels.length; k++) labels[k].classList.toggle('on', k === selected || k === hovered);
      positionLabels();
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
            var local = (now - revealAt - i * 45) / 820;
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
        selT[i] += ((selected === i ? 1 : 0) - selT[i]) * k;
        var t = hoverT[i], s = selT[i];
        var bar = bars[i];
        bar.scale.x = 1 + 0.09 * t + 0.05 * s;
        bar.scale.z = 1 + 0.09 * t + 0.05 * s;
        bar.material.emissiveIntensity = 0.34 + 0.62 * t + 0.42 * s;
        caps[i].scale.setScalar(1 + 0.14 * t + 0.1 * s);
      }
    }

    Ticker.add(function (dt, t) {
      if (!visible) return;
      if (reduce && !dirty) {
        var busy = false;
        for (var j = 0; j < hoverT.length; j++) {
          if (Math.abs(hoverT[j] - (hovered === j ? 1 : 0)) > 0.01) busy = true;
        }
        if (!busy) return;
      }
      var now = performance.now();
      applyProgress(now);
      applyHover(dt);
      if (reduce) {
        barGroup.rotation.y = 0;
      } else {
        sway += dt;
        var pointerNX = (pointer.x >= -1 && pointer.x <= 1) ? pointer.x : 0;
        barGroup.rotation.y = Math.sin(sway * 0.4) * 0.04 + pointerNX * 0.05;
      }
      positionLabels();
      try { renderer.render(scene, camera); } catch (e) { /* keep alive */ }
      dirty = false;
    });

    return { resize: resize, enter: enter, leave: leave, setSelected: setSelected };
  }

  function buildMonthFallback(M, fbEl, labelsEl, labels, card) {
    if (!fbEl) return null;
    fbEl.hidden = false;
    fbEl.innerHTML = '';
    var months = M.monthly;
    var maxTok = 1;
    months.forEach(function (m) { if (m.tokens > maxTok) maxTok = m.tokens; });
    var cols = [];
    months.forEach(function (m, i) {
      var ratio = clamp01(m.tokens / maxTok);
      var col = ratio < 0.5 ? mixHex('#1fb4ff', '#8b6cff', ratio / 0.5) : mixHex('#8b6cff', '#ff4fa8', (ratio - 0.5) / 0.5);
      var wrap = document.createElement('div');
      wrap.className = 'mf-col';
      wrap.setAttribute('data-i', i);
      wrap.style.setProperty('--d', (i * 0.05).toFixed(2) + 's');
      var val = document.createElement('span');
      val.className = 'mf-val';
      val.textContent = monthCapText(m.tokens);
      var bar = document.createElement('div');
      bar.className = 'mf-bar';
      bar.style.height = (m.tokens > 0 ? (10 + 82 * ratio) : 3) + '%';
      bar.style.background = 'linear-gradient(180deg,' + col + ' 0%, rgba(20,30,70,0.55) 100%)';
      wrap.appendChild(val);
      wrap.appendChild(bar);
      fbEl.appendChild(wrap);
      cols.push(wrap);
      wrap.addEventListener('pointerenter', function (e) {
        wrap.classList.add('on');
        if (labels[i]) labels[i].classList.add('on');
        showTip(monthTip(m), e.clientX, e.clientY);
      });
      wrap.addEventListener('pointermove', function (e) {
        showTip(monthTip(m), e.clientX, e.clientY);
      });
      wrap.addEventListener('pointerleave', function () {
        wrap.classList.remove('on');
        if (labels[i] && STATE.ui.monthSelected !== i) labels[i].classList.remove('on');
        hideTip();
      });
      wrap.addEventListener('click', function () { updateMonthSelection(i); });
    });
    var valuesEl = document.getElementById('months-values');
    if (valuesEl) valuesEl.hidden = true;
    var pill = document.getElementById('month-mvp-pill');
    if (pill) pill.style.display = 'none';
    function setSelected(i) {
      cols.forEach(function (c, k) { c.classList.toggle('selected', k === i); });
    }
    setSelected(STATE.ui.monthSelected);
    return {
      resize: function () {},
      enter: function () {},
      leave: function () { hideTip(); },
      setSelected: setSelected
    };
  }

  /* ------------------------------------------------------------
     Share card: 1080×1920 vertical "year in a card" PNG
     ------------------------------------------------------------ */

  var SHARE_W = 1080, SHARE_H = 1920;
  var SHARE_FONT_CN = '"PingFang SC", "Hiragino Sans GB", "Noto Sans SC", "Microsoft YaHei", -apple-system, sans-serif';
  var SHARE_FONT_NUM = '"SF Pro Display", "Helvetica Neue", "PingFang SC", "Noto Sans SC", Arial, sans-serif';

  var SHARE_THEMES = {
    nebula: {
      label: '深空霓虹',
      bg: ['#0b122d', '#070b1d', '#04050e'],
      vignette: '4,5,14',
      glows: [['40,150,255', 0.42], ['146,78,255', 0.34], ['255,58,160', 0.24], ['34,232,255', 0.10]],
      grid: 'rgba(96,156,255,0.05)',
      frame: ['rgba(80,225,255,0.78)', 'rgba(139,108,255,0.52)', 'rgba(255,95,180,0.64)'],
      innerStroke: 'rgba(140,200,255,0.16)',
      logo: ['#5ff2ff', '#8b6cff', '#ff5fb0'],
      year: ['#f4fbff', '#9df1ff', '#7e9bff', '#b56cff', '#ff5fb4'],
      extrude: ['#050b20', '#08102a', '#0b1638'],
      yearGlow: 'rgba(80,200,255,0.55)',
      accent: '#22e8ff', accent2: '#8b6cff',
      pillBorder: 'rgba(120,170,255,0.28)',
      cardFill: ['rgba(24,38,82,0.92)', 'rgba(9,13,32,0.91)'],
      cardBorder: 'rgba(124,170,255,0.24)',
      barTrack: 'rgba(110,150,220,0.14)',
      sectionBar: ['#22e8ff', '#8b6cff'],
      hlFill: ['rgba(22,36,78,0.92)', 'rgba(9,13,32,0.90)'],
      collFill: 'rgba(12,18,42,0.92)'
    },
    aurora: {
      label: '极光冰川',
      bg: ['#061f29', '#071829', '#040c18'],
      vignette: '3,14,22',
      glows: [['24,214,180', 0.36], ['45,148,255', 0.36], ['110,255,214', 0.20], ['80,200,255', 0.12]],
      grid: 'rgba(80,230,210,0.05)',
      frame: ['rgba(72,245,208,0.80)', 'rgba(68,190,255,0.55)', 'rgba(140,255,220,0.60)'],
      innerStroke: 'rgba(120,235,225,0.16)',
      logo: ['#5cffe0', '#2bb8ff', '#6c8bff'],
      year: ['#f2fffc', '#a4ffec', '#63e6ff', '#5aa8ff', '#7b8cff'],
      extrude: ['#031219', '#041d28', '#062938'],
      yearGlow: 'rgba(60,240,205,0.52)',
      accent: '#3df5c8', accent2: '#38b6ff',
      pillBorder: 'rgba(90,235,215,0.30)',
      cardFill: ['rgba(12,52,66,0.92)', 'rgba(6,24,40,0.91)'],
      cardBorder: 'rgba(90,230,220,0.24)',
      barTrack: 'rgba(90,210,210,0.14)',
      sectionBar: ['#3df5c8', '#38b6ff'],
      hlFill: ['rgba(12,48,62,0.92)', 'rgba(6,24,40,0.90)'],
      collFill: 'rgba(9,38,52,0.92)'
    },
    obsidian: {
      label: '曜石流金',
      bg: ['#1b1612', '#120f0d', '#080706'],
      vignette: '10,8,6',
      glows: [['255,178,64', 0.32], ['255,110,60', 0.26], ['255,215,130', 0.20], ['255,160,70', 0.10]],
      grid: 'rgba(255,200,120,0.045)',
      frame: ['rgba(255,210,120,0.80)', 'rgba(230,145,60,0.55)', 'rgba(255,182,90,0.62)'],
      innerStroke: 'rgba(255,210,140,0.15)',
      logo: ['#ffe7a8', '#ffb84d', '#ff7a45'],
      year: ['#fffaf0', '#ffe3a3', '#ffc163', '#f59a45', '#ff7a59'],
      extrude: ['#17110b', '#24180d', '#362313'],
      yearGlow: 'rgba(255,178,72,0.50)',
      accent: '#ffc45c', accent2: '#ff8a4c',
      pillBorder: 'rgba(255,196,92,0.30)',
      cardFill: ['rgba(46,34,22,0.92)', 'rgba(20,15,11,0.92)'],
      cardBorder: 'rgba(255,196,110,0.24)',
      barTrack: 'rgba(255,200,120,0.13)',
      sectionBar: ['#ffc45c', '#ff7a45'],
      hlFill: ['rgba(44,32,20,0.92)', 'rgba(20,15,11,0.90)'],
      collFill: 'rgba(30,22,14,0.92)'
    },
    violet: {
      label: '幻紫星尘',
      bg: ['#1c0f38', '#130a28', '#090516'],
      vignette: '9,5,22',
      glows: [['164,92,255', 0.42], ['255,80,200', 0.30], ['120,110,255', 0.30], ['220,120,255', 0.12]],
      grid: 'rgba(190,140,255,0.055)',
      frame: ['rgba(205,140,255,0.80)', 'rgba(255,110,210,0.55)', 'rgba(140,130,255,0.65)'],
      innerStroke: 'rgba(210,170,255,0.17)',
      logo: ['#e4a6ff', '#a56bff', '#ff6ec7'],
      year: ['#fcf5ff', '#eac4ff', '#c08cff', '#a678ff', '#ff7ad9'],
      extrude: ['#120824', '#1d0e3b', '#2b1554'],
      yearGlow: 'rgba(190,110,255,0.55)',
      accent: '#d08cff', accent2: '#ff6ec7',
      pillBorder: 'rgba(200,140,255,0.30)',
      cardFill: ['rgba(46,26,86,0.92)', 'rgba(20,10,42,0.91)'],
      cardBorder: 'rgba(196,140,255,0.25)',
      barTrack: 'rgba(190,140,255,0.14)',
      sectionBar: ['#d08cff', '#ff6ec7'],
      hlFill: ['rgba(42,24,78,0.92)', 'rgba(20,10,42,0.90)'],
      collFill: 'rgba(32,18,62,0.92)'
    }
  };

  function currentShareTheme() {
    var k = STATE.ui && STATE.ui.shareTheme ? STATE.ui.shareTheme : 'nebula';
    return SHARE_THEMES[k] || SHARE_THEMES.nebula;
  }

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

  function shareFileNameFor(M, hideCost) {
    var y = M && M.year ? M.year : 2026;
    return 'AgentMeter-' + y + '年度分享卡' + (hideCost ? '-纯Token' : '') + '.png';
  }

  function shareFileName() {
    return shareFileNameFor(STATE.data, !!(STATE.ui && STATE.ui.shareHideCost));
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

    var rawModels = Array.isArray(M.models_ranking) ? M.models_ranking : (Array.isArray(M.by_model) ? M.by_model : []);
    var models = rawModels.filter(function (m) { return m && typeof m === 'object'; }).map(function (m) {
      var topApp = m.apps && m.apps.length ? m.apps[0] : null;
      var info = appInfo(topApp ? topApp.app : (m.app || ''));
      var appLabel = '';
      if (Array.isArray(m.apps) && m.apps.length) {
        appLabel = m.apps.slice(0, 2).map(function (a) { return a.name; }).join('、');
        if ((m.app_count || m.apps.length) > 2) appLabel += ' 等 ' + m.app_count + ' 应用';
      } else {
        appLabel = typeof m.app_name === 'string' && m.app_name ? m.app_name : info.name;
      }
      return {
        name: typeof m.key === 'string' && m.key ? modelDisplayName(m.key) : (typeof m.model === 'string' && m.model ? modelDisplayName(m.model) : '未知模型'),
        fullName: m.key || m.model || '',
        appName: appLabel,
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
    var msTotal = M.model_summary && toNum(M.model_summary.total_models) > 0 ? Math.round(toNum(M.model_summary.total_models)) : 0;
    var cacheHit = T.cache_hit_rate != null && isFinite(toNum(T.cache_hit_rate)) ? clamp01(toNum(T.cache_hit_rate)) : null;
    var persona = M.persona || { title: '年度创造者', icon: '✦', reason: '', tone: '#22e8ff' };

    var IS = M.image_stats && typeof M.image_stats === 'object' ? M.image_stats : null;
    var imgCount = IS ? Math.max(0, Math.round(toNum(IS.count))) : Math.max(0, Math.round(toNum(T.images)));
    var imgCost = IS && IS.cost_cny != null && isFinite(Number(IS.cost_cny)) ? Math.max(0, Number(IS.cost_cny)) : null;
    var imgDays = IS ? Math.max(0, Math.round(toNum(IS.days))) : 0;

    return {
      year: year,
      tokens: tokens,
      requests: requests,
      cost: cost,
      lower: lower,
      cacheHit: cacheHit,
      activeDays: activeDays,
      daysInYear: daysInYear,
      avgDay: avgDay,
      perReq: perReq,
      activePct: activePct,
      apps: apps,
      models: models,
      appCount: Math.max(apps.length, Math.round(toNum(T.app_count)) || apps.length),
      modelCount: msTotal || Math.max(models.length, Math.round(toNum(T.model_count)) || models.length),
      bestDay: bd ? bd : null,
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
      unpriced: Array.isArray(N.unpriced_models) ? N.unpriced_models : [],
      persona: persona,
      imageCount: imgCount,
      imageCost: imgCost,
      imageDays: imgDays
    };
  }

  function canvasRoundRect(ctx, x, y, w, h, r) {
    var rr = Math.max(0, Math.min(r, w / 2, h / 2));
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
    for (var i = 0; i < 170; i++) {
      var x = rng() * w;
      var y = rng() * h * 0.75;
      var r = 0.5 + rng() * 1.7;
      var a = 0.10 + rng() * 0.38;
      ctx.beginPath();
      ctx.fillStyle = 'rgba(225,235,255,' + a.toFixed(3) + ')';
      ctx.arc(x, y, r, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  function drawShareYear(ctx, text, cx, baseY, th) {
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
      ctx.fillStyle = k > 9 ? th.extrude[0] : (k > 5 ? th.extrude[1] : th.extrude[2]);
      ctx.fillText(text, cx + k * 0.55, baseY + k * 0.8);
    }
    var grad = ctx.createLinearGradient(0, baseY - 250, 0, baseY + 10);
    grad.addColorStop(0, th.year[0]);
    grad.addColorStop(0.26, th.year[1]);
    grad.addColorStop(0.52, th.year[2]);
    grad.addColorStop(0.72, th.year[3]);
    grad.addColorStop(1, th.year[4]);
    ctx.shadowColor = th.yearGlow;
    ctx.shadowBlur = 44;
    ctx.fillStyle = grad;
    ctx.fillText(text, cx, baseY);
    ctx.shadowBlur = 0;
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = 'rgba(255,255,255,0.30)';
    ctx.strokeText(text, cx, baseY);
    ctx.restore();
  }

  function drawShareStatCard(ctx, x, y, w, h, o, th) {
    ctx.save();
    var g = ctx.createLinearGradient(x, y, x + w, y + h);
    g.addColorStop(0, th.cardFill[0]);
    g.addColorStop(1, th.cardFill[1]);
    canvasRoundRect(ctx, x, y, w, h, 26);
    ctx.fillStyle = g;
    ctx.fill();
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = th.cardBorder;
    ctx.stroke();
    var hl = ctx.createLinearGradient(x, y, x + w, y);
    hl.addColorStop(0, 'rgba(255,255,255,0)');
    hl.addColorStop(0.5, o.accent + '88');
    hl.addColorStop(1, 'rgba(255,255,255,0)');
    ctx.fillStyle = hl;
    ctx.fillRect(x + 22, y + 1, w - 44, 1.5);
    var rg = ctx.createRadialGradient(x + w - 12, y + 6, 0, x + w - 12, y + 6, 130);
    rg.addColorStop(0, o.accent + '4a');
    rg.addColorStop(1, o.accent + '00');
    ctx.fillStyle = rg;
    ctx.fillRect(x + w - 160, y, 160, 160);

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.beginPath();
    ctx.fillStyle = o.accent;
    ctx.shadowColor = o.accent;
    ctx.shadowBlur = 10;
    ctx.arc(x + 36, y + 35, 6, 0, Math.PI * 2);
    ctx.fill();
    ctx.shadowBlur = 0;
    ctx.fillStyle = '#aeb9dc';
    ctx.font = '600 22px ' + SHARE_FONT_CN;
    ctx.fillText(o.label, x + 50, y + 42);

    ctx.fillStyle = '#f6faff';
    ctx.font = '700 54px ' + SHARE_FONT_NUM;
    drawCanvasFit(ctx, o.value, x + 30, y + 99, w - 60);

    ctx.fillStyle = '#8c98bd';
    ctx.font = '500 19px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, o.sub, x + 30, y + 126, w - 60);
    ctx.restore();
  }

  function drawShareSectionTitle(ctx, y, title, meta, th) {
    ctx.save();
    var barGrad = ctx.createLinearGradient(72, y - 18, 72, y + 6);
    barGrad.addColorStop(0, th.sectionBar[0]);
    barGrad.addColorStop(1, th.sectionBar[1]);
    canvasRoundRect(ctx, 72, y - 19, 5, 24, 2.5);
    ctx.fillStyle = barGrad;
    ctx.fill();
    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#e6f6ff';
    ctx.font = '700 23px ' + SHARE_FONT_CN;
    ctx.fillText(title, 90, y);
    ctx.textAlign = 'right';
    ctx.fillStyle = '#8c98bd';
    ctx.font = '500 18px ' + SHARE_FONT_CN;
    ctx.fillText(meta, 1008, y);
    ctx.restore();
  }

  function drawShareCard(ctx, M) {
    var d = buildShareData(M);
    var th = currentShareTheme();
    var hideCost = !!(STATE.ui && STATE.ui.shareHideCost);
    var W = SHARE_W, H = SHARE_H, PAD = 72, CW = W - PAD * 2;

    ctx.save();
    ctx.clearRect(0, 0, W, H);

    var bg = ctx.createLinearGradient(0, 0, 0, H);
    bg.addColorStop(0, th.bg[0]);
    bg.addColorStop(0.38, th.bg[1]);
    bg.addColorStop(1, th.bg[2]);
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, W, H);

    var gl = th.glows;
    drawShareGlow(ctx, 170, 140, 640, gl[0][0], gl[0][1]);
    drawShareGlow(ctx, 950, 300, 620, gl[1][0], gl[1][1]);
    drawShareGlow(ctx, 540, 1780, 640, gl[2][0], gl[2][1]);
    drawShareGlow(ctx, 850, 990, 500, gl[3][0], gl[3][1]);

    ctx.save();
    ctx.lineWidth = 1;
    ctx.strokeStyle = th.grid;
    for (var gx = 60; gx < W; gx += 80) {
      ctx.beginPath(); ctx.moveTo(gx, 40); ctx.lineTo(gx, H - 40); ctx.stroke();
    }
    for (var gy = 60; gy < H; gy += 80) {
      ctx.beginPath(); ctx.moveTo(40, gy); ctx.lineTo(W - 40, gy); ctx.stroke();
    }
    ctx.restore();

    drawShareStars(ctx, W, H);

    var vg = ctx.createLinearGradient(0, H * 0.68, 0, H);
    vg.addColorStop(0, 'rgba(' + th.vignette + ',0)');
    vg.addColorStop(1, 'rgba(' + th.vignette + ',0.76)');
    ctx.fillStyle = vg;
    ctx.fillRect(0, H * 0.68, W, H * 0.32);

    ctx.save();
    var fg = ctx.createLinearGradient(30, 30, W - 30, H - 30);
    fg.addColorStop(0, th.frame[0]);
    fg.addColorStop(0.5, th.frame[1]);
    fg.addColorStop(1, th.frame[2]);
    canvasRoundRect(ctx, 30, 30, W - 60, H - 60, 52);
    ctx.lineWidth = 3;
    ctx.strokeStyle = fg;
    ctx.shadowColor = th.yearGlow;
    ctx.shadowBlur = 24;
    ctx.stroke();
    ctx.shadowBlur = 0;
    canvasRoundRect(ctx, 46, 46, W - 92, H - 92, 40);
    ctx.lineWidth = 1;
    ctx.strokeStyle = th.innerStroke;
    ctx.stroke();
    ctx.restore();

    /* header: official AgentMeter icon + brand */
    ctx.save();
    var mx = PAD, my = 78;
    ctx.shadowColor = th.yearGlow;
    ctx.shadowBlur = 20;
    drawOfficialLogoIcon(ctx, mx, my, 70);
    ctx.shadowBlur = 0;

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#eef6ff';
    ctx.font = '700 34px ' + SHARE_FONT_CN;
    ctx.fillText('AgentMeter', mx + 90, my + 32);
    ctx.fillStyle = '#8fa0c8';
    ctx.font = '500 19px ' + SHARE_FONT_CN;
    ctx.fillText(d.year + ' 年度报告 · ANNUAL REPORT', mx + 90, my + 61);

    ctx.textAlign = 'right';
    ctx.fillStyle = th.accent;
    ctx.font = '700 20px ' + SHARE_FONT_NUM;
    ctx.fillText('YEAR IN A CARD', W - PAD, my + 32);
    ctx.fillStyle = '#8c98bd';
    ctx.font = '500 19px ' + SHARE_FONT_CN;
    ctx.fillText(hideCost ? '纯 Token 年度图谱' : '年度用量图谱', W - PAD, my + 61);
    ctx.restore();

    /* giant year + title */
    drawShareYear(ctx, String(d.year), W / 2, 412, th);

    ctx.save();
    ctx.textAlign = 'center';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#eaf4ff';
    ctx.font = '700 40px ' + SHARE_FONT_CN;
    ctx.fillText('年度 Agent 用量报告', W / 2, 476);
    ctx.restore();

    /* two side-by-side pills: persona badge + scope/date */
    ctx.save();
    ctx.font = '600 21px ' + SHARE_FONT_CN;
    var personaTxt = d.persona.icon + ' ' + d.persona.title;
    var scopeBits = [];
    if (d.throughDay) scopeBits.push('截至 ' + d.throughDay);
    scopeBits.push(d.scope);
    if (d.deviceCount > 1) scopeBits.push(d.deviceCount + ' 台设备');
    var scopeTxt = scopeBits.join(' · ');
    var gapP = 14;
    var maxEach = (CW - gapP) / 2;
    var w1 = Math.min(maxEach, ctx.measureText(personaTxt).width + 48);
    var w2 = Math.min(maxEach, ctx.measureText(scopeTxt).width + 48);
    var totalPW = w1 + gapP + w2;
    var x1 = (W - totalPW) / 2, x2 = x1 + w1 + gapP;
    var pillY = 506, pillH = 44;
    canvasRoundRect(ctx, x1, pillY, w1, pillH, 22);
    ctx.fillStyle = th.cardFill[1];
    ctx.fill();
    ctx.lineWidth = 1.2;
    ctx.strokeStyle = d.persona.tone || th.accent;
    ctx.stroke();
    ctx.fillStyle = d.persona.tone || th.accent;
    ctx.textAlign = 'left';
    ctx.textBaseline = 'middle';
    drawCanvasFit(ctx, personaTxt, x1 + 24, pillY + pillH / 2 + 1, w1 - 48);

    canvasRoundRect(ctx, x2, pillY, w2, pillH, 22);
    ctx.fillStyle = th.cardFill[1];
    ctx.fill();
    ctx.strokeStyle = th.pillBorder;
    ctx.stroke();
    ctx.fillStyle = '#bccbe9';
    ctx.font = '500 20px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, scopeTxt, x2 + 24, pillY + pillH / 2 + 1, w2 - 48);
    ctx.restore();

    /* four core stats */
    var gy2 = 578, gap = 20, cw = (CW - gap) / 2, ch = 138;
    var stat3 = hideCost
      ? {
          accent: '#4dffb8', label: '缓存命中率',
          value: d.cacheHit != null ? fmtPct(d.cacheHit) : fmtTokens(d.avgDay),
          sub: d.cacheHit != null ? '缓存读占输入侧 Token 比例' : '活跃日均 Token 产出'
        }
      : {
          accent: '#ffc45c', label: '估算费用', value: fmtCost(d.cost, { lower: d.lower }),
          sub: d.lower ? '按模型基础价估算 · 下界' : '按模型基础价估算'
        };
    var stats = [
      {
        accent: th.accent, label: '总 Token', value: fmtTokens(d.tokens),
        sub: d.avgDay > 0 ? '活跃日均 ' + fmtTokens(d.avgDay) + ' Token' : '全年 Token 消耗'
      },
      {
        accent: th.accent2, label: '请求数', value: fmtInt(d.requests),
        sub: d.perReq > 0 ? '平均每次 ' + fmtTokens(d.perReq) + ' Token' : '全年调用次数'
      },
      stat3,
      {
        accent: '#ff5fb0', label: '活跃天数', value: d.activeDays + ' / ' + d.daysInYear,
        sub: '出勤率 ' + fmtPct(d.activePct) + ' · 全年 ' + d.daysInYear + ' 天'
      }
    ];
    stats.forEach(function (s, i) {
      var col = i % 2, row = Math.floor(i / 2);
      drawShareStatCard(ctx, PAD + col * (cw + gap), gy2 + row * (ch + gap), cw, ch, s, th);
    });

    /* top apps */
    ctx.save();
    ctx.textBaseline = 'alphabetic';
    drawShareSectionTitle(ctx, 930, 'TOP 应用', 'TOP ' + Math.min(3, d.appCount) + ' / 共 ' + d.appCount + ' 个应用', th);
    var appRowY = 950;
    if (!d.apps.length) {
      ctx.textAlign = 'left';
      ctx.fillStyle = '#8c98bd';
      ctx.font = '500 24px ' + SHARE_FONT_CN;
      ctx.fillText('暂无应用维度的数据', PAD, appRowY + 24);
    } else {
      d.apps.slice(0, 3).forEach(function (a, i) {
        var ry = appRowY + i * 54;
        ctx.textAlign = 'left';
        ctx.fillStyle = 'rgba(140,152,189,0.95)';
        ctx.font = '700 19px ' + SHARE_FONT_NUM;
        ctx.fillText(pad2(i + 1), PAD, ry + 25);

        ctx.beginPath();
        ctx.fillStyle = a.color;
        ctx.shadowColor = a.color;
        ctx.shadowBlur = 10;
        ctx.arc(PAD + 52, ry + 17, 5, 0, Math.PI * 2);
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
        drawCanvasFit(ctx, a.name, PAD + 66, ry + 24, W - PAD - (PAD + 66) - tokW - 26);

        var barX = PAD + 66, barW = W - PAD - barX, barY = ry + 35;
        canvasRoundRect(ctx, barX, barY, barW, 6, 3);
        ctx.fillStyle = th.barTrack;
        ctx.fill();
        var bw = Math.max(6, Math.min(barW, barW * clamp01(a.share)));
        canvasRoundRect(ctx, barX, barY, bw, 6, 3);
        ctx.fillStyle = a.color;
        ctx.fill();
      });
    }
    ctx.restore();

    /* top models */
    ctx.save();
    ctx.textBaseline = 'alphabetic';
    drawShareSectionTitle(ctx, 1142, 'TOP 模型', 'TOP ' + Math.min(3, d.modelCount) + ' / 共 ' + d.modelCount + ' 个模型', th);
    var modelRowY = 1164;
    if (!d.models.length) {
      ctx.textAlign = 'left';
      ctx.fillStyle = '#8c98bd';
      ctx.font = '500 24px ' + SHARE_FONT_CN;
      ctx.fillText('暂无模型维度的数据', PAD, modelRowY + 22);
    } else {
      d.models.slice(0, 3).forEach(function (m, i) {
        var ry = modelRowY + i * 54;
        ctx.textAlign = 'left';
        ctx.fillStyle = 'rgba(140,152,189,0.95)';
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
        ctx.font = '600 24px ' + SHARE_FONT_NUM;
        drawCanvasFit(ctx, m.name, PAD + 42, ry + 22, W - PAD - (PAD + 42) - tokW - 24);

        ctx.fillStyle = 'rgba(175,188,222,0.85)';
        ctx.font = '500 16.5px ' + SHARE_FONT_CN;
        drawCanvasFit(ctx, m.appName, PAD + 42, ry + 44, W - PAD - (PAD + 42));
      });
    }
    ctx.restore();

    /* four highlight cards (including image generation summary) */
    var hy = 1338, hh = 124, hgap = 16, hw = (CW - hgap * 3) / 4;
    var highlights = [];
    highlights.push(d.bestDay
      ? { accent: th.accent, label: '最卷一天', value: mdShort(d.bestDay.date), sub: fmtTokens(d.bestDay.tokens) + ' Token' }
      : { accent: th.accent, label: '最卷一天', value: '—', sub: '暂无单日峰值' });
    highlights.push(d.bestMonth
      ? { accent: '#ff5fb0', label: '最佳月份', value: monthCn(d.bestMonth.month), sub: fmtTokens(d.bestMonth.tokens) + ' Token' }
      : { accent: '#ff5fb0', label: '最佳月份', value: '—', sub: '暂无月度峰值' });
    if (d.streak) {
      var st = d.streak;
      var range = (st.start && st.end) ? mdShort(st.start) + ' → ' + mdShort(st.end) : '年度最长连续纪录';
      highlights.push({ accent: '#4dffb8', label: '最长连续', value: Math.round(toNum(st.days)) + ' 天', sub: range });
    } else {
      highlights.push({ accent: '#4dffb8', label: '最长连续', value: '—', sub: '暂无连续记录' });
    }
    var imgSub;
    if (hideCost) {
      imgSub = d.imageDays > 0 ? '生图 ' + d.imageDays + ' 天' : (d.imageCount > 0 ? '年度累计生成' : '今年暂无生图');
    } else if (d.imageCost != null) {
      imgSub = '估算 ' + fmtCost(d.imageCost);
    } else {
      imgSub = d.imageCount > 0 ? '本机费用未计价' : '今年暂无生图';
    }
    highlights.push({ accent: '#ff9a5c', label: '年度生图', value: fmtInt(d.imageCount) + ' 张', sub: imgSub });
    highlights.forEach(function (h, i) {
      var x = PAD + i * (hw + hgap);
      ctx.save();
      var g = ctx.createLinearGradient(x, hy, x + hw, hy + hh);
      g.addColorStop(0, th.hlFill[0]);
      g.addColorStop(1, th.hlFill[1]);
      canvasRoundRect(ctx, x, hy, hw, hh, 22);
      ctx.fillStyle = g;
      ctx.fill();
      ctx.lineWidth = 1.4;
      ctx.strokeStyle = th.cardBorder;
      ctx.stroke();
      var rg = ctx.createRadialGradient(x + hw - 10, hy + 4, 0, x + hw - 10, hy + 4, 110);
      rg.addColorStop(0, h.accent + '40');
      rg.addColorStop(1, h.accent + '00');
      ctx.fillStyle = rg;
      ctx.fillRect(x + hw - 130, hy, 130, 130);

      ctx.beginPath();
      ctx.fillStyle = h.accent;
      ctx.arc(x + 25, hy + 31, 5, 0, Math.PI * 2);
      ctx.fill();
      ctx.textAlign = 'left';
      ctx.textBaseline = 'alphabetic';
      ctx.fillStyle = '#aeb9dc';
      ctx.font = '600 20px ' + SHARE_FONT_CN;
      ctx.fillText(h.label, x + 38, hy + 38);
      ctx.fillStyle = '#f4faff';
      ctx.font = '700 35px ' + SHARE_FONT_NUM;
      drawCanvasFit(ctx, h.value, x + 23, hy + 82, hw - 42);
      ctx.fillStyle = '#8c98bd';
      ctx.font = '500 16.5px ' + SHARE_FONT_CN;
      drawCanvasFit(ctx, h.sub, x + 23, hy + 109, hw - 42);
      ctx.restore();
    });

    /* collection bar */
    var cy = 1478, chh = 56;
    ctx.save();
    canvasRoundRect(ctx, PAD, cy, CW, chh, 28);
    ctx.fillStyle = th.collFill;
    ctx.fill();
    ctx.lineWidth = 1.4;
    ctx.strokeStyle = th.cardBorder;
    ctx.stroke();
    ctx.beginPath();
    ctx.strokeStyle = th.cardBorder;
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
    ctx.fillStyle = '#aeb9dc';
    ctx.fillText('年度奖章', PAD + 72, cy + chh / 2 + 1);
    ctx.font = '700 28px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#fff3d0';
    ctx.fillText(d.medals + ' 枚', PAD + 178, cy + chh / 2 + 1);

    ctx.font = '700 26px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#b388ff';
    ctx.fillText('◆', PAD + CW / 2 + 34, cy + chh / 2 + 1);
    ctx.font = '500 21px ' + SHARE_FONT_CN;
    ctx.fillStyle = '#aeb9dc';
    ctx.fillText('年度卡牌', PAD + CW / 2 + 72, cy + chh / 2 + 1);
    ctx.font = '700 28px ' + SHARE_FONT_NUM;
    ctx.fillStyle = '#efe6ff';
    var cardsTxt = d.cardsCollected + ' 张' + (d.cardsDistinct > 0 ? ' · ' + d.cardsDistinct + ' 种' : '');
    drawCanvasFit(ctx, cardsTxt, PAD + CW / 2 + 178, cy + chh / 2 + 1, CW / 2 - 178 - 28);
    ctx.restore();

    /* compact single-line basis notes above dedicated QR footer */
    ctx.save();
    var sep = ctx.createLinearGradient(PAD, 0, W - PAD, 0);
    sep.addColorStop(0, 'rgba(124,170,255,0)');
    sep.addColorStop(0.5, th.cardBorder);
    sep.addColorStop(1, 'rgba(124,170,255,0)');
    ctx.fillStyle = sep;
    ctx.fillRect(PAD, 1556, CW, 1.2);

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = 'rgba(180,192,224,0.88)';
    ctx.font = '500 18px ' + SHARE_FONT_CN;
    var metaLine = [];
    if (d.throughDay) metaLine.push('数据截至 ' + d.throughDay);
    metaLine.push(d.scope);
    if (d.deviceCount > 1) metaLine.push(d.deviceCount + ' 台设备');
    metaLine.push(hideCost ? '本地账本与同步日汇总' : d.basis);
    drawCanvasFit(ctx, metaLine.join(' · '), PAD, 1588, CW);

    var costNote;
    if (hideCost) {
      costNote = '纯 Token 口径：已隐藏全部费用金额（含生图费用），仅展示 Token、请求与活跃统计';
    } else if (d.lower) {
      costNote = '费用说明：下界估算（' + d.unpriced.length + ' 个模型未计价），按模型基础价折算，不含峰谷倍率';
    } else {
      costNote = '费用说明：按模型基础价折算的估算值，不含峰谷倍率；生图费用为本机 Codex 估算';
    }
    ctx.fillStyle = hideCost ? 'rgba(170,230,210,0.86)' : 'rgba(168,181,216,0.88)';
    ctx.font = '500 17px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, costNote, PAD, 1618, CW);
    ctx.restore();

    /* dedicated bottom QR footer zone (drawn last so nothing overlays the QR) */
    ctx.save();
    var sep2 = ctx.createLinearGradient(PAD, 0, W - PAD, 0);
    sep2.addColorStop(0, 'rgba(124,170,255,0.08)');
    sep2.addColorStop(0.5, th.cardBorder);
    sep2.addColorStop(1, 'rgba(124,170,255,0.08)');
    ctx.fillStyle = sep2;
    ctx.fillRect(PAD, 1640, CW, 1.2);

    drawOfficialLogoIcon(ctx, PAD, 1672, 62);

    var qrSize = 200, qrX = W - PAD - qrSize, qrY = 1648;
    var leftTextMaxW = qrX - (PAD + 78) - 28;

    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#f4faff';
    ctx.font = '700 30px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, '扫码获取 AgentMeter', PAD + 78, 1702, leftTextMaxW);

    ctx.fillStyle = '#b9c6e8';
    ctx.font = '500 20px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, '查看我的年度报告 · 本地优先的 Agent 用量统计', PAD + 78, 1734, leftTextMaxW);

    ctx.fillStyle = th.accent;
    ctx.font = '700 23px ' + SHARE_FONT_NUM;
    drawCanvasFit(ctx, PROJECT_LINK_LABEL, PAD, 1794, qrX - PAD - 28);

    ctx.fillStyle = 'rgba(160,175,210,0.88)';
    ctx.font = '500 16px ' + SHARE_FONT_CN;
    drawCanvasFit(ctx, '由 AgentMeter 生成 · 仅包含用量统计，不含会话正文与密钥', PAD, 1828, qrX - PAD - 28);
    ctx.restore();

    drawOfficialQR(ctx, qrX, qrY, qrSize);

    ctx.restore();
  }

  function renderShareCard() {
    var canvas = document.getElementById('share-canvas');
    if (!canvas || !STATE.data) return null;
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

  function copySharePng() {
    var canvas = document.getElementById('share-canvas');
    if (!canvas) { showToast('分享卡尚未准备好'); return; }
    if (canvas.getAttribute('data-ready') !== '1') renderShareCard();
    if (!navigator.clipboard || typeof navigator.clipboard.write !== 'function' || typeof window.ClipboardItem !== 'function') {
      showToast('当前环境不支持直接复制图片，请点击「保存 PNG」');
      return;
    }
    try {
      canvas.toBlob(function (blob) {
        if (!blob) { showToast('图片生成失败，请重试'); return; }
        try {
          navigator.clipboard.write([new window.ClipboardItem({ 'image/png': blob })]).then(function () {
            showToast('分享卡图片已复制到剪贴板');
          }, function () {
            showToast('复制未获授权，请点击「保存 PNG」');
          });
        } catch (e) { showToast('当前环境不支持直接复制图片，请点击「保存 PNG」'); }
      }, 'image/png');
    } catch (e) { showToast('当前环境不支持直接复制图片，请点击「保存 PNG」'); }
  }

  function buildSummaryText() {
    var M = STATE.data;
    if (!M) return '';
    var d = buildShareData(M);
    var hideCost = !!(STATE.ui && STATE.ui.shareHideCost);
    var lines = [
      d.year + ' 年度 Agent 用量报告 · ' + d.persona.title,
      '总 Token：' + fmtTokens(d.tokens) + '｜请求：' + fmtInt(d.requests) + ' 次｜活跃：' + d.activeDays + '/' + d.daysInYear + ' 天'
    ];
    if (d.cacheHit != null) lines.push('缓存命中率：' + fmtPct(d.cacheHit));
    if (!hideCost) lines.push('估算费用：' + fmtCost(d.cost, { lower: d.lower }) + (d.lower ? '（下界，部分模型未计价）' : ''));
    if (d.apps.length) {
      lines.push('主力应用：' + d.apps.slice(0, 3).map(function (a) { return a.name + ' ' + fmtPct(a.share, 0); }).join('、'));
    }
    if (d.models.length) {
      lines.push('TOP 模型：' + d.models.slice(0, 3).map(function (m) { return m.name; }).join('、') + '（全年共 ' + d.modelCount + ' 个模型）');
    }
    if (d.bestDay) lines.push('最卷一天：' + d.bestDay.date + '（' + fmtTokens(d.bestDay.tokens) + ' Token）');
    lines.push('年度生图：' + fmtInt(d.imageCount) + ' 张' + (!hideCost && d.imageCost != null ? '（本机估算 ' + fmtCost(d.imageCost) + '）' : ''));
    lines.push('扫码获取 AgentMeter：' + PROJECT_LINK_LABEL);
    lines.push('—— 由 AgentMeter 生成');
    return lines.join('\n');
  }

  function copyShareText() {
    var text = buildSummaryText();
    if (!text) { showToast('暂无年度数据可复制'); return; }
    function fallbackCopy() {
      try {
        var ta = document.createElement('textarea');
        ta.value = text;
        ta.style.position = 'fixed';
        ta.style.opacity = '0';
        document.body.appendChild(ta);
        ta.select();
        var ok = document.execCommand('copy');
        document.body.removeChild(ta);
        showToast(ok ? '年度摘要文案已复制' : '复制失败，请手动选择文字复制');
      } catch (e) { showToast('复制失败，请重试'); }
    }
    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      try {
        navigator.clipboard.writeText(text).then(function () {
          showToast('年度摘要文案已复制');
        }, function () { fallbackCopy(); });
        return;
      } catch (e) { /* fallback */ }
    }
    fallbackCopy();
  }

  /* ------------------------------------------------------------
     Global events
     ------------------------------------------------------------ */

  function initGlobalEvents() {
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

    document.addEventListener('pointermove', function (e) {
      var t = e.target;
      if (!t || !t.closest) return;
      var imgCol = t.closest('.ip-bar-col');
      if (imgCol) {
        var imk = imgCol.getAttribute('data-img-month') || '';
        var imc = toNum(imgCol.getAttribute('data-img-count'));
        showTip('<div class="tt"><span>' + esc(monthCn(imk)) + '</span><span>月度生图</span></div>' +
          '<div class="tr"><span>生成图片</span><b>' + esc(fmtInt(imc)) + ' 张</b></div>', e.clientX, e.clientY);
        return;
      }
      var cell = t.closest('.cal-cell, .mid-bar');
      if (cell && cell.getAttribute('data-date')) {
        showTip(calTip(cell), e.clientX, e.clientY);
      } else if (t.id !== 'month-canvas' && !(t.closest && t.closest('.months-fallback'))) {
        hideTip();
      }

      if (STATE.page === 1) {
        var compEl = t.closest('[data-comp-idx], [data-hover-comp]');
        if (compEl) {
          var raw = compEl.getAttribute('data-comp-idx');
          if (raw == null) raw = compEl.getAttribute('data-hover-comp');
          var idx = parseInt(raw, 10);
          if (isFinite(idx) && STATE.ui.structHover !== idx) applyStructureHover(idx);
        }
      }
    }, { passive: true });

    document.addEventListener('pointerout', function (e) {
      var t = e.target;
      if (!t || !t.closest || STATE.page !== 1) return;
      var inComp = t.closest('.compose-card');
      if (inComp) {
        var rel = e.relatedTarget;
        var stillIn = rel && rel.closest && rel.closest('.compose-card');
        if (!stillIn && STATE.ui.structHover !== -1) applyStructureHover(-1);
      }
    }, { passive: true });

    document.addEventListener('pointerleave', function () { hideTip(); }, { passive: true });

    document.addEventListener('input', function (e) {
      var t = e.target;
      if (t && t.id === 'model-search' && STATE.ui) {
        STATE.ui.modelsQuery = t.value || '';
        updateModelsDynamic(true);
      }
    });

    document.addEventListener('click', function (e) {
      var t = e.target;
      if (!t || !t.closest) return;

      if (STATE.ui && STATE.ui.overlay) {
        var closeEl = t.closest('[data-close-overlay]');
        if (closeEl) {
          var kind = closeEl.getAttribute('data-close-overlay');
          if (kind !== 'bg' || e.target === closeEl) {
            closeOverlay();
            e.preventDefault();
            return;
          }
        }
        var goInOverlay = t.closest('#overlay-root [data-goto]');
        if (goInOverlay) {
          var gi = parseInt(goInOverlay.getAttribute('data-goto'), 10);
          closeOverlay();
          if (isFinite(gi) && Pager.ready()) Pager.go(gi);
          return;
        }
        if (t.closest('.overlay-panel')) return;
      }

      var saveBtn = t.closest('#share-save');
      if (saveBtn) { if (e.detail > 0) saveBtn.blur(); saveShareCard(); return; }
      var copyPngBtn = t.closest('#share-copy');
      if (copyPngBtn) { if (e.detail > 0) copyPngBtn.blur(); copySharePng(); return; }
      var copyTxtBtn = t.closest('#share-copy-text');
      if (copyTxtBtn) { if (e.detail > 0) copyTxtBtn.blur(); copyShareText(); return; }

      var dirBtn = t.closest('[data-open-directory]');
      if (dirBtn) {
        if (e.detail > 0) dirBtn.blur();
        if (STATE.ui.overlay === 'directory') closeOverlay();
        else openDirectory();
        return;
      }

      var segBtn = t.closest('.seg-btn[data-seg-group]');
      if (segBtn) {
        var group = segBtn.getAttribute('data-seg-group');
        var val = segBtn.getAttribute('data-seg-val');
        if (e.detail > 0) segBtn.blur();
        if (group === 'structScale') {
          STATE.ui.structScale = val; syncSegButtons(group, val); updateStructureDynamic();
        } else if (group === 'calMetric') {
          STATE.ui.calMetric = val; syncSegButtons(group, val); updateCalendarDynamic();
        } else if (group === 'appsSort') {
          STATE.ui.appsSort = val; syncSegButtons(group, val); updateAppsDynamic();
        } else if (group === 'modelsSort') {
          STATE.ui.modelsSort = val; syncSegButtons(group, val); updateModelsDynamic(false);
        } else if (group === 'medalTier') {
          STATE.ui.medalTier = val; STATE.ui.medalsExpanded = false; syncSegButtons(group, val); updateMedalsWall();
        } else if (group === 'shareTheme') {
          STATE.ui.shareTheme = val; syncSegButtons(group, val); renderShareCard();
        }
        return;
      }

      var mBtn = t.closest('[data-month-idx]');
      if (mBtn) {
        var mi = parseInt(mBtn.getAttribute('data-month-idx'), 10);
        if (isFinite(mi)) updateMonthSelection(mi);
        if (e.detail > 0) mBtn.blur();
        return;
      }

      var mRow = t.closest('[data-model-key]');
      if (mRow) {
        var mk = mRow.getAttribute('data-model-key');
        STATE.ui.expandedModel = STATE.ui.expandedModel === mk ? null : mk;
        updateModelsDynamic(false);
        return;
      }

      var appDetail = t.closest('[data-app-detail]');
      if (appDetail) {
        openAppDetail(appDetail.getAttribute('data-app-detail'));
        return;
      }

      var actEl = t.closest('[data-action]');
      if (actEl) {
        var act = actEl.getAttribute('data-action');
        if (act === 'apps-toggle-expand') {
          STATE.ui.appsExpanded = !STATE.ui.appsExpanded; updateAppsDynamic();
        } else if (act === 'model-search-clear') {
          STATE.ui.modelsQuery = '';
          var inp = document.getElementById('model-search');
          if (inp) { inp.value = ''; try { inp.focus(); } catch (e1) {} }
          updateModelsDynamic(true);
        } else if (act === 'medals-toggle-expand') {
          STATE.ui.medalsExpanded = !STATE.ui.medalsExpanded; updateMedalsWall();
        } else if (act === 'cards-toggle-expand') {
          STATE.ui.cardsExpanded = !STATE.ui.cardsExpanded; updateCardsDynamic();
        } else if (act === 'share-toggle-cost') {
          STATE.ui.shareHideCost = !STATE.ui.shareHideCost; updateSharePrivacyUI();
        }
        if (e.detail > 0) actEl.blur();
        return;
      }

      var medalCard = t.closest('.medal-card');
      if (medalCard) {
        var flipped = medalCard.classList.toggle('is-flipped');
        medalCard.setAttribute('aria-pressed', flipped ? 'true' : 'false');
        return;
      }

      var goEl = t.closest('[data-goto]');
      if (goEl && Pager.ready()) {
        var idx = parseInt(goEl.getAttribute('data-goto'), 10);
        if (isFinite(idx)) Pager.go(idx);
        if (e.detail > 0) goEl.blur();
      }
    });

    document.addEventListener('keydown', function (e) {
      if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey) return;
      if (!Pager.ready()) return;
      var t = e.target;
      var tag = t && t.tagName ? String(t.tagName).toLowerCase() : '';
      var inField = tag === 'input' || tag === 'textarea' || tag === 'select' || (t && t.isContentEditable);
      var k = e.key || '';

      if (k === 'Escape') {
        if (STATE.ui && STATE.ui.overlay) {
          closeOverlay();
          e.preventDefault();
          return;
        }
        if (tag === 'input' && t.id === 'model-search') {
          if (t.value) {
            STATE.ui.modelsQuery = '';
            t.value = '';
            updateModelsDynamic(true);
          } else {
            t.blur();
          }
          e.preventDefault();
          return;
        }
        return;
      }

      if (inField) return;

      if (STATE.ui && STATE.ui.overlay) {
        if (k === 'g' || k === 'G') { closeOverlay(); e.preventDefault(); }
        return;
      }

      if (k === 'g' || k === 'G') {
        openDirectory();
        e.preventDefault();
        return;
      }

      var isSpace = k === ' ' || k === 'Spacebar' || e.code === 'Space';
      if ((isSpace || k === 'Enter') && t && t.closest) {
        var roleBtn = t.closest('[role="button"]');
        if (roleBtn && tag !== 'button' && tag !== 'a') {
          if (typeof roleBtn.click === 'function') roleBtn.click();
          e.preventDefault();
          return;
        }
      }

      var interactive = tag === 'button' || tag === 'a' || tag === 'summary';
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
        try { updateModelsSummaryAndFoot(); } catch (e) { /* optional */ }
        try { renderShareCard(); } catch (e) { /* optional */ }
      } catch (e) {
        try { renderEmpty(); } catch (e2) { /* ignore */ }
      }
    } else {
      renderEmpty();
    }
    try { initCosmic(); } catch (e) { document.body.classList.add('no-webgl'); }
    try { initGlobalEvents(); } catch (e) { /* ignore */ }

    window.__YEAR_REPORT__ = {
      go: function (i, instant) { if (Pager.ready()) Pager.go(i, instant); },
      current: function () { return Pager.ready() ? Pager.current() : -1; },
      relayout: function () { layoutStages(); if (Pager.ready()) Pager.go(Pager.current(), true); }
    };
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})();
