const DEFAULT_BASE_URL = "https://ark.cn-beijing.volces.com/api/v3/chat/completions";
const DEFAULT_MODEL = "doubao-seed-2-1-lite-260915";
const CACHE_KEY = "suishouyi_web_cache_v1";

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: "suishouyi-translate-selection",
      title: "随手译：原位替换翻译选中段落",
      contexts: ["selection"]
    });
    chrome.contextMenus.create({
      id: "suishouyi-toggle-page",
      title: "随手译：按需翻译当前页英文 / 还原",
      contexts: ["page"]
    });
  });
});

async function sendToTabWithAutoInject(tabId, message) {
  try {
    return await chrome.tabs.sendMessage(tabId, message);
  } catch {
    await chrome.scripting.executeScript({
      target: { tabId },
      files: ["content.js"]
    });
    return await chrome.tabs.sendMessage(tabId, message);
  }
}

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (!tab || !tab.id) return;
  if (info.menuItemId === "suishouyi-translate-selection") {
    sendToTabWithAutoInject(tab.id, { type: "TRANSLATE_SELECTION" }).catch(() => {});
  } else if (info.menuItemId === "suishouyi-toggle-page") {
    sendToTabWithAutoInject(tab.id, { type: "TOGGLE_PAGE" }).catch(() => {});
  }
});

chrome.commands.onCommand.addListener((command) => {
  if (command !== "toggle-page-translate") return;
  chrome.tabs.query({ active: true, currentWindow: true }, (tabs) => {
    if (tabs[0] && tabs[0].id) {
      sendToTabWithAutoInject(tabs[0].id, { type: "TOGGLE_PAGE" }).catch(() => {});
    }
  });
});

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg && msg.type === "TRANSLATE_BATCH") {
    handleTranslateBatch(msg.items || [], msg.pageTitle || "")
      .then((result) => sendResponse({ ok: true, translations: result }))
      .catch((err) => sendResponse({ ok: false, error: err.message || String(err) }));
    return true;
  }
  if (msg && msg.type === "TEST_DOUBAO") {
    testDoubao(msg.apiKey, msg.modelId)
      .then((res) => sendResponse({ ok: true, ...res }))
      .catch((err) => sendResponse({ ok: false, error: err.message || String(err) }));
    return true;
  }
});

async function getConfig() {
  const data = await chrome.storage.local.get(["doubaoApiKey", "doubaoModelId", CACHE_KEY]);
  return {
    apiKey: (data.doubaoApiKey || "").trim(),
    modelId: (data.doubaoModelId || DEFAULT_MODEL).trim() || DEFAULT_MODEL,
    cache: data[CACHE_KEY] || {}
  };
}

async function saveCache(cache) {
  // 限制最多保留 800 条最近翻译，避免本地存储膨胀
  const keys = Object.keys(cache);
  if (keys.length > 800) {
    const trimmed = {};
    for (const k of keys.slice(-800)) trimmed[k] = cache[k];
    await chrome.storage.local.set({ [CACHE_KEY]: trimmed });
  } else {
    await chrome.storage.local.set({ [CACHE_KEY]: cache });
  }
}

async function callDoubao(apiKey, modelId, systemPrompt, userPrompt) {
  const body = {
    model: modelId,
    temperature: 0.1,
    messages: [
      { role: "system", content: systemPrompt },
      { role: "user", content: userPrompt }
    ]
  };
  if (modelId.toLowerCase().includes("doubao-seed")) {
    body.thinking = { type: "disabled" };
  }

  const resp = await fetch(DEFAULT_BASE_URL, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "Authorization": `Bearer ${apiKey}`
    },
    body: JSON.stringify(body)
  });

  if (!resp.ok) {
    const txt = await resp.text().catch(() => "");
    if (resp.status === 401) throw new Error("豆包 API Key 无效，请在扩展弹窗重新粘贴。");
    if (resp.status === 403 || resp.status === 404 || resp.status === 429) {
      throw new Error(`模型 ${modelId} 暂不可用或未开通（HTTP ${resp.status}）。`);
    }
    throw new Error(`豆包请求失败（HTTP ${resp.status}）：${txt.slice(0, 120)}`);
  }

  const json = await resp.json();
  const content = json?.choices?.[0]?.message?.content?.trim();
  if (!content) throw new Error("模型返回为空");
  return content;
}

function parseJsonMapping(raw) {
  let cleaned = raw.trim();
  if (cleaned.startsWith("```")) {
    const nl = cleaned.indexOf("\n");
    if (nl !== -1) cleaned = cleaned.slice(nl + 1);
    const endFence = cleaned.lastIndexOf("```");
    if (endFence !== -1) cleaned = cleaned.slice(0, endFence);
    cleaned = cleaned.trim();
  }
  const s = cleaned.indexOf("{");
  const e = cleaned.lastIndexOf("}");
  if (s !== -1 && e !== -1 && e > s) {
    cleaned = cleaned.slice(s, e + 1);
  }
  return JSON.parse(cleaned);
}

async function handleTranslateBatch(items, pageTitle) {
  const { apiKey, modelId, cache } = await getConfig();
  if (!apiKey) {
    throw new Error("请先点击浏览器右上角「随手译」图标填入豆包 API Key。");
  }

  const output = {};
  const missing = [];
  for (const text of items) {
    if (cache[text]) {
      output[text] = cache[text];
    } else if (!missing.includes(text)) {
      missing.push(text);
    }
  }
  if (missing.length === 0) return output;

  // 每批最多 16 条，兼顾速度与 JSON 稳定解析
  const chunkSize = 16;
  const systemPrompt = [
    `你是网页原位翻译助手（当前页面：${pageTitle || "网页"}）。`,
    "下面 JSON 对象的每个键都是编号，值是网页里的英文段落、按钮或标题。",
    "要求：",
    "1. 译成自然、地道、准确的简体中文；保留原有专有缩写（如 MCP、API、Flow、HDR、16:9、35mm）与代码/网址。",
    "2. 严格返回相同编号键的合法 JSON 对象，值仅为中文译文，不要加任何 Markdown 代码块或多余说明。"
  ].join("\n");

  for (let i = 0; i < missing.length; i += chunkSize) {
    const chunk = missing.slice(i, i + chunkSize);
    const indexedInput = {};
    chunk.forEach((t, idx) => { indexedInput[String(idx)] = t; });

    const raw = await callDoubao(apiKey, modelId, systemPrompt, JSON.stringify(indexedInput));
    let parsed = {};
    try {
      parsed = parseJsonMapping(raw);
    } catch {
      // 兜底：若整批 JSON 解析异常则跳过本批不崩溃
      continue;
    }

    chunk.forEach((orig, idx) => {
      const zh = parsed[String(idx)];
      if (typeof zh === "string" && zh.trim()) {
        const cleanZh = zh.trim();
        output[orig] = cleanZh;
        cache[orig] = cleanZh;
      }
    });
  }

  await saveCache(cache);
  return output;
}

async function testDoubao(apiKey, modelId) {
  const key = (apiKey || "").trim();
  const model = (modelId || DEFAULT_MODEL).trim() || DEFAULT_MODEL;
  if (!key) throw new Error("请先粘贴豆包 API Key");
  const t0 = Date.now();
  const translation = await callDoubao(
    key,
    model,
    "将输入的英文直接翻译成最简短自然的简体中文，只输出译文。",
    "View Diff"
  );
  return { translation, latencyMs: Date.now() - t0 };
}
