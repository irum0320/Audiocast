(() => {
  const $ = (id) => document.getElementById(id);

  let ws = null;
  let muted = false;
  let draggingVol = false;
  let qrMode = "lan";
  let lastQrSignature = "";
  let latestState = null;
  let audioApps = [];
  let prevClientCount = 0;
  let prevStreaming = null;
  let stage = null;
  const meterPeak = { l: 0, r: 0, lHold: 0, rHold: 0 };
  const meterSmooth = { l: 0, r: 0 };

  function updateVuChannel(ch, raw) {
    // Balanced Hi-Fi VU ballistics: crisp musical attack + smooth controlled decay (lively yet zero harsh flicker!)
    const clamped = Math.max(0, Math.min(1, raw || 0));
    const targetPct = clamped > 0.002 ? Math.min(100, Math.pow(clamped, 0.50) * 108) : 0;
    const prev = meterSmooth[ch];
    const coeff = targetPct > prev ? 0.58 : 0.22;
    const smooth = prev + (targetPct - prev) * coeff;
    meterSmooth[ch] = smooth < 0.6 ? 0 : smooth;
    const pct = Math.round(meterSmooth[ch]);

    const fillEl = $("meter-" + ch);
    const peakEl = $("meter-peak-" + ch);
    const chEl = $("meter-ch-" + ch);

    if (fillEl) fillEl.style.setProperty("--lvl", `${pct}%`);

    const holdKey = ch + "Hold";
    if (pct >= meterPeak[ch]) {
      meterPeak[ch] = pct;
      meterPeak[holdKey] = 10;
    } else if (meterPeak[holdKey] > 0) {
      meterPeak[holdKey] -= 1;
    } else {
      meterPeak[ch] = Math.max(pct, meterPeak[ch] - 2.0);
    }

    const peakRound = Math.round(meterPeak[ch]);
    if (peakEl) {
      peakEl.style.setProperty("--peak", `${peakRound}%`);
      peakEl.classList.toggle("visible", peakRound > 6 && peakRound > pct + 2);
      peakEl.classList.toggle("hot", peakRound >= 84);
    }
    if (chEl) {
      chEl.classList.toggle("active", pct > 4 && pct < 84);
      chEl.classList.toggle("hot", pct >= 84);
    }
  }

  const SVG_VOL_ON = `<svg width="16" height="16" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="2" y="6" width="3" height="4"/><rect x="5" y="4" width="2" height="8"/><rect x="7" y="2" width="2" height="12"/><rect x="11" y="5" width="2" height="6"/><rect x="13" y="3" width="1" height="10"/></svg>`;
  const SVG_VOL_OFF = `<svg width="16" height="16" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="2" y="6" width="3" height="4"/><rect x="5" y="4" width="2" height="8"/><rect x="7" y="2" width="2" height="12"/><rect x="10" y="5" width="2" height="2"/><rect x="12" y="7" width="2" height="2"/><rect x="14" y="5" width="1" height="2"/><rect x="10" y="9" width="2" height="2"/><rect x="14" y="9" width="1" height="2"/></svg>`;
  const SVG_MEDIA_PLAY = `<svg width="14" height="14" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="4" y="2" width="2" height="12"/><rect x="6" y="3" width="2" height="10"/><rect x="8" y="5" width="2" height="6"/><rect x="10" y="6" width="2" height="4"/><rect x="12" y="7" width="1" height="2"/></svg>`;
  const SVG_MEDIA_PAUSE = `<svg width="14" height="14" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="3" y="2" width="4" height="12"/><rect x="9" y="2" width="4" height="12"/></svg>`;

  function initStage() {
    const canvas = $("goblin-stage");
    if (canvas && window.GoblinPixelStage) {
      stage = new window.GoblinPixelStage(canvas, { width: 420, height: 196 });
    }
    const brandEl = document.querySelector(".brand");
    if (brandEl) {
      brandEl.addEventListener("click", () => {
        if (stage) stage.celebrate();
        else if (window.PixelFX) window.PixelFX.triggerEdgeCascade("connect");
      });
    }
    const fxBtn = $("fx-test-btn");
    if (fxBtn) {
      fxBtn.addEventListener("click", () => {
        if (stage) stage.celebrate();
        else if (window.PixelFX) window.PixelFX.triggerEdgeCascade("connect");
      });
    }
    const fxOffBtn = $("fx-off-btn");
    if (fxOffBtn) {
      fxOffBtn.addEventListener("click", () => {
        if (window.PixelFX) window.PixelFX.triggerDisconnect();
      });
    }
    const charBtns = document.querySelectorAll("#char-switcher .char-btn");
    if (charBtns.length) {
      const activeId = stage ? stage.getCharacter() : "2";
      charBtns.forEach((btn) => {
        btn.classList.toggle("active", btn.dataset.char === activeId);
        btn.addEventListener("click", () => {
          const id = btn.dataset.char;
          if (stage) stage.setCharacter(id);
          charBtns.forEach((b) => b.classList.toggle("active", b.dataset.char === id));
        });
      });
    }
    const bgBtns = document.querySelectorAll("#bg-switcher .bg-btn");
    if (bgBtns.length) {
      const activeBg = stage ? stage.getBackground() : "1";
      bgBtns.forEach((btn) => {
        btn.classList.toggle("active", btn.dataset.bg === activeBg);
        btn.addEventListener("click", () => {
          const id = btn.dataset.bg;
          if (stage) stage.setBackground(id);
          bgBtns.forEach((b) => b.classList.toggle("active", b.dataset.bg === id));
        });
      });
    }
  }

  function tunnelStatusText(s) {
    if (!s.tunnel_available) return "cloudflared 미설치";
    if (!s.tunnel_enabled) return "외부 터널 꺼짐";
    const st = s.tunnel_status || "";
    if (st.startsWith("rate_limited:")) {
      return `Cloudflare 요청 제한(429) · ${st.split(":")[1]}초 후 재시도`;
    }
    if (st.startsWith("retrying:")) return `터널 재연결 중 (${st.split(":")[1]}초 후)`;
    if (st.startsWith("error")) return `터널 오류: ${st}`;
    return "외부망 터널 주소 생성 중...";
  }

  function updateQrSection(s) {
    if (!s) return;
    let url = s.receiver_url;
    let tag = "같은 Wi-Fi";
    let qrAvailable = true;
    if (qrMode === "tailscale") {
      tag = "Tailscale";
      url = s.tailscale_url || "Tailscale 미실행";
      qrAvailable = !!s.tailscale_url;
    } else if (qrMode === "public") {
      tag = "외부망 터널";
      url = s.public_url || tunnelStatusText(s);
      qrAvailable = !!s.public_url;
    }
    $("conn-mode-tag").textContent = tag;
    $("receiver-url").value = url;
    $("qr-img").style.visibility = qrAvailable ? "visible" : "hidden";

    const sig = `${qrMode}|${s.lan_ip}|${s.tailscale_ip || ""}|${s.public_base_url || ""}`;
    if (qrAvailable && sig !== lastQrSignature) {
      lastQrSignature = sig;
      $("qr-img").src = `/api/qr.svg?mode=${qrMode}&t=${Date.now()}`;
    }
  }

  function send(msg) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(msg));
    }
  }

  async function loadApps(selectedExe) {
    try {
      const res = await fetch("/api/apps");
      const data = await res.json();
      audioApps = data.apps || [];
      const sel = $("app-select");
      if (!sel) return;
      sel.innerHTML = "";
      if (!audioApps.length) {
        const opt = document.createElement("option");
        opt.value = "";
        opt.textContent = "소리 재생 중인 앱이 없습니다";
        sel.appendChild(opt);
        return;
      }
      for (const app of audioApps) {
        const opt = document.createElement("option");
        opt.value = app.exe;
        opt.dataset.name = app.name;
        opt.textContent = `${app.name} (${app.exe})${app.active ? " · 재생 중" : ""}`;
        if (selectedExe && app.exe.toLowerCase() === selectedExe.toLowerCase()) {
          opt.selected = true;
        }
        sel.appendChild(opt);
      }
    } catch (e) {
      console.error("Failed to load audio apps", e);
    }
  }

  async function loadDevices(selectedIdx) {
    try {
      const res = await fetch("/api/devices");
      const data = await res.json();
      const sel = $("device-select");
      sel.innerHTML = "";
      for (const dev of data.devices) {
        const opt = document.createElement("option");
        opt.value = dev.index;
        const cleanName = dev.name.replace(" [Loopback]", "");
        opt.textContent = `${cleanName} (${dev.sample_rate / 1000} kHz)${dev.is_default ? " · 기본" : ""}`;
        if (selectedIdx === dev.index) opt.selected = true;
        sel.appendChild(opt);
      }
    } catch (e) {
      console.error("Failed to load devices", e);
    }
  }

  function renderState(s) {
    latestState = s;
    updateQrSection(s);

    const kbps = Math.round(s.actual_kbps || 0);
    const srKhz = (s.sample_rate / 1000).toFixed(s.sample_rate % 1000 === 0 ? 0 : 1);
    const bitStr = s.bit_depth ? `${s.bit_depth}-bit` : "16-bit";
    const fmtText = `${srKhz} kHz · ${bitStr} · ${s.codec.toUpperCase()}`;

    $("lan-ip-pill").textContent = s.tailscale_ip ? `${s.lan_ip} · ${s.tailscale_ip}` : `${s.lan_ip}:${s.port}`;
    $("format-summary").textContent = fmtText;
    $("stage-format-tag").textContent = fmtText;
    $("bitrate-badge").textContent = `${kbps} kbps`;

    const autoBtn = $("autostart-btn");
    if (autoBtn) {
      const autoOn = Boolean(s.autostart);
      autoBtn.textContent = autoOn ? "자동실행 켜짐" : "자동실행 꺼짐";
      autoBtn.dataset.autostart = String(autoOn);
      autoBtn.classList.toggle("active", autoOn);
    }

    const streamDot = $("stream-dot");
    const streamBadge = $("stream-badge");
    const toggleBtn = $("toggle-stream-btn");
    if (s.streaming) {
      streamDot.className = "status-dot live";
      streamBadge.textContent = "송출 중";
      toggleBtn.textContent = "일시정지";
    } else {
      streamDot.className = "status-dot paused";
      streamBadge.textContent = "일시정지됨";
      toggleBtn.textContent = "송출 재개";
    }
    toggleBtn.dataset.streaming = String(s.streaming);

    const clientCount = s.clients.length;
    $("client-badge").textContent = `수신기 ${clientCount}대`;

    // Celebrate with full-screen edge prism cascade when a receiver connects or streaming resumes!
    const stageFrame = $("stage-frame");
    if (stageFrame) {
      stageFrame.classList.toggle("live", Boolean(s.streaming && clientCount > 0));
    }
    if (stage) {
      const avgLvl = Math.max(s.levels?.[0] || 0, s.levels?.[1] || 0);
      const activePlay = Boolean(s.streaming && (avgLvl > 0.02 || s.now_playing?.playing || clientCount > 0));
      stage.setState({
        connected: clientCount > 0,
        playing: activePlay,
        level: avgLvl,
      });
      if (clientCount > prevClientCount || (prevStreaming === false && s.streaming === true)) {
        stage.celebrate();
      } else if (clientCount < prevClientCount || (prevStreaming === true && s.streaming === false)) {
        if (window.PixelFX) window.PixelFX.triggerDisconnect();
      }
    }
    prevClientCount = clientCount;
    prevStreaming = s.streaming;

    // Retro Hi-Fi Neon VU Meters with Peak-Hold LEDs
    updateVuChannel("l", s.levels?.[0] || 0);
    updateVuChannel("r", s.levels?.[1] || 0);

    // Codec & Bitrate
    document.querySelectorAll("#codec-group .choice-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.codec === s.codec);
    });
    $("bitrate-section").classList.toggle("hidden", s.codec !== "opus");
    document.querySelectorAll("#bitrate-group .seg-tab").forEach((btn) => {
      btn.classList.toggle("active", Number(btn.dataset.br) === s.bitrate);
    });

    // Latency mode
    document.querySelectorAll("#latency-group .choice-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.mode === s.latency_mode);
    });

    // Volume
    muted = Boolean(s.muted);
    const muteBtn = $("mute-btn");
    muteBtn.innerHTML = muted ? SVG_VOL_OFF : SVG_VOL_ON;
    muteBtn.classList.toggle("muted", muted);
    if (!draggingVol) {
      const pct = Math.round((s.volume ?? 1) * 100);
      $("vol-slider").value = pct;
      $("vol-slider").style.setProperty("--val", `${pct}%`);
      $("vol-label").textContent = `${pct}%`;
    }

    // Now playing & distinct Play ▶ vs Pause ⏸ icon
    const mediaPlayBtn = $("media-play-btn");
    const isMediaPlaying = Boolean(s.now_playing && s.now_playing.playing);
    if (mediaPlayBtn) {
      mediaPlayBtn.innerHTML = isMediaPlaying ? SVG_MEDIA_PAUSE : SVG_MEDIA_PLAY;
      mediaPlayBtn.classList.toggle("playing", isMediaPlaying);
      mediaPlayBtn.title = isMediaPlaying ? "일시정지" : "재생";
      mediaPlayBtn.setAttribute("aria-label", isMediaPlaying ? "일시정지" : "재생");
    }
    if (s.now_playing) {
      const title = s.now_playing.title || "제목 없음";
      const artist = s.now_playing.artist || "";
      $("np-title").textContent = title;
      $("np-artist").textContent = `${artist}${s.now_playing.playing ? " · 재생 중" : " · 일시정지"}`;
      $("stage-now-playing").textContent = artist ? `${title} — ${artist}` : title;
    } else {
      $("np-title").textContent = "재생 중인 미디어 없음";
      $("np-artist").textContent = "대기 중";
      $("stage-now-playing").textContent = clientCount > 0 ? `수신기 ${clientCount}대 연결됨 · 캐릭터를 눌러보세요` : "대기 중 · 캐릭터를 눌러보세요";
    }

    // Connected receivers
    const list = $("clients-list");
    if (!s.clients.length) {
      list.innerHTML = `<p class="empty-msg">연결된 기기가 없습니다.</p>`;
    } else {
      list.innerHTML = s.clients
        .map(
          (c) => `
          <div class="client-item">
            <span class="client-left"><span class="status-dot ${c.listening ? "live" : ""}"></span><span class="mono">${c.ip}</span></span>
            <span class="meta-mono">${c.listening ? "수신 중" : "대기"}${c.rtt_ms != null ? ` · ${c.rtt_ms}ms` : ""}</span>
          </div>`
        )
        .join("");
    }

    // Audio source (Process Loopback)
    const src = s.audio_source || { mode: "all", exe: null, name: null };
    const srcLabel =
      src.mode === "include"
        ? `${src.name || src.exe || "앱"}만`
        : src.mode === "exclude"
        ? `${src.name || src.exe || "앱"} 제외`
        : "PC 전체";
    $("stage-source-tag").textContent = srcLabel;

    document.querySelectorAll("#source-mode-group .seg-tab").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.srcmode === src.mode);
    });
    const appRow = $("app-select-row");
    if (appRow) {
      appRow.classList.toggle("hidden", src.mode === "all");
      if (src.mode !== "all") {
        const sel = $("app-select");
        if (sel.options.length === 0) {
          loadApps(src.exe);
        } else if (src.exe && sel.value !== src.exe) {
          sel.value = src.exe;
        }
      }
    }

    // Sync selected device
    const sel = $("device-select");
    if (sel.options.length === 0 && s.device?.index != null) {
      loadDevices(s.device.index);
    } else if (s.device?.index != null && Number(sel.value) !== s.device.index) {
      sel.value = String(s.device.index);
    }
  }

  function connectWs() {
    const proto = location.protocol === "https:" ? "wss" : "ws";
    ws = new WebSocket(`${proto}://${location.host}/ws/dashboard`);
    ws.onmessage = (ev) => {
      const msg = JSON.parse(ev.data);
      if (msg.type === "telemetry" && msg.state) {
        renderState(msg.state);
      }
    };
    ws.onclose = () => {
      setTimeout(connectWs, 1500);
    };
  }

  document.querySelectorAll("#qr-mode-group .seg-tab").forEach((btn) => {
    btn.addEventListener("click", () => {
      qrMode = btn.dataset.qrmode;
      document.querySelectorAll("#qr-mode-group .seg-tab").forEach((b) => {
        b.classList.toggle("active", b.dataset.qrmode === qrMode);
      });
      if (qrMode === "public" && latestState && !latestState.tunnel_enabled && latestState.tunnel_available) {
        send({ type: "tunnel", enabled: true });
      }
      updateQrSection(latestState);
    });
  });

  $("copy-url-btn").addEventListener("click", async () => {
    const val = $("receiver-url").value;
    try {
      await navigator.clipboard.writeText(val);
      $("copy-url-btn").textContent = "복사됨";
      setTimeout(() => ($("copy-url-btn").textContent = "복사"), 1400);
    } catch {
      $("receiver-url").select();
      document.execCommand("copy");
    }
  });

  $("toggle-stream-btn").addEventListener("click", () => {
    const currently = $("toggle-stream-btn").dataset.streaming === "true";
    send({ type: "streaming", enabled: !currently });
  });

  if ($("autostart-btn")) {
    $("autostart-btn").addEventListener("click", () => {
      const currently = $("autostart-btn").dataset.autostart === "true";
      send({ type: "autostart", enabled: !currently });
    });
  }

  $("device-select").addEventListener("change", (e) => {
    send({ type: "device", index: Number(e.target.value) });
  });

  $("refresh-dev-btn").addEventListener("click", () => {
    loadDevices(Number($("device-select").value));
  });

  function applySelectedAudioSource(mode) {
    if (mode === "all") {
      send({ type: "audio_source", mode: "all" });
      return;
    }
    const sel = $("app-select");
    const opt = sel?.selectedOptions?.[0];
    if (opt && opt.value) {
      send({ type: "audio_source", mode, exe: opt.value, name: opt.dataset.name || opt.value });
    }
  }

  document.querySelectorAll("#source-mode-group .seg-tab").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const mode = btn.dataset.srcmode;
      document.querySelectorAll("#source-mode-group .seg-tab").forEach((b) => {
        b.classList.toggle("active", b.dataset.srcmode === mode);
      });
      $("app-select-row").classList.toggle("hidden", mode === "all");
      if (mode === "all") {
        send({ type: "audio_source", mode: "all" });
      } else {
        await loadApps(latestState?.audio_source?.exe);
        applySelectedAudioSource(mode);
      }
    });
  });

  $("app-select")?.addEventListener("change", () => {
    const activeBtn = document.querySelector("#source-mode-group .seg-tab.active");
    const mode = activeBtn ? activeBtn.dataset.srcmode : "include";
    applySelectedAudioSource(mode);
  });

  $("refresh-app-btn")?.addEventListener("click", () => {
    loadApps(latestState?.audio_source?.exe);
  });

  document.querySelectorAll("#codec-group .choice-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "settings", codec: btn.dataset.codec });
    });
  });

  document.querySelectorAll("#bitrate-group .seg-tab").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "settings", codec: "opus", bitrate: Number(btn.dataset.br) });
    });
  });

  document.querySelectorAll("#latency-group .choice-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "latency_mode", mode: btn.dataset.mode });
    });
  });

  document.querySelectorAll("[data-media]").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "media_control", action: btn.dataset.media });
    });
  });

  $("mute-btn").addEventListener("click", () => {
    send({ type: "volume", muted: !muted });
  });

  $("vol-slider").addEventListener("input", (e) => {
    draggingVol = true;
    e.target.style.setProperty("--val", `${e.target.value}%`);
    $("vol-label").textContent = `${e.target.value}%`;
  });
  $("vol-slider").addEventListener("change", (e) => {
    draggingVol = false;
    send({ type: "volume", level: Number(e.target.value) / 100 });
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initStage);
  } else {
    initStage();
  }
  loadDevices(null);
  connectWs();
})();
