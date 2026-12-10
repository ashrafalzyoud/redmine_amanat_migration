// Test-only dependency: jsdom 26. No new Redmine runtime dependency.
const assert = require('assert');
const fs = require('fs');
const {JSDOM} = require('jsdom');
const script = fs.readFileSync(require.resolve('../assets/javascripts/amanat_financial_settings.js'),'utf8');
for (const count of [100, 2000, 10000]) {
  const fields = Array.from({length:count}, (_,i)=>[String(i+1),'field '+(i+1)]);
  const dom = new JSDOM(`<form><input type="hidden" name="settings[item_financial_rules_json]" id="amanat-financial-rules-json" value='{"no_company":{"old":{"68":"zero"}}}'>
    <script type="application/json" id="amanat-financial-fields">${JSON.stringify(fields)}</script>
    <select id="amanat-financial-case"><option value="no_company">Case 1</option><option value="mixed">Case 5</option></select>
    <input id="amanat-financial-search"><table><tbody id="amanat-financial-rows"></tbody></table>
    <button type="button" id="amanat-financial-prev">Prev</button><span id="amanat-financial-page"></span><button type="button" id="amanat-financial-next">Next</button></form>`, {runScripts:'outside-only'});
  const w=dom.window, d=w.document, q=s=>d.querySelector(s), all=s=>d.querySelectorAll(s);
  const change=(el,value,type='change')=>{el.value=value;el.dispatchEvent(new w.Event(type,{bubbles:true}));};
  const started=Date.now();
  w.eval(script);d.dispatchEvent(new w.Event('DOMContentLoaded'));
  assert.equal(all('#amanat-financial-rows tr').length,20);
  assert.equal(all('#amanat-financial-rows select').length,40);
  assert.equal(all('#amanat-financial-rows option').length,120);
  change(q('#amanat-financial-search'),'field 68','input');
  const old=q('#amanat-financial-rows select');assert.equal(old.value,'zero');
  old.focus();change(old,'field:93');q('#amanat-financial-search').focus();
  assert.ok(all('#amanat-financial-rows option').length<=160);
  change(q('#amanat-financial-case'),'mixed');
  change(q('#amanat-financial-rows select'),'same');
  change(q('#amanat-financial-case'),'no_company');
  assert.equal(q('#amanat-financial-rows select').value,'field:93');
  const rules=JSON.parse(q('#amanat-financial-rules-json').value);
  assert.equal(rules.no_company.old['68'],'field:93');assert.equal(rules.mixed.old['68'],'same');
  change(q('#amanat-financial-search'),'','input');q('#amanat-financial-next').click();
  assert.ok(q('#amanat-financial-rows th').textContent.includes('#21'));
  assert.ok(all('#amanat-financial-rows option').length<=160);
  assert.equal(new w.FormData(q('form')).get('settings[item_financial_rules_json]'),JSON.stringify(rules));
  console.log('DOM simulation passed: '+count+' fields; 20 rows/40 selects; edit, source selection, search, case/page switching and serialization. '+(Date.now()-started)+' ms');
  w.close();
}
