(() => {
  const $ = (id) => document.getElementById(id);

  const HEADER_SIZE = 16;
  const MAGIC = 0xAC;
  const PKT_OPUS = 0x01;
  const PKT_PCM = 0x02;

  const BUFFER_TARGETS_SEC = {
    game: 0.010,
    auto: 0.025,
    music: 0.070,
  };

  let ws = null;
  let audioCtx = null;
  let gainNode = null;
  let mediaDest = null;
  let opusDecoder = null;
  let opusReady = false;

  let playbackEngine = "ws"; // "ws" | "http"
  let listening = false;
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

  const wsAudioSink = $("ws-audio-sink");
  const httpAudio = $("http-audio");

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
        try {
          gainNode.disconnect();
        } catch {}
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

    const buf = audioCtx.createBuffer(channels.length, len, frameRate);
    for (let ch = 0; ch < channels.length; ch++) {
      buf.copyToChannel(channels[ch], ch);
    }

    const now = audioCtx.currentTime;
    const target = BUFFER_TARGETS_SEC[latencyMode] || 0.030;

    // Resync smoothly on underrun or excessive drift
    if (nextPlayTime < now - 0.005) {
      nextPlayTime = now + target;
    } else if (nextPlayTime - now > target + 0.08) {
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

    const view = new DataView(arrayBuffer);
    const magic = view.getUint8(0);
    if (magic !== MAGIC) return;

    const pktType = view.getUint8(1);
    const seq = view.getUint32(2, true);
    const payloadLen = view.getUint16(14, true);
    const payloadEnd = HEADER_SIZE + payloadLen;
    if (arrayBuffer.byteLength < payloadEnd) return;

    const isGap = lastSeq !== null && seq > lastSeq + 1;
    lastSeq = seq;
    packetCount++;

    if (pktType === PKT_OPUS) {
      if (!opusReady || !opusDecoder) return;

      // In-band piggyback FEC recovery on packet gap
      if (isGap && arrayBuffer.byteLength >= payloadEnd + 3) {
        const hasFec = view.getUint8(payloadEnd);
        const fecLen = view.getUint16(payloadEnd + 1, true);
        if (hasFec === 1 && arrayBuffer.byteLength >= payloadEnd + 3 + fecLen) {
          try {
            const fecBytes = new Uint8Array(arrayBuffer, payloadEnd + 3, fecLen);
            const rec = opusDecoder.decodeFrame(fecBytes);
            if (rec?.channelData?.length) {
              scheduleChannels(rec.channelData, rec.sampleRate || sampleRate);
              fecCount++;
            }
          } catch {}
        }
      }

      try {
        const opusBytes = new Uint8Array(arrayBuffer, HEADER_SIZE, payloadLen);
        const decoded = opusDecoder.decodeFrame(opusBytes);
        if (decoded?.channelData?.length) {
          scheduleChannels(decoded.channelData, decoded.sampleRate || sampleRate);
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
      scheduleChannels([left, right], sampleRate);
    }

    if (packetCount % 5 === 0) {
      $("stat-pkts").textContent = String(packetCount);
      $("stat-fec").textContent = String(fecCount);
    }
  }

  function updateCodecUi(newCodec, newBitrate) {
    codec = newCodec;
    if (newBitrate) bitrate = newBitrate;
    if (playbackEngine === "http" && listening) {
      const supportsHls = Boolean(httpAudio?.canPlayType("application/vnd.apple.mpegurl"));
      $("codec-pill").textContent = supportsHls ? "HLS AAC 256k" : "HTTP AAC 256k";
    } else {
      $("codec-pill").textContent = newCodec === "pcm" ? "LOSSLESS PCM" : `OPUS ${Math.round((bitrate || 128000) / 1000)}k`;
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

  function updateNowPlaying(np) {
    currentNowPlaying = np || null;
    if (np) {
      $("np-title").textContent = np.title || "제목 없음";
      $("np-artist").textContent = `${np.artist || ""}${np.playing ? " · 재생 중" : " · 일시정지"}`;
    } else {
      $("np-title").textContent = "재생 중인 미디어 없음";
      $("np-artist").textContent = "-";
    }
    if (listening) {
      updateMediaSession(currentNowPlaying, true);
    }
  }

  function updatePcVolume(vol, muted) {
    pcMuted = Boolean(muted);
    $("pc-mute-btn").textContent = pcMuted ? "🔇" : "🔊";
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
      $("conn-status").textContent = "PC와 연결됨";
      $("listen-btn").disabled = false;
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
      } else if (msg.type === "pong" && msg.ts) {
        lastRttMs = Math.round(performance.now() - msg.ts);
        $("stat-rtt").textContent = `${lastRttMs}ms`;
      } else if (msg.type === "settings_updated") {
        updateCodecUi(msg.codec, msg.bitrate);
      } else if (msg.type === "latency_mode_updated") {
        updateLatencyUi(msg.latency_mode);
      } else if (msg.type === "volume_updated") {
        updatePcVolume(msg.volume, msg.muted);
      } else if (msg.type === "now_playing") {
        updateNowPlaying(msg.now_playing);
      }
    };

    ws.onclose = () => {
      $("conn-status").textContent = "재연결 중...";
      setTimeout(connectWs, 1500);
    };
  }

  // Heartbeat RTT ping every 2s
  setInterval(() => {
    if (ws && ws.readyState === WebSocket.OPEN) {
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
      $("codec-pill").textContent = supportsHls ? "HLS AAC 256k" : "HTTP AAC 256k";
      $("stat-buf").textContent = supportsHls ? "iOS HLS" : "HTTP";
    } else {
      await ensureAudioStarted();
      listening = true;
      send({ type: "listen", enabled: true });
      $("conn-status").textContent = "PC와 연결됨 (초저지연)";
      updateCodecUi(codec, bitrate);
    }
    $("listen-btn").classList.add("playing");
    $("listen-btn").querySelector(".btn-icon").textContent = "■";
    $("listen-label").textContent = "수신 중 (탭하여 정지)";
    updateMediaSession(currentNowPlaying, true);
  }

  function stopListening() {
    listening = false;
    send({ type: "listen", enabled: false });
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
    $("listen-btn").querySelector(".btn-icon").textContent = "▶";
    $("listen-label").textContent = "탭하여 PC 오디오 듣기";
    $("stat-buf").textContent = "-";
    updateCodecUi(codec, bitrate);
    updateMediaSession(currentNowPlaying, false);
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

  connectWs();
})();
