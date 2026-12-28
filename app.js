(() => {
  const TENOR_DAYS = { '1M': 30, '3M': 90, '6M': 180, '12M': 365 };
  const TENORS = ['1M', '3M', '6M', '12M'];

  const state = {
    data: null,
    currency: 'ALL',     // ALL | HKD | USD
    fundType: 'ALL',     // ALL | new | existing
    tierLevel: 'ALL',    // ALL | wealth | standard | digital
    bankId: 'ALL',
    tenor: '3M',
    amount: 100000,
    search: '',
    view: 'grouped',     // grouped | ranking
    lastAutoReloadDay: null
  };

  const els = {
    countdownPill: document.getElementById('countdown-pill'),
    lastUpdatedText: document.getElementById('last-updated-text'),
    hktClock: document.getElementById('hkt-clock'),
    refreshBtn: document.getElementById('refresh-btn'),
    historyBtn: document.getElementById('history-btn'),
    kpiHkdRate: document.getElementById('kpi-hkd-rate'),
    kpiHkdDetail: document.getElementById('kpi-hkd-detail'),
    kpiUsdRate: document.getElementById('kpi-usd-rate'),
    kpiUsdDetail: document.getElementById('kpi-usd-detail'),
    kpiExistingRate: document.getElementById('kpi-existing-rate'),
    kpiExistingDetail: document.getElementById('kpi-existing-detail'),
    kpiCoverageCount: document.getElementById('kpi-coverage-count'),
    offersPeriod: document.getElementById('offers-period'),
    recentOffersList: document.getElementById('recent-offers-list'),
    weeklyTrendBadge: document.getElementById('weekly-trend-badge'),
    weeklyPeriod: document.getElementById('weekly-period'),
    weeklyMetrics: document.getElementById('weekly-metrics'),
    weeklyAnalysisList: document.getElementById('weekly-analysis-list'),
    bankSelect: document.getElementById('bank-select'),
    tenorSelect: document.getElementById('tenor-select'),
    amountInput: document.getElementById('amount-input'),
    amountPrefix: document.getElementById('amount-prefix'),
    searchInput: document.getElementById('search-input'),
    dpsWarning: document.getElementById('dps-warning'),
    resultsSummary: document.getElementById('results-summary'),
    ratesContainer: document.getElementById('rates-container'),
    disclaimerText: document.getElementById('disclaimer-text'),
    historyModal: document.getElementById('history-modal'),
    historyBackdrop: document.getElementById('history-backdrop'),
    historyClose: document.getElementById('history-close'),
    historyList: document.getElementById('history-list'),
    toast: document.getElementById('toast')
  };

  function getHktNowParts() {
    const now = new Date();
    const utcMs = now.getTime() + now.getTimezoneOffset() * 60000;
    const hkt = new Date(utcMs + 8 * 3600000);
    return {
      dateObj: hkt,
      year: hkt.getFullYear(),
      month: hkt.getMonth() + 1,
      day: hkt.getDate(),
      hour: hkt.getHours(),
      minute: hkt.getMinutes(),
      second: hkt.getSeconds(),
      dayKey: `${hkt.getFullYear()}-${String(hkt.getMonth() + 1).padStart(2, '0')}-${String(hkt.getDate()).padStart(2, '0')}`
    };
  }

  function formatPad(n) {
    return String(n).padStart(2, '0');
  }

  function formatHktTimestamp(isoString) {
    if (!isoString) return '--';
    const d = new Date(isoString);
    if (Number.isNaN(d.getTime())) return isoString;
    const utcMs = d.getTime() + d.getTimezoneOffset() * 60000;
    const hkt = new Date(utcMs + 8 * 3600000);
    return `${hkt.getFullYear()}-${formatPad(hkt.getMonth() + 1)}-${formatPad(hkt.getDate())} ${formatPad(hkt.getHours())}:${formatPad(hkt.getMinutes())} HKT`;
  }

  function showToast(msg) {
    els.toast.textContent = msg;
    els.toast.classList.remove('hidden');
    clearTimeout(showToast.timer);
    showToast.timer = setTimeout(() => els.toast.classList.add('hidden'), 3600);
  }

  function updateClockAndSchedule() {
    const hkt = getHktNowParts();
    els.hktClock.textContent = `香港時間：${formatPad(hkt.hour)}:${formatPad(hkt.minute)}:${formatPad(hkt.second)}`;

    // Calculate countdown to next 10:00:00 HKT
    const currentSecs = hkt.hour * 3600 + hkt.minute * 60 + hkt.second;
    const targetSecs = 10 * 3600;
    let diff = targetSecs - currentSecs;
    if (diff <= 0) diff += 86400;

    const hrs = Math.floor(diff / 3600);
    const mins = Math.floor((diff % 3600) / 60);
    const secs = diff % 60;
    els.countdownPill.textContent = `距 10:00 更新 ${formatPad(hrs)}:${formatPad(mins)}:${formatPad(secs)}`;

    // Automatic browser refresh at 10:00:05 HKT
    if (hkt.hour === 10 && hkt.minute === 0 && hkt.second >= 5 && state.lastAutoReloadDay !== hkt.dayKey) {
      state.lastAutoReloadDay = hkt.dayKey;
      loadRates({ triggerServerRefresh: true, announce: true });
    }
  }

  async function fetchJsonWithFallback(apiPath, staticPath) {
    const bust = `?t=${Date.now()}`;
    try {
      const res = await fetch(apiPath + bust, { cache: 'no-store' });
      if (res.ok) return await res.json();
    } catch (_) {
      // Static mode fallback below
    }
    const res = await fetch(staticPath + bust, { cache: 'no-store' });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return await res.json();
  }

  async function loadRates({ triggerServerRefresh = false, announce = false } = {}) {
    try {
      if (triggerServerRefresh) {
        try {
          await fetch('/api/refresh', { method: 'POST' });
        } catch (_) {
          // Ignore when running on static file host
        }
      }
      const data = await fetchJsonWithFallback('/api/rates', 'data/rates.json');
      state.data = data;
      populateBankDropdown();
      renderMeta();
      renderKpis();
      renderInsights();
      renderRates();
      if (announce) {
        showToast('已更新至最新香港銀行定期存款利率（每日 10:00 HKT）');
      }
    } catch (err) {
      els.ratesContainer.innerHTML = `<div class="empty-state">無法載入利率資料：${escapeHtml(err.message)}</div>`;
    }
  }

  function populateBankDropdown() {
    if (!state.data) return;
    const current = state.bankId;
    els.bankSelect.innerHTML = '<option value="ALL">全部銀行</option>';
    state.data.banks.forEach((b) => {
      const opt = document.createElement('option');
      opt.value = b.id;
      opt.textContent = `${b.name} (${b.tiers.length} 級別)`;
      els.bankSelect.appendChild(opt);
    });
    els.bankSelect.value = current;
  }

  function renderMeta() {
    const meta = state.data.metadata || {};
    els.lastUpdatedText.textContent = `上次更新：${formatHktTimestamp(meta.lastUpdated)}`;
    els.disclaimerText.textContent = meta.disclaimer || '';
  }

  function flattenEntries() {
    if (!state.data) return [];
    const list = [];
    state.data.banks.forEach((bank) => {
      bank.tiers.forEach((tier) => {
        ['HKD', 'USD'].forEach((ccy) => {
          ['new', 'existing'].forEach((fundType) => {
            const entry = tier.rates?.[ccy]?.[fundType];
            if (!entry) return;
            list.push({
              bankId: bank.id,
              bankName: bank.name,
              bankShort: bank.shortName,
              bankEnglish: bank.englishName,
              bankColor: bank.color,
              officialUrl: bank.officialUrl,
              category: bank.category,
              tierId: tier.id,
              tierName: tier.name,
              tierEnglish: tier.englishName,
              tierLevel: tier.tierLevel,
              currency: ccy,
              fundType,
              ...entry
            });
          });
        });
      });
    });
    return list;
  }

  function findBestEntry(entries, predicate) {
    let best = null;
    entries.filter(predicate).forEach((item) => {
      TENORS.forEach((t) => {
        const val = item[t];
        if (typeof val === 'number' && (!best || val > best.rate)) {
          best = { rate: val, tenor: t, item };
        }
      });
    });
    return best;
  }

  function renderKpis() {
    const all = flattenEntries();
    const bestHkd = findBestEntry(all, (e) => e.currency === 'HKD');
    const bestUsd = findBestEntry(all, (e) => e.currency === 'USD');
    const bestExisting = findBestEntry(all, (e) => e.fundType === 'existing');

    if (bestHkd) {
      els.kpiHkdRate.textContent = `${bestHkd.rate.toFixed(2)}%`;
      els.kpiHkdDetail.textContent = `${bestHkd.item.bankShort} · ${bestHkd.item.tierName}（${tenorLabel(bestHkd.tenor)}｜${bestHkd.item.fundType === 'new' ? '新資金' : '現有資金'}）`;
    }
    if (bestUsd) {
      els.kpiUsdRate.textContent = `${bestUsd.rate.toFixed(2)}%`;
      els.kpiUsdDetail.textContent = `${bestUsd.item.bankShort} · ${bestUsd.item.tierName}（${tenorLabel(bestUsd.tenor)}｜${bestUsd.item.fundType === 'new' ? '新資金' : '現有資金'}）`;
    }
    if (bestExisting) {
      els.kpiExistingRate.textContent = `${bestExisting.rate.toFixed(2)}%`;
      els.kpiExistingDetail.textContent = `${bestExisting.item.bankShort} ${bestExisting.item.currency} · ${bestExisting.item.tierName}（${tenorLabel(bestExisting.tenor)}）`;
    }

    const bankCount = state.data.banks.length;
    const tierCount = state.data.banks.reduce((sum, b) => sum + b.tiers.length, 0);
    els.kpiCoverageCount.textContent = `${bankCount} 銀行 / ${tierCount} 級別`;
  }

  function renderInsights() {
    const insights = state.data?.metadata?.insights || {};
    const offers = insights.recent3DaysOffers;
    const weekly = insights.weeklyHkdAnalysis;

    if (offers) {
      els.offersPeriod.textContent = offers.period || '';
      els.recentOffersList.innerHTML = (offers.items || []).map((item) => `
        <li class="offer-item">
          <div class="offer-top">
            <span class="offer-bank">${escapeHtml(item.bank)} <span class="badge ${item.currency.includes('USD') ? 'badge-usd' : 'badge-hkd'}">${escapeHtml(item.currency)}</span></span>
            <span class="offer-highlight">${escapeHtml(item.highlight)}</span>
          </div>
          <div class="offer-detail">${escapeHtml(item.detail)}</div>
        </li>
      `).join('');
    }

    if (weekly) {
      els.weeklyTrendBadge.textContent = weekly.trendTag || '市場觀察';
      els.weeklyPeriod.textContent = weekly.period || '';
      els.weeklyMetrics.innerHTML = (weekly.metrics || []).map((m) => `
        <div class="trend-metric">
          <div class="trend-metric-label">${escapeHtml(m.label)}</div>
          <div class="trend-metric-val">${escapeHtml(m.value)}</div>
        </div>
      `).join('');
      els.weeklyAnalysisList.innerHTML = (weekly.points || []).map((pt) => {
        const idx = pt.indexOf('：');
        if (idx > 0) {
          return `<li><strong>${escapeHtml(pt.slice(0, idx + 1))}</strong>${escapeHtml(pt.slice(idx + 1))}</li>`;
        }
        return `<li>${escapeHtml(pt)}</li>`;
      }).join('');
    }
  }

  function tenorLabel(t) {
    return { '1M': '1個月', '3M': '3個月', '6M': '6個月', '12M': '12個月' }[t] || t;
  }

  function tierBadge(level) {
    if (level === 'wealth') return '<span class="badge badge-tier">高端理財</span>';
    if (level === 'digital') return '<span class="badge badge-tier-digital">數字銀行</span>';
    return '<span class="badge badge-tier-standard">一般理財</span>';
  }

  function formatMoney(num, currency) {
    const prefix = currency === 'USD' ? 'US$' : 'HK$';
    return `${prefix}${Math.round(num).toLocaleString('en-HK')}`;
  }

  function calcInterest(amount, ratePct, tenor) {
    if (typeof ratePct !== 'number' || !amount || amount <= 0) return null;
    const days = TENOR_DAYS[tenor] || 90;
    return amount * (ratePct / 100) * (days / 365);
  }

  function formatRateCell(val, maxForCol, isFocus) {
    const cls = ['num', 'rate-cell', isFocus ? 'focus-col' : ''].filter(Boolean).join(' ');
    if (typeof val !== 'number') {
      return `<td class="${cls}"><span class="rate-na">—</span></td>`;
    }
    const isTop = maxForCol > 0 && val >= maxForCol - 0.001;
    return `<td class="${cls}"><span class="${isTop ? 'rate-best' : ''}">${val.toFixed(2)}%</span></td>`;
  }

  function matchesFilters(item) {
    if (state.currency !== 'ALL' && item.currency !== state.currency) return false;
    if (state.fundType !== 'ALL' && item.fundType !== state.fundType) return false;
    if (state.tierLevel !== 'ALL' && item.tierLevel !== state.tierLevel) return false;
    if (state.bankId !== 'ALL' && item.bankId !== state.bankId) return false;

    if (state.search.trim()) {
      const q = state.search.trim().toLowerCase();
      const hay = `${item.bankName} ${item.bankEnglish} ${item.tierName} ${item.tierEnglish} ${item.channel} ${item.notes}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    return true;
  }

  function updateAmountUi() {
    els.amountPrefix.textContent = state.currency === 'USD' ? 'US$' : (state.currency === 'HKD' ? 'HK$' : '金額');
    const showDps = state.currency !== 'USD' && state.amount > 800000;
    els.dpsWarning.classList.toggle('hidden', !showDps);
  }

  function renderRates() {
    if (!state.data) return;
    updateAmountUi();

    const filtered = flattenEntries().filter(matchesFilters);
    const focusTenor = state.tenor;

    // Max rate per tenor + currency for highlighting
    const maxMap = {};
    ['HKD', 'USD'].forEach((ccy) => {
      maxMap[ccy] = {};
      TENORS.forEach((t) => {
        maxMap[ccy][t] = filtered
          .filter((e) => e.currency === ccy && typeof e[t] === 'number')
          .reduce((m, e) => Math.max(m, e[t]), 0);
      });
    });

    if (filtered.length === 0) {
      els.resultsSummary.textContent = '沒有符合條件的定期存款方案';
      els.ratesContainer.innerHTML = '<div class="empty-state">找不到符合目前篩選條件的銀行或戶口級別，請調整貨幣、資金類型或搜尋關鍵字。</div>';
      return;
    }

    if (state.view === 'ranking') {
      renderRankingView(filtered, focusTenor, maxMap);
    } else {
      renderGroupedView(filtered, focusTenor, maxMap);
    }
  }

  function buildRowHtml(item, focusTenor, maxMap, rankIdx = null) {
    const focusRate = item[focusTenor];
    const est = calcInterest(state.amount, focusRate, focusTenor);
    const meetsMin = state.amount >= (item.minDeposit || 0);

    const estHtml = est === null
      ? '<span class="rate-na">—</span>'
      : `<span class="interest-est">+${formatMoney(est, item.currency)}</span>`;

    const minHtml = `<span class="${meetsMin ? 'min-ok' : 'min-warn'}">${formatMoney(item.minDeposit, item.currency)}${meetsMin ? '' : '（未達門檻）'}</span>`;

    const ccyBadge = item.currency === 'HKD'
      ? '<span class="badge badge-hkd">HKD 港元</span>'
      : '<span class="badge badge-usd">USD 美元</span>';

    const fundBadge = item.fundType === 'new'
      ? '<span class="badge badge-new">新資金</span>'
      : '<span class="badge badge-existing">現有資金</span>';

    const prefixCells = rankIdx === null ? '' : `
      <td><span class="rank-num ${rankIdx < 3 ? 'top-3' : ''}">${rankIdx + 1}</span></td>
      <td>
        <strong>${escapeHtml(item.bankShort)}</strong>
        <span class="channel-tag">${escapeHtml(item.tierName)}</span>
      </td>
    `;

    return `
      <tr class="${item.fundType === 'new' ? 'row-new' : ''}">
        ${prefixCells}
        <td>${ccyBadge}</td>
        <td>${fundBadge}</td>
        ${TENORS.map((t) => formatRateCell(item[t], maxMap[item.currency][t], t === focusTenor)).join('')}
        <td class="num">${estHtml}</td>
        <td class="num">${minHtml}</td>
        <td class="notes-cell">
          ${escapeHtml(item.notes || '')}
          <span class="channel-tag">渠道：${escapeHtml(item.channel || '')}</span>
        </td>
      </tr>
    `;
  }

  function renderGroupedView(filtered, focusTenor, maxMap) {
    const bankMap = new Map();
    filtered.forEach((item) => {
      if (!bankMap.has(item.bankId)) {
        bankMap.set(item.bankId, {
          bankId: item.bankId,
          bankName: item.bankName,
          bankEnglish: item.bankEnglish,
          bankColor: item.bankColor,
          officialUrl: item.officialUrl,
          category: item.category,
          tiers: new Map()
        });
      }
      const bankObj = bankMap.get(item.bankId);
      if (!bankObj.tiers.has(item.tierId)) {
        bankObj.tiers.set(item.tierId, {
          tierId: item.tierId,
          tierName: item.tierName,
          tierEnglish: item.tierEnglish,
          tierLevel: item.tierLevel,
          rows: []
        });
      }
      bankObj.tiers.get(item.tierId).rows.push(item);
    });

    // Sort banks by highest focus-tenor rate
    const banksSorted = Array.from(bankMap.values()).sort((a, b) => {
      const maxA = Math.max(...Array.from(a.tiers.values()).flatMap((t) => t.rows.map((r) => r[focusTenor] || 0)));
      const maxB = Math.max(...Array.from(b.tiers.values()).flatMap((t) => t.rows.map((r) => r[focusTenor] || 0)));
      return maxB - maxA;
    });

    const totalTiers = banksSorted.reduce((s, b) => s + b.tiers.size, 0);
    els.resultsSummary.textContent = `顯示 ${banksSorted.length} 間銀行 · ${totalTiers} 個戶口級別 · ${filtered.length} 項報價（按 ${tenorLabel(focusTenor)} 最高息排列）`;

    els.ratesContainer.innerHTML = banksSorted.map((bank) => {
      const tiersHtml = Array.from(bank.tiers.values()).map((tier) => {
        const rowsHtml = tier.rows.map((r) => buildRowHtml(r, focusTenor, maxMap)).join('');
        return `
          <div class="tier-block">
            <div class="tier-header">
              ${tierBadge(tier.tierLevel)}
              <span class="tier-name">${escapeHtml(tier.tierName)}</span>
              <span class="tier-en">${escapeHtml(tier.tierEnglish)}</span>
            </div>
            <div class="table-wrap">
              <table class="rate-table">
                <thead>
                  <tr>
                    <th>貨幣</th>
                    <th>資金類型</th>
                    <th>1個月</th>
                    <th>3個月</th>
                    <th>6個月</th>
                    <th>12個月</th>
                    <th>預計利息 (${tenorLabel(focusTenor)})</th>
                    <th>起存額</th>
                    <th>條件與渠道</th>
                  </tr>
                </thead>
                <tbody>${rowsHtml}</tbody>
              </table>
            </div>
          </div>
        `;
      }).join('');

      return `
        <article class="bank-card">
          <div class="bank-header">
            <div class="bank-title-wrap">
              <div class="bank-dot" style="background:${escapeHtml(bank.bankColor)}"></div>
              <div>
                <h2 class="bank-name">${escapeHtml(bank.bankName)}</h2>
                <div class="bank-sub">${escapeHtml(bank.bankEnglish)} · ${bank.category === 'digital' ? '虛擬 / 數字銀行' : '傳統持牌銀行'}</div>
              </div>
            </div>
            <a class="bank-link" href="${escapeHtml(bank.officialUrl)}" target="_blank" rel="noopener noreferrer">官方定存頁面 ↗</a>
          </div>
          <div class="tiers-list">${tiersHtml}</div>
        </article>
      `;
    }).join('');
  }

  function renderRankingView(filtered, focusTenor, maxMap) {
    const sorted = [...filtered].sort((a, b) => {
      const ra = typeof a[focusTenor] === 'number' ? a[focusTenor] : -1;
      const rb = typeof b[focusTenor] === 'number' ? b[focusTenor] : -1;
      if (rb !== ra) return rb - ra;
      return (a.minDeposit || 0) - (b.minDeposit || 0);
    });

    els.resultsSummary.textContent = `全城排行榜：共 ${sorted.length} 項報價（按 ${tenorLabel(focusTenor)} 年利率由高至低排列）`;

    els.ratesContainer.innerHTML = `
      <div class="ranking-card">
        <div class="table-wrap">
          <table class="rate-table">
            <thead>
              <tr>
                <th>#</th>
                <th>銀行 / 戶口級別</th>
                <th>貨幣</th>
                <th>資金類型</th>
                <th>1個月</th>
                <th>3個月</th>
                <th>6個月</th>
                <th>12個月</th>
                <th>預計利息 (${tenorLabel(focusTenor)})</th>
                <th>起存額</th>
                <th>條件與渠道</th>
              </tr>
            </thead>
            <tbody>
              ${sorted.map((item, idx) => buildRowHtml(item, focusTenor, maxMap, idx)).join('')}
            </tbody>
          </table>
        </div>
      </div>
    `;
  }

  async function openHistoryModal() {
    els.historyModal.classList.remove('hidden');
    els.historyList.innerHTML = '載入更新紀錄中…';
    try {
      const history = await fetchJsonWithFallback('/api/history', 'data/history.json');
      const runs = history.runs || [];
      if (runs.length === 0) {
        els.historyList.innerHTML = '<div class="history-item">暫無更新紀錄。</div>';
        return;
      }
      els.historyList.innerHTML = runs.map((run) => `
        <div class="history-item">
          <div class="history-item-top">
            <span>${formatHktTimestamp(run.timestamp)}</span>
            <span class="badge badge-hkd">${escapeHtml(run.trigger || 'auto')}</span>
          </div>
          <div>${escapeHtml(run.summary || '')}</div>
          <div class="channel-tag">檢查銀行：${run.banksChecked || 0} 間 · 利率變動：${run.changesCount || 0} 項</div>
        </div>
      `).join('');
    } catch (err) {
      els.historyList.innerHTML = `<div class="history-item">無法讀取紀錄：${escapeHtml(err.message)}</div>`;
    }
  }

  function closeHistoryModal() {
    els.historyModal.classList.add('hidden');
  }

  function escapeHtml(str) {
    return String(str ?? '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  function bindSegmented(containerId, key) {
    const container = document.getElementById(containerId);
    container.addEventListener('click', (e) => {
      const btn = e.target.closest('.seg-btn');
      if (!btn) return;
      container.querySelectorAll('.seg-btn').forEach((b) => b.classList.remove('active'));
      btn.classList.add('active');
      state[key] = btn.dataset.value;
      renderRates();
    });
  }

  function initEvents() {
    bindSegmented('currency-filter', 'currency');
    bindSegmented('fund-filter', 'fundType');
    bindSegmented('tier-filter', 'tierLevel');

    els.bankSelect.addEventListener('change', (e) => {
      state.bankId = e.target.value;
      renderRates();
    });

    els.tenorSelect.addEventListener('change', (e) => {
      state.tenor = e.target.value;
      renderRates();
    });

    els.amountInput.addEventListener('input', (e) => {
      state.amount = Math.max(0, Number(e.target.value) || 0);
      document.querySelectorAll('.chip').forEach((c) => {
        c.classList.toggle('active', Number(c.dataset.amount) === state.amount);
      });
      renderRates();
    });

    document.querySelectorAll('.chip').forEach((chip) => {
      chip.addEventListener('click', () => {
        const val = Number(chip.dataset.amount);
        state.amount = val;
        els.amountInput.value = val;
        document.querySelectorAll('.chip').forEach((c) => c.classList.remove('active'));
        chip.classList.add('active');
        renderRates();
      });
    });

    els.searchInput.addEventListener('input', (e) => {
      state.search = e.target.value;
      renderRates();
    });

    document.querySelectorAll('.view-btn').forEach((btn) => {
      btn.addEventListener('click', () => {
        document.querySelectorAll('.view-btn').forEach((b) => b.classList.remove('active'));
        btn.classList.add('active');
        state.view = btn.dataset.view;
        renderRates();
      });
    });

    els.refreshBtn.addEventListener('click', async () => {
      els.refreshBtn.disabled = true;
      els.refreshBtn.textContent = '更新中…';
      await loadRates({ triggerServerRefresh: true, announce: true });
      els.refreshBtn.disabled = false;
      els.refreshBtn.textContent = '立即檢查更新';
    });

    els.historyBtn.addEventListener('click', openHistoryModal);
    els.historyClose.addEventListener('click', closeHistoryModal);
    els.historyBackdrop.addEventListener('click', closeHistoryModal);
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') closeHistoryModal();
    });
  }

  initEvents();
  updateClockAndSchedule();
  setInterval(updateClockAndSchedule, 1000);
  loadRates();
})();
