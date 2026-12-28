#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'
require 'time'
require 'fileutils'
require 'optparse'
require_relative 'update_rates'

DEFAULT_GEMINI_MODEL = 'gemini-2.5-flash'
MAX_RATE = 30.0
MIN_RATE = 0.01

def extract_json_object(raw_text)
  text = raw_text.to_s.strip
  # Strip ```json ... ``` fences if present
  if text =~ /```(?:json)?\s*(\{.*\})\s*```/m
    text = Regexp.last_match(1)
  else
    first_brace = text.index('{')
    last_brace = text.rindex('}')
    raise 'No JSON object found in model response' unless first_brace && last_brace && last_brace > first_brace

    text = text[first_brace..last_brace]
  end
  JSON.parse(text)
end

def build_prompt(data, now)
  today_str = now.strftime('%Y-%m-%d')
  three_days_ago = (now - 3 * 86_400).strftime('%Y年%m月%d日')
  seven_days_ago = (now - 7 * 86_400).strftime('%Y年%m月%d日')
  today_zh = now.strftime('%Y年%m月%d日')

  bank_catalog = data['banks'].map do |bank|
    {
      bankId: bank['id'],
      bankName: bank['name'],
      tiers: bank['tiers'].map do |tier|
        {
          tierId: tier['id'],
          tierName: tier['name'],
          currentHKDNew: tier.dig('rates', 'HKD', 'new')&.slice('1M', '3M', '6M', '12M'),
          currentHKDExisting: tier.dig('rates', 'HKD', 'existing')&.slice('1M', '3M', '6M', '12M'),
          currentUSDNew: tier.dig('rates', 'USD', 'new')&.slice('1M', '3M', '6M', '12M'),
          currentUSDExisting: tier.dig('rates', 'USD', 'existing')&.slice('1M', '3M', '6M', '12M')
        }
      end
    }
  end

  <<~PROMPT
    今天是香港時間 #{today_str}。請使用 Google Search 聯網搜尋截至 #{today_zh} 的最新香港銀行定期存款利率（港元 HKD 及美元 USD）、最近三日（#{three_days_ago} – #{today_zh}）的焦點定期存款優惠，以及過去一週（#{seven_days_ago} – #{today_zh}）港元定期存款利率及 HIBOR 整體變化。

    以下是網站現時追蹤的 14 間銀行及戶口級別（請只針對有確實最新公開數據顯示變動的項目輸出更新，無確實證據變動的項目不要亂猜）：
    #{JSON.pretty_generate(bank_catalog)}

    請**只輸出一個合法 JSON 物件**（不要加任何前後解釋文字），必須嚴格符合以下結構：
    {
      "rateUpdates": [
        {
          "bankId": "必須完全符合上面提供的 bankId",
          "tierId": "必須完全符合上面提供的 tierId",
          "currency": "HKD 或 USD",
          "fundType": "new 或 existing",
          "tenors": { "1M": null, "3M": 3.55, "6M": 3.60, "12M": 3.75 },
          "notes": "簡短繁體中文條款備註（如無需更新可省略）"
        }
      ],
      "recent3DaysOffers": {
        "period": "#{three_days_ago} – #{today_zh}",
        "items": [
          {
            "bank": "銀行名稱",
            "currency": "HKD 或 USD 或 USD / HKD",
            "highlight": "一句重點息率優惠",
            "detail": "起存額、資格或截止日期說明"
          }
        ]
      },
      "weeklyHkdAnalysis": {
        "period": "過去一週（#{seven_days_ago} – #{today_zh}）",
        "trendTag": "4-8字趨勢標籤，例如：穩中有升 / 窄幅橫行 / 溫和回落",
        "trendDirection": "up 或 flat 或 down",
        "metrics": [
          { "label": "1個月 HIBOR", "value": "例如 4.01% – 4.15%" },
          { "label": "大行3個月新資金", "value": "例如 2.40%" },
          { "label": "中小/數字行中長線", "value": "例如 3.05% – 3.78%" }
        ],
        "points": [
          "標題：第一點拆息與流動性分析",
          "標題：第二點大行與中小/數字行利率走勢比較",
          "標題：第三點短期推廣截止與後市展望"
        ]
      },
      "summary": "一句繁體中文總結今日更新內容"
    }

    重要規則：
    1. 所有數字必須是年利率百分比（例如 3.55 代表 3.55%，範圍 0.01 至 30.00）。如果某存期沒有提供或無須改動，可省略該鍵或設為 null（注意：不要隨便將現有有效利率改成 null，只列出確實需要修改的存期即可）。
    2. recent3DaysOffers.items 請提供 3 至 4 項最近三日最值得留意的香港定期存款優惠。
    3. weeklyHkdAnalysis.points 請提供 3 點繁體中文分析，每點用「小標題：內容」格式。
  PROMPT
end

def call_gemini_with_search(prompt, api_key, model: DEFAULT_GEMINI_MODEL)
  uri = URI.parse("https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent")
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.open_timeout = 15
  http.read_timeout = 90

  req = Net::HTTP::Post.new(uri.request_uri)
  req['Content-Type'] = 'application/json'
  req['x-goog-api-key'] = api_key
  req.body = JSON.generate(
    contents: [{ parts: [{ text: prompt }] }],
    tools: [{ google_search: {} }],
    generationConfig: { temperature: 0.2 }
  )

  res = http.request(req)
  raise "Gemini API HTTP #{res.code}: #{res.body.to_s[0, 400]}" unless res.is_a?(Net::HTTPSuccess)

  parsed = JSON.parse(res.body)
  candidate = parsed.dig('candidates', 0) || {}
  parts = candidate.dig('content', 'parts') || []
  text = parts.map { |p| p['text'] }.compact.join("\n")

  chunks = candidate.dig('groundingMetadata', 'groundingChunks') || []
  sources = chunks.filter_map { |c| c.dig('web', 'title') || c.dig('web', 'uri') }.uniq.first(8)

  { text: text, sources: sources }
end

def apply_ai_patch!(data, patch, now)
  changes = []

  bank_index = data['banks'].each_with_object({}) { |b, h| h[b['id']] = b }

  Array(patch['rateUpdates']).each do |upd|
    next unless upd.is_a?(Hash)

    bank = bank_index[upd['bankId']]
    next unless bank

    tier = bank['tiers'].find { |t| t['id'] == upd['tierId'] }
    next unless tier

    ccy = upd['currency'].to_s.upcase
    fund_type = upd['fundType'].to_s.downcase
    next unless %w[HKD USD].include?(ccy) && %w[new existing].include?(fund_type)

    target = tier.dig('rates', ccy, fund_type)
    next unless target.is_a?(Hash)

    tenors = upd['tenors']
    if tenors.is_a?(Hash)
      %w[1M 3M 6M 12M].each do |t|
        next unless tenors.key?(t) && !tenors[t].nil?

        val = tenors[t].to_f.round(2)
        next unless val >= MIN_RATE && val <= MAX_RATE

        old_val = target[t]
        next if old_val == val

        changes << {
          'bank' => bank['shortName'],
          'tier' => tier['name'],
          'currency' => ccy,
          'fundType' => fund_type,
          'tenor' => t,
          'from' => old_val,
          'to' => val
        }
        target[t] = val
      end
    end

    note = upd['notes'].to_s.strip
    target['notes'] = note unless note.empty?
  end

  data['metadata']['insights'] ||= {}

  offers = patch['recent3DaysOffers']
  if offers.is_a?(Hash) && offers['items'].is_a?(Array) && !offers['items'].empty?
    valid_items = offers['items'].select do |item|
      item.is_a?(Hash) && !item['bank'].to_s.strip.empty? && !item['highlight'].to_s.strip.empty?
    end
    unless valid_items.empty?
      data['metadata']['insights']['recent3DaysOffers'] = {
        'period' => offers['period'].to_s.strip.empty? ? now.strftime('%Y年%m月%d日') : offers['period'].to_s.strip,
        'items' => valid_items.first(5).map do |i|
          {
            'bank' => i['bank'].to_s.strip,
            'currency' => i['currency'].to_s.strip.empty? ? 'HKD' : i['currency'].to_s.strip,
            'highlight' => i['highlight'].to_s.strip,
            'detail' => i['detail'].to_s.strip
          }
        end
      }
    end
  end

  weekly = patch['weeklyHkdAnalysis']
  if weekly.is_a?(Hash) && weekly['points'].is_a?(Array) && !weekly['points'].empty?
    valid_points = weekly['points'].map { |p| p.to_s.strip }.reject(&:empty?)
    valid_metrics = Array(weekly['metrics']).select { |m| m.is_a?(Hash) && !m['label'].to_s.strip.empty? && !m['value'].to_s.strip.empty? }
    unless valid_points.empty?
      direction = %w[up flat down].include?(weekly['trendDirection']) ? weekly['trendDirection'] : 'flat'
      data['metadata']['insights']['weeklyHkdAnalysis'] = {
        'period' => weekly['period'].to_s.strip,
        'trendTag' => weekly['trendTag'].to_s.strip.empty? ? '市場觀察' : weekly['trendTag'].to_s.strip,
        'trendDirection' => direction,
        'metrics' => valid_metrics.first(4).map { |m| { 'label' => m['label'].to_s.strip, 'value' => m['value'].to_s.strip } },
        'points' => valid_points.first(5)
      }
    end
  end

  changes
end

def run_ai_update(trigger: 'github_actions_10am', dry_run: false, patch_file: nil)
  api_key = ENV['GEMINI_API_KEY'].to_s.strip
  model = ENV['GEMINI_MODEL'].to_s.strip
  model = DEFAULT_GEMINI_MODEL if model.empty?

  if patch_file.nil? && api_key.empty?
    log_line('GEMINI_API_KEY is not set; falling back to standard update_rates.rb')
    return run_update(trigger: "#{trigger}_fallback", dry_run: dry_run)
  end

  data = JSON.parse(File.read(RATES_PATH))
  history = File.exist?(HISTORY_PATH) ? JSON.parse(File.read(HISTORY_PATH)) : { 'runs' => [] }
  now = hkt_now
  next_run = next_10am_hkt(now + 1)

  if patch_file
    patch = JSON.parse(File.read(patch_file))
    sources = ['local_test_patch']
  else
    prompt = build_prompt(data, now)
    ai_res = call_gemini_with_search(prompt, api_key, model: model)
    patch = extract_json_object(ai_res[:text])
    sources = ai_res[:sources]
  end

  changes = apply_ai_patch!(data, patch, now)

  data['metadata']['lastUpdated'] = now.iso8601
  data['metadata']['nextUpdate'] = next_run.iso8601
  data['metadata']['updateMode'] = 'ai_web_grounded'

  summary = patch['summary'].to_s.strip
  summary = "AI 聯網更新完成（利率變動 #{changes.length} 項，並更新最近三日優惠及一週港元分析）" if summary.empty?

  run_record = {
    'timestamp' => now.iso8601,
    'status' => 'updated_ai_grounded',
    'trigger' => trigger,
    'banksChecked' => data['banks'].length,
    'liveParsedCount' => data['banks'].length,
    'changesCount' => changes.length,
    'summary' => summary,
    'sources' => sources,
    'changes' => changes
  }

  unless dry_run
    atomic_write_json(RATES_PATH, data)
    history['runs'] ||= []
    history['runs'].unshift(run_record)
    history['runs'] = history['runs'].first(30)
    atomic_write_json(HISTORY_PATH, history)
  end

  log_line("AI update finished (#{trigger}): model=#{model}, changes=#{changes.length}, sources=#{sources.length}, dry_run=#{dry_run}")
  { ok: true, run: run_record }
rescue StandardError => e
  log_line("AI update failed (#{e.class}: #{e.message}); falling back to standard update_rates.rb")
  run_update(trigger: "#{trigger}_error_fallback", dry_run: dry_run)
end

if $PROGRAM_NAME == __FILE__
  options = { trigger: 'ai_cli', dry_run: false, patch_file: nil }
  OptionParser.new do |opts|
    opts.banner = 'Usage: ai_update_rates.rb [options]'
    opts.on('--trigger NAME', 'Trigger label') { |v| options[:trigger] = v }
    opts.on('--dry-run', 'Validate without writing JSON files') { options[:dry_run] = true }
    opts.on('--patch-file PATH', 'Apply a local JSON patch file for testing') { |v| options[:patch_file] = v }
  end.parse!

  result = run_ai_update(trigger: options[:trigger], dry_run: options[:dry_run], patch_file: options[:patch_file])
  exit(result[:ok] ? 0 : 1)
end
