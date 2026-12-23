const DEFAULT_MODEL = "doubao-seed-2-1-lite-260915";
const apiKeyInput = document.getElementById("apiKey");
const modelIdInput = document.getElementById("modelId");
const statusEl = document.getElementById("status");
const siteAutoBtn = document.getElementById("siteAutoBtn");
const toggleBtn = document.getElementById("toggleBtn");
const selectionBtn = document.getElementById("selectionBtn");
const saveTestBtn = document.getElementById("saveTestBtn");
const clearCacheBtn = document.getElementById("clearCacheBtn");

async function activeTab() {
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  return tabs[0] || null;
}

function isRestrictedPage(url = "") {
  return url.startsWith("chrome://") || url.startsWith("chrome-extension://") || url.startsWith("https://chromewebstore.google.com/");
}

async function sendWithAutoInject(tab, message) {
  if (!tab || !tab.id) throw new Error("未找到当前标签页。");
  if (isRestrictedPage(tab.url || "")) {
    throw new Error("浏览器系统设置页不支持翻译，请切回 Flow Music 等普通网页再点。");
  }
  try {
    return await chrome.tabs.sendMessage(tab.id, message);
  } catch {
    try {
      await chrome.scripting.executeScript({
        target: { tabId: tab.id },
        files: ["content.js"]
      });
      return await chrome.tabs.sendMessage(tab.id, message);
    } catch (err) {
      if ((tab.url || "").startsWith("file://")) {
        throw new Error("本地 HTML 网页需先在 chrome://extensions → 详情 里打开「允许访问文件网址」。");
      }
      throw new Error("当前页面暂不支持注入脚本：" + (err?.message || "请稍后重试"));
    }
  }
}

function renderSiteAutoButton(enabled, siteKey) {
  const label = siteKey ? `（${siteKey}）` : "";
  if (enabled) {
    siteAutoBtn.textContent = `✓ 本网站全程自动翻译已开启${label}`;
    siteAutoBtn.classList.add("active");
  } else {
    siteAutoBtn.textContent = `开启本网站全程自动翻译${label}`;
    siteAutoBtn.classList.remove("active");
  }
}

async function init() {
  const data = await chrome.storage.local.get(["doubaoApiKey", "doubaoModelId"]);
  apiKeyInput.value = data.doubaoApiKey || "";
  modelIdInput.value = data.doubaoModelId || DEFAULT_MODEL;

  const tab = await activeTab();
  if (!tab || isRestrictedPage(tab.url || "")) return;
  try {
    const resp = await sendWithAutoInject(tab, { type: "GET_STATUS" });
    if (!resp) return;
    renderSiteAutoButton(!!resp.siteAutoEnabled, resp.siteKey || "");
    if (resp.pageTranslated && resp.count > 0) {
      toggleBtn.textContent = `还原当前页原文（已译 ${resp.count} 处）`;
    }
  } catch {
    // 弹窗打开时静默忽略，等用户点击按钮时再给出明确指引
  }
}

siteAutoBtn.addEventListener("click", async () => {
  try {
    const tab = await activeTab();
    const resp = await sendWithAutoInject(tab, { type: "TOGGLE_SITE_AUTO" });
    if (resp && resp.ok) window.close();
  } catch (err) {
    statusEl.textContent = err?.message || "开启失败，请切回目标网页再试。";
  }
});

toggleBtn.addEventListener("click", async () => {
  try {
    const tab = await activeTab();
    await sendWithAutoInject(tab, { type: "TOGGLE_PAGE" });
    window.close();
  } catch (err) {
    statusEl.textContent = err?.message || "翻译失败，请切回目标网页再试。";
  }
});

selectionBtn.addEventListener("click", async () => {
  try {
    const tab = await activeTab();
    await sendWithAutoInject(tab, { type: "TRANSLATE_SELECTION" });
    window.close();
  } catch (err) {
    statusEl.textContent = err?.message || "翻译选中段落失败，请重试。";
  }
});

saveTestBtn.addEventListener("click", async () => {
  const apiKey = apiKeyInput.value.trim();
  const modelId = modelIdInput.value.trim() || DEFAULT_MODEL;
  await chrome.storage.local.set({ doubaoApiKey: apiKey, doubaoModelId: modelId });
  statusEl.textContent = "正在连接豆包 API 并测速…";

  chrome.runtime.sendMessage({ type: "TEST_DOUBAO", apiKey, modelId }, (resp) => {
    if (resp && resp.ok) {
      statusEl.textContent = `连接成功！耗时 ${resp.latencyMs} 毫秒（View Diff → ${resp.translation}）`;
    } else {
      statusEl.textContent = resp?.error || "连接失败，请检查 Key 与模型 ID。";
    }
  });
});

clearCacheBtn.addEventListener("click", async () => {
  await chrome.storage.local.remove("suishouyi_web_cache_v1");
  statusEl.textContent = "已清空本机网页翻译缓存。";
});

init();
