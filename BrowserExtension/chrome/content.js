(() => {
  if (window.__suishouyiWebLoaded) return;
  window.__suishouyiWebLoaded = true;

  const AUTO_SITES_KEY = "suishouyi_auto_sites_v1";

  // 记录每个被替换的文本节点：original -> translated，实现 0ms 瞬切原文与还原
  const translatedNodes = new Map(); // TextNode -> { original: string, translated: string }
  // 记录正在排队/翻译中的节点，避免 MutationObserver 重复触发
  const inflightNodes = new WeakSet();

  let pageTranslated = false;
  let siteAutoEnabled = false;
  let isPeekingOriginal = false;
  let isTranslating = false;
  let mutationObserver = null;
  let mutationTimer = null;
  let pendingRoots = new Set();

  const SKIP_TAGS = new Set([
    "SCRIPT", "STYLE", "NOSCRIPT", "CODE", "KBD", "SAMP", "VAR",
    "TEXTAREA", "INPUT", "SELECT", "OPTION", "SVG", "MATH", "CANVAS", "IFRAME"
  ]);

  function currentSiteKey() {
    if (location.protocol === "file:") {
      // 本地 HTML 按所在目录区分，避免误伤其他本地文件
      const dir = location.pathname.replace(/\/[^/]*$/, "");
      return "file:" + dir;
    }
    return location.hostname || location.origin;
  }

  function showToast(message, isError = false) {
    let el = document.getElementById("suishouyi-web-toast");
    if (!el) {
      el = document.createElement("div");
      el.id = "suishouyi-web-toast";
      Object.assign(el.style, {
        position: "fixed",
        top: "14px",
        right: "16px",
        zIndex: "2147483647",
        padding: "8px 14px",
        borderRadius: "10px",
        fontSize: "13px",
        fontFamily: "-apple-system, BlinkMacSystemFont, sans-serif",
        boxShadow: "0 6px 20px rgba(0,0,0,0.22)",
        transition: "opacity 0.2s ease",
        pointerEvents: "none"
      });
      document.documentElement.appendChild(el);
    }
    el.style.background = isError ? "rgba(185, 28, 28, 0.94)" : "rgba(24, 24, 27, 0.90)";
    el.style.color = "#ffffff";
    el.textContent = message;
    el.style.opacity = "1";
    clearTimeout(el._timer);
    el._timer = setTimeout(() => { el.style.opacity = "0"; }, isError ? 4200 : 2400);
  }

  function isEnglishLine(raw) {
    const text = raw.trim();
    if (text.length < 2) return false;
    // 跳过网址、路径、时间码、分辨率、纯数字/符号
    if (/^(https?:\/\/|www\.|\/|~\/|\d+:\d+|\d+(\.\d+)?\s*(p|k|fps|hz|ms|s|px|%|x)$)/i.test(text)) return false;
    const chineseCount = (text.match(/[\u4E00-\u9FFF]/g) || []).length;
    const asciiLetters = (text.match(/[A-Za-z]/g) || []).length;
    if (asciiLetters < 2) return false;
    if (!/[A-Za-z]{2,}/.test(text)) return false;
    if (chineseCount > 0 && !(asciiLetters >= 24 && chineseCount <= 2)) return false;
    return true;
  }

  function extractEnglishSegments(rawNodeText) {
    const lines = rawNodeText.split("\n");
    const englishSegments = [];
    for (const line of lines) {
      if (isEnglishLine(line)) {
        englishSegments.push(line.trim());
      }
    }
    return englishSegments;
  }

  function applyTranslationsToNodeText(origText, translationMap) {
    const lines = origText.split("\n");
    let changed = false;
    const nextLines = lines.map((line) => {
      const trimmed = line.trim();
      if (!trimmed || !isEnglishLine(line)) return line;
      const zh = translationMap[trimmed];
      if (!zh) return line;
      changed = true;
      const leading = line.match(/^\s*/)[0];
      const trailing = line.match(/\s*$/)[0];
      return leading + zh + trailing;
    });
    return changed ? nextLines.join("\n") : null;
  }

  function isElementVisible(el) {
    if (!el || el.nodeType !== Node.ELEMENT_NODE) return false;
    const style = window.getComputedStyle(el);
    if (style.display === "none" || style.visibility === "hidden" || style.opacity === "0") return false;
    return true;
  }

  function distanceToViewport(node) {
    const el = node.parentElement;
    if (!el) return 999999;
    const rect = el.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) return 999999;
    const vh = window.innerHeight || 900;
    if (rect.bottom >= 0 && rect.top <= vh) return 0;
    return rect.top < 0 ? Math.abs(rect.bottom) : rect.top - vh;
  }

  function collectCandidateNodes(root, onlyInsideRange = null, skipAlreadyTranslated = false) {
    if (!root) return [];
    const nodes = [];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        if (onlyInsideRange && !onlyInsideRange.intersectsNode(node)) return NodeFilter.FILTER_REJECT;
        if (skipAlreadyTranslated) {
          if (inflightNodes.has(node)) return NodeFilter.FILTER_REJECT;
          const prev = translatedNodes.get(node);
          if (prev && (node.nodeValue === prev.translated || node.nodeValue === prev.original)) {
            return NodeFilter.FILTER_REJECT;
          }
        }
        let p = node.parentElement;
        while (p) {
          if (SKIP_TAGS.has(p.tagName)) return NodeFilter.FILTER_REJECT;
          if (p.isContentEditable) return NodeFilter.FILTER_REJECT;
          if (p.id === "suishouyi-web-toast") return NodeFilter.FILTER_REJECT;
          p = p.parentElement;
        }
        if (!isElementVisible(node.parentElement)) return NodeFilter.FILTER_REJECT;
        const orig = translatedNodes.has(node) ? translatedNodes.get(node).original : node.nodeValue;
        if (extractEnglishSegments(orig).length === 0) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    let current;
    while ((current = walker.nextNode())) {
      nodes.push(current);
    }
    nodes.sort((a, b) => distanceToViewport(a) - distanceToViewport(b));
    return nodes;
  }

  async function translateNodes(nodes, { silent = false } = {}) {
    if (!nodes.length) {
      if (!silent) showToast("当前区域没有检测到英文段落");
      return;
    }

    const nodeOriginals = new Map();
    const orderedUnique = [];
    const seen = new Set();

    for (const n of nodes) {
      inflightNodes.add(n);
      const orig = translatedNodes.has(n) ? translatedNodes.get(n).original : n.nodeValue;
      nodeOriginals.set(n, orig);
      for (const seg of extractEnglishSegments(orig)) {
        if (!seen.has(seg)) {
          seen.add(seg);
          orderedUnique.push(seg);
        }
      }
    }

    if (orderedUnique.length === 0) {
      for (const n of nodes) inflightNodes.delete(n);
      if (!silent) showToast("当前区域没有检测到英文段落");
      return;
    }

    isTranslating = true;
    if (!silent) {
      showToast(`正在用豆包翻译（优先当前视野，共 ${orderedUnique.length} 段）…`);
    }

    try {
      const batchSize = 10;
      const fullMap = {};
      let totalAppliedNodes = 0;

      for (let i = 0; i < orderedUnique.length; i += batchSize) {
        const chunk = orderedUnique.slice(i, i + batchSize);
        const resp = await chrome.runtime.sendMessage({
          type: "TRANSLATE_BATCH",
          items: chunk,
          pageTitle: document.title || ""
        });

        if (!resp || !resp.ok) {
          if (!silent) showToast(resp?.error || "翻译失败，请检查豆包 API Key 配置", true);
          return;
        }

        Object.assign(fullMap, resp.translations || {});

        let appliedThisRound = 0;
        for (const n of nodes) {
          if (!n.isConnected) continue;
          const orig = nodeOriginals.get(n);
          const replaced = applyTranslationsToNodeText(orig, fullMap);
          if (!replaced) continue;
          translatedNodes.set(n, { original: orig, translated: replaced });
          if (!isPeekingOriginal) {
            n.nodeValue = replaced;
          }
          appliedThisRound++;
        }
        totalAppliedNodes = appliedThisRound;
        if (appliedThisRound > 0) {
          pageTranslated = true;
        }
      }

      if (!silent) {
        if (totalAppliedNodes > 0) {
          showToast(`翻译完成（共 ${orderedUnique.length} 段，按住 Option 随时看原文）`);
        } else {
          showToast("未获取到有效中文译文，请确认豆包 Key 和模型已开通", true);
        }
      }
    } catch (err) {
      if (!silent) showToast("翻译出错：" + (err?.message || String(err)), true);
    } finally {
      for (const n of nodes) inflightNodes.delete(n);
      isTranslating = false;
    }
  }

  function restoreAll({ silent = false } = {}) {
    for (const [node, rec] of translatedNodes.entries()) {
      if (node.isConnected) {
        node.nodeValue = rec.original;
      }
    }
    translatedNodes.clear();
    pageTranslated = false;
    isPeekingOriginal = false;
    if (!silent) showToast("已还原为原网页英文");
  }

  function setPeekOriginal(peeking) {
    if (translatedNodes.size === 0 || isPeekingOriginal === peeking) return;
    isPeekingOriginal = peeking;
    for (const [node, rec] of translatedNodes.entries()) {
      if (!node.isConnected) continue;
      node.nodeValue = peeking ? rec.original : rec.translated;
    }
  }

  // MARK: - 本网站全程自动翻译（监听新页面、单页应用切换与动态弹窗）

  function flushPendingMutations() {
    mutationTimer = null;
    if (!siteAutoEnabled || isPeekingOriginal) {
      pendingRoots.clear();
      return;
    }
    const roots = Array.from(pendingRoots);
    pendingRoots.clear();

    const collected = [];
    const seen = new Set();
    for (const root of roots) {
      if (!root.isConnected) continue;
      if (root.nodeType === Node.TEXT_NODE) {
        const parent = root.parentElement;
        if (!parent || SKIP_TAGS.has(parent.tagName) || parent.isContentEditable) continue;
        if (inflightNodes.has(root)) continue;
        const prev = translatedNodes.get(root);
        if (prev && (root.nodeValue === prev.translated || root.nodeValue === prev.original)) continue;
        if (extractEnglishSegments(root.nodeValue || "").length > 0 && !seen.has(root)) {
          seen.add(root);
          collected.push(root);
        }
      } else if (root.nodeType === Node.ELEMENT_NODE) {
        for (const n of collectCandidateNodes(root, null, true)) {
          if (!seen.has(n)) {
            seen.add(n);
            collected.push(n);
          }
        }
      }
    }

    if (collected.length > 0) {
      translateNodes(collected, { silent: true });
    }
  }

  function startAutoObserver() {
    if (mutationObserver) return;
    mutationObserver = new MutationObserver((mutations) => {
      if (!siteAutoEnabled || isPeekingOriginal) return;
      for (const m of mutations) {
        if (m.type === "childList") {
          for (const added of m.addedNodes) {
            if (added.id === "suishouyi-web-toast") continue;
            if (added.nodeType === Node.ELEMENT_NODE || added.nodeType === Node.TEXT_NODE) {
              pendingRoots.add(added);
            }
          }
        } else if (m.type === "characterData" && m.target) {
          const prev = translatedNodes.get(m.target);
          if (!prev || (m.target.nodeValue !== prev.translated && m.target.nodeValue !== prev.original)) {
            pendingRoots.add(m.target);
          }
        }
      }
      if (pendingRoots.size > 0 && !mutationTimer) {
        mutationTimer = setTimeout(flushPendingMutations, 260);
      }
    });
    if (document.body) {
      mutationObserver.observe(document.body, {
        childList: true,
        subtree: true,
        characterData: true
      });
    }
  }

  function stopAutoObserver() {
    if (mutationObserver) {
      mutationObserver.disconnect();
      mutationObserver = null;
    }
    if (mutationTimer) {
      clearTimeout(mutationTimer);
      mutationTimer = null;
    }
    pendingRoots.clear();
  }

  async function setSiteAutoTranslate(enabled) {
    const key = currentSiteKey();
    const data = await chrome.storage.local.get([AUTO_SITES_KEY]);
    const list = new Set(data[AUTO_SITES_KEY] || []);
    if (enabled) {
      list.add(key);
    } else {
      list.delete(key);
    }
    await chrome.storage.local.set({ [AUTO_SITES_KEY]: Array.from(list) });
    siteAutoEnabled = enabled;

    if (enabled) {
      startAutoObserver();
      showToast(`已开启「${key}」全程自动翻译（新页面和弹窗自动变中文）`);
      const nodes = collectCandidateNodes(document.body, null, true);
      if (nodes.length > 0) {
        translateNodes(nodes, { silent: true });
      }
    } else {
      stopAutoObserver();
      restoreAll({ silent: true });
      showToast(`已关闭「${key}」全程自动翻译并还原原文`);
    }
  }

  async function checkAutoTranslateOnLoad() {
    try {
      const key = currentSiteKey();
      const data = await chrome.storage.local.get([AUTO_SITES_KEY]);
      const list = data[AUTO_SITES_KEY] || [];
      if (list.includes(key)) {
        siteAutoEnabled = true;
        startAutoObserver();
        // 首次加载完立刻翻译首屏，同时对异步渲染的 SPA（如 Flow Music）在 800ms 后再补扫一次
        const initialNodes = collectCandidateNodes(document.body, null, true);
        if (initialNodes.length > 0) {
          translateNodes(initialNodes, { silent: true });
        }
        setTimeout(() => {
          if (!siteAutoEnabled || isPeekingOriginal) return;
          const lateNodes = collectCandidateNodes(document.body, null, true);
          if (lateNodes.length > 0) translateNodes(lateNodes, { silent: true });
        }, 900);
      }
    } catch {
      // 忽略扩展上下文重置等异常
    }
  }

  // 按住 Option (Alt) 键 0 毫秒瞬间看原文，松开立刻切回中文
  window.addEventListener("keydown", (e) => {
    if (e.key === "Alt" && !e.metaKey && !e.ctrlKey && !e.shiftKey) {
      setPeekOriginal(true);
    }
  }, true);

  window.addEventListener("keyup", (e) => {
    if (e.key === "Alt") {
      setPeekOriginal(false);
    }
  }, true);

  window.addEventListener("blur", () => setPeekOriginal(false));
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) setPeekOriginal(false);
  });

  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (!msg) return;
    if (msg.type === "GET_STATUS") {
      sendResponse({
        pageTranslated,
        siteAutoEnabled,
        siteKey: currentSiteKey(),
        count: translatedNodes.size,
        isTranslating
      });
      return;
    }
    if (msg.type === "TOGGLE_SITE_AUTO") {
      setSiteAutoTranslate(!siteAutoEnabled).then(() => {
        sendResponse({ ok: true, siteAutoEnabled });
      });
      return true;
    }
    if (msg.type === "TOGGLE_PAGE") {
      if (pageTranslated && translatedNodes.size > 0) {
        restoreAll();
      } else {
        const nodes = collectCandidateNodes(document.body);
        translateNodes(nodes);
      }
      sendResponse({ ok: true });
      return;
    }
    if (msg.type === "TRANSLATE_PAGE") {
      const nodes = collectCandidateNodes(document.body);
      translateNodes(nodes);
      sendResponse({ ok: true });
      return;
    }
    if (msg.type === "RESTORE_PAGE") {
      restoreAll();
      sendResponse({ ok: true });
      return;
    }
    if (msg.type === "TRANSLATE_SELECTION") {
      const sel = window.getSelection();
      if (!sel || sel.rangeCount === 0 || sel.isCollapsed) {
        showToast("请先用鼠标选中要翻译的英文段落");
        sendResponse({ ok: false });
        return;
      }
      const range = sel.getRangeAt(0);
      const container = range.commonAncestorContainer.nodeType === Node.TEXT_NODE
        ? range.commonAncestorContainer.parentElement
        : range.commonAncestorContainer;
      const nodes = collectCandidateNodes(container || document.body, range);
      translateNodes(nodes);
      sendResponse({ ok: true });
    }
  });

  // 页面加载时检查当前网站是否在“全程自动翻译”白名单中
  checkAutoTranslateOnLoad();
})();
