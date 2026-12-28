#!/usr/bin/env ruby
# frozen_string_literal: true

require 'webrick'
require 'json'
require 'time'
require_relative 'scripts/ai_update_rates'

PORT = (ENV['PORT'] || 8080).to_i
BIND = ENV['BIND'] || '127.0.0.1'
PUBLIC_DIR = File.expand_path(__dir__)

MIME_TYPES = {
  '.html' => 'text/html; charset=utf-8',
  '.css' => 'text/css; charset=utf-8',
  '.js' => 'application/javascript; charset=utf-8',
  '.json' => 'application/json; charset=utf-8',
  '.svg' => 'image/svg+xml',
  '.png' => 'image/png',
  '.ico' => 'image/x-icon'
}.freeze

update_mutex = Mutex.new

# Background thread that triggers daily at 10:00:00 HKT (+08:00)
scheduler_thread = Thread.new do
  loop do
    now = hkt_now
    target = next_10am_hkt(now)
    sleep_seconds = [target - now, 1].max
    log_line("Scheduler armed: next auto-update at #{target.iso8601} (in #{sleep_seconds.round}s)")
    sleep(sleep_seconds)

    update_mutex.synchronize do
      run_ai_update(trigger: 'daily_10am_scheduler')
    end
  rescue StandardError => e
    log_line("Scheduler error: #{e.class} - #{e.message}")
    sleep(60)
  end
end
scheduler_thread.abort_on_exception = false

server = WEBrick::HTTPServer.new(
  Port: PORT,
  BindAddress: BIND,
  AccessLog: [[$stderr, WEBrick::AccessLog::COMMON_LOG_FORMAT]]
)

# Serve static files via binread to avoid WEBrick IO.copy_stream/sendfile EPERM in sandboxed macOS
server.mount_proc '/' do |req, res|
  rel = req.path == '/' ? 'index.html' : req.path.sub(%r{\A/+}, '')
  candidate = File.expand_path(rel, PUBLIC_DIR)

  unless candidate.start_with?("#{PUBLIC_DIR}/") && File.file?(candidate)
    res.status = 404
    res['Content-Type'] = 'text/plain; charset=utf-8'
    res.body = 'Not Found'
    next
  end

  ext = File.extname(candidate).downcase
  res['Content-Type'] = MIME_TYPES[ext] || 'application/octet-stream'
  res['Cache-Control'] = ext == '.json' ? 'no-store' : 'no-cache'
  res.body = File.binread(candidate)
end

server.mount_proc '/api/rates' do |_req, res|
  res['Content-Type'] = 'application/json; charset=utf-8'
  res['Cache-Control'] = 'no-store'
  res.body = File.binread(RATES_PATH)
end

server.mount_proc '/api/history' do |_req, res|
  res['Content-Type'] = 'application/json; charset=utf-8'
  res['Cache-Control'] = 'no-store'
  res.body = File.exist?(HISTORY_PATH) ? File.binread(HISTORY_PATH) : '{"runs":[]}'
end

server.mount_proc '/api/status' do |_req, res|
  data = JSON.parse(File.read(RATES_PATH))
  res['Content-Type'] = 'application/json; charset=utf-8'
  res['Cache-Control'] = 'no-store'
  res.body = JSON.generate(
    ok: true,
    serverTimeHkt: hkt_now.iso8601,
    lastUpdated: data.dig('metadata', 'lastUpdated'),
    nextUpdate: data.dig('metadata', 'nextUpdate'),
    schedule: data.dig('metadata', 'schedule')
  )
end

server.mount_proc '/api/refresh' do |req, res|
  res['Content-Type'] = 'application/json; charset=utf-8'
  res['Cache-Control'] = 'no-store'
  if req.request_method != 'POST'
    res.status = 405
    res.body = JSON.generate(ok: false, error: 'Method Not Allowed')
    next
  end

  result = update_mutex.synchronize { run_ai_update(trigger: 'manual_web_refresh') }
  res.body = JSON.generate(result)
end

trap('INT') { server.shutdown }
trap('TERM') { server.shutdown }

puts "HK Time Deposit Rates server running at http://#{BIND}:#{PORT}"
server.start
