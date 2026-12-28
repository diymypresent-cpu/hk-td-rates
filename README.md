# 香港銀行定期存款利率網站 (HK Time Deposit Rates Hub)

支援 **港元 (HKD)** 及 **美元 (USD)** 定期存款利率比較，按 **每間銀行 → 各級別戶口 → 新資金 / 現有資金** 清楚分類，並內建 **每日 10:00 AM HKT 自動更新** 機制。

## 主要功能
- **14 間香港主要傳統及數字銀行**：滙豐 (HSBC)、中銀香港 (BOCHK)、恒生、渣打、花旗 (Citibank)、星展 (DBS)、東亞 (BEA)、富邦 (Fubon)、華僑 (OCBC)、招商永隆 (CMB Wing Lung)、Mox Bank、WeLab Bank、livi bank、ZA Bank。
- **級別戶口分類**：清晰區分高端理財（如卓越理財、私人財富、優越理財、優先理財、Citigold、豐盛理財、宏富理財、顯卓理財）與一般綜合理財及數字銀行戶口。
- **新資金 / 現有資金對比**：每項戶口級別均獨立列出「新資金」優惠與「現有資金」參考利率。
- **定期利息計算機**：即時計算 1 / 3 / 6 / 12 個月預計到期利息，並自動提示各銀行最低起存額及香港存款保障 HK$800,000 上限。
- **雙視圖切換**：「銀行及級別分組」及「全城利率排行榜」。

## 啟動網站與每日 10:00 AM 自動更新

### 1. 本機啟動（內建每日 10:00 HKT 自動排程）
```bash
cd /Users/testing/.gemini/antigravity/scratch/hk-td-rates
ruby server.rb
```
瀏覽器開啟 `http://127.0.0.1:8080`。伺服器背景執行緒會每天香港時間 **10:00:00** 自動執行 `scripts/update_rates.rb`，前端頁面亦會於每天 **10:00:05 HKT** 自動重新載入最新利率。

### 2. 手動執行一次更新檢查
```bash
ruby scripts/update_rates.rb --trigger=manual
```
如你有自建結構化 JSON 利率來源，可設定環境變數 `RATE_FEED_URL="https://..."` 讓腳本自動比對並寫入變動紀錄。

### 3. macOS 系統定時任務（即使沒開著 server 也於每日 10:00 執行）
```bash
cp automation/com.hktdrates.daily-update.plist ~/Library/LaunchAgents/
launchctl load ~/Library/LaunchAgents/com.hktdrates.daily-update.plist
```

### 4. 雲端 24/7 部署（關電腦亦每日 10:00 自動更新：GitHub Pages + GitHub Actions + AI 聯網搜尋）
1. 在 GitHub 建立一個新 Repository，將整個 `hk-td-rates` 資料夾內容上傳（包括 `.github/workflows/daily-update.yml` 與 `.nojekyll`）。
2. 進入 Repository 的 **Settings → Pages**，Source 選擇 **Deploy from a branch**（`main` / `/ (root)`），儲存後即可透過 `https://<你的帳號>.github.io/<repo>/` 24 小時瀏覽。
3. 進入 **Settings → Actions → General**，將 Workflow permissions 設為 **Read and write permissions**。
4. **啟用每日 10 點自動聯網更新利率＋優惠＋週報分析**：
   - 前往 Google AI Studio (`https://aistudio.google.com/apikey`) 建立免費 Gemini API Key。
   - 在 GitHub Repository 進入 **Settings → Secrets and variables → Actions → Secrets**，按 **New repository secret**：
     - Name：`GEMINI_API_KEY`
     - Secret：貼上你的 API Key
5. 內附的 `.github/workflows/daily-update.yml` 會於每日 `02:00 UTC`（即香港時間 `10:00 AM`）在 GitHub 雲端執行 `scripts/ai_update_rates.rb`（使用 `gemini-2.5-flash` + Google Search 聯網搜尋），經嚴格格式與利率範圍校驗後更新 `data/rates.json` 與 `data/history.json` 並自動發布。如未設定 `GEMINI_API_KEY`，腳本會自動回退至 `scripts/update_rates.rb`（亦支援在 Repository Variables 設定 `RATE_FEED_URL`）。
