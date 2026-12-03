(() => {
  // 16-bit Pixel Art Goblin-World Stage + Global Pixel Particle FX Engine
  // Battery-friendly: auto-pauses when document is hidden; overlay FX loop stops at 0 particles.

  const PALETTE = {
    mint: "#5EEAD4",
    mintBright: "#CCFBF1",
    gold: "#FBBF24",
    goldBright: "#FEF08A",
    coral: "#FB7185",
    lavender: "#C4B5FD",
    sky: "#93C5FD",
    white: "#FFFDF7",
  };

  // Tiny crisp pixel bitmaps (5x5 / 5x6) drawn as 1x1 logical pixels
  const BITMAP_STAR = [
    "..1..",
    "..1..",
    "11111",
    "..1..",
    "..1..",
  ];
  const BITMAP_NOTE = [
    "..111",
    "..1.1",
    "..1..",
    "111..",
    "111..",
  ];
  const BITMAP_HEART = [
    ".1.1.",
    "11111",
    "11111",
    ".111.",
    "..1..",
  ];

  function drawBitmap(ctx, bmp, x, y, scale, color) {
    ctx.fillStyle = color;
    const rx = Math.round(x);
    const ry = Math.round(y);
    for (let r = 0; r < bmp.length; r++) {
      const row = bmp[r];
      for (let c = 0; c < row.length; c++) {
        if (row[c] === "1") {
          ctx.fillRect(rx + c * scale, ry + r * scale, scale, scale);
        }
      }
    }
  }

  function drawPixelRing(ctx, cx, cy, radius, thickness, color) {
    ctx.fillStyle = color;
    const steps = Math.max(16, Math.round(radius * 2.4));
    for (let i = 0; i < steps; i++) {
      const a = (i / steps) * Math.PI * 2;
      const px = Math.round(cx + Math.cos(a) * radius);
      const py = Math.round(cy + Math.sin(a) * radius);
      ctx.fillRect(px, py, thickness, thickness);
    }
  }

  // =========================================================================
  // 1. Global Button Click / Connect Pixel Particle Overlay (window.PixelFX)
  // =========================================================================
  class PixelFXOverlay {
    constructor() {
      this.canvas = document.createElement("canvas");
      this.canvas.id = "pixel-fx-overlay";
      Object.assign(this.canvas.style, {
        position: "fixed",
        inset: "0",
        width: "100vw",
        height: "100vh",
        pointerEvents: "none",
        zIndex: "9999",
        imageRendering: "pixelated",
      });
      document.body.appendChild(this.canvas);
      this.ctx = this.canvas.getContext("2d");
      this.scale = 3; // Each logical pixel = 3x3 CSS pixels for chunky crisp retro look
      this.particles = [];
      this.rings = [];
      this.rafId = null;
      this.lastTime = 0;

      this.resize();
      window.addEventListener("resize", () => this.resize());
      this.bindGlobalClicks();
    }

    resize() {
      this.w = Math.max(1, Math.ceil(window.innerWidth / this.scale));
      this.h = Math.max(1, Math.ceil(window.innerHeight / this.scale));
      this.canvas.width = this.w;
      this.canvas.height = this.h;
      this.ctx.imageSmoothingEnabled = false;
    }

    bindGlobalClicks() {
      document.addEventListener(
        "pointerdown",
        (ev) => {
          const btn = ev.target.closest("button, .seg-tab, .choice-btn, .chip, .icon-btn, .listen-btn");
          if (!btn || btn.disabled) return;
          const isMajor =
            btn.classList.contains("btn-primary") ||
            btn.classList.contains("listen-btn") ||
            btn.classList.contains("primary") ||
            btn.id === "toggle-stream-btn" ||
            btn.id === "copy-url-btn";
          this.burst(ev.clientX, ev.clientY, isMajor ? "major" : "tap");
        },
        { passive: true }
      );
    }

    burst(clientX, clientY, style = "tap") {
      if (document.hidden) return;
      const x = clientX / this.scale;
      const y = clientY / this.scale;

      const colors =
        style === "connect"
          ? [PALETTE.mint, PALETTE.gold, PALETTE.lavender, PALETTE.coral, PALETTE.white]
          : style === "major"
          ? [PALETTE.gold, PALETTE.mint, PALETTE.goldBright, PALETTE.white]
          : [PALETTE.mint, PALETTE.gold, PALETTE.lavender, PALETTE.mintBright];

      const count = style === "connect" ? 42 : style === "major" ? 22 : 13;

      for (let i = 0; i < count; i++) {
        const angle = (Math.PI * 2 * i) / count + (Math.random() - 0.5) * 0.45;
        const speed =
          style === "connect"
            ? 24 + Math.random() * 58
            : style === "major"
            ? 18 + Math.random() * 38
            : 12 + Math.random() * 26;
        const kindRand = Math.random();
        const kind =
          style === "connect" && kindRand < 0.22
            ? "note"
            : kindRand < 0.34
            ? "star"
            : "px";
        this.particles.push({
          x,
          y,
          vx: Math.cos(angle) * speed,
          vy: Math.sin(angle) * speed - (style === "connect" ? 16 : 8),
          gravity: style === "connect" ? 42 : 34,
          life: 0,
          maxLife: 0.36 + Math.random() * (style === "connect" ? 0.52 : 0.28),
          size: kind === "px" ? (Math.random() < 0.55 ? 2 : 1) : 1,
          color: colors[i % colors.length],
          kind,
        });
      }

      if (style === "major" || style === "connect") {
        this.rings.push({
          x,
          y,
          r: 2,
          maxR: style === "connect" ? 36 : 16,
          life: 0,
          maxLife: style === "connect" ? 0.48 : 0.28,
          color: style === "connect" ? PALETTE.mint : PALETTE.gold,
        });
        if (style === "connect") {
          this.rings.push({
            x,
            y,
            r: 1,
            maxR: 24,
            life: 0,
            maxLife: 0.38,
            color: PALETTE.gold,
          });
        }
      }

      this.ensureRunning();
    }

    celebrateElement(el) {
      if (!el) return;
      const rect = el.getBoundingClientRect();
      this.burst(rect.left + rect.width * 0.5, rect.top + rect.height * 0.5, "connect");
    }

    ensureRunning() {
      if (this.rafId !== null) return;
      this.lastTime = performance.now();
      const tick = (now) => {
        if (document.hidden) {
          this.particles.length = 0;
          this.rings.length = 0;
          this.ctx.clearRect(0, 0, this.w, this.h);
          this.rafId = null;
          return;
        }
        const dt = Math.min(0.05, (now - this.lastTime) / 1000);
        this.lastTime = now;
        this.updateAndDraw(dt);
        if (this.particles.length > 0 || this.rings.length > 0) {
          this.rafId = requestAnimationFrame(tick);
        } else {
          this.ctx.clearRect(0, 0, this.w, this.h);
          this.rafId = null;
        }
      };
      this.rafId = requestAnimationFrame(tick);
    }

    updateAndDraw(dt) {
      const ctx = this.ctx;
      ctx.clearRect(0, 0, this.w, this.h);

      // Rings
      for (let i = this.rings.length - 1; i >= 0; i--) {
        const ring = this.rings[i];
        ring.life += dt;
        if (ring.life >= ring.maxLife) {
          this.rings.splice(i, 1);
          continue;
        }
        const p = ring.life / ring.maxLife;
        const r = ring.r + (ring.maxR - ring.r) * (1 - (1 - p) * (1 - p));
        ctx.globalAlpha = Math.max(0, 1 - p);
        drawPixelRing(ctx, ring.x, ring.y, r, 1, ring.color);
      }

      // Particles
      for (let i = this.particles.length - 1; i >= 0; i--) {
        const p = this.particles[i];
        p.life += dt;
        if (p.life >= p.maxLife) {
          this.particles.splice(i, 1);
          continue;
        }
        p.vy += p.gravity * dt;
        p.vx *= 0.96;
        p.x += p.vx * dt;
        p.y += p.vy * dt;

        const alpha = 1 - p.life / p.maxLife;
        // Blink near end like classic 16-bit sprites
        if (alpha < 0.25 && Math.floor(p.life * 30) % 2 === 0) continue;
        ctx.globalAlpha = Math.min(1, alpha * 1.3);

        if (p.kind === "star") {
          drawBitmap(ctx, BITMAP_STAR, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "note") {
          drawBitmap(ctx, BITMAP_NOTE, p.x - 2, p.y - 2, 1, p.color);
        } else {
          ctx.fillStyle = p.color;
          ctx.fillRect(Math.round(p.x), Math.round(p.y), p.size, p.size);
        }
      }
      ctx.globalAlpha = 1;
    }
  }

  // =========================================================================
  // 2. Goblin-World Pixel Diorama Canvas (PixelStage)
  // =========================================================================
  class GoblinPixelStage {
    constructor(canvas, options = {}) {
      this.canvas = canvas;
      this.ctx = canvas.getContext("2d");
      this.w = options.width || 384;
      this.h = options.height || 180;
      this.canvas.width = this.w;
      this.canvas.height = this.h;
      this.ctx.imageSmoothingEnabled = false;

      // Assets
      this.images = {};
      const assetList = [
        ["bg", "/static/pixel/goblin_bg.png"],
        ["idle", "/static/pixel/char_idle.png"],
        ["walk", "/static/pixel/char_walk.png"],
        ["dance", "/static/pixel/char_dance.png"],
        ["cheer", "/static/pixel/char_cheer.png"],
      ];
      for (const [key, src] of assetList) {
        const img = new Image();
        img.src = src;
        this.images[key] = img;
      }

      // Live audio / connection state
      this.connected = false;
      this.playing = false;
      this.audioLevel = 0;
      this.smoothedLevel = 0;
      this.eqBars = new Array(16).fill(0);

      // Character state
      this.charX = this.w * 0.42;
      this.charTargetX = this.w * 0.64;
      this.charDir = 1; // 1 = right, -1 = left
      this.charMode = "walk"; // "idle" | "walk" | "dance" | "cheer"
      this.modeTimer = 2.4;
      this.jumpOffset = 0;
      this.jumpVel = 0;
      this.cheerTimer = 0;
      this.walkPhase = 0;

      // Ambient wisps (도깨비불) + twinkling stars
      this.wisps = [
        { bx: 58, by: 78, phase: 0.2, speed: 1.1, col: PALETTE.mint, glow: "rgba(94,234,212,0.22)" },
        { bx: 124, by: 62, phase: 1.8, speed: 0.9, col: PALETTE.gold, glow: "rgba(251,191,36,0.20)" },
        { bx: 256, by: 68, phase: 3.1, speed: 1.25, col: PALETTE.mint, glow: "rgba(94,234,212,0.22)" },
        { bx: 326, by: 82, phase: 4.5, speed: 0.95, col: PALETTE.gold, glow: "rgba(251,191,36,0.20)" },
        { bx: 192, by: 50, phase: 2.4, speed: 0.75, col: PALETTE.lavender, glow: "rgba(196,181,253,0.18)" },
      ];
      this.stars = Array.from({ length: 18 }, (_, i) => ({
        x: ((i * 53 + 17) % (this.w - 16)) + 8,
        y: ((i * 29 + 7) % 54) + 5,
        phase: i * 0.9,
      }));

      // Local stage particles (music notes, sparkles, magic rings)
      this.particles = [];
      this.rings = [];
      this.noteCooldown = 0;

      // Timing (capped ~24fps active / ~12fps idle for ultra-low CPU)
      this.time = 0;
      this.lastFrame = performance.now();
      this.rafId = null;

      this.canvas.style.cursor = "pointer";
      this.canvas.addEventListener("pointerdown", (ev) => this.handleTap(ev));
      document.addEventListener("visibilitychange", () => {
        if (document.hidden) {
          this.stop();
        } else {
          this.start();
        }
      });

      this.start();
    }

    setState({ connected, playing, level }) {
      if (typeof connected === "boolean") this.connected = connected;
      if (typeof playing === "boolean") this.playing = playing;
      if (typeof level === "number") this.audioLevel = Math.max(0, Math.min(1, level));
    }

    handleTap(ev) {
      const rect = this.canvas.getBoundingClientRect();
      const lx = ((ev.clientX - rect.left) / rect.width) * this.w;
      const ly = ((ev.clientY - rect.top) / rect.height) * this.h;

      // Make character jump & cheer, or walk toward tap if tapped far away
      if (Math.abs(lx - this.charX) < 42) {
        this.triggerJumpCheer(false);
      } else {
        this.charTargetX = Math.max(36, Math.min(this.w - 36, lx));
        this.charDir = this.charTargetX >= this.charX ? 1 : -1;
        this.charMode = "walk";
        this.modeTimer = 3.2;
        this.spawnSparkles(lx, Math.min(this.h - 28, ly), 10, false);
      }
    }

    triggerJumpCheer(isCelebration = false) {
      this.jumpVel = isCelebration ? 115 : 88;
      this.cheerTimer = isCelebration ? 1.5 : 0.85;
      const groundY = this.h - 32;
      this.spawnSparkles(this.charX, groundY - 24, isCelebration ? 34 : 16, isCelebration);
      if (isCelebration) {
        this.rings.push({ x: this.charX, y: groundY - 22, r: 4, maxR: 62, life: 0, maxLife: 0.65, color: PALETTE.mint });
        this.rings.push({ x: this.charX, y: groundY - 22, r: 2, maxR: 44, life: 0, maxLife: 0.52, color: PALETTE.gold });
        this.rings.push({ x: this.charX, y: groundY - 22, r: 1, maxR: 28, life: 0, maxLife: 0.40, color: PALETTE.lavender });
      }
    }

    celebrate() {
      this.triggerJumpCheer(true);
      if (window.PixelFX) {
        window.PixelFX.celebrateElement(this.canvas);
      }
    }

    spawnSparkles(x, y, count, includeNotes) {
      const cols = [PALETTE.mint, PALETTE.gold, PALETTE.lavender, PALETTE.coral, PALETTE.white];
      for (let i = 0; i < count; i++) {
        const a = (Math.PI * 2 * i) / count + (Math.random() - 0.5) * 0.4;
        const sp = 20 + Math.random() * (includeNotes ? 66 : 36);
        const r = Math.random();
        const kind = includeNotes && r < 0.28 ? "note" : r < 0.45 ? "star" : r < 0.55 ? "heart" : "px";
        this.particles.push({
          x,
          y,
          vx: Math.cos(a) * sp,
          vy: Math.sin(a) * sp - 24,
          gravity: kind === "note" || kind === "heart" ? -12 : 48,
          life: 0,
          maxLife: 0.6 + Math.random() * 0.65,
          color: cols[i % cols.length],
          kind,
          size: Math.random() < 0.5 ? 2 : 1,
        });
      }
    }

    spawnMusicNote() {
      const groundY = this.h - 32;
      const cols = [PALETTE.mint, PALETTE.gold, PALETTE.lavender, PALETTE.coral];
      this.particles.push({
        x: this.charX + (Math.random() - 0.5) * 20,
        y: groundY - 46 - Math.random() * 8,
        vx: (Math.random() - 0.5) * 14,
        vy: -18 - Math.random() * 14,
        gravity: -4,
        life: 0,
        maxLife: 1.15 + Math.random() * 0.45,
        color: cols[Math.floor(Math.random() * cols.length)],
        kind: Math.random() < 0.72 ? "note" : "star",
        size: 1,
      });
    }

    start() {
      if (this.rafId !== null || document.hidden) return;
      this.lastFrame = performance.now();
      const loop = (now) => {
        if (document.hidden) {
          this.rafId = null;
          return;
        }
        const elapsed = now - this.lastFrame;
        const hasFx = this.particles.length > 0 || this.rings.length > 0 || this.jumpOffset > 0 || this.playing;
        const minInterval = hasFx ? 40 : 80; // ~25fps active, ~12fps calm
        if (elapsed >= minInterval) {
          const dt = Math.min(0.1, elapsed / 1000);
          this.lastFrame = now;
          this.update(dt);
          this.draw();
        }
        this.rafId = requestAnimationFrame(loop);
      };
      this.rafId = requestAnimationFrame(loop);
    }

    stop() {
      if (this.rafId !== null) {
        cancelAnimationFrame(this.rafId);
        this.rafId = null;
      }
    }

    update(dt) {
      this.time += dt;
      const activeAudio = this.playing && (this.audioLevel > 0.025 || this.connected);
      const targetLvl = this.playing ? Math.max(this.audioLevel, this.connected ? 0.14 : 0) : 0;
      this.smoothedLevel += (targetLvl - this.smoothedLevel) * Math.min(1, dt * 8);

      // Update pixel EQ bars
      for (let i = 0; i < this.eqBars.length; i++) {
        const wave = Math.abs(Math.sin(this.time * (3.2 + i * 0.45) + i * 0.7));
        const targetBar = activeAudio ? Math.min(1, this.smoothedLevel * (0.65 + wave * 0.95)) : 0;
        this.eqBars[i] += (targetBar - this.eqBars[i]) * Math.min(1, dt * 10);
      }

      // Jump physics
      if (this.jumpOffset > 0 || this.jumpVel !== 0) {
        this.jumpOffset += this.jumpVel * dt;
        this.jumpVel -= 290 * dt;
        if (this.jumpOffset <= 0) {
          this.jumpOffset = 0;
          this.jumpVel = 0;
        }
      }

      if (this.cheerTimer > 0) {
        this.cheerTimer = Math.max(0, this.cheerTimer - dt);
      }

      // Autonomous Goblin Girl movement
      this.modeTimer -= dt;
      if (this.cheerTimer <= 0) {
        if (this.charMode === "walk") {
          const speed = activeAudio ? 34 : 24;
          const dx = this.charTargetX - this.charX;
          if (Math.abs(dx) < 3) {
            this.charX = this.charTargetX;
            this.charMode = activeAudio ? "dance" : "idle";
            this.modeTimer = activeAudio ? 3.0 + Math.random() * 2.5 : 1.8 + Math.random() * 2.2;
          } else {
            this.charDir = dx > 0 ? 1 : -1;
            this.charX += this.charDir * speed * dt;
            this.walkPhase += dt * (activeAudio ? 7.5 : 5.5);
          }
        } else {
          if (activeAudio && this.charMode === "idle") {
            this.charMode = "dance";
          } else if (!activeAudio && this.charMode === "dance") {
            this.charMode = "idle";
          }
          if (this.modeTimer <= 0) {
            // Pick a new scenic point along the grass path
            let nextX = 48 + Math.random() * (this.w - 96);
            if (Math.abs(nextX - this.charX) < 55) {
              nextX = this.charX > this.w * 0.5 ? 64 + Math.random() * 90 : this.w - 64 - Math.random() * 90;
            }
            this.charTargetX = nextX;
            this.charDir = nextX >= this.charX ? 1 : -1;
            this.charMode = "walk";
            this.modeTimer = 6.0;
          }
        }
      }

      // Floating musical notes when streaming!
      if (activeAudio) {
        this.noteCooldown -= dt;
        const rate = Math.max(0.28, 0.88 - this.smoothedLevel * 0.55);
        if (this.noteCooldown <= 0) {
          this.noteCooldown = rate;
          this.spawnMusicNote();
        }
      }

      // Update rings
      for (let i = this.rings.length - 1; i >= 0; i--) {
        const ring = this.rings[i];
        ring.life += dt;
        if (ring.life >= ring.maxLife) this.rings.splice(i, 1);
      }

      // Update particles
      for (let i = this.particles.length - 1; i >= 0; i--) {
        const p = this.particles[i];
        p.life += dt;
        if (p.life >= p.maxLife) {
          this.particles.splice(i, 1);
          continue;
        }
        p.vy += p.gravity * dt;
        p.x += p.vx * dt;
        p.y += p.vy * dt;
      }
    }

    draw() {
      const ctx = this.ctx;
      ctx.imageSmoothingEnabled = false;

      // 1. Background image (cropped neatly from bottom so grass & stone path sit cleanly at bottom!)
      const bg = this.images.bg;
      if (bg && bg.complete && bg.naturalWidth > 0) {
        const srcH = bg.naturalHeight;
        const srcW = bg.naturalWidth;
        // Map full width, align bottom edge so grass path is always visible
        const drawH = Math.round((this.w / srcW) * srcH);
        const offsetY = this.h - drawH;
        ctx.drawImage(bg, 0, 0, srcW, srcH, 0, offsetY, this.w, drawH);
      } else {
        ctx.fillStyle = "#12152a";
        ctx.fillRect(0, 0, this.w, this.h);
      }

      // 2. Twinkling pixel stars
      for (const s of this.stars) {
        const tw = Math.sin(this.time * 2.4 + s.phase);
        if (tw > 0.35) {
          ctx.fillStyle = tw > 0.8 ? PALETTE.goldBright : PALETTE.white;
          ctx.fillRect(s.x, s.y, 1, 1);
          if (tw > 0.85) {
            ctx.fillStyle = "rgba(255,253,247,0.5)";
            ctx.fillRect(s.x - 1, s.y, 1, 1);
            ctx.fillRect(s.x + 1, s.y, 1, 1);
            ctx.fillRect(s.x, s.y - 1, 1, 1);
            ctx.fillRect(s.x, s.y + 1, 1, 1);
          }
        }
      }

      // 3. Subtle pixel equalizer behind grass horizon when music plays
      const groundY = this.h - 26;
      const barW = 4;
      const gap = 3;
      const totalEqW = this.eqBars.length * (barW + gap) - gap;
      const eqStartX = Math.round((this.w - totalEqW) / 2);
      for (let i = 0; i < this.eqBars.length; i++) {
        const val = this.eqBars[i];
        if (val < 0.04) continue;
        const segs = Math.max(1, Math.min(8, Math.round(val * 8)));
        const bx = eqStartX + i * (barW + gap);
        for (let s = 0; s < segs; s++) {
          const by = groundY - 4 - s * 3;
          ctx.fillStyle = s >= 6 ? PALETTE.gold : s >= 3 ? PALETTE.mint : "rgba(94,234,212,0.55)";
          ctx.fillRect(bx, by, barW, 2);
        }
      }

      // 4. Floating spirit wisps (도깨비불)
      for (const w of this.wisps) {
        const wx = Math.round(w.bx + Math.sin(this.time * w.speed + w.phase) * 9);
        const wy = Math.round(w.by + Math.cos(this.time * (w.speed * 1.3) + w.phase) * 5 - (this.playing ? this.smoothedLevel * 4 : 0));
        ctx.fillStyle = w.glow;
        ctx.fillRect(wx - 3, wy - 3, 7, 7);
        ctx.fillStyle = w.col;
        ctx.fillRect(wx - 1, wy - 2, 3, 4);
        ctx.fillRect(wx, wy - 4, 1, 2);
        ctx.fillStyle = PALETTE.white;
        ctx.fillRect(wx, wy - 1, 1, 2);
      }

      // 5. Magic celebration rings behind character
      for (const ring of this.rings) {
        const p = ring.life / ring.maxLife;
        const r = ring.r + (ring.maxR - ring.r) * (1 - (1 - p) * (1 - p));
        ctx.globalAlpha = Math.max(0, 1 - p);
        drawPixelRing(ctx, ring.x, ring.y, r, 2, ring.color);
      }
      ctx.globalAlpha = 1;

      // 6. Goblin-world Girl Character Sprite
      let spriteKey = "idle";
      let bobY = 0;
      if (this.cheerTimer > 0) {
        spriteKey = "cheer";
      } else if (this.charMode === "walk") {
        const step = Math.floor(this.walkPhase) % 2;
        spriteKey = step === 0 ? "walk" : "idle";
        bobY = step === 0 ? -1 : 0;
      } else if (this.charMode === "dance") {
        const beat = Math.floor(this.time * (4.2 + this.smoothedLevel * 3)) % 2;
        spriteKey = beat === 0 ? "dance" : "idle";
        bobY = beat === 0 ? -2 : 0;
      } else {
        // Gentle breathing bob
        bobY = Math.floor(this.time * 2) % 2 === 0 ? 0 : -1;
      }

      const sprite = this.images[spriteKey] || this.images.idle;
      const drawSize = 60;
      const cx = Math.round(this.charX);
      const footY = this.h - 21; // Right on top of the lush green grass path!

      // Soft pixel shadow under boots
      const shadowScale = Math.max(0.45, 1 - this.jumpOffset / 45);
      const sw = Math.round(22 * shadowScale);
      ctx.fillStyle = "rgba(8, 10, 20, 0.48)";
      ctx.fillRect(cx - Math.round(sw / 2), footY - 2, sw, 3);

      if (sprite && sprite.complete && sprite.naturalWidth > 0) {
        const drawY = Math.round(footY - drawSize + 2 + bobY - this.jumpOffset);
        ctx.save();
        if (this.charDir < 0 && spriteKey !== "dance" && spriteKey !== "cheer") {
          ctx.translate(cx, 0);
          ctx.scale(-1, 1);
          ctx.drawImage(sprite, -Math.round(drawSize / 2), drawY, drawSize, drawSize);
        } else {
          ctx.drawImage(sprite, cx - Math.round(drawSize / 2), drawY, drawSize, drawSize);
        }
        ctx.restore();
      }

      // 7. Foreground sparkles, hearts, musical notes
      for (const p of this.particles) {
        const alpha = 1 - p.life / p.maxLife;
        if (alpha < 0.22 && Math.floor(p.life * 26) % 2 === 0) continue;
        ctx.globalAlpha = Math.min(1, alpha * 1.25);
        if (p.kind === "note") {
          drawBitmap(ctx, BITMAP_NOTE, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "star") {
          drawBitmap(ctx, BITMAP_STAR, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "heart") {
          drawBitmap(ctx, BITMAP_HEART, p.x - 2, p.y - 2, 1, PALETTE.coral);
        } else {
          ctx.fillStyle = p.color;
          ctx.fillRect(Math.round(p.x), Math.round(p.y), p.size, p.size);
        }
      }
      ctx.globalAlpha = 1;
    }
  }

  // Expose globally once DOM is ready
  function initPixelFX() {
    if (!window.PixelFX) {
      window.PixelFX = new PixelFXOverlay();
    }
    window.GoblinPixelStage = GoblinPixelStage;
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initPixelFX);
  } else {
    initPixelFX();
  }
})();
