(() => {
  const $ = (id) => document.getElementById(id);

  let ws = null;
  let muted = false;
  let draggingVol = false;

  function send(msg) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(msg));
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
    $("receiver-url").value = s.receiver_url;
    $("lan-ip-pill").textContent = `${s.lan_ip}:${s.port}`;
    $("format-summary").textContent = `${s.sample_rate / 1000} kHz · ${s.frame_ms}ms · ${s.codec.toUpperCase()}`;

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

  $("device-select").addEventListener("change", (e) => {
    send({ type: "device", index: Number(e.target.value) });
  });

  $("refresh-dev-btn").addEventListener("click", () => {
    loadDevices(Number($("device-select").value));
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
