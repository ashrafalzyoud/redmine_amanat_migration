#!/usr/bin/env ruby
# frozen_string_literal: true

# Save-time and concurrency probe for a STAGING Redmine, through the REST API
# (so the real IssuesController callbacks, retry and isolation run).
# It WRITES: every request updates a custom field of an existing issue. Use a
# copy of the database. Needs only Ruby's standard library.
#
# Latency: update the same field of several issues from N threads and report
# the latency distribution and status codes.
#   ruby save_benchmark.rb --host https://staging.example --key API_KEY \
#        --issues 101,102,103 --field 454 --values 100,101 --threads 4 --rounds 25
#
# Two simultaneous requests on one reserve (the over-allocation test):
#   ruby save_benchmark.rb --host ... --key ... --issues 101,102 --field 454 \
#        --values 400 --threads 2 --rounds 1 --barrier --expect-rejections 1
#
# Before/after financial totals of a position and reserve (read-only reads):
#   add --position 5001 --reserve 6001
#
# Exit code 0 = the optional expectations held; 1 = they did not; 2 = bad usage.

require 'json'
require 'net/http'
require 'optparse'
require 'uri'

options = { threads: 2, rounds: 10, values: [], issues: [], barrier: false, insecure: false }
OptionParser.new do |o|
  o.banner = 'Usage: save_benchmark.rb --host URL --key KEY --issues 1,2 --field ID --values a,b [options]'
  o.on('--host URL') { |v| options[:host] = v }
  o.on('--key KEY') { |v| options[:key] = v }
  o.on('--issues IDS') { |v| options[:issues] = v.split(',').map(&:to_i) }
  o.on('--field ID', Integer) { |v| options[:field] = v }
  o.on('--values LIST', 'values written in turn, e.g. 100,101') { |v| options[:values] = v.split(',') }
  o.on('--threads N', Integer) { |v| options[:threads] = v }
  o.on('--rounds N', Integer, 'requests per thread') { |v| options[:rounds] = v }
  o.on('--barrier', 'release all threads together on every round') { options[:barrier] = true }
  o.on('--position ID', Integer) { |v| options[:position] = v }
  o.on('--reserve ID', Integer) { |v| options[:reserve] = v }
  o.on('--expect-rejections N', Integer) { |v| options[:expect_rejections] = v }
  o.on('--insecure', 'skip TLS verification (self-signed staging only)') { options[:insecure] = true }
end.parse!

%i[host key field].each do |name|
  abort("missing --#{name}") unless options[name]
end
abort('give --issues and --values') if options[:issues].empty? || options[:values].empty?

BASE = URI(options[:host].chomp('/'))

def http
  client = Net::HTTP.new(BASE.host, BASE.port)
  client.use_ssl = BASE.scheme == 'https'
  client.verify_mode = OpenSSL::SSL::VERIFY_NONE if client.use_ssl? && OPTIONS_INSECURE
  client.read_timeout = 120
  client
end
OPTIONS_INSECURE = options[:insecure]

def request(klass, path, key, body = nil)
  req = klass.new(path)
  req['X-Redmine-API-Key'] = key
  req['Content-Type'] = 'application/json'
  req.body = JSON.generate(body) if body
  http.request(req)
end

def fetch_fields(id, key)
  response = request(Net::HTTP::Get, "/issues/#{id}.json", key)
  return {} unless response.code == '200'

  JSON.parse(response.body).dig('issue', 'custom_fields').to_a.to_h { |f| [f['id'], f['value']] }
end

SUMMARY = { 456 => 'المرصود', 458 => 'الإحالة', 459 => 'المسدد', 460 => 'غير المسدد', 488 => 'المرفوع', 465 => 'الوفر' }.freeze

def print_totals(label, ids, key)
  ids.each do |role, id|
    next unless id

    fields = fetch_fields(id, key)
    puts "#{label} #{role} ##{id}: " + SUMMARY.map { |fid, name| "#{name}=#{fields[fid].inspect}" }.join('  ')
  end
end

ids = { 'position' => options[:position], 'reserve' => options[:reserve] }
print_totals('BEFORE', ids, options[:key])

results = Queue.new
total_threads = options[:threads]
barrier_mutex = Mutex.new
barrier_cv = ConditionVariable.new
arrived = 0
generation = 0

wait_for_everyone = lambda do
  barrier_mutex.synchronize do
    arrived += 1
    if arrived == total_threads
      arrived = 0
      generation += 1
      barrier_cv.broadcast
    else
      current = generation
      barrier_cv.wait(barrier_mutex) while current == generation
    end
  end
end

started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
workers = Array.new(total_threads) do |index|
  Thread.new do
    options[:rounds].times do |round|
      wait_for_everyone.call if options[:barrier]
      issue_id = options[:issues][(index + round) % options[:issues].size]
      value = options[:values][(index + round) % options[:values].size]
      body = { issue: { custom_fields: [{ id: options[:field], value: value }] } }
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      begin
        response = request(Net::HTTP::Put, "/issues/#{issue_id}.json", options[:key], body)
        code = response.code
        note = code.start_with?('2') ? nil : (JSON.parse(response.body)['errors'].to_a.first(2).join(' | ') rescue response.body.to_s[0, 120])
      rescue StandardError => e
        code = 'ERR'
        note = "#{e.class}: #{e.message}"
      end
      results << { ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round, code: code, issue: issue_id, note: note }
    end
  end
end
workers.each(&:join)
wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

rows = []
rows << results.pop until results.empty?
times = rows.map { |r| r[:ms] }.sort
percentile = ->(p) { times.empty? ? 0 : times[[(times.size * p / 100.0).ceil - 1, 0].max] }
codes = rows.group_by { |r| r[:code] }.transform_values(&:size)
accepted = rows.count { |r| r[:code].start_with?('2') }
rejected = rows.count { |r| r[:code] == '422' }

puts
puts "requests=#{rows.size} wall=#{wall.round(2)}s throughput=#{(rows.size / wall).round(2)}/s"
puts "latency ms: min=#{times.first} p50=#{percentile.call(50)} p90=#{percentile.call(90)} p95=#{percentile.call(95)} p99=#{percentile.call(99)} max=#{times.last}"
puts "status codes: #{codes.inspect}"
rows.reject { |r| r[:code].start_with?('2') }.first(5).each { |r| puts "  #{r[:code]} issue ##{r[:issue]}: #{r[:note]}" }
puts "accepted=#{accepted} rejected(422)=#{rejected}"

print_totals('AFTER ', ids, options[:key])

if options[:expect_rejections]
  ok = rejected == options[:expect_rejections] && !codes.key?('ERR') && !codes.key?('500')
  puts ok ? "PASS: exactly #{options[:expect_rejections]} request(s) rejected" : "FAIL: expected #{options[:expect_rejections]} rejection(s), got #{rejected} (codes #{codes.inspect})"
  exit(ok ? 0 : 1)
end
exit(codes.keys.any? { |c| c == 'ERR' || c.start_with?('5') } ? 1 : 0)
