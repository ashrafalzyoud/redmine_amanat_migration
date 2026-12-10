/* Place the authorized link in Redmine's original issue action bar.
   Never add any link for a tender/company/payment: the server partial does not
   render its source for an ineligible Issue. No Redmine core views are patched. */
(function () {
  'use strict';

  function installAction() {
    var source = document.getElementById('amanat-action-source');
    var action = document.getElementById('amanat-migration-form');
    if (!source || !action) return;

    var content = document.getElementById('content');
    if (!content) return;
    var contextuals = content.querySelectorAll('.contextual');
    var toolbar = null;
    for (var i = 0; i < contextuals.length; i++) {
      var node = contextuals[i];
      // Ignore quote buttons and edit controls nested inside the issue body.
      if (!node.closest('.issue') && !node.closest('.description') && !node.closest('.journal')) {
        toolbar = node;
        break;
      }
    }
    if (!toolbar) {
      // Avoid a misplaced visible button inside issue attributes; fail closed.
      return;
    }

    var links = toolbar.querySelectorAll('a');
    var after = null;
    for (var j = 0; j < links.length; j++) {
      var current = links[j];
      var href = current.getAttribute('href') || '';
      var classes = current.className || '';
      if (/icon-copy/.test(classes) || /(?:\/copy(?:\?|$)|copy_from=)/.test(href)) {
        after = current;
        break;
      }
      if (!after && (/icon-edit/.test(classes) || /\/edit(?:\?|$)/.test(href))) after = current;
    }
    if (after) after.insertAdjacentElement('afterend', action);
    else toolbar.appendChild(action);
    source.remove();
    var button = document.getElementById('amanat-migration-action');
    if (button) button.addEventListener('click', function (event) {
      if (!window.confirm('هل تريد بدء ترحيل هذا البند؟ إذا توفر أكثر من نوع أمانات في المشروع ستختار النوع قبل التنفيذ.')) {
        event.preventDefault();
      }
    });
    // Prevent a second POST without cancelling the browser's first submission.
    var isSubmitting = false;
    action.addEventListener('submit', function (event) {
      if (isSubmitting) { event.preventDefault(); return; }
      isSubmitting = true;
    });
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', installAction);
  else installAction();
  document.addEventListener('turbo:load', installAction);
})();
