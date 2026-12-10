/* Redmine's own custom field value names are preserved. This is intentionally
   limited to the first post-migration edit form for the new Amanat issue. */
(function () {
  'use strict';

  function install() {
    var holder = document.getElementById('amanat-numbering-options');
    if (!holder) return;
    var payload;
    try { payload = JSON.parse(holder.textContent || '{}'); }
    catch (_) { return; }
    var form = holder.closest('form') || document.querySelector('form#issue-form') ||
      document.querySelector('form.edit_issue');
    if (!form) return;

    function control(id) {
      var name = 'issue[custom_field_values][' + id + ']';
      return Array.prototype.find.call(form.querySelectorAll('input,select,textarea'), function (el) {
        return el.name === name;
      });
    }

    function replaceWithList(id, options) {
      if (!Array.isArray(options) || !options.length) return;
      var old = control(id);
      if (!old || old.multiple || old.getAttribute('data-amanat-rendered') === '1') return;
      // No substitution when the current field has multi-valued controls.
      var next = document.createElement('select');
      next.name = old.name;
      next.id = old.id;
      next.className = old.className || '';
      next.required = old.required;
      next.setAttribute('data-amanat-rendered', '1');
      var empty = document.createElement('option');
      empty.value = '';
      empty.textContent = '— اختر من خيارات Redmine —';
      next.appendChild(empty);
      var current = String(old.value || '');
      options.forEach(function (entry) {
        if (!Array.isArray(entry) || entry.length !== 2) return;
        var opt = document.createElement('option');
        opt.textContent = String(entry[0]);
        opt.value = String(entry[1]);
        next.appendChild(opt);
      });
      // If a value already exists but isn't a current allowed option, leave
      // the native control alone rather than silently dropping the value.
      if (current && !Array.prototype.some.call(next.options, function (o) { return o.value === current; })) return;
      next.value = current;
      old.replaceWith(next);
    }

    var ids = payload.ids || {};
    replaceWithList(ids.general || 536, payload.general);
    replaceWithList(ids.sub || 537, payload.sub);

    // Only text-compatible Redmine field formats support arbitrary text.
    // List/enumeration formats MUST NOT be faked as text: model validation
    // would reject an arbitrary number on submit.
    if (payload.commitment_text) {
      var old = control(ids.commitment || 418);
      if (old && old.tagName !== 'TEXTAREA' && old.type !== 'text' && old.type !== 'number') {
        var text = document.createElement('input');
        text.type = 'text';
        text.name = old.name;
        text.id = old.id;
        text.className = old.className || '';
        text.value = old.value || '';
        text.required = true;
        text.autocomplete = 'off';
        text.placeholder = 'اكتب رقم الالتزام';
        old.replaceWith(text);
      } else if (old) {
        old.setAttribute('placeholder', 'اكتب رقم الالتزام');
      }
    }
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', install);
  else install();
  document.addEventListener('turbo:load', install);
})();
