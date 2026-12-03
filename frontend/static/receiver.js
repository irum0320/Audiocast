(() => {
  const $ = (id) => document.getElementById(id);

  const HEADER_SIZE = 16;
  const MAGIC = 0xAC;
  const PKT_OPUS = 0x01;
  const PKT_PCM = 0x02;
  const PKT_PCM24 = 0x03;

  const BUFFER_TARGETS_SEC = {
    game: 0.010,
    auto: 0.025,
    music: 0.070,
  };

  const SVG_PLAY = `<svg width="16" height="16" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="4" y="2" width="2" height="12"/><rect x="6" y="3" width="2" height="10"/><rect x="8" y="5" width="2" height="6"/><rect x="10" y="6" width="2" height="4"/><rect x="12" y="7" width="1" height="2"/></svg>`;
  const SVG_PAUSE = `<svg width="16" height="16" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="3" y="2" width="4" height="12"/><rect x="9" y="2" width="4" height="12"/></svg>`;
  const SVG_STOP = `<svg width="16" height="16" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="3" y="3" width="10" height="10"/></svg>`;
  const SVG_VOL_ON = `<svg width="15" height="15" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="2" y="6" width="3" height="4"/><rect x="5" y="4" width="2" height="8"/><rect x="7" y="2" width="2" height="12"/><rect x="11" y="5" width="2" height="6"/><rect x="13" y="3" width="1" height="10"/></svg>`;
  const SVG_VOL_OFF = `<svg width="15" height="15" viewBox="0 0 16 16" shape-rendering="crispEdges" fill="currentColor"><rect x="2" y="6" width="3" height="4"/><rect x="5" y="4" width="2" height="8"/><rect x="7" y="2" width="2" height="12"/><rect x="10" y="5" width="2" height="2"/><rect x="12" y="7" width="2" height="2"/><rect x="14" y="5" width="1" height="2"/><rect x="10" y="9" width="2" height="2"/><rect x="14" y="9" width="1" height="2"/></svg>`;

  let ws = null;
  let audioCtx = null;
  let gainNode = null;
  let mediaDest = null;
  let opusDecoder = null;
  let opusReady = false;
  let stage = null;

  let playbackEngine = "ws";
  let listening = false;
  let wsConnected = false;
  let latencyMode = "auto";
  let codec = "opus";
  let bitrate = 128000;
  let sampleRate = 48000;
  let pcMuted = false;
  let draggingPcVol = false;
  let currentNowPlaying = null;
  let mediaSessionBound = false;

  let nextPlayTime = 0;
  let lastSeq = null;
  let packetCount = 0;
  let fecCount = 0;
  let lastRttMs = null;
  let bytesSinceRateCheck = 0;
  let lastRateTime = performance.now();
  let liveAudioLevel = 0;

  const wsAudioSink = $("ws-audio-sink");
  const httpAudio = $("http-audio");

  function initStage() {
    const canvas = $("goblin-stage");
    if (canvas && window.GoblinPixelStage) {
      stage = new window.GoblinPixelStage(canvas, { width: 384, height: 196 });
    }
    const headLeft = document.querySelector(".head-left");
    if (headLeft) {
      headLeft.addEventListener("click", () => {
        if (stage) stage.celebrate();
        else if (window.PixelFX) window.PixelFX.triggerEdgeCascade("connect");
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

  function send(msg) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(msg));
    }
  }

  function updateMediaSession(np, active) {
    if (!("mediaSession" in navigator)) return;
    try {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: (np && np.title) ? np.title : "MyAudioCast",
        artist: (np && np.artist) ? np.artist : "PC 오디오 스트리밍 중",
        album: (np && np.album) ? np.album : "",
      });
      navigator.mediaSession.playbackState = active ? "playing" : "paused";
      if (!mediaSessionBound) {
        mediaSessionBound = true;
        navigator.mediaSession.setActionHandler("play", () => send({ type: "media_control", action: "play" }));
        navigator.mediaSession.setActionHandler("pause", () => send({ type: "media_control", action: "pause" }));
        navigator.mediaSession.setActionHandler("previoustrack", () => send({ type: "media_control", action: "prev" }));
        navigator.mediaSession.setActionHandler("nexttrack", () => send({ type: "media_control", action: "next" }));
      }
    } catch {}
  }

  async function ensureAudioStarted() {
    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    if (!audioCtx) {
      audioCtx = new AudioCtx({ sampleRate: 48000, latencyHint: "interactive" });
      gainNode = audioCtx.createGain();
      gainNode.gain.value = Number($("local-vol").value) / 100;
      if (typeof audioCtx.createMediaStreamDestination === "function" && wsAudioSink) {
        mediaDest = audioCtx.createMediaStreamDestination();
        gainNode.connect(mediaDest);
        wsAudioSink.srcObject = mediaDest.stream;
      } else {
        gainNode.connect(audioCtx.destination);
      }
    }
    if (audioCtx.state === "suspended") {
      await audioCtx.resume();
    }
    if (mediaDest && wsAudioSink) {
      try {
        await wsAudioSink.play();
      } catch {
        try { gainNode.disconnect(); } catch {}
        gainNode.connect(audioCtx.destination);
        mediaDest = null;
      }
    }
    if (!opusDecoder && window["opus-decoder"]?.OpusDecoder) {
      const { OpusDecoder } = window["opus-decoder"];
      opusDecoder = new OpusDecoder({ sampleRate: 48000, channels: 2 });
      await opusDecoder.ready;
      opusReady = true;
    }
    nextPlayTime = audioCtx.currentTime + (BUFFER_TARGETS_SEC[latencyMode] || 0.030);
  }

  function scheduleChannels(channels, frameRate) {
    if (!audioCtx || !gainNode || !listening) return;
    const len = channels[0].length;
    if (!len) return;

    // Quick RMS level estimate for the goblin stage visualizer
    let peak = 0;
    const step = Math.max(1, Math.floor(len / 32));
    const ch0 = channels[0];
    for (let i = 0; i < len; i += step) {
      const v = Math.abs(ch0[i]);
      if (v > peak) peak = v;
    }
    liveAudioLevel = Math.min(1, peak * 1.4);
    if (stage) {
      stage.setState({ connected: wsConnected, playing: listening, level: liveAudioLevel });
    }

    const buf = audioCtx.createBuffer(channels.length, len, frameRate);
    for (let ch = 0; ch < channels.length; ch++) {
      buf.copyToChannel(channels[ch], ch);
    }

    const now = audioCtx.currentTime;
    const target = BUFFER_TARGETS_SEC[latencyMode] || 0.030;
    if (nextPlayTime < now - 0.005 || nextPlayTime - now > target + 0.08) {
      nextPlayTime = now + target;
    }

    const src = audioCtx.createBufferSource();
    src.buffer = buf;
    src.connect(gainNode);
    src.start(nextPlayTime);

    nextPlayTime += len / frameRate;
    const bufferedMs = Math.max(0, Math.round((nextPlayTime - audioCtx.currentTime) * 1000));
    $("stat-buf").textContent = `${bufferedMs}ms`;
  }

  function decodeAndPlayPacket(arrayBuffer) {
    if (!listening || !audioCtx) return;
    if (arrayBuffer.byteLength < HEADER_SIZE) return;

    bytesSinceRateCheck += arrayBuffer.byteLength;
    const nowMs = performance.now();
    if (nowMs - lastRateTime >= 1000) {
      const kbps = Math.round((bytesSinceRateCheck * 8) / (nowMs - lastRateTime));
      bytesSinceRateCheck = 0;
      lastRateTime = nowMs;
      $("stat-kbps").textContent = `${kbps}k`;
      $("kbps-pill").textContent = `${kbps} kbps`;
    }

    const view = new DataView(arrayBuffer);
    if (view.getUint8(0) !== MAGIC) return;

    const pktType = view.getUint8(1);
    const seq = view.getUint32(2, true);
    const pktRate = view.getUint32(10, true) || sampleRate;
    const payloadLen = view.getUint16(14, true);
    const payloadEnd = HEADER_SIZE + payloadLen;
    if (arrayBuffer.byteLength < payloadEnd) return;

    const isGap = lastSeq !== null && seq > lastSeq + 1;
    lastSeq = seq;
    packetCount++;

    if (pktType === PKT_OPUS) {
      if (!opusReady || !opusDecoder) return;

      if (isGap && arrayBuffer.byteLength >= payloadEnd + 3) {
        const hasFec = view.getUint8(payloadEnd);
        const fecLen = view.getUint16(payloadEnd + 1, true);
        if (hasFec === 1 && arrayBuffer.byteLength >= payloadEnd + 3 + fecLen) {
          try {
            const fecBytes = new Uint8Array(arrayBuffer, payloadEnd + 3, fecLen);
            const rec = opusDecoder.decodeFrame(fecBytes);
            if (rec?.channelData?.length) {
              scheduleChannels(rec.channelData, rec.sampleRate || pktRate);
              fecCount++;
            }
          } catch {}
        }
      }

      try {
        const opusBytes = new Uint8Array(arrayBuffer, HEADER_SIZE, payloadLen);
        const decoded = opusDecoder.decodeFrame(opusBytes);
        if (decoded?.channelData?.length) {
          scheduleChannels(decoded.channelData, decoded.sampleRate || pktRate);
        }
      } catch (e) {
        console.warn("Opus decode error", e);
      }
    } else if (pktType === PKT_PCM) {
      const byteSlice = arrayBuffer.slice(HEADER_SIZE, payloadEnd);
      const i16 = new Int16Array(byteSlice);
      const frames = Math.floor(i16.length / 2);
      const left = new Float32Array(frames);
      const right = new Float32Array(frames);
      for (let i = 0; i < frames; i++) {
        left[i] = i16[i * 2] / 32768.0;
        right[i] = i16[i * 2 + 1] / 32768.0;
      }
      scheduleChannels([left, right], pktRate);
    } else if (pktType === PKT_PCM24) {
      // 24-bit signed little-endian stereo (6 bytes per stereo frame)
      const u8 = new Uint8Array(arrayBuffer, HEADER_SIZE, payloadLen);
      const frames = Math.floor(payloadLen / 6);
      const left = new Float32Array(frames);
      const right = new Float32Array(frames);
      for (let i = 0; i < frames; i++) {
        const o = i * 6;
        let l = u8[o] | (u8[o + 1] << 8) | (u8[o + 2] << 16);
        if (l & 0x800000) l |= ~0xffffff;
        let r = u8[o + 3] | (u8[o + 4] << 8) | (u8[o + 5] << 16);
        if (r & 0x800000) r |= ~0xffffff;
        left[i] = l / 8388608.0;
        right[i] = r / 8388608.0;
      }
      scheduleChannels([left, right], pktRate);
    }

    if (packetCount % 5 === 0) {
      $("stat-fec").textContent = String(fecCount);
    }
  }

  function updateCodecUi(newCodec, newBitrate) {
    codec = newCodec;
    if (newBitrate) bitrate = newBitrate;
    if (playbackEngine === "http" && listening) {
      const supportsHls = Boolean(httpAudio?.canPlayType("application/vnd.apple.mpegurl"));
      $("codec-pill").textContent = supportsHls ? "HLS AAC" : "HTTP AAC";
    } else if (newCodec === "pcm24") {
      $("codec-pill").textContent = `24-BIT ${Math.round(sampleRate / 1000)}K`;
    } else if (newCodec === "pcm") {
      $("codec-pill").textContent = "PCM 16-BIT";
    } else {
      $("codec-pill").textContent = `OPUS ${Math.round((bitrate || 128000) / 1000)}K`;
    }

    document.querySelectorAll("#codec-seg .seg-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.codec === newCodec);
    });
    $("br-row").classList.toggle("hidden", newCodec !== "opus");
    if (bitrate) {
      document.querySelectorAll("#br-row .chip").forEach((b) => {
        b.classList.toggle("active", Number(b.dataset.br) === bitrate);
      });
    }
  }

  function updateLatencyUi(mode) {
    latencyMode = mode;
    document.querySelectorAll("#lat-seg .seg-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.mode === mode);
    });
  }

  function updateAudioSourceUi(src) {
    if (!src) return;
    const pill = $("source-pill");
    if (!pill) return;
    if (src.mode === "include") {
      pill.textContent = `${src.name || src.exe || "앱"}만`;
    } else if (src.mode === "exclude") {
      pill.textContent = `${src.name || src.exe || "앱"} 제외`;
    } else {
      pill.textContent = "PC 전체";
    }
  }

  function updateNowPlaying(np) {
    currentNowPlaying = np || null;
    const isMediaPlaying = Boolean(np && np.playing);
    const playBtn = $("media-play-btn");
    if (playBtn) {
      playBtn.innerHTML = isMediaPlaying ? SVG_PAUSE : SVG_PLAY;
      playBtn.classList.toggle("is-playing", isMediaPlaying);
      playBtn.setAttribute("aria-label", isMediaPlaying ? "일시정지" : "재생");
    }
    if (np) {
      $("np-title").textContent = np.title || "제목 없음";
      $("np-artist").textContent = `${np.artist || ""}${np.playing ? " · 재생 중" : " · 일시정지"}`;
    } else {
      $("np-title").textContent = "재생 중인 미디어 없음";
      $("np-artist").textContent = "캐릭터를 탭해보세요";
    }
    if (listening) {
      updateMediaSession(currentNowPlaying, true);
    }
  }

  function updatePcVolume(vol, muted) {
    pcMuted = Boolean(muted);
    const btn = $("pc-mute-btn");
    btn.innerHTML = pcMuted ? SVG_VOL_OFF : SVG_VOL_ON;
    btn.classList.toggle("muted", pcMuted);
    if (!draggingPcVol && vol != null) {
      const pct = Math.round(vol * 100);
      $("pc-vol").value = pct;
      $("pc-vol-val").textContent = `${pct}%`;
    }
  }

  function connectWs() {
    const proto = location.protocol === "https:" ? "wss" : "ws";
    ws = new WebSocket(`${proto}://${location.host}/ws/receiver`);
    ws.binaryType = "arraybuffer";

    ws.onopen = () => {
      const wasDisconnected = !wsConnected;
      wsConnected = true;
      $("conn-dot").classList.add("connected");
      $("conn-status").textContent = "PC와 연결됨";
      $("listen-btn").disabled = false;
      if (stage) {
        stage.setState({ connected: true, playing: listening, level: liveAudioLevel });
        if (wasDisconnected) stage.celebrate();
      }
      if (listening && playbackEngine === "ws") {
        send({ type: "listen", enabled: true });
      }
    };

    ws.onmessage = (ev) => {
      if (ev.data instanceof ArrayBuffer) {
        decodeAndPlayPacket(ev.data);
        return;
      }
      const msg = JSON.parse(ev.data);
      if (msg.type === "welcome") {
        sampleRate = msg.sample_rate || 48000;
        updateCodecUi(msg.codec, msg.bitrate);
        updateLatencyUi(msg.latency_mode || "auto");
        updatePcVolume(msg.volume, msg.muted);
        updateNowPlaying(msg.now_playing);
        updateAudioSourceUi(msg.audio_source);
      } else if (msg.type === "pong" && msg.ts) {
        lastRttMs = Math.round(performance.now() - msg.ts);
        $("stat-rtt").textContent = `${lastRttMs}ms`;
      } else if (msg.type === "settings_updated") {
        if (msg.sample_rate) sampleRate = msg.sample_rate;
        updateCodecUi(msg.codec, msg.bitrate);
      } else if (msg.type === "latency_mode_updated") {
        updateLatencyUi(msg.latency_mode);
      } else if (msg.type === "volume_updated") {
        updatePcVolume(msg.volume, msg.muted);
      } else if (msg.type === "now_playing") {
        updateNowPlaying(msg.now_playing);
      } else if (msg.type === "audio_source_updated") {
        updateAudioSourceUi(msg.audio_source);
      }
    };

    ws.onclose = () => {
      const wasConn = wsConnected;
      wsConnected = false;
      $("conn-dot").classList.remove("connected");
      $("conn-status").textContent = "재연결 중...";
      if (stage) stage.setState({ connected: false, playing: false, level: 0 });
      if (wasConn && window.PixelFX) window.PixelFX.triggerDisconnect();
      setTimeout(connectWs, 1500);
    };
  }

  setInterval(() => {
    if (ws && ws.readyState === WebSocket.OPEN && !document.hidden) {
      send({ type: "ping", ts: performance.now(), rtt_ms: lastRttMs });
    }
  }, 2000);

  if (httpAudio) {
    httpAudio.addEventListener("error", () => {
      if (listening && playbackEngine === "http") {
        $("conn-status").textContent = "HLS/AAC 스트림 오류 — 다시 시도해 주세요";
        stopListening();
      }
    });
  }

  async function startListening() {
    lastSeq = null;
    bytesSinceRateCheck = 0;
    lastRateTime = performance.now();

    if (playbackEngine === "http") {
      send({ type: "listen", enabled: false });
      const supportsHls = Boolean(httpAudio.canPlayType("application/vnd.apple.mpegurl"));
      httpAudio.src = supportsHls ? `/hls/live.m3u8?t=${Date.now()}` : `/stream.aac?t=${Date.now()}`;
      httpAudio.volume = Number($("local-vol").value) / 100;
      httpAudio.load();
      try {
        await httpAudio.play();
      } catch (err) {
        $("conn-status").textContent = `재생 실패: ${err?.message || "다시 탭해 주세요"}`;
        stopListening();
        return;
      }
      listening = true;
      $("conn-status").textContent = supportsHls ? "HLS 백그라운드 스트리밍 중" : "HTTP AAC 스트리밍 중";
      $("stat-buf").textContent = supportsHls ? "HLS" : "HTTP";
      $("kbps-pill").textContent = "256 kbps";
    } else {
      await ensureAudioStarted();
      listening = true;
      send({ type: "listen", enabled: true });
      $("conn-status").textContent = "PC와 연결됨 (초저지연)";
      updateCodecUi(codec, bitrate);
    }

    $("listen-btn").classList.add("playing");
    $("listen-icon").innerHTML = SVG_STOP;
    $("listen-label").textContent = "수신 중 · 탭하여 정지";
    document.querySelector(".stage-card")?.classList.add("live");
    updateMediaSession(currentNowPlaying, true);
    if (stage) {
      stage.setState({ connected: wsConnected, playing: true, level: 0.35 });
      stage.celebrate();
    }
  }

  function stopListening() {
    const wasListening = listening;
    listening = false;
    liveAudioLevel = 0;
    send({ type: "listen", enabled: false });
    if (wasListening && window.PixelFX) window.PixelFX.triggerDisconnect();
    if (wsAudioSink) {
      try { wsAudioSink.pause(); } catch {}
    }
    if (httpAudio) {
      try {
        httpAudio.pause();
        httpAudio.removeAttribute("src");
        httpAudio.load();
      } catch {}
    }
    $("listen-btn").classList.remove("playing");
    document.querySelector(".stage-card")?.classList.remove("live");
    $("listen-icon").innerHTML = SVG_PLAY;
    $("listen-label").textContent = "PC 오디오 듣기";
    $("stat-buf").textContent = "-";
    $("stat-kbps").textContent = "0k";
    $("kbps-pill").textContent = "0 kbps";
    updateCodecUi(codec, bitrate);
    updateMediaSession(currentNowPlaying, false);
    if (stage) {
      stage.setState({ connected: wsConnected, playing: false, level: 0 });
    }
  }

  $("listen-btn").addEventListener("click", async () => {
    if (!listening) {
      await startListening();
    } else {
      stopListening();
    }
  });

  document.querySelectorAll("#engine-seg .seg-btn").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const nextEngine = btn.dataset.engine;
      if (nextEngine === playbackEngine) return;
      playbackEngine = nextEngine;
      document.querySelectorAll("#engine-seg .seg-btn").forEach((b) => {
        b.classList.toggle("active", b.dataset.engine === playbackEngine);
      });
      if (listening) {
        stopListening();
        await startListening();
      }
    });
  });

  $("local-vol").addEventListener("input", (e) => {
    const pct = Number(e.target.value);
    $("local-vol-val").textContent = `${pct}%`;
    if (gainNode) gainNode.gain.value = pct / 100;
    if (httpAudio) httpAudio.volume = pct / 100;
  });

  $("pc-mute-btn").addEventListener("click", () => {
    send({ type: "volume", muted: !pcMuted });
  });

  $("pc-vol").addEventListener("input", (e) => {
    draggingPcVol = true;
    $("pc-vol-val").textContent = `${e.target.value}%`;
  });
  $("pc-vol").addEventListener("change", (e) => {
    draggingPcVol = false;
    send({ type: "volume", level: Number(e.target.value) / 100 });
  });

  document.querySelectorAll("[data-media]").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "media_control", action: btn.dataset.media });
    });
  });

  document.querySelectorAll("#codec-seg .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "settings", codec: btn.dataset.codec });
    });
  });

  document.querySelectorAll("#br-row .chip").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "settings", codec: "opus", bitrate: Number(btn.dataset.br) });
    });
  });

  document.querySelectorAll("#lat-seg .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      send({ type: "latency_mode", mode: btn.dataset.mode });
    });
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initStage);
  } else {
    initStage();
  }
  updatePcVolume(1.0, false);
  connectWs();
})();
