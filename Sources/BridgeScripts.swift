import Foundation

enum BridgeScripts {
    /// Clean-room bridge injected at document start for every isolated WKWebView.
    /// Bridges web notifications, unread badges, and audio mute state to Swift.
    static func coreBridgeScript(adapter: AdapterKind, isMuted: Bool, reduceMotion: Bool = false) -> String {
        let escapedAdapter = adapter.rawValue
        let mutedJS = isMuted ? "true" : "false"
        let reduceJS = reduceMotion ? "true" : "false"
        return """
        (function() {
          if (window.__GODA_CHAT_BRIDGE__) return;
          window.__GODA_CHAT_BRIDGE__ = true;
          window.__GODA_ADAPTER__ = "\(escapedAdapter)";
          window.__GODA_MUTED__ = \(mutedJS);
          window.__GODA_REDUCE_MOTION__ = \(reduceJS);

          // 0) Aggressive Reduce Motion / RAM saver mode:
          //    - Kills CSS animations, transitions, blurs & autoplay videos
          //    - Throttles decorative requestAnimationFrame / canvas snowfall
          //    - Hides non-interactive seasonal floating corner overlays (e.g. Christmas snowman/trees/snow!)
          const __godaOrigRAF = window.requestAnimationFrame ? window.requestAnimationFrame.bind(window) : null;
          if (__godaOrigRAF) {
            window.requestAnimationFrame = function(cb) {
              if (window.__GODA_REDUCE_MOTION__) {
                // Keep app functional while drastically cutting animation FPS (~1fps instead of 60fps)
                return setTimeout(() => cb(performance.now()), 900);
              }
              return __godaOrigRAF(cb);
            };
          }

          const hideDecorativeOverlays = () => {
            if (!window.__GODA_REDUCE_MOTION__) return;
            // Pause decorative videos & animated canvases
            document.querySelectorAll('video[autoplay], video[loop]').forEach(v => {
              try { v.pause(); } catch (_) {}
            });
            // Hide non-interactive fixed/absolute seasonal overlays (snowfall, corner snowman/trees, holiday stickers)
            const all = document.querySelectorAll('canvas, img, svg, div');
            for (const el of all) {
              if (el.children.length > 8) continue;
              const cls = ((el.className || '').toString() + ' ' + (el.id || '')).toLowerCase();
              const isSeasonalName = /snow|noel|xmas|christmas|santa|snowman|holiday|decor|confetti|firework|particle|lottie|effect-overlay|tet-decor/.test(cls);
              const cs = getComputedStyle(el);
              const isFloatingNoPointer = (cs.position === 'fixed' || cs.position === 'absolute') &&
                (cs.pointerEvents === 'none') &&
                el.tagName !== 'BODY' && el.tagName !== 'HTML';

              if (isSeasonalName && (cs.position === 'fixed' || cs.position === 'absolute' || el.tagName === 'CANVAS' || el.tagName === 'IMG')) {
                el.style.setProperty('display', 'none', 'important');
                el.setAttribute('data-goda-hidden-decor', '1');
              } else if (isFloatingNoPointer && (el.tagName === 'CANVAS' || el.tagName === 'IMG' || el.tagName === 'SVG')) {
                const r = el.getBoundingClientRect();
                // Skip tiny UI icons (<=36px) and avoid hiding full-screen structural wrappers with inputs
                if (r.width >= 48 && r.height >= 48 && !el.querySelector('input, textarea, button, a')) {
                  el.style.setProperty('display', 'none', 'important');
                  el.setAttribute('data-goda-hidden-decor', '1');
                }
              }
            }
          };

          const applyReduceMotion = () => {
            const id = '__goda_reduce_motion_css__';
            let style = document.getElementById(id);
            if (window.__GODA_REDUCE_MOTION__) {
              if (!style) {
                style = document.createElement('style');
                style.id = id;
                style.textContent = `
                  *, *::before, *::after {
                    animation-duration: 0.001ms !important;
                    animation-iteration-count: 1 !important;
                    animation-play-state: paused !important;
                    transition-duration: 0.001ms !important;
                    scroll-behavior: auto !important;
                    backdrop-filter: none !important;
                    -webkit-backdrop-filter: none !important;
                  }
                  [class*="snow" i], [class*="noel" i], [class*="xmas" i], [class*="christmas" i],
                  [class*="snowman" i], [class*="holiday" i], [class*="confetti" i], [class*="lottie" i],
                  [id*="snow" i], [id*="noel" i], [id*="xmas" i], [id*="christmas" i] {
                    display: none !important;
                    animation: none !important;
                  }
                `;
                (document.head || document.documentElement).appendChild(style);
              }
              hideDecorativeOverlays();
            } else {
              if (style) style.remove();
              document.querySelectorAll('[data-goda-hidden-decor="1"]').forEach(el => {
                el.style.removeProperty('display');
                el.removeAttribute('data-goda-hidden-decor');
              });
            }
          };
          window.__GODA_SET_REDUCE_MOTION__ = (flag) => {
            window.__GODA_REDUCE_MOTION__ = Boolean(flag);
            applyReduceMotion();
          };
          document.addEventListener('DOMContentLoaded', applyReduceMotion);
          setInterval(() => { if (window.__GODA_REDUCE_MOTION__) hideDecorativeOverlays(); }, 2500);
          if (window.__GODA_REDUCE_MOTION__) applyReduceMotion();

          const post = (name, payload) => {
            try {
              window.webkit?.messageHandlers?.[name]?.postMessage(payload);
            } catch (_) {}
          };

          const toText = (v) => {
            if (typeof v === 'string') return v;
            if (v == null) return '';
            if (typeof v === 'object' && v.props && typeof v.props.content === 'string') return v.props.content;
            return String(v);
          };

          // 1) Wrap window.Notification cleanly
          const NativeNotification = window.Notification;
          function GodaNotification(title, options) {
            const opts = options || {};
            const t = toText(title);
            const b = toText(opts.body);
            const id = 'gn-' + Date.now() + '-' + Math.random().toString(36).slice(2, 8);
            post('godaNotify', { id, title: t, body: b, tag: opts.tag ? String(opts.tag) : '' });
            this.title = t;
            this.body = b;
            this.tag = opts.tag || '';
            this.onclick = null;
            this.onclose = null;
            this.onshow = null;
            this.close = () => {};
            this.addEventListener = () => {};
            this.removeEventListener = () => {};
          }
          GodaNotification.permission = 'granted';
          GodaNotification.requestPermission = function(cb) {
            if (typeof cb === 'function') cb('granted');
            return Promise.resolve('granted');
          };
          try {
            Object.defineProperty(window, 'Notification', {
              value: GodaNotification,
              configurable: true,
              writable: true,
            });
          } catch (_) {
            window.Notification = GodaNotification;
          }

          // Also intercept ServiceWorkerRegistration.showNotification
          if (window.ServiceWorkerRegistration && ServiceWorkerRegistration.prototype.showNotification) {
            const origShow = ServiceWorkerRegistration.prototype.showNotification;
            ServiceWorkerRegistration.prototype.showNotification = function(title, options) {
              const opts = options || {};
              post('godaNotify', {
                id: 'sw-' + Date.now(),
                title: toText(title),
                body: toText(opts.body),
                tag: opts.tag ? String(opts.tag) : ''
              });
              return Promise.resolve();
            };
            void origShow;
          }

          // 1b) Zalo Web keep-alive & auto-reactivate (prevents "Bạn đang mở Zalo trên một Tab khác..." grey screen!)
          if (window.__GODA_ADAPTER__ === 'zalo') {
            try {
              Object.defineProperty(document, 'hidden', { get: () => false, configurable: true });
              Object.defineProperty(document, 'visibilityState', { get: () => 'visible', configurable: true });
            } catch (_) {}

            const reactivateZalo = () => {
              const bodyText = (document.body?.innerText || '').toLowerCase();
              const isInactiveOverlay = bodyText.includes('không sử dụng zalo quá lâu') ||
                bodyText.includes('đang mở zalo trên một tab khác') ||
                bodyText.includes('nhấn kích hoạt để sử dụng');
              if (!isInactiveOverlay) return false;
              const btns = Array.from(document.querySelectorAll('button, [role="button"], div, span, a'));
              const btn = btns.find(el => {
                const t = (el.textContent || '').trim().toLowerCase();
                return (t === 'kích hoạt' || t === 'activate') && el.children.length <= 2;
              });
              if (btn) {
                ['pointerdown', 'mousedown', 'mouseup', 'click'].forEach(evt => {
                  try { btn.dispatchEvent(new MouseEvent(evt, { bubbles: true, cancelable: true, view: window })); } catch (_) {}
                });
                return true;
              }
              return false;
            };
            window.__GODA_ZALO_REACTIVATE__ = reactivateZalo;
            setInterval(reactivateZalo, 2000);
            document.addEventListener('DOMContentLoaded', () => setTimeout(reactivateZalo, 600));
            window.addEventListener('focus', reactivateZalo);
          }

          // 2) Audio mute helper
          const applyMute = () => {
            document.querySelectorAll('audio, video').forEach(el => {
              el.muted = Boolean(window.__GODA_MUTED__);
            });
          };
          window.__GODA_SET_MUTED__ = (flag) => {
            window.__GODA_MUTED__ = Boolean(flag);
            applyMute();
          };
          const muteObserver = new MutationObserver(() => {
            if (window.__GODA_MUTED__) applyMute();
          });
          document.addEventListener('DOMContentLoaded', () => {
            muteObserver.observe(document.documentElement, { childList: true, subtree: true });
            applyMute();
          });

          // 3) Unread badge observer (anti-flicker hysteresis + DOM selectors!)
          let stableBadge = 0;
          let zeroStreak = 0;

          const parseMessengerUnread = (title) => {
            const m = title.match(/[\\(\\[](\\d+\\+?)[\\)\\]]/);
            if (m) return parseInt(m[1], 10) || 0;

            // Messenger flashes title to "<Name> sent a message" / "<Name> đã gửi..."
            const lower = title.toLowerCase();
            const isFlashingMsg = lower.includes('nhắn tin') || lower.includes('đã gửi') || lower.includes('sent a message') || lower.includes('messaged you');

            // Check DOM unread indicators in conversation list & nav rail
            let domCount = 0;
            const ariaUnread = document.querySelectorAll('[aria-label*="chưa đọc" i], [aria-label*="unread message" i], [aria-label*="tin nhắn chưa đọc" i]');
            ariaUnread.forEach(el => {
              const lbl = el.getAttribute('aria-label') || '';
              const nm = lbl.match(/(\\d+)/);
              if (nm) domCount = Math.max(domCount, parseInt(nm[1], 10) || 0);
              else domCount = Math.max(domCount, 1);
            });

            // Count unread rows (Messenger puts bold/unread aria or blue dot span inside rows)
            if (domCount === 0) {
              const dots = document.querySelectorAll('[role="navigation"] [role="row"] [aria-label*="Mark as read" i], [role="navigation"] [role="row"] [aria-label*="Đánh dấu là đã đọc" i]');
              if (dots.length > 0) domCount = dots.length;
            }

            if (domCount > 0) return domCount;
            if (isFlashingMsg) return Math.max(1, stableBadge);
            return 0;
          };

          const parseBadge = () => {
            const title = document.title || '';
            const titleMatch = title.match(/[\\(\\[](\\d+\\+?)[\\)\\]]/);
            let count = titleMatch ? parseInt(titleMatch[1], 10) || 0 : 0;
            const ad = window.__GODA_ADAPTER__;

            if (ad === 'messenger') {
              count = parseMessengerUnread(title);
            } else if (ad === 'outlook') {
              const unreadEls = document.querySelectorAll('[aria-label*="chưa đọc"], [aria-label*="unread"], span[title*="unread"]');
              let maxN = count;
              unreadEls.forEach(el => {
                const txt = (el.textContent || el.getAttribute('aria-label') || '').trim();
                const m = txt.match(/(\\d+)/);
                if (m && (el.closest('[data-folder-name*="inbox" i]') || el.closest('[aria-label*="Hộp thư đến" i]') || el.closest('[aria-label*="Inbox" i]'))) {
                  maxN = Math.max(maxN, parseInt(m[1], 10) || 0);
                }
              });
              count = maxN;
            } else if (ad === 'zalo') {
              const badges = document.querySelectorAll('.leftbar-tab .badge, .tab-main .unread-dot, .conv-item-unread, [data-id*="unread"]');
              let total = 0;
              badges.forEach(b => {
                const n = parseInt((b.textContent || '').trim(), 10);
                if (!Number.isNaN(n) && n > 0 && n < 1000) total += n;
              });
              if (total > count) count = total;
            } else if (ad === 'fptChat') {
              // Prefer chat badge number (capped sane range); keep working reliably like v1.0
              const badges = document.querySelectorAll('[class*="badge" i], [class*="unread" i], [class*="count" i]');
              let best = count;
              badges.forEach(b => {
                const txt = (b.textContent || '').trim();
                if (/^\\d{1,3}\\+?$/.test(txt)) {
                  const n = parseInt(txt, 10);
                  if (n > 0 && n <= 999) best = Math.max(best, n);
                }
              });
              count = Math.max(count, best);
            } else if (ad === 'telegram') {
              const badgeEls = document.querySelectorAll('.chatlist-chat .badge:not(.is-muted), .sidebar-folder-badge');
              let total = 0;
              badgeEls.forEach(b => {
                const n = parseInt((b.textContent || '').trim(), 10);
                if (!Number.isNaN(n) && n > 0 && n < 1000) total += n;
              });
              if (total > count) count = total;
            } else if (ad === 'gmail') {
              const m = title.match(/\\((\\d+)\\)/);
              if (m) count = parseInt(m[1], 10) || count;
            }

            // Anti-flicker hysteresis: never instantly drop to 0 on a single transient title flash!
            if (count > 0) {
              zeroStreak = 0;
              stableBadge = count;
            } else if (stableBadge > 0) {
              zeroStreak += 1;
              const requiredZeros = (ad === 'messenger') ? 4 : 2;
              if (zeroStreak < requiredZeros) {
                count = stableBadge; // Hold steady while title flashes
              } else {
                stableBadge = 0;
              }
            }

            post('godaBadge', { count, title });
          };

          let lastReportedTitle = '';
          let lastReportedCount = -1;
          const checkBadge = () => {
            const title = document.title || '';
            const titleMatch = title.match(/[\\(\\[](\\d+\\+?)[\\)\\]]/);
            const quickCount = titleMatch ? (parseInt(titleMatch[1], 10) || 0) : 0;
            // For Messenger, don't trigger instant zero drop on title mutation alone
            if (window.__GODA_ADAPTER__ === 'messenger' && quickCount === 0 && stableBadge > 0) {
              return;
            }
            if (title !== lastReportedTitle || quickCount !== lastReportedCount) {
              lastReportedTitle = title;
              lastReportedCount = quickCount;
              parseBadge();
            }
          };

          setInterval(() => { parseBadge(); }, 3500);
          const titleEl = document.querySelector('title');
          if (titleEl) {
            new MutationObserver(checkBadge).observe(titleEl, { childList: true });
          }
          window.addEventListener('load', () => {
            setTimeout(parseBadge, 1500);
          });

          // 4) Dynamic favicon lookup
          const reportFavicon = () => {
            const link = document.querySelector('link[rel*="icon" i]');
            if (link && link.href) {
              post('godaFavicon', { url: link.href });
            }
          };
          window.addEventListener('load', () => setTimeout(reportFavicon, 2000));

          window.__GODA_RESET_BADGE__ = () => {
            stableBadge = 0;
            zeroStreak = 0;
            lastReportedCount = 0;
            post('godaBadge', { count: 0, title: document.title || '' });
          };

          // Keep track of text insertion target for Quick Replies
          window.__GODA_INSERT_TEXT__ = (text) => {
            const active = document.activeElement;
            if (!active) return false;
            if (active.tagName === 'TEXTAREA' || active.tagName === 'INPUT') {
              const start = active.selectionStart ?? active.value.length;
              const end = active.selectionEnd ?? active.value.length;
              active.value = active.value.slice(0, start) + text + active.value.slice(end);
              active.dispatchEvent(new Event('input', { bubbles: true }));
              return true;
            }
            if (active.isContentEditable) {
              document.execCommand('insertText', false, text);
              return true;
            }
            const fallback = document.querySelector('[contenteditable="true"], textarea');
            if (fallback) {
              fallback.focus();
              if (fallback.isContentEditable) {
                document.execCommand('insertText', false, text);
              } else {
                fallback.value += text;
                fallback.dispatchEvent(new Event('input', { bubbles: true }));
              }
              return true;
            }
            return false;
          };

          void NativeNotification;
        })();
        """
    }

    /// Clean-room JS extractor run on demand or on schedule to capture visible messages/emails
    /// from the currently open thread/inbox into normalized JSON (stripping style/script/CSS noise).
    static func extractMessagesScript(adapter: AdapterKind, maxMessages: Int = 80) -> String {
        return """
        (function() {
          const URL_RE = /https?:\\/\\/[^\\s<>"')]+/gi;
          const clean = (s) => (s || '')
            .replace(/\\{[^{}]{0,400}\\}/g, ' ')
            .replace(/\\.[a-z0-9_-]+\\s+[a-z0-9_\\s>+~:.-]*\\{[^}]*\\}/gi, ' ')
            .replace(/\\b\\d{1,2}:\\d{2}\\d*\\d{1,2}:\\d{2}[A-Z0-9+]*\\b/g, ' ')
            .replace(/\\s+/g, ' ')
            .trim();

          // Clone element and remove <style>, <script>, <svg>, hidden elements before reading text
          const cleanNodeText = (el) => {
            if (!el) return '';
            const clone = el.cloneNode(true);
            clone.querySelectorAll('style, script, noscript, svg, template, [aria-hidden="true"], [hidden]').forEach(x => x.remove());
            return clean(clone.textContent || '');
          };

          const isBadTitle = (t) => {
            const l = (t || '').toLowerCase();
            return !t || t.length < 2 || l === 'tìm kiếm' || l === 'search' || l === 'filter' || l === 'bộ lọc' || l === 'tin nhắn';
          };

          const extractLinks = (root, txt) => {
            const seen = new Set();
            const out = [];
            if (root) {
              root.querySelectorAll('a[href]').forEach(a => {
                const h = a.getAttribute('href') || '';
                if (/^https?:\\/\\//i.test(h) && !seen.has(h)) {
                  seen.add(h); out.push(h.slice(0, 300));
                }
              });
            }
            const matches = (txt || '').match(URL_RE) || [];
            matches.forEach(u => {
              if (!seen.has(u)) { seen.add(u); out.push(u.slice(0, 300)); }
            });
            return out.slice(0, 12);
          };

          const slug = (s) => clean(s).toLowerCase().replace(/[^a-z0-9\\u00C0-\\u024F\\u1E00-\\u1EFF]+/g, '_').slice(0, 80) || 'default';
          const ad = "\(adapter.rawValue)";
          let threadTitle = '';
          let messages = [];
          const seenContent = new Set();

          const pushMsg = (idx, sender, isMe, text, root) => {
            const content = clean(text);
            const links = extractLinks(root, content);
            if (content.length < 4 && links.length === 0) return;
            // Drop pure CSS junk or pure timestamps
            if (content.includes('margin-top:') || content.includes('font-family:')) return;
            const fp = content.toLowerCase().slice(0, 60);
            if (seenContent.has(fp)) return;
            seenContent.add(fp);

            let cleanSender = clean(sender);
            // Guard against sender field accidentally holding entire message text
            if (cleanSender.length > 48 || cleanSender === content) {
              cleanSender = isMe ? 'Tôi' : 'Thành viên';
            }

            messages.push({
              externalId: root?.getAttribute('data-qid') || root?.getAttribute('data-mid') || root?.getAttribute('data-id') || root?.id || ('dom-' + idx + '-' + fp.slice(0, 24)),
              sender: cleanSender || (isMe ? 'Tôi' : 'Thành viên'),
              isMe: Boolean(isMe),
              content: content.slice(0, 3000),
              links
            });
          };

          if (ad === 'zalo') {
            const tEl = document.querySelector('.header-title') || document.querySelector('[data-id="div_Main_TabName"]') || document.querySelector('#header .title');
            threadTitle = cleanNodeText(tEl);
            const nodes = document.querySelectorAll('[data-id^="div_Msg_"], .chat-item, .message-view__scroll .card, .msg-item');
            let lastSender = 'Thành viên';
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('.message-sender-name, .sender-name, [data-id="lbl_SenderName"]');
              const sTxt = cleanNodeText(sEl);
              if (sTxt && sTxt.length <= 40) lastSender = sTxt;
              const txtEl = n.querySelector('.text, .message-content, [data-id="lbl_MsgContent"]') || n;
              const isMe = n.classList.contains('me') || Boolean(n.closest('.me'));
              pushMsg(i, isMe ? 'Tôi' : lastSender, isMe, cleanNodeText(txtEl), n);
            });
            // Fallback: read conversation list preview rows so Zalo never returns 0 tin when sitting on chat list
            if (messages.length === 0) {
              threadTitle = threadTitle || 'Danh sách hội thoại Zalo';
              document.querySelectorAll('.conv-item, [id^="friend-item-"]').forEach((r, i) => {
                const name = cleanNodeText(r.querySelector('.conv-item-title__name, .truncate')) || 'Hội thoại Zalo';
                const snip = cleanNodeText(r.querySelector('.conv-item-body__main, .last-msg, .truncate-2'));
                if (snip) pushMsg(i, name, false, name + ': ' + snip, r);
              });
            }
          } else if (ad === 'telegram') {
            const tEl = document.querySelector('.top .peer-title, .chat-info .peer-title, .MiddleHeader .title');
            threadTitle = cleanNodeText(tEl);
            const nodes = document.querySelectorAll('.bubble:not(.service), .Message');
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('.peer-title, .name, .sender-title');
              const txtEl = n.querySelector('.message, .text-content, .translatable-message') || n;
              const isMe = n.classList.contains('is-out') || n.classList.contains('own');
              pushMsg(i, isMe ? 'Tôi' : (cleanNodeText(sEl) || threadTitle || 'Thành viên'), isMe, cleanNodeText(txtEl), n);
            });
          } else if (ad === 'messenger') {
            const tEl = document.querySelector('[role="main"] h1, [role="main"] h2 span');
            threadTitle = cleanNodeText(tEl);
            const nodes = document.querySelectorAll('[role="main"] [role="row"]');
            nodes.forEach((n, i) => {
              const txtEl = n.querySelector('[dir="auto"]');
              if (!txtEl) return;
              const rect = txtEl.getBoundingClientRect();
              const isMe = rect.left > (window.innerWidth * 0.52);
              pushMsg(i, isMe ? 'Tôi' : (threadTitle || 'Đối tác'), isMe, cleanNodeText(txtEl), n);
            });
          } else if (ad === 'fptChat') {
            // Find real room title (NEVER grab the "Tìm kiếm" search box!)
            const titleCandidates = document.querySelectorAll(
              '[data-testid="channelHeaderTitle"], #channelHeaderTitle, .channel-header__info h1, [class*="chat-header" i] h2, [class*="chat-header" i] [class*="title" i], [class*="room-name" i], [class*="conversation-title" i]'
            );
            for (const el of titleCandidates) {
              const cand = cleanNodeText(el);
              if (!isBadTitle(cand) && cand.length <= 60) {
                threadTitle = cand;
                break;
              }
            }
            if (isBadTitle(threadTitle)) {
              threadTitle = clean(document.title.replace(/\\(\\d+\\+?\\)/g, '')) || 'FPT Chat';
            }

            // Prefer actual open conversation pane over sidebar list!
            const mainPane = document.querySelector('[role="main"], [class*="message-list" i], [class*="chat-body" i], [class*="messages-container" i]') || document;
            const nodes = mainPane.querySelectorAll(
              '[data-testid^="postView"], .post, .rcx-message, [class*="message-item" i], [class*="msg-item" i]'
            );
            let lastSender = 'Đồng nghiệp FPT';
            nodes.forEach((n, i) => {
              // Skip sidebar search/list items accidentally caught
              if (n.closest('aside, [role="navigation"], [class*="sidebar" i], [class*="search" i]')) return;
              const sEl = n.querySelector('.user-popover, [data-testid="postHeaderName"], [class*="sender-name" i], [class*="author-name" i], [class*="username" i]');
              const sTxt = cleanNodeText(sEl);
              if (sTxt && sTxt.length <= 36) lastSender = sTxt;
              const txtEl = n.querySelector('.post-message__text, [class*="message-content" i], [class*="message-body" i], [class*="msg-text" i]') || n;
              const cls = (n.className || '').toString().toLowerCase();
              const isMe = cls.includes('current--user') || cls.includes('is-me') || cls.includes('self') || cls.includes('outgoing');
              pushMsg(i, isMe ? 'Tôi' : lastSender, isMe, cleanNodeText(txtEl), n);
            });

            // Clean fallback to visible conversation preview items (deduped, without concatenated times!)
            if (messages.length === 0) {
              const rows = document.querySelectorAll('[class*="chat-list" i] > div, [class*="conv" i] [role="listitem"], [class*="thread" i]');
              rows.forEach((r, i) => {
                const nameEl = r.querySelector('[class*="name" i], [class*="title" i], strong');
                const bodyEl = r.querySelector('[class*="preview" i], [class*="last" i], [class*="desc" i], p');
                const name = cleanNodeText(nameEl) || 'Nhóm FPT Chat';
                const body = bodyEl ? cleanNodeText(bodyEl) : cleanNodeText(r).replace(name, '');
                if (body && body.length > 5 && !isBadTitle(name)) {
                  pushMsg(i, name, false, name + ': ' + body, r);
                }
              });
            }
          } else if (ad === 'outlook') {
            const subjEl = document.querySelector('[role="main"] h1, [data-testid="Subject"], .allowTextSelection[role="heading"]');
            const candSubj = cleanNodeText(subjEl);
            threadTitle = !isBadTitle(candSubj) ? candSubj : 'Hộp thư đến Outlook';
            const bodies = document.querySelectorAll('[role="document"], [aria-label*="Nội dung thư" i], [aria-label*="Message body" i]');
            if (bodies.length > 0) {
              bodies.forEach((b, i) => {
                const fromEl = document.querySelector('[data-testid="MessageHeaderFrom"], span[class*="sender" i]');
                const fromName = cleanNodeText(fromEl) || 'Người gửi Outlook';
                pushMsg(i, fromName, false, cleanNodeText(b), b);
              });
            } else {
              const rows = document.querySelectorAll('[role="option"], [data-convid]');
              rows.forEach((r, i) => {
                const aria = clean(r.getAttribute('aria-label') || cleanNodeText(r));
                if (aria.length < 10) return;
                pushMsg(i, 'Email Outlook', false, aria, r);
              });
            }
          } else if (ad === 'gmail') {
            const subjEl = document.querySelector('h2.hP');
            threadTitle = cleanNodeText(subjEl) || 'Hộp thư đến Gmail';
            const bodies = document.querySelectorAll('.a3s.aiL');
            if (bodies.length > 0) {
              bodies.forEach((b, i) => {
                const card = b.closest('.gs');
                const sender = cleanNodeText(card?.querySelector('.gD')) || 'Người gửi';
                pushMsg(i, sender, false, cleanNodeText(b), b);
              });
            } else {
              const rows = document.querySelectorAll('tr.zA');
              rows.forEach((r, i) => {
                const sender = cleanNodeText(r.querySelector('.yW')) || 'Email';
                const subj = cleanNodeText(r.querySelector('.bog'));
                const snip = cleanNodeText(r.querySelector('.y2'));
                pushMsg(i, sender, false, subj + ' — ' + snip, r);
              });
            }
          } else if (ad === 'slack') {
            const tEl = document.querySelector('[data-qa="channel_name"], .p-view_header__channel_title');
            threadTitle = cleanNodeText(tEl);
            document.querySelectorAll('[data-qa="message_container"]').forEach((n, i) => {
              const sEl = n.querySelector('[data-qa="message_sender_name"]');
              const txtEl = n.querySelector('[data-qa="message-text"]') || n;
              pushMsg(i, cleanNodeText(sEl) || 'Thành viên', false, cleanNodeText(txtEl), n);
            });
          } else if (ad === 'teams') {
            const tEl = document.querySelector('[data-tid="chat-header-title"], h1');
            threadTitle = cleanNodeText(tEl);
            document.querySelectorAll('[data-tid="chat-pane-message"], [data-tid="messageBodyContent"]').forEach((n, i) => {
              const sEl = n.querySelector('[data-tid="message-author-name"]');
              pushMsg(i, cleanNodeText(sEl) || 'Thành viên', false, cleanNodeText(n), n);
            });
          }

          if (messages.length === 0) {
            threadTitle = !isBadTitle(threadTitle) ? threadTitle : clean(document.title.replace(/\\(\\d+\\+?\\)/g, ''));
            const candidates = document.querySelectorAll('[role="main"] [role="listitem"], [role="main"] article, [role="main"] [role="option"], [role="log"] > div');
            candidates.forEach((n, i) => {
              pushMsg(i, 'Nguồn', false, cleanNodeText(n), n);
            });
          }

          return JSON.stringify({
            threadId: ad + ':' + slug(threadTitle || location.pathname),
            threadTitle: !isBadTitle(threadTitle) ? threadTitle : location.hostname,
            url: location.href,
            messages: messages.slice(-\(maxMessages))
          });
        })();
        """
    }

    /// Scans visible conversation/group list items so the user can pin specific groups into their Watchlist.
    static func scanThreadListScript(adapter: AdapterKind) -> String {
        return """
        (function() {
          const clean = (s) => (s || '').replace(/\\s+/g, ' ').trim();
          const ad = "\(adapter.rawValue)";
          const items = [];
          const seen = new Set();
          const pushItem = (title, unread) => {
            const t = clean(title).slice(0, 90);
            if (!t || t.length < 2 || seen.has(t.toLowerCase())) return;
            seen.add(t.toLowerCase());
            items.push({
              threadId: ad + ':' + t.toLowerCase().replace(/[^a-z0-9\\u00C0-\\u024F\\u1E00-\\u1EFF]+/g, '_').slice(0, 80),
              threadTitle: t,
              unread: Number(unread) || 0
            });
          };

          if (ad === 'zalo') {
            document.querySelectorAll('.conv-item, [id^="friend-item-"], [data-id^="div_LastSentMsg_"]').forEach(el => {
              const title = el.querySelector('.conv-item-title__name, .truncate')?.textContent;
              const badge = parseInt(el.querySelector('.badge, .unread')?.textContent || '0', 10) || 0;
              if (title) pushItem(title, badge);
            });
          } else if (ad === 'telegram') {
            document.querySelectorAll('.chatlist-chat, .ListItem').forEach(el => {
              const title = el.querySelector('.peer-title, .fullName, .title')?.textContent;
              const badge = parseInt(el.querySelector('.badge, .ChatBadge')?.textContent || '0', 10) || 0;
              if (title) pushItem(title, badge);
            });
          } else if (ad === 'messenger') {
            document.querySelectorAll('[role="navigation"] [role="row"], [role="grid"] [role="row"]').forEach(el => {
              const title = el.querySelector('span[dir="auto"]')?.textContent;
              if (title) pushItem(title, 0);
            });
          } else if (ad === 'fptChat') {
            document.querySelectorAll('[data-testid="sidebarItem"], .sidebar-item, [class*="sidebar" i] [class*="item" i], [class*="room-item" i], nav a').forEach(el => {
              const title = el.querySelector('[class*="name" i], [class*="title" i], span')?.textContent || el.textContent;
              const badge = parseInt(el.querySelector('[class*="badge" i], [class*="unread" i]')?.textContent || '0', 10) || 0;
              if (title && title.length < 70) pushItem(title, badge);
            });
          } else if (ad === 'outlook') {
            pushItem('Hộp thư đến Outlook', 0);
            document.querySelectorAll('[data-folder-name]').forEach(el => {
              const title = el.getAttribute('title') || el.textContent;
              if (title) pushItem(title, 0);
            });
          } else {
            document.querySelectorAll('[role="navigation"] a, [role="listitem"]').forEach(el => {
              const t = el.textContent || '';
              if (t.length > 2 && t.length < 60) pushItem(t, 0);
            });
          }
          return JSON.stringify(items.slice(0, 60));
        })();
        """
    }

    /// Step 1 of real multi-round Mark All Read: click explicit "Mark all read" or switch to "Chưa đọc" filter tab.
    static func markReadPrepareScript(adapter: AdapterKind) -> String {
        return """
        (function() {
          const ad = "\(adapter.rawValue)";
          const norm = (el) => ((el.textContent || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '')).toLowerCase().trim();
          const fireClick = (el) => {
            if (!el) return;
            ['pointerdown','mousedown','mouseup','click'].forEach(evt => {
              try { el.dispatchEvent(new MouseEvent(evt, { bubbles: true, cancelable: true, view: window })); } catch (_) {}
            });
          };

          // Try native "Mark all as read" button first
          const btns = Array.from(document.querySelectorAll('button, [role="button"], [role="menuitem"], a'));
          const markAll = btns.find(el => {
            const t = norm(el);
            return t.includes('đánh dấu tất cả') || t.includes('đọc tất cả') || t.includes('mark all as read') || t.includes('mark all read');
          });
          if (markAll) {
            fireClick(markAll);
            return 'MARK_ALL_CLICKED';
          }

          // For FPT Chat & Zalo: click "Chưa đọc" / "Unread" filter pill so unread items jump to the top!
          if (ad === 'fptChat' || ad === 'zalo') {
            const unreadTab = Array.from(document.querySelectorAll('button, [role="tab"], [role="button"], span, div')).find(el => {
              const t = (el.textContent || '').trim().toLowerCase();
              const r = el.getBoundingClientRect();
              return (t === 'chưa đọc' || t === 'unread') && r.width > 20 && r.height > 14 && el.children.length === 0;
            });
            if (unreadTab) {
              fireClick(unreadTab);
              return 'UNREAD_FILTER_CLICKED';
            }
          }
          if (ad === 'outlook') {
            const unreadBtn = btns.find(el => norm(el).includes('chưa đọc') || norm(el).includes('unread'));
            if (unreadBtn) { fireClick(unreadBtn); return 'UNREAD_FILTER_CLICKED'; }
          }
          return 'READY';
        })();
        """
    }

    /// Step 2 of real multi-round Mark All Read: finds the next unread conversation row in the left list pane,
    /// dispatches full pointer/mouse click events so React marks it read on the server, and scrolls the chat pane.
    static func markReadClickNextScript(adapter: AdapterKind, visitedKeys: [String]) -> String {
        let visitedData = (try? JSONSerialization.data(withJSONObject: visitedKeys)) ?? Data("[]".utf8)
        let visitedJSON = String(data: visitedData, encoding: .utf8) ?? "[]"
        return """
        (function() {
          const ad = "\(adapter.rawValue)";
          const visited = new Set(\(visitedJSON));
          const fireClick = (el) => {
            if (!el) return;
            el.scrollIntoView({ block: 'center' });
            ['pointerdown','mousedown','mouseup','click'].forEach(evt => {
              try { el.dispatchEvent(new MouseEvent(evt, { bubbles: true, cancelable: true, view: window })); } catch (_) {}
            });
          };

          const isInLeftListPane = (el) => {
            const r = el.getBoundingClientRect();
            return r.width >= 120 && r.height >= 36 && r.height <= 120 && r.left >= 0 && r.left < Math.min(480, window.innerWidth * 0.45) && r.top > 40;
          };

          let candidates = [];
          if (ad === 'fptChat') {
            // Find any visible left-pane row containing a numeric unread badge pill (e.g. "1", "42", "99+")
            const badges = Array.from(document.querySelectorAll('span, div')).filter(el => {
              if (el.children.length > 0) return false;
              const txt = (el.textContent || '').trim();
              if (!/^\\d{1,3}\\+?$/.test(txt)) return false;
              const r = el.getBoundingClientRect();
              if (r.width === 0 || r.height === 0 || r.left > 480 || r.top < 110) return false;
              const bg = getComputedStyle(el).backgroundColor || '';
              const looksLikeBadge = bg && !bg.includes('rgba(0, 0, 0, 0)') && bg !== 'transparent';
              return looksLikeBadge || el.className.toString().toLowerCase().includes('badge') || el.className.toString().toLowerCase().includes('unread');
            });
            for (const b of badges) {
              let row = b.parentElement;
              for (let depth = 0; depth < 6 && row; depth++) {
                if (isInLeftListPane(row)) { candidates.push(row); break; }
                row = row.parentElement;
              }
            }
          } else if (ad === 'zalo') {
            candidates = Array.from(document.querySelectorAll('.conv-item')).filter(el =>
              el.querySelector('.badge, .z-noti-badge, .conv-item-unread, [data-id*="unread"]') ||
              el.classList.contains('conv-item-unread')
            );
          } else if (ad === 'messenger') {
            candidates = Array.from(document.querySelectorAll('[role="navigation"] [role="row"] [aria-label*="Đánh dấu là đã đọc" i], [role="navigation"] [role="row"] [aria-label*="Mark as read" i]'));
          } else if (ad === 'telegram') {
            candidates = Array.from(document.querySelectorAll('.chatlist-chat')).filter(el => el.querySelector('.badge:not(.is-muted)'));
          }

          // Deduplicate & find first unvisited row
          for (const row of candidates) {
            const key = (row.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 50);
            if (!key || visited.has(key)) continue;
            fireClick(row);
            // Also scroll message view to bottom so server marks latest message read
            setTimeout(() => {
              document.querySelectorAll('[role="main"], [class*="message-list" i], [class*="chat-body" i], .message-view__scroll').forEach(p => {
                p.scrollTop = p.scrollHeight;
              });
            }, 120);
            return JSON.stringify({ clicked: true, key, remaining: candidates.length - 1 });
          }

          // If none visible right now, scroll the left list container down slightly to reveal virtualized items
          const scrollers = Array.from(document.querySelectorAll('div, ul')).filter(el => {
            const r = el.getBoundingClientRect();
            return r.left < 420 && r.width > 160 && r.height > 250 && el.scrollHeight > el.clientHeight + 40;
          });
          let scrolled = false;
          if (scrollers.length > 0) {
            const s = scrollers.sort((a, b) => b.scrollHeight - a.scrollHeight)[0];
            if (s.scrollTop + s.clientHeight < s.scrollHeight - 20) {
              s.scrollTop += Math.max(220, s.clientHeight * 0.7);
              scrolled = true;
            }
          }
          return JSON.stringify({ clicked: false, scrolled, remaining: 0 });
        })();
        """
    }

    static func markReadFinishScript(adapter: AdapterKind) -> String {
        return """
        (function() {
          const ad = "\(adapter.rawValue)";
          if (ad === 'fptChat' || ad === 'zalo') {
            const allTab = Array.from(document.querySelectorAll('button, [role="tab"], [role="button"], span, div')).find(el => {
              const t = (el.textContent || '').trim().toLowerCase();
              const r = el.getBoundingClientRect();
              return (t === 'tất cả' || t === 'all') && r.width > 20 && r.height > 14 && el.children.length === 0;
            });
            if (allTab) {
              ['pointerdown','mousedown','mouseup','click'].forEach(evt => {
                try { allTab.dispatchEvent(new MouseEvent(evt, { bubbles: true, cancelable: true, view: window })); } catch (_) {}
              });
            }
          }
          window.__GODA_RESET_BADGE__?.();
          return true;
        })();
        """
    }

    /// Best-effort click on a sidebar group/thread by its visible title during background digest sweeps.
    static func clickThreadByTitleScript(title: String, adapter: AdapterKind) -> String {
        let escaped = title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return """
        (function() {
          const target = "\(escaped)".toLowerCase().trim();
          if (!target) return false;
          const ad = "\(adapter.rawValue)";
          let candidates = [];
          if (ad === 'zalo') {
            candidates = Array.from(document.querySelectorAll('.conv-item, [id^="friend-item-"]'));
          } else if (ad === 'telegram') {
            candidates = Array.from(document.querySelectorAll('.chatlist-chat, .ListItem, a[href^="#"]'));
          } else if (ad === 'messenger') {
            candidates = Array.from(document.querySelectorAll('[role="navigation"] [role="link"], [role="row"] a, [role="row"]'));
          } else if (ad === 'fptChat') {
            candidates = Array.from(document.querySelectorAll('[data-testid="sidebarItem"], .sidebar-item, [class*="sidebar" i] a, [class*="room-item" i], nav a'));
          } else {
            candidates = Array.from(document.querySelectorAll('[role="navigation"] a, [data-folder-name], [role="listitem"]'));
          }
          const match = candidates.find(el => (el.textContent || '').toLowerCase().includes(target));
          if (match) {
            match.scrollIntoView({ block: 'nearest' });
            match.click();
            return true;
          }
          return false;
        })();
        """
    }
}
