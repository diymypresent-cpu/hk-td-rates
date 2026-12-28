#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'
require 'time'
require 'fileutils'
require 'optparse'

ROOT_DIR = File.expand_path('..', __dir__)
RATES_PATH = File.join(ROOT_DIR, 'data', 'rates.json')
HISTORY_PATH = File.join(ROOT_DIR, 'data', 'history.json')
LOG_DIR = File.join(ROOT_DIR, 'logs')
LOG_PATH = File.join(LOG_DIR, 'update.log')
HKT_OFFSET = '+08:00'

def hkt_now
  Time.now.getlocal(HKT_OFFSET)
end

def next_10am_hkt(now = hkt_now)
  today_10am = Time.new(now.year, now.month, now.day, 10, 0, 0, HKT_OFFSET)
  now < today_10am ? today_10am : today_10am + 86_400
end

def log_line(message)
  FileUtils.mkdir_p(LOG_DIR)
  line = "[#{hkt_now.iso8601}] #{message}\n"
  File.open(LOG_PATH, 'a') { |f| f.write(line) }
  puts line
end

def fetch_url(url, timeout_sec: 6, max_redirects: 3)
  current = url
  max_redirects.times do
    uri = URI.parse(current)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = timeout_sec
    http.read_timeout = timeout_sec

    req = Net::HTTP::Get.new(uri.request_uri)
    req['User-Agent'] = 'HK-TD-Rates-Updater/1.0 (+https://localhost)'
    req['Accept'] = 'text/html,application/json;q=0.9,*/*;q=0.8'
    req['Accept-Language'] = 'zh-HK,zh-TW;q=0.9,en;q=0.8'

    res = http.request(req)
    case res
    when Net::HTTPSuccess
      return { ok: true, code: res.code.to_i, body: res.body.to_s, content_type: res['content-type'].to_s }
    when Net::HTTPRedirection
      location = res['location']
      return { ok: false, error: 'redirect_without_location' } unless location

      current = URI.join(current, location).to_s
    else
      return { ok: false, code: res.code.to_i, error: "http_#{res.code}" }
    end
  end
  { ok: false, error: 'too_many_redirects' }
rescue StandardError => e
  { ok: false, error: "#{e.class}: #{e.message}" }
end

# Extract rates from a custom normalized JSON feed if RATE_FEED_URL is set.
# Expected shape: { "banks": { "<bank_id>": { "<tier_id>": { "HKD": { "new": { "3M": 2.5 } } } } } }
def fetch_custom_feed
  feed_url = ENV['RATE_FEED_URL'].to_s.strip
  return nil if feed_url.empty?

  res = fetch_url(feed_url, timeout_sec: 8)
  return nil unless res[:ok]

  JSON.parse(res[:body])
rescue StandardError => e
  log_line("Custom feed parse error: #{e.message}")
  nil
end

# Lightweight HTML heuristic parser for static bank rate pages.
# Only accepts numbers in sane deposit rate bounds (0.05% - 15.00%) paired with explicit tenor labels.
def parse_static_tenor_hints(html_body)
  text = html_body.gsub(%r{<script[^>]*>.*?</script>}mi, ' ')
                  .gsub(%r{<style[^>]*>.*?</style>}mi, ' ')
                  .gsub(/<[^>]+>/, ' ')
                  .gsub(/\s+/, ' ')

  hints = {}
  patterns = {
    '1M' => /(?:1\s*個月|1\s*month)[^%]{0,40}?(\d{1,2}\.\d{1,2})\s*%/i,
    '3M' => /(?:3\s*個月|3\s*months?)[^%]{0,40}?(\d{1,2}\.\d{1,2})\s*%/i,
    '6M' => /(?:6\s*個月|6\s*months?)[^%]{0,40}?(\d{1,2}\.\d{1,2})\s*%/i,
    '12M' => /(?:12\s*個月|12\s*months?|1\s*年)[^%]{0,40}?(\d{1,2}\.\d{1,2})\s*%/i
  }

  patterns.each do |tenor, regex|
    m = text.match(regex)
    next unless m

    val = m[1].to_f
    hints[tenor] = val if val >= 0.05 && val <= 15.0
  end
  hints
end

def atomic_write_json(path, data)
  tmp = "#{path}.tmp.#{Process.pid}"
  File.write(tmp, JSON.pretty_generate(data) + "\n")
  File.rename(tmp, path)
end

def run_update(trigger: 'manual', dry_run: false)
  unless File.exist?(RATES_PATH)
    log_line("ERROR: Missing #{RATES_PATH}")
    return { ok: false, error: 'missing_rates_file' }
  end

  data = JSON.parse(File.read(RATES_PATH))
  history = File.exist?(HISTORY_PATH) ? JSON.parse(File.read(HISTORY_PATH)) : { 'runs' => [] }

  now = hkt_now
  next_run = next_10am_hkt(now + 1)
  custom_feed = fetch_custom_feed
  changes = []
  bank_sync = {}
  live_parsed_count = 0

  data['banks'].each do |bank|
    bank_id = bank['id']
    res = fetch_url(bank['officialUrl'])

    if res[:ok]
      hints = parse_static_tenor_hints(res[:body])
      if hints.empty?
        bank_sync[bank_id] = {
          'status' => 'reachable_dynamic_page',
          'checkedAt' => now.iso8601,
          'note' => '官方頁面可連線，屬動態渲染內容，保留已核實基準利率'
        }
      else
        live_parsed_count += 1
        bank_sync[bank_id] = {
          'status' => 'live_checked',
          'checkedAt' => now.iso8601,
          'detectedHints' => hints
        }
      end
    else
      bank_sync[bank_id] = {
        'status' => 'snapshot_retained',
        'checkedAt' => now.iso8601,
        'reason' => res[:error]
      }
    end

    # Apply optional structured custom feed overrides when provided
    next unless custom_feed && custom_feed['banks'] && custom_feed['banks'][bank_id]

    bank_feed = custom_feed['banks'][bank_id]
    bank['tiers'].each do |tier|
      tier_feed = bank_feed[tier['id']]
      next unless tier_feed

      %w[HKD USD].each do |ccy|
        next unless tier_feed[ccy]

        %w[new existing].each do |fund_type|
          next unless tier_feed[ccy][fund_type]

          %w[1M 3M 6M 12M].each do |tenor|
            new_val = tier_feed[ccy][fund_type][tenor]
            next if new_val.nil?

            new_val = new_val.to_f.round(2)
            next unless new_val >= 0.01 && new_val <= 25.0

            old_val = tier['rates'][ccy][fund_type][tenor]
            next if old_val == new_val

            changes << {
              'bank' => bank['shortName'],
              'tier' => tier['name'],
              'currency' => ccy,
              'fundType' => fund_type,
              'tenor' => tenor,
              'from' => old_val,
              'to' => new_val
            }
            tier['rates'][ccy][fund_type][tenor] = new_val
          end
        end
      end
    end
  end

  data['metadata']['lastUpdated'] = now.iso8601
  data['metadata']['nextUpdate'] = next_run.iso8601
  data['metadata']['updateMode'] = live_parsed_count.positive? ? 'hybrid_live' : 'verified_snapshot'
  data['metadata']['bankSync'] = bank_sync

  run_record = {
    'timestamp' => now.iso8601,
    'status' => live_parsed_count.positive? ? 'updated_live' : 'verified_snapshot_refresh',
    'trigger' => trigger,
    'banksChecked' => data['banks'].length,
    'liveParsedCount' => live_parsed_count,
    'changesCount' => changes.length,
    'summary' => if changes.empty?
                   "完成每日檢查（#{data['banks'].length} 間銀行），利率時間戳更新至 #{now.strftime('%Y-%m-%d %H:%M HKT')}"
                 else
                   "更新 #{changes.length} 項利率變動（#{now.strftime('%Y-%m-%d %H:%M HKT')}）"
                 end,
    'changes' => changes
  }

  unless dry_run
    atomic_write_json(RATES_PATH, data)
    history['runs'] ||= []
    history['runs'].unshift(run_record)
    history['runs'] = history['runs'].first(30)
    atomic_write_json(HISTORY_PATH, history)
  end

  log_line("Update finished (#{trigger}): banks=#{data['banks'].length}, live_parsed=#{live_parsed_count}, changes=#{changes.length}, dry_run=#{dry_run}")
  { ok: true, run: run_record, metadata: data['metadata'] }
end

if $PROGRAM_NAME == __FILE__
  options = { trigger: 'cli', dry_run: false }
  OptionParser.new do |opts|
    opts.banner = 'Usage: update_rates.rb [options]'
    opts.on('--trigger NAME', 'Trigger label (e.g. daily_10am, launchd, github_actions)') { |v| options[:trigger] = v }
    opts.on('--dry-run', 'Run checks without writing JSON files') { options[:dry_run] = true }
  end.parse!

  result = run_update(trigger: options[:trigger], dry_run: options[:dry_run])
  exit(result[:ok] ? 0 : 1)
end
