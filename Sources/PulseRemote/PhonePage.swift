import Foundation
import CryptoKit

/// The page a phone opens: one HTML document with its styles and script inside, plus the app's own font files.
/// It never asks for anything outside this Mac (venues often have no internet).
///
/// Names from the show reach the page as text nodes only, and the content security policy allows exactly this script
/// and these styles, so a clip name can never run as code.
struct PhonePage {
    let html: Data
    private let scriptHash: String
    private let styleHash: String

    init() {
        html = Data((Self.head + "<style>" + Self.css + "</style></head>" + Self.body
                     + "<script>" + Self.script + "</script></body></html>").utf8)
        scriptHash = Self.sha256(Self.script)
        styleHash = Self.sha256(Self.css)
    }

    /// `host` must already have been checked against this Mac's own addresses.
    func policy(host: String) -> String {
        "default-src 'none'; script-src 'sha256-\(scriptHash)'; style-src 'sha256-\(styleHash)'; font-src 'self'; img-src data:; "
            + "connect-src ws://\(host); base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    }

    private static func sha256(_ s: String) -> String {
        Data(SHA256.hash(data: Data(s.utf8))).base64EncodedString()
    }

    static let head = #"""
    <!DOCTYPE html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover">
    <meta name="theme-color" content="#0b0c0e"><meta name="color-scheme" content="dark">
    <meta name="format-detection" content="telephone=no">
    <link rel="icon" href="data:,"><title>PulseDeck</title>
    """#

    static let body = #"""
    <body class="off gated">
    <header>
      <button id="tap" aria-label="Tap tempo"><span class="bpm"><b id="bpm">–</b> BPM</span><span class="row"><span>Tap tempo</span><span id="beat" aria-hidden="true"><i></i><i></i><i></i><i></i></span></span></button>
      <button id="auto" aria-pressed="false"><b>Auto VJ</b><span id="autoText">Off</span></button>
    </header>
    <div id="lost" role="status">Not connected to PulseDeck. Trying again.</div>
    <nav role="tablist">
      <button role="tab" data-tab="clips" aria-selected="true">Clips</button>
      <button role="tab" data-tab="looks" aria-selected="false">Looks</button>
      <button role="tab" data-tab="fx" aria-selected="false">Effects</button>
    </nav>
    <main>
      <section id="clips"><div id="banks"></div><div id="scroll"><div id="grid"></div></div></section>
      <section id="looks" hidden><p>Tap a look to play it. A look that isn't in this bank goes into its next empty column.</p><div id="lookList"></div></section>
      <section id="fx" hidden></section>
    </main>
    <footer>
      <button id="blackout" aria-pressed="false">Blackout</button>
      <button id="flash">Flash</button>
    </footer>
    <div id="toast" role="status" hidden></div>
    <div id="gate"><div class="block"><h1 id="gateTitle">Connecting.</h1><p id="gateText">Looking for PulseDeck on your Mac.</p><button id="again" hidden>Try again</button></div></div>
    <noscript>This page needs JavaScript.</noscript>
    """#

    static let css = #"""
    @font-face{font-family:"Hanken Grotesk";src:url("/fonts/HankenGrotesk-Regular.ttf");font-weight:400}
    @font-face{font-family:"Hanken Grotesk";src:url("/fonts/HankenGrotesk-Medium.ttf");font-weight:500}
    @font-face{font-family:"Hanken Grotesk";src:url("/fonts/HankenGrotesk-SemiBold.ttf");font-weight:600}
    :root{--void:#0b0c0e;--surface:#141619;--raised:#1c1f23;--line:#262a2f;--strong:#666e77;--ink:#f4f5f6;--body:#c2c7cc;--muted:#949ba3;
      --cyan:#39e7ff;--magenta:#ff00b8;--danger:#ff7a70;--warning:#e8b04a;--gap:6px}
    /* As on the Mac: magenta is what is happening (tempo, playing clips, flash), cyan is what you choose. */
    *{box-sizing:border-box;margin:0;-webkit-tap-highlight-color:transparent}
    [hidden]{display:none!important}
    html,body{height:100%;overflow:hidden;overscroll-behavior:none;background:var(--void)}
    body{position:fixed;inset:0;display:flex;flex-direction:column;gap:8px;color:var(--ink);
      font:500 15px/1.25 "Hanken Grotesk",system-ui,sans-serif;touch-action:manipulation;
      -webkit-user-select:none;user-select:none;-webkit-touch-callout:none;-webkit-text-size-adjust:100%;
      padding:calc(env(safe-area-inset-top) + 8px) calc(env(safe-area-inset-right) + 10px) calc(env(safe-area-inset-bottom) + 8px) calc(env(safe-area-inset-left) + 10px)}
    button{appearance:none;border:0;border-radius:6px;background:var(--line);color:var(--ink);font:inherit;padding:0 10px;min-height:44px;touch-action:manipulation}
    button:active{opacity:.75}
    button:focus-visible,[role=slider]:focus-visible{outline:3px solid var(--ink);outline-offset:2px}
    header{display:grid;grid-template-columns:3fr 2fr;gap:8px}
    header button{display:flex;flex-direction:column;justify-content:center;gap:4px;min-height:68px;border-radius:10px;padding:8px 12px;text-align:left}
    #tap{background:var(--magenta);color:var(--void);touch-action:none}
    .bpm{font-weight:600}.bpm b{font-size:28px;line-height:1;letter-spacing:-.02em}
    .row{display:flex;justify-content:space-between;align-items:center}
    #beat{display:flex;gap:4px}#beat i{width:10px;height:10px;border-radius:2px;background:var(--void);opacity:.22}#beat i.on{opacity:1}
    #auto b{font-size:17px;font-weight:600}#auto[aria-pressed=true]{background:var(--cyan);color:var(--void)}
    #lost{background:var(--warning);color:var(--void);border-radius:6px;padding:10px 12px;font-weight:600}
    body:not(.off) #lost,body.gated #lost{display:none}
    body.off header,body.off nav,body.off main,body.off footer{opacity:.35;pointer-events:none}
    nav,footer{display:grid;grid-auto-flow:column;grid-auto-columns:1fr;gap:8px}
    nav button[aria-selected=true]{background:var(--cyan);color:var(--void);font-weight:600}
    main{flex:1;min-height:0;display:flex}
    section{flex:1;min-width:0;min-height:0}
    #clips{display:flex;flex-direction:column;gap:8px}
    #banks{display:flex;gap:6px;overflow-x:auto;touch-action:pan-x;scrollbar-width:none;flex:none}
    #banks button{flex:none;min-width:64px}#banks button.on{background:var(--cyan);color:var(--void);font-weight:600}
    #scroll{flex:1;min-height:0;overflow:auto;overscroll-behavior:contain;touch-action:pan-x pan-y;scrollbar-width:none}
    #scroll.fits{overflow:hidden;touch-action:none}#scroll.fits button{touch-action:none}
    #grid{display:grid;gap:var(--gap);min-height:100%}
    #grid button{min-width:0;min-height:0;padding:4px;font-size:12px;letter-spacing:-.01em;line-height:1.15;overflow:hidden;overflow-wrap:anywhere;-webkit-hyphens:auto;hyphens:auto;text-align:left}
    #grid button span{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden}
    #grid .layer{background:var(--surface);color:var(--body);text-align:center}
    #grid .corner{display:flex;align-items:center;color:var(--muted);font-size:12px}
    #grid .col{background:#0c2c33;font-weight:600}#grid .col b{display:block;font-size:17px}
    #grid .col.on{background:var(--cyan);color:var(--void)}
    #grid .empty{background:var(--surface)}
    #grid .clip.on{background:var(--magenta)!important;color:var(--void);font-weight:600}
    #looks,#fx{overflow-y:auto;overscroll-behavior:contain;touch-action:pan-y;scrollbar-width:none}
    p{color:var(--body);font-weight:400}
    #lookList{display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-top:10px}
    #lookList button{min-height:92px;padding:10px 12px;border-radius:10px;text-align:left;color:var(--void);display:flex;flex-direction:column;justify-content:space-between}
    #lookList b{font-size:19px;font-weight:600;letter-spacing:-.01em}#lookList span{font-size:13px}
    #fx h2{font-size:17px;font-weight:600;margin:16px 0 8px}#fx h2:first-child{margin-top:0}
    .chips{display:grid;grid-template-columns:repeat(3,1fr);gap:6px}
    .chips button{font-size:13px;padding:0 6px}.chips button.on{background:var(--cyan);color:var(--void);font-weight:600}
    .bar{position:relative;height:48px;border-radius:6px;background:var(--raised);overflow:hidden;touch-action:pan-y;margin-bottom:6px}
    .bar div{position:absolute;inset:0;display:flex;align-items:center;justify-content:space-between;padding:0 12px}
    .bar .fill{background:var(--cyan);color:var(--void);clip-path:inset(0 100% 0 0)}
    .hot .bar .fill{background:var(--magenta)}
    .pick{margin:10px 0}.pick>span{color:var(--body);font-size:13px}
    .pick>div{display:grid;grid-auto-flow:column;grid-auto-columns:1fr;gap:4px;margin-top:4px}
    .pick button{padding:0 2px;font-size:13px}.pick button.on{background:var(--cyan);color:var(--void);font-weight:600}
    .hot .pick button.on{background:var(--magenta)}.pick button.on.zero{background:var(--body)}
    footer{grid-auto-flow:row;grid-template-columns:2fr 3fr}
    footer button{min-height:76px;border-radius:10px;font-size:21px;font-weight:600;touch-action:none}
    #flash{background:var(--magenta);color:var(--void)}
    #blackout[aria-pressed=true]{background:var(--danger);color:var(--void)}
    #toast{position:fixed;left:12px;right:12px;bottom:calc(env(safe-area-inset-bottom) + 96px);background:var(--ink);color:var(--void);border-radius:10px;padding:12px 14px;font-weight:600}
    #gate{display:none;position:fixed;inset:0;background:var(--void);padding:calc(env(safe-area-inset-top) + 24px) 20px 24px;align-items:flex-end}
    body.gated #gate{display:flex}
    .block{width:100%;background:var(--cyan);color:var(--void);border-radius:16px;padding:24px}
    .block h1{font-size:34px;line-height:1.05;font-weight:600;letter-spacing:-.025em;margin-bottom:12px}
    .block p{color:var(--void);font-size:17px;font-weight:500}
    .block.hot{background:var(--magenta)}
    .block button{margin-top:20px;width:100%;min-height:52px;background:var(--void);color:var(--ink)}
    @media (orientation:landscape) and (max-height:480px){header button{min-height:48px}footer button{min-height:52px}#tap .row{display:none}#auto{flex-direction:row;align-items:center;justify-content:space-between}}
    """#

    static let script = #"""
    "use strict";
    (() => {
    const $ = id => document.getElementById(id);
    const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
    const now = () => performance.now();

    // MARK: Crypto. WebCrypto's hashing is only offered over HTTPS, so SHA-256 is written out here.
    // The strings that are signed match PhoneAuth.swift.
    const K = new Uint32Array([
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]);
    function sha256(msg) {
      const size = ((msg.length + 8) >> 6) + 1 << 6, data = new Uint8Array(size), view = new DataView(data.buffer);
      data.set(msg); data[msg.length] = 0x80;
      view.setUint32(size - 8, Math.floor(msg.length / 0x20000000)); view.setUint32(size - 4, msg.length << 3);
      const H = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
      const w = new Uint32Array(64), rot = (x, n) => (x >>> n) | (x << (32 - n));
      for (let at = 0; at < size; at += 64) {
        for (let i = 0; i < 16; i++) w[i] = view.getUint32(at + i * 4);
        for (let i = 16; i < 64; i++) {
          const a = w[i - 15], b = w[i - 2];
          w[i] = w[i - 16] + (rot(a, 7) ^ rot(a, 18) ^ (a >>> 3)) + w[i - 7] + (rot(b, 17) ^ rot(b, 19) ^ (b >>> 10));
        }
        let [a, b, c, d, e, f, g, h] = H;
        for (let i = 0; i < 64; i++) {
          const t1 = (h + (rot(e, 6) ^ rot(e, 11) ^ rot(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i]) | 0;
          const t2 = ((rot(a, 2) ^ rot(a, 13) ^ rot(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) | 0;
          h = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
        }
        [a, b, c, d, e, f, g, h].forEach((v, i) => { H[i] += v; });
      }
      const out = new DataView(new ArrayBuffer(32));
      H.forEach((v, i) => out.setUint32(i * 4, v));
      return new Uint8Array(out.buffer);
    }
    const utf8 = new TextEncoder();
    function hmac(key, text) {
      const msg = utf8.encode(text), pad = new Uint8Array(64), inner = new Uint8Array(64 + msg.length), outer = new Uint8Array(96);
      pad.set(key.length > 64 ? sha256(key) : key);
      for (let i = 0; i < 64; i++) { inner[i] = pad[i] ^ 0x36; outer[i] = pad[i] ^ 0x5c; }
      inner.set(msg, 64); outer.set(sha256(inner), 64);
      return sha256(outer);
    }
    const b64 = bytes => btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    const unb64 = s => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), c => c.charCodeAt(0));
    const pairProof = (secret, sn, cn, name) => b64(hmac(secret, `pulsedeck-pair|${sn}|${cn}|${name}`));
    const phoneKey = (secret, sn, cn) => hmac(secret, `pulsedeck-key|${sn}|${cn}`);
    const signInProof = (key, sn, cn, id) => { const sig = hmac(sha256(key), `pulsedeck-auth|${sn}|${cn}|${id}`); return b64(key.map((v, i) => v ^ sig[i])); };
    const sessionKey = (key, sn, cn) => hmac(sha256(key), `pulsedeck-session|${sn}|${cn}`);
    const commandMAC = (session, seq, body) => b64(hmac(session, `${seq}|${body}`).slice(0, 16));

    // MARK: What this phone remembers
    let creds = null, code = null;
    try { creds = JSON.parse(localStorage.getItem("pulsedeck")); } catch {}
    if (!creds || typeof creds.id !== "string" || typeof creds.key !== "string") creds = null;
    function takeCode() {
      const m = /^#p=([A-Za-z0-9_-]{22})$/.exec(location.hash);
      if (location.hash) history.replaceState(null, "", "/");   // keep the code out of the history
      if (m) code = m[1];
      return !!m;
    }
    const phoneName = () => {
      const ua = navigator.userAgent, android = /Android[^;]*; ([^;)]+?)(?: Build|\)|;)/.exec(ua);
      if (/iPhone/.test(ua)) return "iPhone";
      if (/iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1)) return "iPad";
      return android && android[1].length > 1 ? android[1].slice(0, 32) : /Android/.test(ua) ? "Android phone" : "Browser";
    };

    // MARK: Connection
    let ws = null, session = null, pending = null, seq = 0, heard = 0, tries = 0, timer = 0, online = false, halted = false;
    let catalog = null, layout = null, live = null, liveAt = 0;

    function connect() {
      clearTimeout(timer);
      if (ws) { const old = ws; ws = null; old.onmessage = old.onclose = null; try { old.close(); } catch {} }
      setOnline(false);
      session = null;
      if (!creds && !code) { gate("Pair this phone.", "On your Mac, open the Phone tab in PulseDeck, choose Pair a phone, and scan the code with this phone's camera."); return; }
      halted = false;
      heard = now();
      const s = ws = new WebSocket("ws://" + location.host + "/ws");
      s.onmessage = e => {
        if (s !== ws) return;
        heard = now();
        let m; try { m = JSON.parse(e.data); } catch { return; }
        receive(m);
      };
      s.onclose = () => { if (s === ws) { ws = null; retry(); } };
    }
    function retry() {
      setOnline(false);
      if (halted) return;
      clearTimeout(timer);
      timer = setTimeout(connect, Math.min(3000, 300 * 2 ** tries++));
    }
    function halt(title, text) { halted = true; const old = ws; ws = null; if (old) try { old.close(); } catch {} setOnline(false); gate(title, text, true); }

    function receive(m) {
      switch (m.t) {
      case "hello": {
        const cn = b64(crypto.getRandomValues(new Uint8Array(16)));
        if (creds) {
          const key = unb64(creds.key);
          pending = { session: sessionKey(key, m.n, cn) };
          ws.send(JSON.stringify({ t: "auth", id: creds.id, cn, proof: signInProof(key, m.n, cn, creds.id) }));
        } else {
          const secret = unb64(code), name = phoneName(), key = phoneKey(secret, m.n, cn);
          pending = { session: sessionKey(key, m.n, cn), key: b64(key) };
          ws.send(JSON.stringify({ t: "pair", cn, name, proof: pairProof(secret, m.n, cn, name) }));
        }
        break;
      }
      case "paired":
        creds = { id: m.id, key: pending.key }; code = null;
        try { localStorage.setItem("pulsedeck", JSON.stringify(creds)); } catch { toast("This browser can't remember the pairing. Leave private browsing to keep it."); }
        // falls through
      case "ok": session = pending.session; pending = null; seq = 0; code = null; layout = live = null; break;
      case "denied": denied(m.m); break;
      case "catalog": catalog = m.d; buildLooks(); buildFX(); break;
      case "layout": layout = m.d; buildGrid(); break;
      case "live":
        live = m.d; liveAt = now() - 1000 * 60 / Math.max(live.bpm, 1) * m.beat;
        if (layout) { tries = 0; ungate(); setOnline(true); showLive(); }
        break;
      case "note": toast(m.m); break;
      }
    }
    function denied(why) {
      if (why === "unknown" && creds && code) { creds = null; connect(); return; }   // an old pairing, and a fresh code to replace it
      if (why !== "blocked" && why !== "busy") code = null;
      const texts = {
        unknown: ["Not paired any more.", "This phone was removed in PulseDeck. Scan a new code in the Phone tab to pair it again."],
        expired: ["That code has run out.", "Codes work once, for two minutes. Choose Pair a phone in PulseDeck again and scan the new one."],
        wrong: ["That code didn't work.", "Choose Pair a phone in PulseDeck again and scan the new code."],
        blocked: ["Too many tries.", "Wait a minute, then try again."],
        full: ["No room for another phone.", "Remove a phone in the Phone tab in PulseDeck, then pair this one."],
        busy: ["Too many phones connected.", "Eight phones can be connected at once. Close PulseDeck on another one, then try again."] };
      const [title, text] = texts[why] || texts.unknown;
      halt(title, text);
    }
    function setOnline(on) { online = on; document.body.classList.toggle("off", !on); }
    function gate(title, text, bad) {
      $("gateTitle").textContent = title; $("gateText").textContent = text; $("again").hidden = !bad;
      document.querySelector(".block").classList.toggle("hot", !!bad);
      document.body.classList.add("gated");
    }
    const ungate = () => document.body.classList.remove("gated");

    /// Sends a command, or drops it when the line is not good: a flash that arrives seconds late is worse than none.
    function send(cmd) {
      if (!online || !ws || ws.readyState !== 1 || now() - heard > 2500 || ws.bufferedAmount > 4096) return false;
      const b = JSON.stringify(cmd);
      seq += 1;
      ws.send(JSON.stringify({ t: "c", s: seq, b, m: commandMAC(session, seq, b) }));
      return true;
    }
    setInterval(() => { if (ws && now() - heard > 4500) connect(); }, 1000);
    const wake = () => { if (!document.hidden && !halted && (!ws || now() - heard > 2500)) { tries = 0; connect(); } };
    document.addEventListener("visibilitychange", wake);
    addEventListener("pageshow", wake);
    addEventListener("online", wake);
    addEventListener("hashchange", () => { if (takeCode()) { tries = 0; connect(); } });
    $("again").onclick = () => { tries = 0; connect(); };

    // MARK: Buttons
    /// Acts on touch-down when the pad is not inside something that scrolls, otherwise on a completed tap.
    function press(b, act, instant) {
      let done = false;
      b.addEventListener("pointerdown", e => { if (e.button === 0 && instant()) { done = true; act(); } });
      const end = () => setTimeout(() => { done = false; }, 100);
      b.addEventListener("pointerup", end);
      b.addEventListener("pointercancel", end);
      b.addEventListener("click", () => { if (done) done = false; else act(); });
    }
    const always = () => true, never = () => false;
    press($("flash"), () => send({ k: "flash" }), always);
    let told = false;
    press($("blackout"), () => {
      if (!live || !send({ k: "blackout", on: !live.black }) || live.black || told) return;
      told = true;
      toast("The lights come back if this phone disconnects.");
    }, always);
    press($("tap"), () => send({ k: "tap" }), always);
    press($("auto"), () => { if (live) send({ k: "auto", on: !live.auto }); }, never);
    for (const b of document.querySelectorAll("nav button")) b.onclick = () => {
      for (const o of document.querySelectorAll("nav button")) { o.setAttribute("aria-selected", o === b); $(o.dataset.tab).hidden = o !== b; }
      if (b.dataset.tab === "clips") measure();
    };
    for (const type of ["gesturestart", "dblclick", "contextmenu"]) document.addEventListener(type, e => e.preventDefault(), { passive: false });

    let toastTimer = 0;
    function toast(text) { const t = $("toast"); t.textContent = text; t.hidden = false; clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.hidden = true; }, 3000); }

    // MARK: Clips
    let cells = [], columns = [], fits = true;
    const color = (h, s, l) => `hsl(${Math.round(h * 360)} ${Math.round(s * 100)}% ${l}%)`;
    function measure() {
      const s = $("scroll");
      s.classList.remove("fits");
      fits = s.scrollHeight <= s.clientHeight + 1 && s.scrollWidth <= s.clientWidth + 1;
      s.classList.toggle("fits", fits);
    }
    function buildGrid() {
      const g = layout.g, bank = layout.bank, n = layout.layers.length, first = bank * 8;
      const banks = $("banks"), scrolled = banks.scrollLeft;
      banks.hidden = layout.banks.length < 2;
      banks.replaceChildren(...layout.banks.map((name, i) => {
        const b = el("button", i === bank ? "on" : "", name);
        b.dataset.name = name; b.setAttribute("aria-pressed", i === bank);
        b.onclick = () => send({ k: "bank", g, b: i });
        return b;
      }));
      banks.scrollLeft = scrolled;

      const grid = $("grid"), instant = () => fits;
      grid.style.gridTemplateColumns = `minmax(62px, 1.1fr) repeat(${n}, minmax(56px, 1fr))`;
      grid.style.gridTemplateRows = "34px repeat(8, minmax(44px, 1fr))";
      const items = [el("div", "corner", "Column")];
      cells = Array.from({ length: n }, () => []); columns = [];
      const order = Array.from({ length: n }, (_, i) => n - 1 - i);   // top layer first, like the rows on the Mac
      for (const l of order) {
        const b = el("button", "layer"); b.append(el("span", "", layout.layers[l]));
        b.setAttribute("aria-label", "Clear " + layout.layers[l]);
        b.onclick = () => send({ k: "clear", g, l });
        items.push(b);
      }
      for (let c = 0; c < 8; c++) {
        const any = layout.cells.some(row => row[c]), head = el("button", any ? "col" : "col empty");
        head.append(el("b", "", c + 1));
        if (layout.looks[c]) head.append(el("span", "", layout.looks[c]));
        head.setAttribute("aria-label", `Column ${c + 1}${layout.looks[c] ? ", " + layout.looks[c] : ""}`);
        if (any) press(head, () => send({ k: "column", g, c: first + c }), instant); else head.disabled = true;
        columns.push(head); items.push(head);
        for (const l of order) {
          const clip = layout.cells[l][c], b = el("button", clip ? "clip" : "empty");
          if (clip) {
            b.append(el("span", "", clip.n));
            b.style.background = color(clip.h, clip.s * .6, 24);
            press(b, () => send({ k: "cell", g, l, c: first + c }), instant);
          } else { b.disabled = true; b.setAttribute("aria-label", "Empty"); }
          cells[l].push(b); items.push(b);
        }
      }
      grid.replaceChildren(...items);
      measure();
      showLooks();
      if (live) showLive();
    }
    addEventListener("resize", measure);

    // MARK: Looks
    const lookButtons = new Map();
    function buildLooks() {
      lookButtons.clear();
      $("lookList").replaceChildren(...catalog.looks.map((look, i) => {
        const b = el("button"); b.append(el("b", "", look.n), el("span"));
        b.style.background = look.s < .2 ? (i % 2 ? "var(--magenta)" : "var(--cyan)") : color(look.h, .9, 66);
        press(b, () => send({ k: "look", n: look.n }), never);
        lookButtons.set(look.n, b);
        return b;
      }));
    }
    function showLooks() {
      for (const [name, b] of lookButtons) {
        const c = layout ? layout.looks.indexOf(name) : -1;
        const on = c >= 0 && live && live.play.includes(layout.bank * 8 + c);
        b.lastChild.textContent = c < 0 ? "Not in this bank" : `${on ? "▶ Playing in" : "In"} column ${c + 1}`;
      }
    }

    // MARK: Effects
    const fields = new Map(), presets = new Map(), held = new Map();
    const holding = id => (held.get(id) || 0) > now();
    function buildFX() {
      fields.clear(); presets.clear();
      const out = [], groups = [...new Set(catalog.fields.map(f => f.group))];
      groups.forEach((name, i) => {
        const box = el("div", i % 2 ? "hot" : "");
        box.append(el("h2", "", name));
        for (const f of catalog.fields) if (f.group === name) box.append(f.opts ? picker(f) : slider(f));
        out.push(box);
        if (i === 0) {
          const chips = el("div", "chips");
          for (const p of catalog.presets) {
            const b = el("button", "", p.n);
            press(b, () => send({ k: "preset", n: p.n }), never);
            presets.set(p.n, b); chips.append(b);
          }
          out.push(el("h2", "", "Presets"), chips);
        }
      });
      $("fx").replaceChildren(...out);
    }
    function picker(f) {
      const box = el("div", "pick"), row = el("div"), title = el("span", "", f.label);
      const buttons = f.opts.map((text, v) => {
        const b = el("button", "", text);
        press(b, () => send({ k: "fx", n: f.id, v }), never);
        return b;
      });
      row.append(...buttons); box.append(title, row);
      fields.set(f.id, v => {
        buttons.forEach((b, i) => { b.className = i === v ? (i ? "on" : "on zero") : ""; b.setAttribute("aria-pressed", i === v); });
        if (f.id === "strobe") title.textContent = live && live.limit == null ? "Strobe per beat. The limiter is off on the Mac." : `Strobe per beat, held to ${live ? live.limit : 3} a second`;
      });
      return box;
    }
    function slider(f) {
      const bar = el("div", "bar"), under = el("div"), fill = el("div", "fill"), span = f.max - f.min;
      const values = [under, fill].map(d => { const v = el("span"); d.append(el("span", "", f.label), v); return v; });
      bar.append(under, fill);
      bar.tabIndex = 0; bar.setAttribute("role", "slider"); bar.setAttribute("aria-label", f.label);
      bar.setAttribute("aria-valuemin", f.min); bar.setAttribute("aria-valuemax", f.max);
      fill.setAttribute("aria-hidden", "true");
      let value = f.def, sent = null, last = 0, wait = 0, drag = null;
      const show = v => {
        value = v;
        const p = x => 100 * (x - f.min) / span, zero = f.min < 0 ? p(0) : 0, at = p(v), lo = Math.min(zero, at), hi = Math.max(zero, at);
        fill.style.clipPath = `inset(0 ${100 - hi}% 0 ${lo}%)`;
        const text = f.id.toLowerCase().includes("hue") && f.id !== "hueSpin" ? Math.round(v * 360) + "°" : Math.round(v * 100) + "%";
        for (const s of values) s.textContent = text;
        bar.setAttribute("aria-valuenow", v); bar.setAttribute("aria-valuetext", text);
      };
      const push = () => {
        clearTimeout(wait);
        const left = 50 - (now() - last);
        if (left > 0) { wait = setTimeout(push, left); return; }
        const v = Math.round(value * 1000) / 1000;
        if (v !== sent && send({ k: "fx", n: f.id, v })) { sent = v; last = now(); }
      };
      const change = v => { held.set(f.id, now() + 600); show(Math.min(f.max, Math.max(f.min, v))); push(); };
      // Relative dragging, so touching a bar while scrolling never makes it jump.
      bar.addEventListener("pointerdown", e => { if (!drag && e.button === 0) { drag = { id: e.pointerId, x: e.clientX, from: value, moved: false }; sent = null; } });
      bar.addEventListener("pointermove", e => {
        if (!drag || e.pointerId !== drag.id) return;
        const dx = e.clientX - drag.x;
        if (!drag.moved) { if (Math.abs(dx) < 6) return; drag.moved = true; drag.x = e.clientX; bar.setPointerCapture(e.pointerId); return; }
        change(drag.from + dx / bar.clientWidth * span);
      });
      const end = e => { if (drag && e.pointerId === drag.id) drag = null; };
      bar.addEventListener("pointerup", end); bar.addEventListener("pointercancel", end);
      bar.addEventListener("keydown", e => {
        const d = { ArrowRight: 1, ArrowUp: 1, ArrowLeft: -1, ArrowDown: -1 }[e.key];
        if (d) { e.preventDefault(); change(value + d * span / 20); }
      });
      fields.set(f.id, v => { if (!holding(f.id) && !(drag && drag.moved)) show(v); });
      return bar;
    }

    // MARK: Live state
    function showLive() {
      const first = layout.bank * 8;
      cells.forEach((row, l) => row.forEach((b, c) => {
        const on = live.play[l] === first + c;
        b.classList.toggle("on", on); if (!b.disabled) b.setAttribute("aria-pressed", on);
      }));
      columns.forEach((b, c) => b.classList.toggle("on", live.play.includes(first + c)));
      [...$("banks").children].forEach((b, i) => { b.textContent = (live.play.some(p => p != null && p >> 3 === i) ? "▶ " : "") + b.dataset.name; });
      showLooks();
      $("bpm").textContent = live.tempo ? live.bpm.toFixed(1) : "–";
      $("auto").setAttribute("aria-pressed", live.auto);
      $("autoText").textContent = !live.auto ? "Off" : live.next == null ? "On" : live.next === 1 ? "Next in 1 bar" : `Next in ${live.next} bars`;
      $("blackout").setAttribute("aria-pressed", live.black);
      $("blackout").textContent = live.black ? "Lights back" : "Blackout";
      for (const [name, b] of presets) { b.classList.toggle("on", name === live.preset); b.setAttribute("aria-pressed", name === live.preset); }
      for (const [id, show] of fields) if (id in live.fx) show(live.fx[id]);
    }
    // One small square moves along the bar. Nothing on this page flashes.
    const still = matchMedia("(prefers-reduced-motion: reduce)"), dots = [...$("beat").children];
    let lit = -1;
    setInterval(() => {
      const beat = online && live && live.tempo && !still.matches ? Math.floor((now() - liveAt) / 60000 * live.bpm) % 4 : -1;
      if (beat === lit) return;
      lit = beat;
      dots.forEach((d, i) => d.classList.toggle("on", i === beat));
    }, 40);

    takeCode();
    connect();
    })();
    """#
}
