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

          // 0) Lightweight Reduce Motion / Seasonal Decor Saver:
          //    NEVER throttle requestAnimationFrame (React apps like FPT Chat need 60fps rAF for instant chat switching & tooltip dismissal!).
          //    NEVER querySelectorAll('div') + getComputedStyle on an interval (prevents layout thrashing!).
          const hideDecorativeOverlays = () => {
            if (!window.__GODA_REDUCE_MOTION__) return;
            document.querySelectorAll('video[autoplay], video[loop]').forEach(v => {
              try { v.pause(); } catch (_) {}
            });
            // Only inspect lightweight media elements (img/canvas/svg), never every div in the DOM!
            const seasonal = document.querySelectorAll(
              '[class*="snow" i], [class*="noel" i], [class*="xmas" i], [class*="christmas" i], [class*="snowman" i], [class*="holiday" i], [class*="confetti" i], [class*="lottie" i], [id*="snow" i], [id*="noel" i], [id*="xmas" i], [id*="christmas" i], canvas[style*="pointer-events: none" i]'
            );
            seasonal.forEach(el => {
              el.style.setProperty('display', 'none', 'important');
              el.setAttribute('data-goda-hidden-decor', '1');
            });
            // Hide non-interactive corner holiday images/canvases (pointer-events:none, fixed/absolute, >=60px)
            document.querySelectorAll('img, canvas').forEach(el => {
              if (el.getAttribute('data-goda-hidden-decor') === '1') return;
              const src = (el.getAttribute('src') || '').toLowerCase();
              if (/snow|noel|xmas|christmas|santa|snowman|holiday|tet-decor|banner-top/.test(src)) {
                el.style.setProperty('display', 'none', 'important');
                el.setAttribute('data-goda-hidden-decor', '1');
                return;
              }
              const cs = getComputedStyle(el);
              if ((cs.position === 'fixed' || cs.position === 'absolute') && cs.pointerEvents === 'none') {
                const r = el.getBoundingClientRect();
                if (r.width >= 60 && r.height >= 60) {
                  el.style.setProperty('display', 'none', 'important');
                  el.setAttribute('data-goda-hidden-decor', '1');
                }
              }
            });
          };

          const applyReduceMotion = () => {
            const id = '__goda_reduce_motion_css__';
            let style = document.getElementById(id);
            if (window.__GODA_REDUCE_MOTION__) {
              if (!style) {
                style = document.createElement('style');
                style.id = id;
                // Keep tooltip transitions intact so Radix/FloatingUI tooltips close properly!
                style.textContent = `
                  html, body { scroll-behavior: auto !important; }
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
          document.addEventListener('DOMContentLoaded', () => {
            applyReduceMotion();
            setTimeout(() => { if (window.__GODA_REDUCE_MOTION__) hideDecorativeOverlays(); }, 2000);
          });
          if (window.__GODA_REDUCE_MOTION__) applyReduceMotion();

          const post = (name, payload) => {
            try {
              window.webkit?.messageHandlers?.[name]?.postMessage(payload);
            } catch (_) {}
          };

          // 0b) Disable native macOS inline autocorrect/autocapitalize popover on search & text inputs
          //     so clicking a search result (e.g. Zalo contact list) opens on the 1st click instead of
          //     having the 1st click swallowed by macOS "[ Word | x ]" correction bubble.
          const disableInputAutocorrect = (el) => {
            try {
              if (!el || el.nodeType !== 1) return;
              const tag = (el.tagName || '').toUpperCase();
              if (tag === 'INPUT') {
                const t = (el.getAttribute('type') || 'text').toLowerCase();
                if (t === 'text' || t === 'search' || t === 'email' || t === 'url' || t === 'tel' || t === '') {
                  el.setAttribute('autocorrect', 'off');
                  el.setAttribute('autocapitalize', 'off');
                  el.setAttribute('spellcheck', 'false');
                  el.spellcheck = false;
                }
              } else if (el.getAttribute && (el.getAttribute('role') === 'searchbox' || el.getAttribute('role') === 'combobox')) {
                el.setAttribute('autocorrect', 'off');
                el.setAttribute('autocapitalize', 'off');
                el.setAttribute('spellcheck', 'false');
                el.spellcheck = false;
              }
            } catch (_) {}
          };
          document.addEventListener('focusin', (e) => disableInputAutocorrect(e.target), true);
          document.addEventListener('mousedown', (e) => disableInputAutocorrect(e.target), true);
          document.addEventListener('DOMContentLoaded', () => {
            try {
              document.querySelectorAll('input, [role="searchbox"], [role="combobox"]').forEach(disableInputAutocorrect);
            } catch (_) {}
          });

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
            const titleCount = m ? (parseInt(m[1], 10) || 0) : 0;

            const lower = title.toLowerCase();
            const isFlashingMsg = lower.includes('nhắn tin') || lower.includes('đã gửi') || lower.includes('sent a message') || lower.includes('messaged you') || lower.includes('new message');

            // 1) Explicit aria unread attributes
            let domCount = 0;
            document.querySelectorAll('[aria-label*="chưa đọc" i], [aria-label*="unread message" i], [aria-label*="tin nhắn chưa đọc" i], [aria-label*="đánh dấu là đã đọc" i], [aria-label*="mark as read" i]').forEach(el => {
              const lbl = el.getAttribute('aria-label') || '';
              const nm = lbl.match(/(\\d+)/);
              domCount = Math.max(domCount, nm ? (parseInt(nm[1], 10) || 1) : 1);
            });

            // 2) Locale-independent check: count Messenger conversation rows with blue unread dot OR bold preview text!
            let rowUnread = 0;
            const rows = document.querySelectorAll('[role="navigation"] a[href*="/t/"], [role="grid"] [role="row"] a[href*="/t/"]');
            rows.forEach(row => {
              const spans = row.querySelectorAll('span');
              let hasBold = false;
              let hasBlueDot = false;
              for (const s of spans) {
                if (s.children.length === 0) {
                  const cs = getComputedStyle(s);
                  const w = parseInt(cs.fontWeight, 10) || 400;
                  if (w >= 600 && (s.textContent || '').trim().length > 2) hasBold = true;
                  const r = s.getBoundingClientRect();
                  if (r.width >= 6 && r.width <= 14 && r.height >= 6 && r.height <= 14) {
                    const bg = (cs.backgroundColor || '').replace(/\\s+/g, '');
                    if (bg.includes('0,132,255') || bg.includes('8,102,255') || bg.includes('0,104,255') || bg.includes('24,119,242')) {
                      hasBlueDot = true;
                    }
                  }
                }
              }
              if (hasBlueDot || hasBold) rowUnread += 1;
            });

            const best = Math.max(titleCount, domCount, rowUnread);
            if (best > 0) return best;
            // Messenger dynamically swaps `<link rel="icon">` away from its clean static icon (`qa11ER6rke_.ico`) to a red-dot icon when unread > 0!
            const iconHref = (document.querySelector('link[rel*="icon" i]')?.href || '').toLowerCase();
            if (iconHref && iconHref.includes('fbcdn.net') && !iconHref.includes('qa11er6rke_.ico')) {
              return Math.max(1, stableBadge);
            }
            if (isFlashingMsg) return Math.max(1, stableBadge);
            return 0;
          };

          const isRedBadgeColor = (bg) => {
            if (!bg) return false;
            const m = bg.match(/rgba?\\((\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)/i);
            if (m) {
              const r = parseInt(m[1], 10), g = parseInt(m[2], 10), b = parseInt(m[3], 10);
              return r >= 165 && g <= 95 && b <= 95;
            }
            const srgb = bg.match(/color\\(srgb\\s+([0-9.]+)\\s+([0-9.]+)\\s+([0-9.]+)/i);
            if (srgb) {
              const r = parseFloat(srgb[1]), g = parseFloat(srgb[2]), b = parseFloat(srgb[3]);
              return r >= 0.65 && g <= 0.38 && b <= 0.38;
            }
            return false;
          };

          const hasRedBg = (el) => {
            let cur = el;
            for (let depth = 0; depth < 3 && cur; depth++) {
              try {
                if (isRedBadgeColor(getComputedStyle(cur).backgroundColor)) return true;
              } catch (_) {}
              cur = cur.parentElement;
            }
            return false;
          };

          const parseZaloUnread = (title) => {
            const tm = title.match(/[\\(\\[](\\d+\\+?)[\\)\\]]/);
            let count = tm ? (parseInt(tm[1], 10) || 0) : 0;

            // 0) Check #favico href ONLY as a numeric unread hint if Zalo encodes noti count in URL (never used as icon image!)
            const favEl = document.getElementById('favico') || document.querySelector('link[rel*="icon" i]');
            const favHref = (favEl?.getAttribute('href') || '').trim();
            const favNum = favHref.match(/(?:favicon|noti|badge)[_-](\\d{1,2})\\.(?:png|ico|svg)/i);
            if (favNum) count = Math.max(count, parseInt(favNum[1], 10) || 0);

            // 1) Check Zalo left blue navigation rail (top Messages tab badge: x < 85, y in 40..240)
            let railBadge = 0;
            const railSelectors = '[data-id="div_Main_TabMsg"] *, [data-translate-title*="Tin nhắn" i] *, .leftbar-tab *, #main-tab *, [class*="badge" i], [class*="unread" i], [class*="noti" i], i[class*="fa-num-"], i[class*="fa-"]';
            document.querySelectorAll(railSelectors).forEach(el => {
              const cls = typeof el.className === 'string' ? el.className : '';
              const numCls = cls.match(/fa-num-(\\d+)/i) || cls.match(/fa-(\\d+)[_-]?plus/i);
              const r = el.getBoundingClientRect();

              if (numCls && ((r.width > 0 && r.left < 85 && r.top >= 35 && r.top <= 240) || el.closest('[data-id="div_Main_TabMsg"], .leftbar-tab'))) {
                railBadge = Math.max(railBadge, parseInt(numCls[1], 10) || 0);
                return;
              }
              if (r.width > 0 && r.height > 0 && r.left < 85 && r.top >= 35 && r.top <= 240 && el.children.length === 0) {
                const txt = (el.textContent || '').trim();
                if (/^\\d{1,3}\\+?$/.test(txt) && hasRedBg(el)) {
                  railBadge = Math.max(railBadge, parseInt(txt, 10) || 0);
                }
              }
            });
            if (railBadge > count) count = railBadge;

            // 2) Fallback: sum bright-RED unread circles in conversation list (x: 60..560)
            //    Strictly require RED background so white/grey group member counts (e.g. "5") are NEVER counted!
            if (count === 0) {
              let convSum = 0;
              document.querySelectorAll('div, span, i').forEach(el => {
                if (el.children.length > 0) return;
                const txt = (el.textContent || '').trim();
                if (!/^\\d{1,2}\\+?$/.test(txt) && txt !== 'N') return;
                const r = el.getBoundingClientRect();
                if (r.left < 60 || r.left > 560 || r.top < 70 || r.width < 11 || r.width > 38 || r.height < 11 || r.height > 30) return;
                if (hasRedBg(el)) {
                  const n = txt === 'N' ? 1 : (parseInt(txt, 10) || 1);
                  if (n > 0 && n < 200) convSum += n;
                }
              });
              if (convSum > count) count = convSum;
            }
            // 3) Fallback: Zalo Web replaces `#favico` with a `data:image/` canvas badge ONLY when unread > 0
            if (count === 0 && favHref.startsWith('data:image/')) {
              count = Math.max(1, stableBadge);
            }
            return count;
          };

          const parseOutlookUnread = (title) => {
            const tm = title.match(/[\\(\\[](\\d+\\+?)[\\)\\]]/) || title.match(/(\\d+)\\s*(?:mục\\s+|thư\\s+|items?\\s+)?(?:chưa đọc|unread)/i);
            let maxN = tm ? (parseInt(tm[1], 10) || 0) : 0;

            const isInboxLabel = (s) => /(?:^|\\b)(?:hộp thư đến|inbox)(?:\\b|$)/i.test(s || '');

            // 1) Inspect Inbox / Hộp thư đến folder treeitem directly (case-insensitive, supports "3 mục chưa đọc" / "3 thư chưa đọc" / "3 unread items"!)
            const candidateNodes = new Set(
              document.querySelectorAll(
                '[data-folder-name="inbox" i], [role="treeitem"][title*="Hộp thư đến" i], [role="treeitem"][title*="Inbox" i], [role="treeitem"][aria-label*="Hộp thư đến" i], [role="treeitem"][aria-label*="Inbox" i]'
              )
            );
            document.querySelectorAll('[role="treeitem"]').forEach(node => {
              const txt = (node.textContent || '').trim();
              if (txt.length <= 80 && isInboxLabel(txt)) candidateNodes.add(node);
            });

            candidateNodes.forEach(node => {
              const aria = (node.getAttribute('aria-label') || '') + ' ' + (node.getAttribute('title') || '');
              const m1 = aria.match(/(\\d+)\\s*(?:mục\\s+|thư\\s+|tin\\s+|email\\s+|items?\\s+|messages?\\s+)?(?:chưa đọc|unread)/i)
                || aria.match(/(?:chưa đọc|unread)\\D{0,12}(\\d+)/i);
              if (m1) maxN = Math.max(maxN, parseInt(m1[1], 10) || 0);

              // Also check plain numeric badge spans inside the Inbox treeitem row
              node.querySelectorAll('span, div').forEach(ch => {
                if (ch.children.length > 0) return;
                const t = (ch.textContent || '').trim();
                if (/^\\d{1,4}\\+?$/.test(t)) {
                  const r = ch.getBoundingClientRect();
                  if (r.width > 0 && r.height > 0) {
                    maxN = Math.max(maxN, parseInt(t, 10) || 0);
                  }
                }
              });
            });

            // 2) Fallback: aria-label unread markers in left folder pane
            if (maxN === 0) {
              document.querySelectorAll('[aria-label*="chưa đọc" i], [aria-label*="unread" i]').forEach(el => {
                const r = el.getBoundingClientRect();
                if (r.width === 0 || r.left > 360) return;
                const holder = el.closest('[data-folder-name="inbox" i], [role="treeitem"], [aria-label*="Hộp thư đến" i], [aria-label*="Inbox" i]');
                if (!holder) return;
                const hText = (holder.getAttribute('aria-label') || '') + ' ' + (holder.textContent || '');
                if (!isInboxLabel(hText)) return;
                const txt = (el.textContent || el.getAttribute('aria-label') || '').trim();
                const m = txt.match(/(\\d+)/);
                if (m) maxN = Math.max(maxN, parseInt(m[1], 10) || 0);
              });
            }

            // 3) Fallback when folder tree is collapsed: count visible unread email rows in Inbox list
            if (maxN === 0) {
              const unreadRows = document.querySelectorAll(
                '[role="option"][aria-label*="chưa đọc" i], [role="option"][aria-label*="unread" i], [data-convid] [aria-label*="chưa đọc" i], [data-convid] [aria-label*="unread" i]'
              );
              if (unreadRows.length > 0) maxN = unreadRows.length;
            }
            return maxN;
          };

          const parseBadge = () => {
            const title = document.title || '';
            const titleMatch = title.match(/[\\(\\[](\\d+\\+?)[\\)\\]]/);
            let count = titleMatch ? parseInt(titleMatch[1], 10) || 0 : 0;
            const ad = window.__GODA_ADAPTER__;

            if (ad === 'messenger') {
              count = parseMessengerUnread(title);
            } else if (ad === 'outlook') {
              count = parseOutlookUnread(title);
            } else if (ad === 'zalo') {
              count = parseZaloUnread(title);
            } else if (ad === 'fptChat') {
              // FPT Chat has a separate red Bell/Notifications feed badge ("99+") on the left rail!
              // Strictly ignore the Bell/Notifications/Place/Todo/Calendar tabs so only REAL unread chats count!
              const bodyLower = (document.body?.innerText || '').toLowerCase();
              const isEmptyUnreadFilter = bodyLower.includes('không có cuộc hội thoại nào');
              if (isEmptyUnreadFilter) {
                count = 0;
              } else {
                const badges = document.querySelectorAll('[class*="badge" i], [class*="unread" i], [class*="count" i]');
                let best = count;
                badges.forEach(b => {
                  const txt = (b.textContent || '').trim();
                  if (!/^\\d{1,3}\\+?$/.test(txt)) return;
                  const n = parseInt(txt, 10);
                  if (!(n > 0 && n <= 999)) return;

                  // Inspect enclosing button/tab to skip Bell / Notifications / Place / Todo / Meeting / Calendar rail items
                  const holder = b.closest('button, a, [role="button"], [role="tab"], [aria-label], [title]') || b.parentElement;
                  const meta = (
                    (holder?.getAttribute?.('aria-label') || '') + ' ' +
                    (holder?.getAttribute?.('title') || '') + ' ' +
                    (holder?.getAttribute?.('data-testid') || '') + ' ' +
                    (b.getAttribute?.('aria-label') || '') + ' ' +
                    (b.getAttribute?.('title') || '')
                  ).toLowerCase();
                  if (/notif|thông báo|bell|place|todo|calendar|lịch|meeting|call/.test(meta)) return;

                  // Skip the left-rail Bell icon (positioned left < 85px and below the top Chat bubble button)
                  const r = b.getBoundingClientRect();
                  if (r.width === 0 || r.height === 0) return;
                  if (r.left < 85 && r.top > 180) return;

                  // Also skip muted/red bell feed pills displaying "99+" on the vertical app rail
                  if (r.left < 85 && txt === '99+') return;

                  best = Math.max(best, n);
                });
                count = Math.max(count, best);
              }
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

          // CRITICAL: ONLY run badge & favicon observers in the top-level main frame!
          // Hidden/auth/analytics iframes MUST NEVER report `count: 0` or wipe main-frame badges.
          if (window === window.top) {
            setInterval(() => { parseBadge(); }, 3500);
            let headObserverAttached = false;
            const attachTitleObserver = () => {
              if (headObserverAttached) return;
              const head = document.head || document.documentElement;
              if (!head) return;
              headObserverAttached = true;
              new MutationObserver(() => { checkBadge(); }).observe(head, {
                childList: true,
                subtree: true,
                characterData: true,
                attributes: true,
                attributeFilter: ['href']
              });
            };
            document.addEventListener('DOMContentLoaded', () => {
              attachTitleObserver();
              setTimeout(parseBadge, 1200);
            });
            attachTitleObserver();
            window.addEventListener('load', () => {
              attachTitleObserver();
              setTimeout(parseBadge, 1500);
            });

            // 4) Clean static favicon lookup (NEVER use dynamic canvas data: URLs, Zalo giant red numbers, or Messenger red-dot icon!)
            const reportFavicon = () => {
              if (window.__GODA_ADAPTER__ === 'zalo') {
                post('godaFavicon', { url: 'https://chat.zalo.me/favicon-96x96.v1.png' });
                return;
              }
              if (window.__GODA_ADAPTER__ === 'messenger') {
                post('godaFavicon', { url: 'https://static.xx.fbcdn.net/rsrc.php/yO/r/qa11ER6rke_.ico' });
                return;
              }
              const links = Array.from(document.querySelectorAll('link[rel*="icon" i]'));
              for (const link of links) {
                const href = (link.href || '').trim();
                if (!href || href.startsWith('data:') || href.startsWith('blob:')) continue;
                if (/(?:favicon|noti|icon)[_-]\\d{1,2}\\.(?:png|ico|svg)(?:$|[?#])|unread|badge/i.test(href)) continue;
                post('godaFavicon', { url: href });
                return;
              }
            };
            window.addEventListener('load', () => setTimeout(reportFavicon, 1500));

            window.__GODA_CHECK_BADGE__ = () => { parseBadge(); };

            window.__GODA_RESET_BADGE__ = () => {
              stableBadge = 0;
              zeroStreak = 0;
              lastReportedCount = 0;
              post('godaBadge', { count: 0, title: document.title || '' });
            };
          }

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
            const tEl = document.querySelector('.header-title, [data-id="div_Main_TabName"], #header .title, .threadChat__title');
            threadTitle = cleanNodeText(tEl);
            // CRITICAL: Scope strictly to the active RIGHT message pane! Never scrape left sidebar `.conv-item` / `.msg-item`
            // rows under the currently open chat's title (causes cross-thread misattribution like "Thịnh Metta" getting another group's text!).
            const msgPane = document.querySelector('#messageViewContainer, #messageView, #messageViewScroll, .message-view__scroll, [data-id="div_MessageView"]');
            const isInsideSidebar = (el) => Boolean(el.closest('#conversationListId, .conv-item, [id*="conv-list" i], [class*="conv-list" i], [data-id="div_Conv_List"], .leftbar, nav, aside'));
            const SIDEBAR_CONCAT_RE = /(?:\\d+\\s*(?:phút|giờ|ngày|tuần)|hôm qua|vừa xong)\\s*(?:Bạn:|[^:]{2,32}:)/i;
            const nodes = msgPane
              ? msgPane.querySelectorAll('[data-id^="div_Msg_"], .chat-item, .msg-item, .card')
              : document.querySelectorAll('[data-id^="div_Msg_"], .message-view__scroll .chat-item, .message-view__scroll .msg-item, .message-view__scroll .card');
            let lastSender = 'Thành viên';
            nodes.forEach((n, i) => {
              if (isInsideSidebar(n)) return;
              const sEl = n.querySelector('.message-sender-name, .sender-name, [data-id="lbl_SenderName"]');
              const sTxt = cleanNodeText(sEl);
              if (sTxt && sTxt.length <= 40) lastSender = sTxt;
              const txtEl = n.querySelector('.text, .message-content, [data-id="lbl_MsgContent"]') || n;
              const rawTxt = cleanNodeText(txtEl);
              if (SIDEBAR_CONCAT_RE.test(rawTxt)) return;
              const isMe = n.classList.contains('me') || Boolean(n.closest('.me'));
              pushMsg(i, isMe ? 'Tôi' : lastSender, isMe, rawTxt, n);
            });
            // Only fall back to left conversation list if NO open chat pane exists at all — and never stamp another open chat's title!
            if (messages.length === 0 && !msgPane) {
              threadTitle = 'Danh sách hội thoại Zalo';
              document.querySelectorAll('.conv-item, [id^="friend-item-"]').forEach((r, i) => {
                const name = cleanNodeText(r.querySelector('.conv-item-title__name, .truncate')) || 'Hội thoại Zalo';
                const snip = cleanNodeText(r.querySelector('.conv-item-body__main, .last-msg, .truncate-2'));
                if (!snip || /^Bạn:/i.test(snip)) return;
                pushMsg(i, name, false, name + ': ' + snip, r);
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
            const MESS_UI_NOISE = [
              'quyền riêng tư và hỗ trợ',
              'thông tin về đoạn chat',
              'tùy chỉnh đoạn chat',
              'file phương tiện',
              'các bạn không phải là bạn bè',
              'chi tiết cuộc trò chuyện',
              'được mã hóa đầu cuối',
              'end-to-end encrypted',
              'nhập, tin nhắn',
              'nhập, chi tiết',
              'chọn biểu tượng cảm xúc',
              'bày tỏ cảm xúc',
              'gửi lượt thích',
              'đã gửi',
              'privacy and support',
              'chat info',
              'customize chat',
              'media, files and links',
              'you are not friends on facebook',
            ];
            const isNoise = (s) => {
              const l = (s || '').toLowerCase();
              if (!l || l.length < 3) return true;
              return MESS_UI_NOISE.some(p => l.includes(p));
            };

            const titleCandidates = document.querySelectorAll(
              '[role="main"] header h1, [role="main"] header h2, [role="main"] [data-scope="header"] span, [role="main"] a[href*="/profile"] span, [role="main"] h1'
            );
            for (const el of titleCandidates) {
              const cand = cleanNodeText(el);
              if (cand && cand.length >= 2 && cand.length <= 55 && cand.toLowerCase() !== 'messenger' && cand.toLowerCase() !== 'đoạn chat' && cand.toLowerCase() !== 'chats') {
                threadTitle = cand;
                break;
              }
            }
            if (!threadTitle || threadTitle.toLowerCase() === 'messenger') {
              const activeRow = document.querySelector('[role="navigation"] a[aria-current="page"], [role="grid"] a[aria-selected="true"]');
              const activeName = cleanNodeText(activeRow?.querySelector('span[dir="auto"]'));
              threadTitle = (activeName && activeName.length <= 55) ? activeName : 'Messenger';
            }

            // Restrict strictly to actual message area (exclude right info panel & header!)
            const mainEl = document.querySelector('[role="main"]');
            const mainRect = mainEl ? mainEl.getBoundingClientRect() : { left: 0, right: window.innerWidth, width: window.innerWidth };
            const msgCenterX = mainRect.left + (mainRect.width * 0.5);
            const msgNodes = document.querySelectorAll('[role="main"] [role="grid"] [role="row"] [dir="auto"], [role="main"] [data-scope="messages_table"] [dir="auto"]');
            msgNodes.forEach((txtEl, i) => {
              if (txtEl.closest('header, [role="complementary"], [role="region"][aria-label*="thông tin" i], [aria-label*="Conversation information" i]')) return;
              const rawText = cleanNodeText(txtEl);
              if (isNoise(rawText)) return;
              if (rawText === threadTitle) return;
              const rect = txtEl.getBoundingClientRect();
              if (rect.width === 0 || rect.height === 0) return;
              // Exclude right info drawer (anything far past right 78% of main panel)
              if (rect.left > mainRect.left + mainRect.width * 0.85) return;
              const bubbleCenter = rect.left + rect.width / 2;
              const isMe = bubbleCenter > msgCenterX;
              pushMsg(i, isMe ? 'Tôi' : threadTitle, isMe, rawText, txtEl);
            });

            // Always supplement with clean left-list conversation previews if open thread has < 4 real messages
            if (messages.length < 4) {
              const rows = document.querySelectorAll('[role="navigation"] a[href*="/t/"], [role="grid"] a[href*="/t/"]');
              rows.forEach((r, i) => {
                if (i >= 18) return;
                const spans = Array.from(r.querySelectorAll('span[dir="auto"]'))
                  .map(s => cleanNodeText(s))
                  .filter(t => t && !isNoise(t) && !/^\\d+[mhdwphg]$/.test(t));
                if (spans.length >= 2) {
                  const partner = spans[0].slice(0, 44);
                  const snippet = spans[1].slice(0, 220);
                  pushMsg(100 + i, partner, false, `[${partner}]: ${snippet}`, r);
                }
              });
            }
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
              // Capture From / To / Cc header metadata so AI distinguishes direct action vs CC/FYI!
              const fromEl = document.querySelector('[data-testid="MessageHeaderFrom"], span[class*="sender" i]');
              const toEl = document.querySelector('[aria-label*="Đến:" i], [aria-label*="To:" i], [data-testid="MessageHeaderTo"]');
              const ccEl = document.querySelector('[aria-label*="Cc:" i], [data-testid="MessageHeaderCc"]');
              const fromName = cleanNodeText(fromEl) || 'Người gửi Outlook';
              const toText = toEl ? cleanNodeText(toEl).slice(0, 140) : '';
              const ccText = ccEl ? cleanNodeText(ccEl).slice(0, 140) : '';
              const headerTag = `[Tiêu đề: ${threadTitle}]` + (toText ? ` [To: ${toText}]` : '') + (ccText ? ` [Cc: ${ccText}]` : '');
              bodies.forEach((b, i) => {
                pushMsg(i, fromName, false, `${headerTag} — ${cleanNodeText(b)}`, b);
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
          } else {
            const host = (location.hostname || '').toLowerCase();
            // Deep AI Assistant extractors (ChatGPT, Gemini, Claude, Perplexity, Copilot)
            if (host.includes('chatgpt.com') || host.includes('openai.com')) {
              const cleanTitle = clean(document.title.replace(/\\s*[-|•]\\s*ChatGPT.*$/i, ''));
              threadTitle = (!isBadTitle(cleanTitle) && cleanTitle.toLowerCase() !== 'chatgpt') ? cleanTitle : 'ChatGPT';
              const turns = document.querySelectorAll('[data-message-author-role]');
              turns.forEach((n, i) => {
                const role = (n.getAttribute('data-message-author-role') || '').toLowerCase();
                const isUser = role === 'user';
                const txt = cleanNodeText(n).slice(0, isUser ? 1400 : 800);
                if (txt.length >= 4) pushMsg(i, isUser ? 'Tôi' : 'ChatGPT', isUser, txt, n);
              });
              // Also extract recent sidebar conversation topics so GODA AI understands ongoing research/work themes!
              const sideLinks = document.querySelectorAll('nav a[href*="/c/"], aside a[href*="/c/"]');
              let topicIdx = 500;
              sideLinks.forEach(a => {
                if (topicIdx >= 524) return;
                const topic = cleanNodeText(a);
                if (topic.length >= 4 && topic.length <= 140 && topic.toLowerCase() !== 'new chat') {
                  pushMsg(topicIdx++, 'Tôi', true, '[Chủ đề ChatGPT gần đây] ' + topic, a);
                }
              });
            } else if (host.includes('gemini.google.com')) {
              const cleanTitle = clean(document.title.replace(/\\s*[-|•]\\s*Google Gemini.*$/i, '').replace(/^Gemini\\s*[-|•]?\\s*/i, ''));
              threadTitle = !isBadTitle(cleanTitle) ? cleanTitle : 'Google Gemini';
              const queries = document.querySelectorAll('user-query, .user-query-container, [data-test-id="user-query"], message-content, model-response');
              queries.forEach((n, i) => {
                const tag = (n.tagName || '').toLowerCase();
                const isUser = tag === 'user-query' || (n.className || '').toString().includes('user-query') || n.getAttribute('data-test-id') === 'user-query';
                const txt = cleanNodeText(n).slice(0, isUser ? 1400 : 800);
                if (txt.length >= 4) pushMsg(i, isUser ? 'Tôi' : 'Gemini', isUser, txt, n);
              });
              const sideItems = document.querySelectorAll('[data-test-id="conversation"], a[href*="/app/"], .conversation-title');
              let topicIdx = 500;
              sideItems.forEach(el => {
                if (topicIdx >= 524) return;
                const topic = cleanNodeText(el);
                if (topic.length >= 4 && topic.length <= 140 && !/^(new chat|cuộc trò chuyện mới|gemini)$/i.test(topic)) {
                  pushMsg(topicIdx++, 'Tôi', true, '[Chủ đề Gemini gần đây] ' + topic, el);
                }
              });
            } else if (host.includes('claude.ai')) {
              const cleanTitle = clean(document.title.replace(/\\s*[-|•]\\s*Claude.*$/i, ''));
              threadTitle = (!isBadTitle(cleanTitle) && cleanTitle.toLowerCase() !== 'claude') ? cleanTitle : 'Claude AI';
              const userMsgs = document.querySelectorAll('[data-testid="user-message"], .font-user-message');
              userMsgs.forEach((n, i) => {
                const txt = cleanNodeText(n).slice(0, 1400);
                if (txt.length >= 4) pushMsg(i, 'Tôi', true, txt, n);
              });
              const assistantMsgs = document.querySelectorAll('[data-testid="chat-message-content"], .font-claude-message');
              assistantMsgs.forEach((n, i) => {
                const txt = cleanNodeText(n).slice(0, 800);
                if (txt.length >= 4) pushMsg(200 + i, 'Claude', false, txt, n);
              });
              const sideLinks = document.querySelectorAll('nav a[href*="/chat/"], aside a[href*="/chat/"]');
              let topicIdx = 500;
              sideLinks.forEach(a => {
                if (topicIdx >= 524) return;
                const topic = cleanNodeText(a);
                if (topic.length >= 4 && topic.length <= 140) {
                  pushMsg(topicIdx++, 'Tôi', true, '[Chủ đề Claude gần đây] ' + topic, a);
                }
              });
            } else if (host.includes('perplexity.ai') || host.includes('copilot.microsoft.com')) {
              const aiLabel = host.includes('perplexity') ? 'Perplexity' : 'Copilot';
              threadTitle = clean(document.title.replace(/\\s*[-|•]\\s*(Perplexity|Copilot).*$/i, '')) || aiLabel;
              document.querySelectorAll('h1, [data-testid="query"], [role="main"] article, [class*="query" i]').forEach((n, i) => {
                const txt = cleanNodeText(n).slice(0, 900);
                if (txt.length >= 6) pushMsg(i, n.tagName === 'H1' ? 'Tôi' : aiLabel, n.tagName === 'H1', txt, n);
              });
            }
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
            const host = (location.hostname || '').toLowerCase();
            if (host.includes('chatgpt.com') || host.includes('openai.com')) {
              document.querySelectorAll('nav a[href*="/c/"], aside a[href*="/c/"]').forEach(el => {
                const t = el.textContent || '';
                if (t.length > 2 && t.length < 90) pushItem(t, 0);
              });
            } else if (host.includes('gemini.google.com')) {
              document.querySelectorAll('[data-test-id="conversation"], a[href*="/app/"], .conversation-title').forEach(el => {
                const t = el.textContent || '';
                if (t.length > 2 && t.length < 90) pushItem(t, 0);
              });
            } else if (host.includes('claude.ai')) {
              document.querySelectorAll('nav a[href*="/chat/"], aside a[href*="/chat/"]').forEach(el => {
                const t = el.textContent || '';
                if (t.length > 2 && t.length < 90) pushItem(t, 0);
              });
            } else {
              document.querySelectorAll('[role="navigation"] a, [role="listitem"]').forEach(el => {
                const t = el.textContent || '';
                if (t.length > 2 && t.length < 60) pushItem(t, 0);
              });
            }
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

    /// Reads visible calendar events directly from the user's already-logged-in corporate Outlook Web (`/calendar/`) tab!
    /// Uses BOTH full OWA `aria-label` attributes AND geometric day-cell matching (works even on absolute-positioned week overlays).
    static func extractOutlookCalendarScript() -> String {
        return """
        (function() {
          const href = (location.href || '').toLowerCase();
          const isCalendarView = href.includes('/calendar');

          // 1) Detect visible Month / Year heading (e.g. "Tháng Mười Hai 2026" or "December 2026")
          let monthHeader = '';
          const headingCandidates = document.querySelectorAll('button, h1, h2, span, div');
          for (const el of headingCandidates) {
            if (el.children.length > 2) continue;
            const t = (el.textContent || '').trim();
            if (t.length >= 6 && t.length <= 36 && /(?:tháng\\s+.+202\\d|(?:january|february|march|april|may|june|july|august|september|october|november|december)\\s+202\\d)/i.test(t)) {
              const r = el.getBoundingClientRect();
              if (r.width > 40 && r.top > 35 && r.top < 260 && r.left > 160) {
                monthHeader = t;
                break;
              }
            }
          }

          // 2) Index visible month-grid day cells AND standalone day-number headers (e.g. "30 Thg11", "02", "07", "28", "1 Thg1")
          //    CRITICAL: On Outlook Web, day numbers are often RIGHT-aligned inside each cell while event pills start at the LEFT edge!
          //    So we MUST hit-test the pill's horizontal CENTER against real `[role="gridcell"]` rects, or match the same column's day header —
          //    NEVER bias toward the left (which previously shifted Monday pills onto Sunday!).
          const dayCells = [];
          document.querySelectorAll('[role="gridcell"], [data-date]').forEach(cell => {
            const r = cell.getBoundingClientRect();
            if (r.width < 45 || r.height < 40 || r.left < 160 || r.top < 95) return;
            const label = cell.getAttribute('data-date') || cell.getAttribute('aria-label') || (cell.innerText || '').split('\\n')[0] || '';
            if (label.trim()) {
              dayCells.push({ rect: r, label: label.trim().slice(0, 80) });
            }
          });

          const dayHeaders = [];
          document.querySelectorAll('span, div, button').forEach(el => {
            if (el.children.length > 1) return;
            const t = (el.textContent || '').trim();
            if (!/^\\d{1,2}(\\s*thg\\s*\\d{1,2})?$/i.test(t)) return;
            const r = el.getBoundingClientRect();
            // Exclude the left mini-calendar (left < 245) — only index the main month grid!
            if (r.left < 245 || r.top < 110 || r.width < 8 || r.width > 120 || r.height < 10 || r.height > 38) return;
            // Anchor to parent column cell if present so right-aligned day numbers still cover the full cell width!
            const hostCell = el.closest('[role="gridcell"], [data-date]') || el.parentElement;
            const hr = hostCell ? hostCell.getBoundingClientRect() : r;
            const useCellBounds = hr.width >= 55 && hr.width <= 320 && hr.left >= 200;
            dayHeaders.push({
              x: useCellBounds ? hr.left : r.left,
              right: useCellBounds ? hr.right : (r.left + Math.max(r.width, 80)),
              cx: useCellBounds ? (hr.left + hr.width / 2) : (r.left + r.width / 2),
              y: r.top,
              label: t
            });
          });

          const findCellDateByRect = (pillRect) => {
            const cx = pillRect.left + Math.min(pillRect.width * 0.5, 65);
            const cy = pillRect.top + pillRect.height * 0.5;
            // 1) Exact strict hit inside [role="gridcell"] (no +/-4 border bleed into previous column!)
            for (const c of dayCells) {
              if (cx >= c.rect.left + 1 && cx <= c.rect.right - 1 && cy >= c.rect.top + 1 && cy <= c.rect.bottom - 1) {
                return c.label;
              }
            }
            // 2) Match day header whose cell column horizontally encloses cx (and sits above cy in the same week row)
            let best = null;
            let bestScore = Infinity;
            for (const h of dayHeaders) {
              const dy = cy - h.y;
              if (dy < -4 || dy > 180) continue;
              const insideX = (cx >= h.x - 2 && cx <= h.right + 2);
              const horizDist = Math.abs(cx - h.cx);
              if (!insideX && horizDist > 90) continue;
              const score = dy * 1.5 + (insideX ? 0 : 1000) + horizDist;
              if (score < bestScore) {
                bestScore = score;
                best = h.label;
              }
            }
            return best || '';
          };

          // 3) Collect ALL visible calendar event pills (both role="button" and styled event divs with "9 SA / 2:20 CH / 14:00")
          const events = [];
          const seen = new Set();
          const candidateEls = document.querySelectorAll(
            '[data-app-section="CalendarItem"], [role="button"], [class*="calendar" i] [title], [role="grid"] div, [role="grid"] span'
          );

          candidateEls.forEach(el => {
            const r = el.getBoundingClientRect();
            if (r.width < 32 || r.width > 420 || r.height < 14 || r.height > 52 || r.left < 240 || r.top < 115) return;

            const aria = (el.getAttribute('aria-label') || '').trim();
            const titleAttr = (el.getAttribute('title') || '').trim();
            const text = (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim();
            if (!text && !aria) return;
            if (text.length > 260) return;

            const lowText = text.toLowerCase();
            if (text.length < 4 && aria.length < 10) return;
            if (/^(hôm nay|today|tháng|tuần|ngày|sự kiện mới|new event|chia sẻ|share|in|print|thêm lịch|add calendar|hiển thị tất cả|tìm kiếm)/.test(lowText)) return;
            if (/^\\d{1,2}(\\s*thg\\s*\\d{1,2})?$/i.test(text)) return;

            // Must look like a calendar event pill (starts with time like "9 SA", "2:20 CH", "14:00", or has OWA date/time aria-label)
            const startsWithTime = /^\\d{1,2}(?::\\d{2})?\\s*(?:SA|CH|AM|PM)\\s+\\S/i.test(text) || /^\\d{1,2}:\\d{2}\\s+\\S/.test(text);
            const ariaLooksEvent = aria.length >= 16 && /(?:\\d{1,2}(?::\\d{2})?\\s*(?:SA|CH|AM|PM)|\\b[01]?\\d:[0-5]\\d\\b|đến|to\\s+\\d)/i.test(aria);
            if (!startsWithTime && !ariaLooksEvent) return;

            // Avoid picking an outer wrapper when an inner child is already the exact pill
            if (!ariaLooksEvent && el.children.length > 5) return;

            let cellDateText = '';
            const cell = el.closest('[role="gridcell"], [data-date]');
            if (cell) {
              cellDateText = cell.getAttribute('data-date') || cell.getAttribute('aria-label') || (cell.innerText || '').split('\\n')[0] || '';
            }
            if (!cellDateText || cellDateText.length > 60) {
              const geo = findCellDateByRect(r);
              if (geo) cellDateText = geo;
            }

            const key = Math.round(r.left / 15) + ':' + Math.round(r.top / 10) + '|' + text.slice(0, 40).toLowerCase();
            if (seen.has(key)) return;
            seen.add(key);

            events.push({
              title: (titleAttr.length > text.length ? titleAttr : text).slice(0, 240),
              ariaLabel: aria.slice(0, 600),
              cellDateText: cellDateText.trim().slice(0, 120),
              timeText: ''
            });
          });

          return JSON.stringify({ isCalendarView, monthHeader, events });
        })();
        """
    }
}
