#!/usr/bin/env bash
# Run all checks and summarize every failure instead of exiting on the first.
set -uo pipefail
cd "$(dirname "$0")/.."

failed=0
passed=0
skipped=0
failures=()

run_check() {
  local label="$1"; shift
  echo "=== $label ==="
  if "$@"; then
    echo "PASS $label"
    ((passed+=1))
  else
    local code=$?
    echo "FAIL $label (exit $code)"
    failures+=("$label")
    ((failed+=1))
  fi
}

ruby_available=1
if ! command -v ruby >/dev/null 2>&1; then
  echo "WARNING: ruby is unavailable; Ruby tests and syntax checks will be skipped."
  ruby_available=0
fi

while IFS= read -r file; do
  if ((ruby_available == 0)); then
    echo "SKIPPED $file (ruby unavailable)"
    ((skipped+=1))
    continue
  fi
  if [[ "$file" == *"amanat_engine_database_test.rb" ]]; then
    if command -v bundle >/dev/null 2>&1; then
      run_check "$file (isolated MySQL test DB)" bundle exec rake -f Rakefile test_amanat_database
    else
      echo "SKIPPED $file (bundle unavailable; run through the Redmine test bundle)"
      ((skipped+=1))
    fi
    continue
  fi
  run_check "$file" ruby "$file"
done < <(find test -type f -name '*_test.rb' -print | sort)

if command -v node >/dev/null 2>&1; then
  for file in test/action_placement_test.js test/numbering_form_browser_test.js test/financial_settings_test.js; do
    [[ -f "$file" ]] && run_check "$file" node "$file"
  done
  if [[ -f test/financial_settings_dom_test.js ]]; then
    if node -e 'require("jsdom")' >/dev/null 2>&1; then
      run_check test/financial_settings_dom_test.js node test/financial_settings_dom_test.js
    else
      echo "SKIPPED test/financial_settings_dom_test.js (jsdom unavailable)"
      ((skipped+=1))
    fi
  fi
  if [[ -f test/financial_settings_browser_test.js ]]; then
    if node -e 'require("playwright")' >/dev/null 2>&1; then
      run_check test/financial_settings_browser_test.js node test/financial_settings_browser_test.js
    else
      echo "SKIPPED test/financial_settings_browser_test.js (playwright unavailable)"
      ((skipped+=1))
    fi
  fi
else
  echo "WARNING: node is unavailable; JavaScript tests are skipped."
  ((skipped+=1))
fi

if ((ruby_available == 1)); then
  # Plain ERB cannot parse "<%= helper do %>" (Rails/Erubi block helpers), so
  # compile a copy where block-opening output tags become plain "<% ... %>".
  run_check "Settings ERB syntax" ruby -r erb -e 'src = File.read(ARGV[0], encoding: "UTF-8").gsub(/<%=((?:(?!%>).)*?\bdo\b(?:\s*\|[^|]*\|)?\s*)%>/m) { "<%#{$1}%>" }; RubyVM::InstructionSequence.compile("# encoding: utf-8\n" + ERB.new(src).src); puts "Settings ERB syntax OK"' app/views/settings/_redmine_amanat_migration.html.erb
  while IFS= read -r -d '' file; do
    run_check "View ERB syntax: $file" ruby -r erb -e 'src = File.read(ARGV[0], encoding: "UTF-8").gsub(/<%=((?:(?!%>).)*?\bdo\b(?:\s*\|[^|]*\|)?\s*)%>/m) { "<%#{$1}%>" }; RubyVM::InstructionSequence.compile("# encoding: utf-8\n" + ERB.new(src).src)' "$file"
  done < <(find app/views -name '*.erb' -print0)
  while IFS= read -r -d '' file; do
    run_check "Ruby syntax: $file" ruby -c "$file"
  done < <(find . -name '*.rb' -print0)
else
  echo "SKIPPED Ruby syntax and Settings ERB syntax (ruby unavailable)"
  ((skipped+=1))
fi

echo
echo "Checks: $passed passed, $failed failed, $skipped skipped."
if ((failed > 0)); then
  printf 'Failures: %s\n' "${failures[*]}"
  exit 1
fi
if ((ruby_available == 0)); then
  exit 2
fi
