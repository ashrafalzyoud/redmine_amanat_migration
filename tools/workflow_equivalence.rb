# frozen_string_literal: true

# Differential check for the workflow scripts: runs each script as it was at BASE_REF
# (default: the commit before your working tree) and as it is now, on thousands of
# random field combinations, and compares errors, field writes and status changes.
# Numbers inside messages are compared at 3-decimal precision (the old Float output,
# e.g. 0.30000000000000004, is the defect being fixed). Any NEW-only scientific
# notation ("0.15e4", what a bare BigDecimal prints) counts as a mismatch.
#
#   ruby tools/workflow_equivalence.rb [BASE_REF]
#
# It uses fakes for Issue/CustomValueSum, so it proves script logic, not DB behaviour.
ROOT = File.expand_path('..', __dir__)
require File.join(ROOT, 'test', 'test_helper')
require 'tmpdir'
require 'open3'
require 'bigdecimal'
srand(20261212)
class Object; def try(*a, &b); return nil if nil?; b ? b.call(self) : public_send(*a); end; end
class NilClass; def try(*); nil; end; end
class Issue; def self.where(*); Object.new; end; end
class RedmineMyRules::Services::CustomValueSum
  def self.call(scope:, field_id:); BigDecimal(['0','100','250.125','1000.5','0.1','0.2','5000'].sample); end
end
FIELDS = [600, 68, 294, 292, 293, 239, 569, 582, 565, 566, 456, 458, 459, 460, 488, 465]
VALS = ['1', '100', '250.125', '1000.5', '0', '12.3', '0.1', '0.2', '1234567.891', '7', '0.3', nil, '', '0', '0.0', '100', '100.5', '250.125', '1234567.891', '0.1', '0.2', '0.3', '99999999.999', '12.3', '7']
class Errs; attr_reader :m; def initialize; @m = []; end; def add(_k, msg); @m << msg.to_s; end; def any?; !@m.empty?; end; def empty?; @m.empty?; end; end
Val = Struct.new(:value, :value_was)
class Ctx
  attr_accessor :tracker_id, :status_id, :parent, :errors, :writes, :vals, :was, :id, :nr, :kids
  def initialize(v, w, tracker, status, parent); @vals = v; @was = w; @tracker_id = tracker; @status_id = status; @parent = parent
    @errors = Errs.new; @writes = []; @id = 1; @nr = false; @kids = []; @issue = self; end
  def custom_field_value(f); @vals[f]; end
  def custom_value_for(f); Val.new(@was[f], @was[f]); end
  def custom_field_values=(h); @writes << h.map { |k, x| [k, x] }; end
  def new_record?; @nr; end
  def children; @kids; end
  def project; nil; end
  def root; @parent || self; end
  def parent_id; @parent&.id; end
  def redmine_my_rules_no_open_descendants?; true; end
  def present?; true; end
  def update(h); @writes << [:update, h]; @status_id = h[:status_id] if h[:status_id]; end
  Cv = Struct.new(:custom_field_id, :value)
  def custom_field_values; @cfv ||= FIELDS.map { |f| Cv.new(f, @vals[f]) }; end
  def save; @writes << [:save, custom_field_values.map { |c| [c.custom_field_id, norm(c.value)] }]; true; end
  def snapshot; [@status_id, @writes.map { |w| w.to_s }]; end
  def method_missing(n, *a); nil; end
  def respond_to_missing?(*); true; end
end
$small=false
def rv; $small ? ['0','100','200','100.5','0.1','0.2','0.3','1'].sample : VALS.sample; end
def build(tracker, status)
  v = FIELDS.to_h { |f| [f, rv] }; w = FIELDS.to_h { |f| [f, rv] }
  pv = FIELDS.to_h { |f| [f, rv] }
  parent = Ctx.new(pv, pv.dup, [126, 128].sample, [33, 28, 8].sample, nil); parent.id = 2
  Ctx.new(v, w, tracker, status, parent)
end
# numbers inside messages are compared at 3-decimal precision: the old Float output
# (e.g. 0.30000000000000004) is the defect being fixed, not behaviour to preserve.
$sci = 0
def norm(s) ($sci += 1) if s.to_s =~ /\d\.\d+e[+-]?\d/i; s.to_s.gsub(/-?\d+\.\d+(?:e[+-]?\d+)?/i) { |x| format('%.3f', Float(x)) } end
def run(path, ctx)
  ctx.instance_eval(File.read(path, encoding: 'utf-8'), path, 1)
  p = ctx.parent
  [:ok, ctx.errors.m.map { |x| norm(x) }, ctx.writes.map { |w| w.is_a?(Array) && w.first.is_a?(Array) ? w.map { |k, x| [k, norm(x)] } : norm(w.to_s) }, ctx.status_id, p && p.writes.map { |w| norm(w.to_s) }, p && p.status_id]
rescue StandardError => e
  $why ||= {}; $why[path] ||= "#{e.class}: #{e.message[0,90]}"
  [:raised, e.class.name]
end
BASE = ARGV.first || 'HEAD'
TMP = Dir.mktmpdir('wf-equivalence')
Dir.chdir(ROOT) do
  files, = Open3.capture2('git', 'ls-files', '-z', 'workflows')
  files.split("\0").grep(/\.rb\z/).each do |path|
    old, status = Open3.capture2('git', 'show', "#{BASE}:#{path}")
    next unless status.success?
    now = File.read(path, encoding: 'utf-8')
    next if now == old.force_encoding('UTF-8')
    parts = path.split('/')
    stem = File.join(TMP, "#{parts[1]}_#{parts[2]}_#{parts.last[0, 3]}")
    File.write("#{stem}.old.rb", old); File.write("#{stem}.new.rb", now)
  end
end
cases = Dir[File.join(TMP, '*.old.rb')].sort
abort("no changed scripts between #{BASE} and the working tree") if cases.empty?
total = 0; bad = 0; scientific = 0
cases.each do |old|
  new = old.sub('.old.rb', '.new.rb'); mism = 0; n = 0
  key = File.basename(old)
  trackers = case key
             when /_017/ then [128]
             when /_025|_009|_027/ then [162, 1, 2]
             when /_046|_024|_006|_026/ then [161, 159, 1, 4]
             else [128, 126, 161, 162, 159, 121, 1, 200] end
  statuses = key =~ /_026|_027/ ? [99] : key =~ /_017/ ? [30, 33] : [33, 30, 28, 8, 53, 37, 38, 39, 69, 72, 7]
  1500.times do
    st = Random.new_seed; $small = (n % 2 == 0); t = trackers.sample; s = statuses.sample
    srand(st); $sci = 0; a = run(old, build(t, s)); sa = $sci; srand(st); $sci = 0; b = run(new, build(t, s)); sb = $sci; n += 1
    scientific += 1 if sb > 0
    (mism += 1; puts("  RAW-SCIENTIFIC in NEW only: #{File.basename(old)[0,34]}") if mism < 2) if sb > 0 && sa == 0
    $act ||= Hash.new(0); $act[File.basename(old,'.old.rb')] += 1 if a[0]==:ok && (!a[1].empty? || !a[2].empty? || (a[4] && !a[4].empty?) || (a[3] && [7, 8].include?(a[3])))
    $exc ||= Hash.new(0); $exc[File.basename(old,'.old.rb')] += 1 if a[0]==:raised
    scientific += 1 if b.flatten.any? { |m| m.to_s =~ /\d\.\d+e[+-]?\d/i }
    if a != b
      mism += 1
      if mism <= 2 then puts "  MISMATCH #{File.basename(old)[0, 40]} tracker=#{t} status=#{s}\n    old=#{a.inspect[0, 300]}\n    new=#{b.inspect[0, 300]}" end
    end
  end
  total += n; bad += mism
  puts format('%-52s %4d runs  %d mismatches', File.basename(old, '.old.rb'), n, mism)
end
puts "TOTAL #{total} runs, #{bad} mismatches, #{scientific} messages with scientific notation"
exit(1) if bad.positive?

puts '--- runs that produced errors/writes (coverage) | runs that raised:'
CASES=Dir[File.join(TMP, '*.old.rb')].sort.map{|f|File.basename(f,'.old.rb')}
CASES.each{|c| puts format('%-34s active=%3d raised=%3d', c, $act[c].to_i, $exc[c].to_i)}

$why&.each{|k,v| puts "raised-example #{File.basename(k)[0,34]}: #{v}"}
