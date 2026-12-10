/* Bounded DOM: one case, 20 rows, source options only in the focused select. */
(function (root) {
  'use strict';
  function compact(input) {
    var result = {};
    Object.keys(input).forEach(function (scenario) {
      Object.keys(input[scenario]).forEach(function (side) {
        Object.keys(input[scenario][side]).forEach(function (id) {
          var value = input[scenario][side][id];
          if (!value || value === 'default') return;
          if (!result[scenario]) result[scenario] = {};
          if (!result[scenario][side]) result[scenario][side] = {};
          result[scenario][side][id] = value;
        });
      });
    });
    return result;
  }
  function change(rules, scenario, side, id, value) {
    if (!rules[scenario]) rules[scenario] = {};
    if (!rules[scenario][side]) rules[scenario][side] = {};
    if (value === 'default') delete rules[scenario][side][id];
    else rules[scenario][side][id] = value;
  }
  function page(fields, query, index) {
    query = query.trim().toLowerCase();
    var selected = fields.filter(function (f) { return (f[0] + ' ' + f[1]).toLowerCase().indexOf(query) !== -1; });
    var count = Math.max(1, Math.ceil(selected.length / 20));
    index = Math.max(0, Math.min(index, count - 1));
    return {rows: selected.slice(index * 20, index * 20 + 20), index: index, count: count, total: selected.length};
  }
  if (typeof module !== 'undefined' && module.exports) module.exports = {compact: compact, change: change, page: page};
  function init() {
    var hidden = document.getElementById('amanat-financial-rules-json');
    var rows = document.getElementById('amanat-financial-rows');
    if (!hidden || !rows || hidden.dataset.initialized) return;
    hidden.dataset.initialized = '1';
    var fields = JSON.parse(document.getElementById('amanat-financial-fields').textContent);
    var rules = compact(JSON.parse(hidden.value));
    var names = {};
    fields.forEach(function (f) { names[f[0]] = f[1]; });
    var caseInput = document.getElementById('amanat-financial-case');
    var search = document.getElementById('amanat-financial-search');
    var prev = document.getElementById('amanat-financial-prev');
    var next = document.getElementById('amanat-financial-next');
    var index = 0;
    function sync() { hidden.value = JSON.stringify(compact(rules)); }
    function option(select, text, value) {
      var opt = document.createElement('option');
      opt.textContent = text; opt.value = value; select.appendChild(opt);
    }
    function basic(select, value) {
      select.textContent = '';
      option(select, 'قاعدة الحالة (افتراضي)', 'default');
      option(select, '0 — تصفير', 'zero');
      option(select, 'نفس قيمة الخانة الأصلية', 'same');
      if (value.indexOf('field:') === 0) {
        var id = value.slice(6);
        option(select, 'قيمة ' + (names[id] || '') + ' (#' + id + ') من البند الأصلي', value);
      }
      select.value = value;
    }
    function picker(id, name, side, scenario) {
      var select = document.createElement('select');
      select.className = 'amanat-input';
      select.setAttribute('aria-label', (side === 'old' ? 'القديم — ' : 'الجديد — ') + name);
      var value = ((rules[scenario] || {})[side] || {})[id] || 'default';
      basic(select, value);
      select.addEventListener('focus', function () {
        var current = select.value;
        basic(select, current);
        fields.forEach(function (f) {
          if ('field:' + f[0] !== current) option(select, 'قيمة ' + f[1] + ' (#' + f[0] + ') من البند الأصلي', 'field:' + f[0]);
        });
        select.value = current;
      });
      select.addEventListener('change', function () { change(rules, scenario, side, id, select.value); sync(); });
      select.addEventListener('blur', function () { basic(select, select.value); });
      return select;
    }
    function render() {
      var result = page(fields, search.value, index);
      index = result.index;
      rows.textContent = '';
      result.rows.forEach(function (field) {
        var tr = document.createElement('tr');
        var th = document.createElement('th');
        th.scope = 'row'; th.textContent = field[1] + ' (#' + field[0] + ')'; tr.appendChild(th);
        ['old', 'new'].forEach(function (side) {
          var td = document.createElement('td'); td.appendChild(picker(field[0], field[1], side, caseInput.value)); tr.appendChild(td);
        });
        rows.appendChild(tr);
      });
      document.getElementById('amanat-financial-page').textContent = ' صفحة ' + (index + 1) + ' / ' + result.count + ' — ' + result.total + ' حقل ';
      prev.disabled = index === 0; next.disabled = index + 1 === result.count;
    }
    prev.addEventListener('click', function () { index--; render(); });
    next.addEventListener('click', function () { index++; render(); });
    caseInput.addEventListener('change', function () { index = 0; render(); });
    search.addEventListener('input', function () { index = 0; render(); });
    hidden.form.addEventListener('submit', sync);
    sync(); render();
  }
  if (typeof document !== 'undefined') {
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
    else init();
  }
}(this));
