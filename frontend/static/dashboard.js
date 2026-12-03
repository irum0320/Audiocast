(() => {
  const $ = (id) => document.getElementById(id);

  let ws = null;
  let muted = false;
  let draggingVol = false;
  let qrMode = "lan";
  let lastQrSignature = "";
  let latestState = null;
  let audioApps = [];

  function tunnelStatusText(s) {
    if (!s.tunnel_available) return "cloudflared 미설치";
    if (!s.tunnel_enabled) return "외부 터널 꺼짐";
    const st = s.tunnel_status || "";
    if (st.startsWith("rate_limited:")) {
      return `Cloudflare 요청 제한(429) — ${st.split(":")[1]}초 후 자동 재시도 중...`;
    }
    if (st.startsWith("retrying:")) return `터널 재연결 중... (${st.split(":")[1]}초 후)`;
    if (st.startsWith("error")) return `터널 오류: ${st}`;
    return "외부망 터널 주소 생성 중... (3~8초)";
  }

  function updateQrSection(s) {
    if (!s) return;
    let url = s.receiver_url;
    let tag = "같은 Wi-Fi";
    let qrAvailable = true;
    if (qrMode === "tailscale") {
      tag = "Tailscale 가상망";
      url = s.tailscale_url || "Tailscale 미실행 (Tailscale을 켜주세요)";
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
        opt.textContent = "소리 재생 중인 앱이 없습니다 (앱에서 재생 후 ↻)";
        sel.appendChild(opt);
        return;
      }
      for (const app of audioApps) {
        const opt = document.createElement("option");
        opt.value = app.exe;
        opt.dataset.name = app.name;
        opt.textContent = `${app.active ? "● " : ""}${app.name} (${app.exe})`;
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
        opt.textContent = `${dev.is_default ? "★ " : ""}${dev.name} (${dev.sample_rate}Hz, ${dev.channels}ch)`;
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
    $("lan-ip-pill").textContent = s.tailscale_ip ? `${s.lan_ip} · TS ${s.tailscale_ip}` : `${s.lan_ip}:${s.port}`;
    $("format-summary").textContent = `${srKhz} kHz · ${bitStr} · ${s.codec.toUpperCase()} · ${kbps} kbps`;
    $("bitrate-badge").textContent = `${kbps} kbps`;

    const autoBtn = $("autostart-btn");
    if (autoBtn) {
      const autoOn = Boolean(s.autostart);
      autoBtn.textContent = autoOn ? "자동실행 켜짐" : "자동실행 꺼짐";
      autoBtn.dataset.autostart = String(autoOn);
      autoBtn.className = autoOn ? "btn btn-primary" : "btn btn-secondary";
    }

    const streamBadge = $("stream-badge");
    const toggleBtn = $("toggle-stream-btn");
    if (s.streaming) {
      streamBadge.textContent = "● 송출 중";
      streamBadge.className = "pill pill-live";
      toggleBtn.textContent = "일시정지";
    } else {
      streamBadge.textContent = "❚❚ 일시정지됨";
      streamBadge.className = "pill pill-paused";
      toggleBtn.textContent = "송출 재개";
    }
    toggleBtn.dataset.streaming = String(s.streaming);

    $("client-badge").textContent = `수신기 ${s.clients.length}대`;

    // Meters
    const lPct = Math.min(100, Math.round((s.levels?.[0] || 0) * 100));
    const rPct = Math.min(100, Math.round((s.levels?.[1] || 0) * 100));
    $("meter-l").style.width = `${lPct}%`;
    $("meter-r").style.width = `${rPct}%`;

    // Codec & Bitrate
    document.querySelectorAll("#codec-group .seg-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.codec === s.codec);
    });
    $("bitrate-section").classList.toggle("hidden", s.codec !== "opus");
    document.querySelectorAll("#bitrate-group .chip").forEach((btn) => {
      btn.classList.toggle("active", Number(btn.dataset.br) === s.bitrate);
    });

    // Latency mode
    document.querySelectorAll("#latency-group .seg-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.mode === s.latency_mode);
    });

    // Volume
    muted = Boolean(s.muted);
    $("mute-btn").textContent = muted ? "🔇" : "🔊";
    if (!draggingVol) {
      const pct = Math.round((s.volume ?? 1) * 100);
      $("vol-slider").value = pct;
      $("vol-label").textContent = `${pct}%`;
    }

    // Now playing
    if (s.now_playing) {
      $("np-title").textContent = s.now_playing.title || "제목 없음";
      $("np-artist").textContent =
        `${s.now_playing.artist || ""}${s.now_playing.playing ? " · 재생 중" : " · 일시정지"}`;
    } else {
      $("np-title").textContent = "재생 중인 미디어 없음";
      $("np-artist").textContent = "Windows 미디어 세션 연동 대기";
    }

    // Connected receivers
    const list = $("clients-list");
    if (!s.clients.length) {
      list.innerHTML = `<p class="empty-msg">아직 연결된 수신기가 없습니다.</p>`;
    } else {
      list.innerHTML = s.clients
        .map(
          (c) => `
          <div class="client-item">
            <span>📱 ${c.ip} (${c.id})</span>
            <span class="mono-pill">${c.listening ? "수신 중" : "대기"}${c.rtt_ms != null ? ` · ${c.rtt_ms}ms` : ""}</span>
          </div>`
        )
        .join("");
    }

    // Audio source (Process Loopback)
    const src = s.audio_source || { mode: "all", exe: null, name: null };
    document.querySelectorAll("#source-mode-group .seg-btn").forEach((btn) => {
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

    // Sync selected device if needed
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

  document.querySelectorAll("#qr-mode-group .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      qrMode = btn.dataset.qrmode;
      document.querySelectorAll("#qr-mode-group .seg-btn").forEach((b) => {
        b.classList.toggle("active", b.dataset.qrmode === qrMode);
      });
      if (qrMode === "public" && latestState && !latestState.tunnel_enabled && latestState.tunnel_available) {
        send({ type: "tunnel", enabled: true });
      }
      updateQrSection(latestState);
    });
  });

  // Event bindings
  $("copy-url-btn").addEventListener("click", async () => {
    const val = $("receiver-url").value;
    try {
      await navigator.clipboard.writeText(val);
      $("copy-url-btn").textContent = "복사됨!";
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

  document.querySelectorAll("#source-mode-group .seg-btn").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const mode = btn.dataset.srcmode;
      document.querySelectorAll("#source-mode-group .seg-btn").forEach((b) => {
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
    const activeBtn = document.querySelector("#source-mode-group .seg-btn.active");
    const mode = activeBtn ? activeBtn.dataset.srcmode : "include";
    applySelectedAudioSource(mode);
  });

  $("refresh-app-btn")?.addEventListener("click", () => {
    loadApps(latestState?.audio_source?.exe);
  });

  document.querySelectorAll("#codec-group .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "settings", codec: btn.dataset.codec });
    });
  });

  document.querySelectorAll("#bitrate-group .chip").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "settings", codec: "opus", bitrate: Number(btn.dataset.br) });
    });
  });

  document.querySelectorAll("#latency-group .seg-btn").forEach((btn) => {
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
    $("vol-label").textContent = `${e.target.value}%`;
  });
  $("vol-slider").addEventListener("change", (e) => {
    draggingVol = false;
    send({ type: "volume", level: Number(e.target.value) / 100 });
  });

  loadDevices(null);
  connectWs();
})();
