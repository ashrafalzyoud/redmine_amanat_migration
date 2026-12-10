// Optional browser regression; requires Playwright + Chromium in a test environment only.
const assert = require('assert');
const fs = require('fs');
const {chromium} = require('playwright');
(async () => {
  const browser = await chromium.launch({headless: true, args:['--no-sandbox']});
  try {
    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    const fields = Array.from({length:2000}, (_,i)=>[String(i+1),'field '+(i+1)]);
    await page.setContent(`<form><input type="hidden" id="amanat-financial-rules-json" value='{"no_company":{"old":{"68":"zero"}}}'>
      <script type="application/json" id="amanat-financial-fields">${JSON.stringify(fields)}</script>
      <select id="amanat-financial-case"><option value="no_company">Case 1</option><option value="mixed">Case 5</option></select>
      <input id="amanat-financial-search"><table><tbody id="amanat-financial-rows"></tbody></table>
      <button type="button" id="amanat-financial-prev">Prev</button><span id="amanat-financial-page"></span><button type="button" id="amanat-financial-next">Next</button></form>`);
    const start = Date.now();
    await page.addScriptTag({content:fs.readFileSync(require.resolve('../assets/javascripts/amanat_financial_settings.js'),'utf8')});
    assert.equal(await page.locator('#amanat-financial-rows tr').count(),20);
    assert.equal(await page.locator('#amanat-financial-rows select').count(),40);
    assert.equal(await page.locator('#amanat-financial-rows option').count(),120);
    await page.locator('#amanat-financial-search').fill('field 68');
    const old = page.locator('#amanat-financial-rows select').first();
    assert.equal(await old.inputValue(),'zero');
    await old.focus();
    await old.selectOption('field:293');
    await page.locator('#amanat-financial-search').focus();
    await page.locator('#amanat-financial-case').selectOption('mixed');
    await page.locator('#amanat-financial-rows select').first().selectOption('same');
    await page.locator('#amanat-financial-case').selectOption('no_company');
    assert.equal(await page.locator('#amanat-financial-rows select').first().inputValue(),'field:293');
    const rules = JSON.parse(await page.locator('#amanat-financial-rules-json').inputValue());
    assert.equal(rules.no_company.old['68'],'field:293');
    assert.equal(rules.mixed.old['68'],'same');
    await page.locator('#amanat-financial-search').fill('');
    await page.locator('#amanat-financial-next').click();
    assert.ok((await page.locator('#amanat-financial-rows th').first().textContent()).includes('#21'));
    assert.ok(await page.locator('#amanat-financial-rows option').count() <= 160);
    assert.deepStrictEqual(errors,[]);
    console.log('Browser checks passed: 2000 fields, 20 rows, 40 selectors; edits survive case/search/page changes. Elapsed '+(Date.now()-start)+' ms.');
  } finally {await browser.close();}
})().catch(e=>{console.error(e);process.exit(1);});
