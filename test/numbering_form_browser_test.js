const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(__dirname + '/../assets/javascripts/amanat_numbering_form.js', 'utf8');

function test(payload, inputValues) {
  const controls = [];
  function makeSelect(name, value) {
    const old = {name, value, tagName: 'SELECT', type: 'select-one', id:'id'+name,
      className: 'redmine-native', required:true, multiple:false,
      getAttribute() {return null;},
      replaceWith(next) {controls.splice(controls.indexOf(old),1,next);}};
    controls.push(old);
    return old;
  }
  const g=makeSelect('issue[custom_field_values][536]',inputValues[536]||'');
  const s=makeSelect('issue[custom_field_values][537]',inputValues[537]||'');
  const c=makeSelect('issue[custom_field_values][418]',inputValues[418]||'');
  const form={querySelectorAll(){return controls;}};
  const holder={textContent:JSON.stringify(payload),closest(){return form;}};
  const doc={readyState:'complete',getElementById(id){return id==='amanat-numbering-options'?holder:null;},
    querySelector(){return null;},
    addEventListener(){},
    createElement(kind){
      const obj={tagName:kind.toUpperCase(),className:'',value:'', required:false,
        setAttribute(){},appendChild(child){ if (kind==='select') this.options.push(child);}};
      if(kind==='select') obj.options=[];
      return obj;
    }};
  vm.runInNewContext(source,{document:doc});
  return {controls,g,s,c};
}
const valid=test({general:[['عام أول','701'],['عام ثان','702']],sub:[['فرعي','803']],commitment_text:true},
  {536:'701',537:'803',418:''});
assert.equal(valid.controls[0].tagName,'SELECT');
assert.equal(valid.controls[0].value,'701');
assert.equal(valid.controls[0].options[1].textContent,'عام أول');
assert.equal(valid.controls[1].value,'803');
assert.equal(valid.controls[2].type,'text');
assert.equal(valid.controls[2].name,'issue[custom_field_values][418]');
assert.equal(valid.controls[2].required,true);
const incompatible=test({general:[['عام','701']],sub:[],commitment_text:false},
  {536:'999',537:'',418:'123'});
assert.equal(incompatible.controls[0],incompatible.g,'unknown selected value must not be silently overwritten');
assert.equal(incompatible.controls[2],incompatible.c,'list-type commitment must not be faked as free text');
console.log('2 numbering form DOM scenarios passed');
