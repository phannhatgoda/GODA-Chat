import Foundation

enum BridgeScripts {
    /// Clean-room bridge injected at document start for every isolated WKWebView.
    /// Bridges web notifications, unread badges, and audio mute state to Swift.
    static func coreBridgeScript(adapter: AdapterKind, isMuted: Bool) -> String {
        let escapedAdapter = adapter.rawValue
        let mutedJS = isMuted ? "true" : "false"
        return """
        (function() {
          if (window.__GODA_CHAT_BRIDGE__) return;
          window.__GODA_CHAT_BRIDGE__ = true;
          window.__GODA_ADAPTER__ = "\(escapedAdapter)";
          window.__GODA_MUTED__ = \(mutedJS);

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
    /// from the currently open thread/inbox into normalized JSON.
    static func extractMessagesScript(adapter: AdapterKind, maxMessages: Int = 80) -> String {
        return """
        (function() {
          const URL_RE = /https?:\\/\\/[^\\s<>"')]+/gi;
          const clean = (s) => (s || '').replace(/\\s+/g, ' ').trim();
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

          // Helper for generic message node lists
          const pushMsg = (idx, sender, isMe, text, root) => {
            const content = clean(text);
            const links = extractLinks(root, content);
            if ((content.length < 2) && links.length === 0) return;
            messages.push({
              externalId: root?.getAttribute('data-qid') || root?.getAttribute('data-mid') || root?.getAttribute('data-id') || root?.id || ('dom-' + idx + '-' + content.slice(0, 24)),
              sender: clean(sender) || (isMe ? 'Tôi' : 'Thành viên'),
              isMe: Boolean(isMe),
              content: content.slice(0, 3000),
              links
            });
          };

          if (ad === 'zalo') {
            const tEl = document.querySelector('.header-title') || document.querySelector('[data-id="div_Main_TabName"]') || document.querySelector('#header .title');
            threadTitle = clean(tEl?.textContent);
            const nodes = document.querySelectorAll('[data-id^="div_Msg_"], .chat-item, .message-view__scroll .card');
            let lastSender = 'Thành viên';
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('.message-sender-name, .sender-name, [data-id="lbl_SenderName"]');
              if (sEl && clean(sEl.textContent)) lastSender = clean(sEl.textContent);
              const txtEl = n.querySelector('.text, .message-content, [data-id="lbl_MsgContent"]') || n;
              const isMe = n.classList.contains('me') || Boolean(n.closest('.me'));
              pushMsg(i, isMe ? 'Tôi' : lastSender, isMe, txtEl.textContent, n);
            });
          } else if (ad === 'telegram') {
            const tEl = document.querySelector('.top .peer-title, .chat-info .peer-title, .MiddleHeader .title');
            threadTitle = clean(tEl?.textContent);
            const nodes = document.querySelectorAll('.bubble:not(.service), .Message');
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('.peer-title, .name, .sender-title');
              const txtEl = n.querySelector('.message, .text-content, .translatable-message') || n;
              const isMe = n.classList.contains('is-out') || n.classList.contains('own');
              pushMsg(i, isMe ? 'Tôi' : (sEl?.textContent || threadTitle || 'Thành viên'), isMe, txtEl.textContent, n);
            });
          } else if (ad === 'messenger') {
            const tEl = document.querySelector('h1, [role="main"] h2 span, [role="main"] [dir="auto"]');
            threadTitle = clean(tEl?.textContent);
            const nodes = document.querySelectorAll('[role="main"] [role="row"]');
            nodes.forEach((n, i) => {
              const txtEl = n.querySelector('[dir="auto"]');
              if (!txtEl) return;
              const rect = txtEl.getBoundingClientRect();
              const isMe = rect.left > (window.innerWidth * 0.52);
              pushMsg(i, isMe ? 'Tôi' : (threadTitle || 'Đối tác'), isMe, n.textContent, n);
            });
          } else if (ad === 'fptChat') {
            // FPT Chat (web chat enterprise: Mattermost/Rocket.Chat/React-based chat UI resilient selectors)
            const tEl = document.querySelector(
              '[data-testid="channelHeaderTitle"], #channelHeaderTitle, .channel-header__info h1, header h1, header h2, [class*="header" i] [class*="title" i], [class*="room-name" i], [class*="chat-header" i] h2'
            );
            threadTitle = clean(tEl?.textContent) || clean(document.title.replace(/\\(\\d+\\+?\\)/g, ''));
            const nodes = document.querySelectorAll(
              '[data-testid^="postView"], .post, .rcx-message, [class*="message-item" i], [class*="msg-item" i], [role="listitem"]'
            );
            let lastSender = 'Đồng nghiệp FPT';
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('.user-popover, [data-testid="postHeaderName"], [class*="sender" i], [class*="author" i], [class*="username" i]');
              if (sEl && clean(sEl.textContent)) lastSender = clean(sEl.textContent);
              const txtEl = n.querySelector('.post-message__text, [class*="message-content" i], [class*="message-body" i], [class*="msg-text" i]') || n;
              const cls = (n.className || '').toString().toLowerCase();
              const isMe = cls.includes('current--user') || cls.includes('is-me') || cls.includes('self') || cls.includes('outgoing');
              pushMsg(i, isMe ? 'Tôi' : lastSender, isMe, txtEl.textContent, n);
            });
          } else if (ad === 'outlook') {
            // Extract open mail reading pane + visible inbox list items
            const subjEl = document.querySelector('[role="main"] h1, [data-testid="Subject"], .allowTextSelection[role="heading"]');
            threadTitle = clean(subjEl?.textContent) || 'Hộp thư đến Outlook';
            const bodies = document.querySelectorAll('[role="document"], [aria-label*="Nội dung thư" i], [aria-label*="Message body" i], .rps_body');
            if (bodies.length > 0) {
              bodies.forEach((b, i) => {
                const fromEl = document.querySelector('[data-testid="MessageHeaderFrom"], .OZZZK, span[class*="sender" i]');
                pushMsg(i, fromEl?.textContent || 'Người gửi Outlook', false, b.textContent, b);
              });
            } else {
              // Fall back to visible inbox email previews
              const rows = document.querySelectorAll('[role="option"], [data-convid]');
              rows.forEach((r, i) => {
                const aria = r.getAttribute('aria-label') || r.textContent || '';
                if (clean(aria).length < 10) return;
                pushMsg(i, 'Email Outlook', false, aria, r);
              });
            }
          } else if (ad === 'gmail') {
            const subjEl = document.querySelector('h2.hP');
            threadTitle = clean(subjEl?.textContent) || 'Hộp thư đến Gmail';
            const bodies = document.querySelectorAll('.a3s.aiL');
            if (bodies.length > 0) {
              bodies.forEach((b, i) => {
                const card = b.closest('.gs');
                const sender = card?.querySelector('.gD')?.textContent || 'Người gửi';
                pushMsg(i, sender, false, b.textContent, b);
              });
            } else {
              const rows = document.querySelectorAll('tr.zA');
              rows.forEach((r, i) => {
                const sender = r.querySelector('.yW')?.textContent || 'Email';
                const subj = r.querySelector('.bog')?.textContent || '';
                const snip = r.querySelector('.y2')?.textContent || '';
                pushMsg(i, sender, false, subj + ' — ' + snip, r);
              });
            }
          } else if (ad === 'slack') {
            const tEl = document.querySelector('[data-qa="channel_name"], .p-view_header__channel_title');
            threadTitle = clean(tEl?.textContent);
            const nodes = document.querySelectorAll('[data-qa="message_container"]');
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('[data-qa="message_sender_name"]');
              const txtEl = n.querySelector('[data-qa="message-text"]') || n;
              pushMsg(i, sEl?.textContent || 'Thành viên', false, txtEl.textContent, n);
            });
          } else if (ad === 'teams') {
            const tEl = document.querySelector('[data-tid="chat-header-title"], h1');
            threadTitle = clean(tEl?.textContent);
            const nodes = document.querySelectorAll('[data-tid="chat-pane-message"], [data-tid="messageBodyContent"]');
            nodes.forEach((n, i) => {
              const sEl = n.querySelector('[data-tid="message-author-name"]');
              pushMsg(i, sEl?.textContent || 'Thành viên', false, n.textContent, n);
            });
          }

          // Generic fallback if adapter selectors yielded nothing
          if (messages.length === 0) {
            threadTitle = threadTitle || clean(document.title.replace(/\\(\\d+\\+?\\)/g, ''));
            const candidates = document.querySelectorAll('[role="main"] [role="listitem"], [role="main"] article, [role="main"] [role="option"], [role="log"] > div');
            candidates.forEach((n, i) => {
              pushMsg(i, 'Nguồn', false, n.textContent, n);
            });
          }

          return JSON.stringify({
            threadId: ad + ':' + slug(threadTitle || location.pathname),
            threadTitle: threadTitle || location.hostname,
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
