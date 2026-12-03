(() => {
  // 16-bit Pixel Art Goblin-World Stage + Ultra-Prismatic Screen-Edge Cascade FX Engine
  // Battery-friendly: auto-pauses when document is hidden; FX overlay stops RAF completely at 0 active FX.

  const PRISM = [
    "#5EEAD4", // neon mint
    "#38BDF8", // electric cyan
    "#A78BFA", // arcane violet
    "#F472B6", // prism pink
    "#FB7185", // coral
    "#FBBF24", // radiant gold
    "#FEF08A", // starlight yellow
    "#FFFDF7", // pure spark white
  ];

  const PALETTE = {
    mint: "#5EEAD4",
    cyan: "#38BDF8",
    gold: "#FBBF24",
    goldBright: "#FEF08A",
    coral: "#FB7185",
    pink: "#F472B6",
    lavender: "#C4B5FD",
    white: "#FFFDF7",
  };

  const BITMAP_STAR = [
    "..1..",
    "..1..",
    "11111",
    "..1..",
    "..1..",
  ];
  const BITMAP_BIG_STAR = [
    "...1...",
    "...1...",
    ".1.1.1.",
    "1111111",
    ".1.1.1.",
    "...1...",
    "...1...",
  ];
  const BITMAP_DIAMOND = [
    ".1.",
    "111",
    ".1.",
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
    const steps = Math.max(20, Math.round(radius * 2.4));
    for (let i = 0; i < steps; i++) {
      const a = (i / steps) * Math.PI * 2;
      const px = Math.round(cx + Math.cos(a) * radius);
      const py = Math.round(cy + Math.sin(a) * radius);
      ctx.fillRect(px, py, thickness, thickness);
    }
  }

  function drawPixelRectOutline(ctx, x, y, w, h, thick, color) {
    ctx.fillStyle = color;
    const rx = Math.round(x);
    const ry = Math.round(y);
    const rw = Math.round(w);
    const rh = Math.round(h);
    ctx.fillRect(rx, ry, rw, thick);
    ctx.fillRect(rx, ry + rh - thick, rw, thick);
    ctx.fillRect(rx, ry, thick, rh);
    ctx.fillRect(rx + rw - thick, ry, thick, rh);
  }

  // =========================================================================
  // 1. Global Full-Screen Pixel FX Overlay (Edge Cascade + Button Shockwaves)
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
      this.scale = 3; // Chunky crisp 3x3 retro pixels
      this.particles = [];
      this.rings = [];
      this.rectWaves = [];
      this.edgeCascades = [];
      this.rafId = null;
      this.lastTime = 0;
      this.lastHoverSpark = 0;

      this.resize();
      window.addEventListener("resize", () => this.resize());
      this.bindGlobalInteractions();
    }

    resize() {
      this.w = Math.max(1, Math.ceil(window.innerWidth / this.scale));
      this.h = Math.max(1, Math.ceil(window.innerHeight / this.scale));
      this.canvas.width = this.w;
      this.canvas.height = this.h;
      this.ctx.imageSmoothingEnabled = false;
    }

    bindGlobalInteractions() {
      document.addEventListener(
        "pointerdown",
        (ev) => {
          const btn = ev.target.closest(
            "button, .seg-tab, .choice-btn, .chip, .icon-btn, .listen-btn, .seg-btn"
          );
          if (!btn || btn.disabled) return;
          const isMajor =
            btn.classList.contains("btn-primary") ||
            btn.classList.contains("btn-gold") ||
            btn.classList.contains("listen-btn") ||
            btn.classList.contains("primary") ||
            btn.classList.contains("play") ||
            btn.id === "toggle-stream-btn" ||
            btn.id === "copy-url-btn";

          const rect = btn.getBoundingClientRect();
          this.burstButton(ev.clientX, ev.clientY, rect, isMajor ? "major" : "tap");
        },
        { passive: true }
      );

      // Subtle animated micro-sparks when hovering major buttons on desktop
      document.addEventListener(
        "pointerenter",
        (ev) => {
          if (ev.pointerType === "touch") return;
          const now = performance.now();
          if (now - this.lastHoverSpark < 110) return;
          const btn = ev.target?.closest?.(
            "button.btn, button.choice-btn, button.listen-btn, button.t-btn"
          );
          if (!btn || btn.disabled) return;
          this.lastHoverSpark = now;
          const rect = btn.getBoundingClientRect();
          this.spawnHoverGlint(rect);
        },
        true
      );
    }

    spawnHoverGlint(rect) {
      if (document.hidden) return;
      const count = 5;
      for (let i = 0; i < count; i++) {
        const edgeX = rect.left + Math.random() * rect.width;
        const edgeY = rect.top + (Math.random() < 0.5 ? 0 : rect.height);
        this.particles.push({
          x: edgeX / this.scale,
          y: edgeY / this.scale,
          vx: (Math.random() - 0.5) * 16,
          vy: -10 - Math.random() * 14,
          gravity: 16,
          life: 0,
          maxLife: 0.28 + Math.random() * 0.2,
          size: 1,
          color: PRISM[Math.floor(Math.random() * PRISM.length)],
          kind: i === 0 ? "diamond" : "px",
          trail: false,
        });
      }
      this.ensureRunning();
    }

    burstButton(clientX, clientY, rect, style = "tap") {
      if (document.hidden) return;
      this.burst(clientX, clientY, style);

      // Expanding pixel border outline shockwave right from the button's edges!
      if (rect && rect.width > 0) {
        this.rectWaves.push({
          x: rect.left / this.scale,
          y: rect.top / this.scale,
          w: rect.width / this.scale,
          h: rect.height / this.scale,
          life: 0,
          maxLife: style === "major" ? 0.36 : 0.24,
          expand: style === "major" ? 8 : 4,
          color: style === "major" ? PALETTE.gold : PALETTE.mint,
        });
        if (style === "major") {
          this.rectWaves.push({
            x: rect.left / this.scale,
            y: rect.top / this.scale,
            w: rect.width / this.scale,
            h: rect.height / this.scale,
            life: -0.05,
            maxLife: 0.34,
            expand: 12,
            color: PALETTE.mint,
          });
        }
      }
      this.ensureRunning();
    }

    burst(clientX, clientY, style = "tap") {
      if (document.hidden) return;
      const x = clientX / this.scale;
      const y = clientY / this.scale;
      const count = style === "connect" ? 48 : style === "major" ? 26 : 16;

      for (let i = 0; i < count; i++) {
        const angle = (Math.PI * 2 * i) / count + (Math.random() - 0.5) * 0.45;
        const speed =
          style === "connect"
            ? 28 + Math.random() * 72
            : style === "major"
            ? 20 + Math.random() * 44
            : 14 + Math.random() * 30;
        const r = Math.random();
        const kind =
          style === "connect" && r < 0.22
            ? "note"
            : r < 0.28
            ? "star"
            : r < 0.52
            ? "diamond"
            : "px";
        this.particles.push({
          x,
          y,
          vx: Math.cos(angle) * speed,
          vy: Math.sin(angle) * speed - (style === "connect" ? 18 : 10),
          gravity: style === "connect" ? 40 : 34,
          life: 0,
          maxLife: 0.36 + Math.random() * (style === "connect" ? 0.56 : 0.30),
          size: Math.random() < 0.55 ? 2 : 1,
          color: PRISM[i % PRISM.length],
          kind,
          trail: style !== "tap" && i % 3 === 0,
        });
      }

      if (style === "major" || style === "connect") {
        this.rings.push({
          x,
          y,
          r: 2,
          maxR: style === "connect" ? 40 : 18,
          life: 0,
          maxLife: style === "connect" ? 0.48 : 0.28,
          color: style === "connect" ? PALETTE.mint : PALETTE.gold,
        });
      }

      this.ensureRunning();
    }

    // ULTRA-CODE STYLE FULL-SCREEN PERIMETER PRISM CASCADE ("화면 가장자리 촤라락!")
    triggerEdgeCascade(intensity = "connect") {
      if (document.hidden) return;
      const duration = intensity === "connect" ? 1.55 : 1.05;
      this.edgeCascades.push({
        life: 0,
        maxLife: duration,
        emitAccum: 0,
        hitTopCorners: false,
        hitBottomCorners: false,
        hitBottomMerge: false,
        intensity,
      });

      // Immediate top-center prism burst to launch the cascade!
      this.spawnEdgeBurst(this.w * 0.5, 2, 0, 1, 20);
      this.ensureRunning();
    }

    // Map normalized perimeter progress u in [0, 1] along half-perimeter:
    // top-center -> corner (left or right) -> side edge -> bottom corner -> bottom-center
    sampleHalfPerimeter(u, side) {
      const hw = this.w * 0.5;
      const h = this.h;
      const total = hw + h + hw;
      const d = Math.max(0, Math.min(total, u * total));
      if (d <= hw) {
        return {
          x: side > 0 ? hw + d : hw - d,
          y: 1,
          nx: 0,
          ny: 1,
        };
      } else if (d <= hw + h) {
        return {
          x: side > 0 ? this.w - 2 : 1,
          y: d - hw,
          nx: side > 0 ? -1 : 1,
          ny: 0,
        };
      } else {
        const rem = d - (hw + h);
        return {
          x: side > 0 ? this.w - rem : rem,
          y: h - 2,
          nx: 0,
          ny: -1,
        };
      }
    }

    spawnEdgeBurst(x, y, nx, ny, count) {
      for (let i = 0; i < count; i++) {
        // Spray inward from edge with lush angular spread
        const baseAngle = Math.atan2(ny, nx);
        const spread = (Math.random() - 0.5) * 1.9;
        const a = baseAngle + spread;
        const speed = 22 + Math.random() * 68;
        const r = Math.random();
        const kind =
          r < 0.14
            ? "bigstar"
            : r < 0.34
            ? "star"
            : r < 0.52
            ? "note"
            : r < 0.72
            ? "diamond"
            : "px";
        this.particles.push({
          x,
          y,
          vx: Math.cos(a) * speed,
          vy: Math.sin(a) * speed,
          gravity: 14,
          life: 0,
          maxLife: 0.48 + Math.random() * 0.58,
          size: Math.random() < 0.6 ? 2 : 1,
          color: PRISM[Math.floor(Math.random() * PRISM.length)],
          kind,
          trail: Math.random() < 0.45,
        });
      }
      this.rings.push({
        x,
        y,
        r: 2,
        maxR: 22,
        life: 0,
        maxLife: 0.34,
        color: PRISM[Math.floor(Math.random() * PRISM.length)],
      });
    }

    celebrateElement(el) {
      this.triggerEdgeCascade("connect");
      if (!el) return;
      const rect = el.getBoundingClientRect();
      this.burstButton(
        rect.left + rect.width * 0.5,
        rect.top + rect.height * 0.5,
        rect,
        "connect"
      );
    }

    ensureRunning() {
      if (this.rafId !== null) return;
      this.lastTime = performance.now();
      const tick = (now) => {
        if (document.hidden) {
          this.particles.length = 0;
          this.rings.length = 0;
          this.rectWaves.length = 0;
          this.edgeCascades.length = 0;
          this.ctx.clearRect(0, 0, this.w, this.h);
          this.rafId = null;
          return;
        }
        const dt = Math.min(0.05, (now - this.lastTime) / 1000);
        this.lastTime = now;
        this.updateAndDraw(dt);
        if (
          this.particles.length > 0 ||
          this.rings.length > 0 ||
          this.rectWaves.length > 0 ||
          this.edgeCascades.length > 0
        ) {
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

      // 1. ULTRA-CODE PRISMATIC SCREEN-EDGE CASCADE
      for (let i = this.edgeCascades.length - 1; i >= 0; i--) {
        const c = this.edgeCascades[i];
        c.life += dt;
        if (c.life >= c.maxLife) {
          this.edgeCascades.splice(i, 1);
          continue;
        }

        const p = c.life / c.maxLife;
        // Lead sweep finishes racing perimeter at p = 0.68, then prism border shimmers & fades!
        const leadU = Math.min(1, p / 0.68);
        const trailU = Math.max(0, (p - 0.16) / 0.68);
        const fade = p < 0.72 ? 1 : Math.max(0, 1 - (p - 0.72) / 0.28);

        // Corner starburst milestones
        const hw = this.w * 0.5;
        const total = hw + this.h + hw;
        const uTopCorner = hw / total;
        const uBottomCorner = (hw + this.h) / total;

        if (!c.hitTopCorners && leadU >= uTopCorner) {
          c.hitTopCorners = true;
          this.spawnEdgeBurst(2, 2, 1, 1, 18);
          this.spawnEdgeBurst(this.w - 3, 2, -1, 1, 18);
        }
        if (!c.hitBottomCorners && leadU >= uBottomCorner) {
          c.hitBottomCorners = true;
          this.spawnEdgeBurst(2, this.h - 3, 1, -1, 18);
          this.spawnEdgeBurst(this.w - 3, this.h - 3, -1, -1, 18);
        }
        if (!c.hitBottomMerge && leadU >= 0.99) {
          c.hitBottomMerge = true;
          this.spawnEdgeBurst(this.w * 0.5, this.h - 2, 0, -1, 26);
        }

        // Continuous inward pixel sparkle spray from moving wave heads ("촤라락!")
        if (leadU < 1) {
          c.emitAccum += dt * 75;
          while (c.emitAccum >= 1) {
            c.emitAccum -= 1;
            for (const side of [-1, 1]) {
              const pt = this.sampleHalfPerimeter(leadU, side);
              const speed = 18 + Math.random() * 52;
              const spread = (Math.random() - 0.5) * 1.3;
              const baseA = Math.atan2(pt.ny, pt.nx) + spread;
              const r = Math.random();
              this.particles.push({
                x: pt.x,
                y: pt.y,
                vx: Math.cos(baseA) * speed,
                vy: Math.sin(baseA) * speed,
                gravity: 10,
                life: 0,
                maxLife: 0.36 + Math.random() * 0.44,
                size: Math.random() < 0.6 ? 2 : 1,
                color: PRISM[Math.floor((c.life * 28 + Math.random() * 4)) % PRISM.length],
                kind: r < 0.22 ? "star" : r < 0.42 ? "diamond" : r < 0.52 ? "note" : "px",
                trail: Math.random() < 0.4,
              });
            }
          }
        }

        // Draw chunky prismatic glowing pixel border along swept perimeter!
        const steps = 110;
        const colorShift = Math.floor(c.life * 24);
        for (const side of [-1, 1]) {
          for (let s = 0; s <= steps; s++) {
            const u = (s / steps) * leadU;
            if (u < trailU * 0.65) continue;
            const pt = this.sampleHalfPerimeter(u, side);
            const distFromHead = Math.max(0, leadU - u);
            const isHead = distFromHead < 0.045 && leadU < 1;
            const colIdx = (Math.floor(s * 0.35) + colorShift) % PRISM.length;
            const col = isHead ? PALETTE.white : PRISM[colIdx];

            // Outer vivid pixel rim (3px thick)
            ctx.globalAlpha = fade * (isHead ? 1 : 0.88);
            ctx.fillStyle = col;
            ctx.fillRect(Math.round(pt.x) - 1, Math.round(pt.y) - 1, 3, 3);

            // Inner chromatic halo pixel step (ultra-code glow!)
            ctx.globalAlpha = fade * (isHead ? 0.65 : 0.32);
            ctx.fillStyle = PRISM[(colIdx + 1) % PRISM.length];
            ctx.fillRect(
              Math.round(pt.x + pt.nx * 3) - 1,
              Math.round(pt.y + pt.ny * 3) - 1,
              3,
              3
            );
          }

          // Bright 7x7 pixel star flare riding on the wave head!
          if (leadU < 1) {
            const head = this.sampleHalfPerimeter(leadU, side);
            ctx.globalAlpha = 1;
            drawBitmap(ctx, BITMAP_BIG_STAR, head.x - 3, head.y - 3, 1, PALETTE.white);
          }
        }
        ctx.globalAlpha = 1;
      }

      // 2. Expanding Button Pixel Border Shockwaves
      for (let i = this.rectWaves.length - 1; i >= 0; i--) {
        const rw = this.rectWaves[i];
        rw.life += dt;
        if (rw.life < 0) continue;
        if (rw.life >= rw.maxLife) {
          this.rectWaves.splice(i, 1);
          continue;
        }
        const p = rw.life / rw.maxLife;
        const pad = rw.expand * (1 - (1 - p) * (1 - p));
        ctx.globalAlpha = Math.max(0, (1 - p) * 0.9);
        drawPixelRectOutline(
          ctx,
          rw.x - pad,
          rw.y - pad,
          rw.w + pad * 2,
          rw.h + pad * 2,
          1,
          rw.color
        );
      }

      // 3. Expanding Pixel Rings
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

      // 4. Particles (with crisp pixel comet tails)
      for (let i = this.particles.length - 1; i >= 0; i--) {
        const p = this.particles[i];
        p.life += dt;
        if (p.life >= p.maxLife) {
          this.particles.splice(i, 1);
          continue;
        }
        const prevX = p.x;
        const prevY = p.y;
        p.vy += p.gravity * dt;
        p.vx *= 0.955;
        p.vy *= 0.975;
        p.x += p.vx * dt;
        p.y += p.vy * dt;

        const alpha = 1 - p.life / p.maxLife;
        if (alpha < 0.24 && Math.floor(p.life * 32) % 2 === 0) continue;

        if (p.trail) {
          ctx.globalAlpha = alpha * 0.42;
          ctx.fillStyle = p.color;
          ctx.fillRect(Math.round(prevX), Math.round(prevY), 1, 1);
        }

        ctx.globalAlpha = Math.min(1, alpha * 1.35);
        if (p.kind === "bigstar") {
          drawBitmap(ctx, BITMAP_BIG_STAR, p.x - 3, p.y - 3, 1, p.color);
        } else if (p.kind === "star") {
          drawBitmap(ctx, BITMAP_STAR, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "diamond") {
          drawBitmap(ctx, BITMAP_DIAMOND, p.x - 1, p.y - 1, 1, p.color);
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
  // 2. Goblin-World Pixel Diorama Canvas (Zero Cropping! Responsive Aspect!)
  // =========================================================================
  class GoblinPixelStage {
    constructor(canvas, options = {}) {
      this.canvas = canvas;
      this.ctx = canvas.getContext("2d");
      this.logicalHeight = options.height || 196;
      this.w = options.width || 384;
      this.h = this.logicalHeight;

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

      // Live state
      this.connected = false;
      this.playing = false;
      this.audioLevel = 0;
      this.smoothedLevel = 0;
      this.eqBars = new Array(20).fill(0);

      // Character state (stored in normalized 0..1 X so resizing never breaks position!)
      this.charNormX = 0.44;
      this.charTargetNormX = 0.66;
      this.charDir = 1;
      this.charMode = "walk";
      this.modeTimer = 2.4;
      this.jumpOffset = 0;
      this.jumpVel = 0;
      this.cheerTimer = 0;
      this.walkPhase = 0;

      // Ambient wisps (normalized X/Y so they scale seamlessly on wide & mobile screens)
      this.wisps = [
        { bx: 0.14, by: 0.44, phase: 0.2, speed: 1.1, col: PALETTE.mint, glow: "rgba(94,234,212,0.24)" },
        { bx: 0.30, by: 0.35, phase: 1.8, speed: 0.9, col: PALETTE.gold, glow: "rgba(251,191,36,0.22)" },
        { bx: 0.50, by: 0.28, phase: 2.4, speed: 0.8, col: PALETTE.lavender, glow: "rgba(196,181,253,0.20)" },
        { bx: 0.70, by: 0.37, phase: 3.1, speed: 1.25, col: PALETTE.mint, glow: "rgba(94,234,212,0.24)" },
        { bx: 0.86, by: 0.46, phase: 4.5, speed: 0.95, col: PALETTE.gold, glow: "rgba(251,191,36,0.22)" },
      ];
      this.stars = Array.from({ length: 22 }, (_, i) => ({
        nx: ((i * 53 + 11) % 94 + 3) / 100,
        ny: ((i * 29 + 7) % 32 + 4) / 100,
        phase: i * 0.9,
      }));
      // Drifting Wuxia plum-blossom petals (매화 꽃잎)
      this.petals = Array.from({ length: 10 }, (_, i) => ({
        nx: (i * 0.11 + 0.05) % 1,
        ny: (i * 0.17) % 0.85,
        speedX: 0.025 + (i % 3) * 0.012,
        speedY: 0.065 + (i % 4) * 0.016,
        phase: i * 1.1,
      }));

      this.particles = [];
      this.rings = [];
      this.noteCooldown = 0;
      this.time = 0;
      this.lastFrame = performance.now();
      this.rafId = null;

      this.syncCanvasResolution();
      window.addEventListener("resize", () => this.syncCanvasResolution());
      if (typeof ResizeObserver === "function") {
        new ResizeObserver(() => this.syncCanvasResolution()).observe(this.canvas);
      }

      this.canvas.style.cursor = "pointer";
      this.canvas.addEventListener("pointerdown", (ev) => this.handleTap(ev));
      document.addEventListener("visibilitychange", () => {
        if (document.hidden) this.stop();
        else this.start();
      });

      this.start();
    }

    syncCanvasResolution() {
      const rect = this.canvas.getBoundingClientRect();
      if (rect.width < 10 || rect.height < 10) return;
      const aspect = rect.width / rect.height;
      const nextH = this.logicalHeight;
      const nextW = Math.max(220, Math.min(720, Math.round(nextH * aspect)));
      if (this.canvas.width !== nextW || this.canvas.height !== nextH) {
        this.w = nextW;
        this.h = nextH;
        this.canvas.width = nextW;
        this.canvas.height = nextH;
        this.ctx.imageSmoothingEnabled = false;
      }
    }

    setState({ connected, playing, level }) {
      if (typeof connected === "boolean") this.connected = connected;
      if (typeof playing === "boolean") this.playing = playing;
      if (typeof level === "number") this.audioLevel = Math.max(0, Math.min(1, level));
    }

    handleTap(ev) {
      const rect = this.canvas.getBoundingClientRect();
      const nx = Math.max(0.08, Math.min(0.92, (ev.clientX - rect.left) / rect.width));
      const ly = ((ev.clientY - rect.top) / rect.height) * this.h;

      if (Math.abs(nx - this.charNormX) < 0.11) {
        this.triggerJumpCheer(false);
        if (window.PixelFX) {
          window.PixelFX.burst(ev.clientX, ev.clientY, "major");
        }
      } else {
        this.charTargetNormX = nx;
        this.charDir = nx >= this.charNormX ? 1 : -1;
        this.charMode = "walk";
        this.modeTimer = 3.6;
        this.spawnSparkles(nx * this.w, Math.min(this.h - 26, ly), 12, false);
        if (window.PixelFX) {
          window.PixelFX.burst(ev.clientX, ev.clientY, "tap");
        }
      }
    }

    triggerJumpCheer(isCelebration = false) {
      this.jumpVel = isCelebration ? 132 : 98;
      this.cheerTimer = isCelebration ? 1.65 : 0.90;
      const cx = this.charNormX * this.w;
      const groundY = this.h - 28;
      this.spawnSparkles(cx, groundY - 26, isCelebration ? 40 : 18, isCelebration);
      if (isCelebration) {
        this.rings.push({ x: cx, y: groundY - 24, r: 4, maxR: 74, life: 0, maxLife: 0.68, color: PALETTE.mint });
        this.rings.push({ x: cx, y: groundY - 24, r: 2, maxR: 52, life: 0, maxLife: 0.54, color: PALETTE.gold });
        this.rings.push({ x: cx, y: groundY - 24, r: 1, maxR: 34, life: 0, maxLife: 0.42, color: PALETTE.pink });
      }
    }

    celebrate() {
      this.triggerJumpCheer(true);
      if (window.PixelFX) {
        window.PixelFX.celebrateElement(this.canvas);
      }
    }

    spawnSparkles(x, y, count, includeNotes) {
      for (let i = 0; i < count; i++) {
        const a = (Math.PI * 2 * i) / count + (Math.random() - 0.5) * 0.45;
        const sp = 22 + Math.random() * (includeNotes ? 74 : 40);
        const r = Math.random();
        const kind =
          includeNotes && r < 0.28
            ? "note"
            : r < 0.46
            ? "star"
            : r < 0.60
            ? "heart"
            : r < 0.78
            ? "diamond"
            : "px";
        this.particles.push({
          x,
          y,
          vx: Math.cos(a) * sp,
          vy: Math.sin(a) * sp - 26,
          gravity: kind === "note" || kind === "heart" ? -12 : 48,
          life: 0,
          maxLife: 0.62 + Math.random() * 0.68,
          color: PRISM[i % PRISM.length],
          kind,
          size: Math.random() < 0.55 ? 2 : 1,
        });
      }
    }

    spawnMusicNote() {
      const cx = this.charNormX * this.w;
      const groundY = this.h - 28;
      this.particles.push({
        x: cx + (Math.random() - 0.5) * 22,
        y: groundY - 48 - Math.random() * 8,
        vx: (Math.random() - 0.5) * 16,
        vy: -20 - Math.random() * 14,
        gravity: -4,
        life: 0,
        maxLife: 1.15 + Math.random() * 0.45,
        color: PRISM[Math.floor(Math.random() * PRISM.length)],
        kind: Math.random() < 0.7 ? "note" : "star",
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
        const minInterval = hasFx ? 40 : 75;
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
      const targetLvl = this.playing ? Math.max(this.audioLevel, this.connected ? 0.16 : 0) : 0;
      this.smoothedLevel += (targetLvl - this.smoothedLevel) * Math.min(1, dt * 8);

      for (let i = 0; i < this.eqBars.length; i++) {
        const wave = Math.abs(Math.sin(this.time * (3.2 + i * 0.42) + i * 0.65));
        const targetBar = activeAudio ? Math.min(1, this.smoothedLevel * (0.65 + wave * 0.95)) : 0;
        this.eqBars[i] += (targetBar - this.eqBars[i]) * Math.min(1, dt * 10);
      }

      if (this.jumpOffset > 0 || this.jumpVel !== 0) {
        this.jumpOffset += this.jumpVel * dt;
        this.jumpVel -= 300 * dt;
        if (this.jumpOffset <= 0) {
          this.jumpOffset = 0;
          this.jumpVel = 0;
        }
      }

      if (this.cheerTimer > 0) {
        this.cheerTimer = Math.max(0, this.cheerTimer - dt);
      }

      this.modeTimer -= dt;
      if (this.cheerTimer <= 0) {
        if (this.charMode === "walk") {
          const pxSpeed = activeAudio ? 38 : 26;
          const normSpeed = pxSpeed / Math.max(240, this.w);
          const dx = this.charTargetNormX - this.charNormX;
          if (Math.abs(dx) < 0.008) {
            this.charNormX = this.charTargetNormX;
            this.charMode = activeAudio ? "dance" : "idle";
            this.modeTimer = activeAudio ? 2.8 + Math.random() * 2.4 : 1.8 + Math.random() * 2.0;
          } else {
            this.charDir = dx > 0 ? 1 : -1;
            this.charNormX += this.charDir * normSpeed * dt;
            this.walkPhase += dt * (activeAudio ? 7.5 : 5.5);
          }
        } else {
          if (activeAudio && this.charMode === "idle") this.charMode = "dance";
          else if (!activeAudio && this.charMode === "dance") this.charMode = "idle";
          if (this.modeTimer <= 0) {
            let nextX = 0.14 + Math.random() * 0.72;
            if (Math.abs(nextX - this.charNormX) < 0.16) {
              nextX = this.charNormX > 0.5 ? 0.16 + Math.random() * 0.24 : 0.60 + Math.random() * 0.24;
            }
            this.charTargetNormX = nextX;
            this.charDir = nextX >= this.charNormX ? 1 : -1;
            this.charMode = "walk";
            this.modeTimer = 6.5;
          }
        }
      }

      if (activeAudio) {
        this.noteCooldown -= dt;
        const rate = Math.max(0.26, 0.84 - this.smoothedLevel * 0.55);
        if (this.noteCooldown <= 0) {
          this.noteCooldown = rate;
          this.spawnMusicNote();
        }
      }

      // Update drifting plum-blossom petals
      for (const pt of this.petals) {
        pt.nx += (pt.speedX + Math.sin(this.time * 1.6 + pt.phase) * 0.014) * dt;
        pt.ny += pt.speedY * dt;
        if (pt.ny > 0.90) {
          pt.ny = -0.04;
          pt.nx = (pt.nx + 0.37) % 1;
        }
        if (pt.nx > 1.04) pt.nx = -0.04;
      }

      for (let i = this.rings.length - 1; i >= 0; i--) {
        const ring = this.rings[i];
        ring.life += dt;
        if (ring.life >= ring.maxLife) this.rings.splice(i, 1);
      }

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

      // 1. Seamless Full-Height Background (ZERO vertical cropping! Moon + grass + stones 100% visible!)
      const bg = this.images.bg;
      if (bg && bg.complete && bg.naturalWidth > 0) {
        const tileH = this.h;
        const tileW = Math.round(tileH * (bg.naturalWidth / bg.naturalHeight));
        const centerX = Math.round((this.w - tileW) / 2);

        // Center hero panel (crescent moon + main glade)
        ctx.drawImage(bg, 0, 0, bg.naturalWidth, bg.naturalHeight, centerX, 0, tileW, tileH);

        // Seamless mirrored left & right enchanted forest wings for wide PC banners!
        if (centerX > 0) {
          ctx.save();
          ctx.translate(centerX, 0);
          ctx.scale(-1, 1);
          ctx.drawImage(bg, 0, 0, bg.naturalWidth, bg.naturalHeight, 0, 0, tileW, tileH);
          ctx.restore();

          const rightStart = centerX + tileW;
          if (rightStart < this.w) {
            ctx.save();
            ctx.translate(rightStart + tileW, 0);
            ctx.scale(-1, 1);
            ctx.drawImage(bg, 0, 0, bg.naturalWidth, bg.naturalHeight, 0, 0, tileW, tileH);
            ctx.restore();
          }
        }
      } else {
        ctx.fillStyle = "#111428";
        ctx.fillRect(0, 0, this.w, this.h);
      }

      // 2. Twinkling pixel stars
      for (const s of this.stars) {
        const sx = Math.round(s.nx * this.w);
        const sy = Math.round(s.ny * this.h);
        const tw = Math.sin(this.time * 2.4 + s.phase);
        if (tw > 0.35) {
          ctx.fillStyle = tw > 0.8 ? PALETTE.goldBright : PALETTE.white;
          ctx.fillRect(sx, sy, 1, 1);
          if (tw > 0.85) {
            ctx.fillStyle = "rgba(255,253,247,0.5)";
            ctx.fillRect(sx - 1, sy, 1, 1);
            ctx.fillRect(sx + 1, sy, 1, 1);
            ctx.fillRect(sx, sy - 1, 1, 1);
            ctx.fillRect(sx, sy + 1, 1, 1);
          }
        }
      }

      // 3. Horizon Audio-Reactive Pixel Equalizer (prismatic gradient bars!)
      const grassFootY = Math.round(this.h * 0.905); // Exact center of the carved Wuxia stone terrace!
      const barW = 4;
      const gap = 3;
      const totalEqW = this.eqBars.length * (barW + gap) - gap;
      const eqStartX = Math.round((this.w - totalEqW) / 2);
      for (let i = 0; i < this.eqBars.length; i++) {
        const val = this.eqBars[i];
        if (val < 0.04) continue;
        const segs = Math.max(1, Math.min(9, Math.round(val * 9)));
        const bx = eqStartX + i * (barW + gap);
        for (let s = 0; s < segs; s++) {
          const by = grassFootY - 12 - s * 3;
          ctx.fillStyle =
            s >= 7
              ? PALETTE.pink
              : s >= 5
              ? PALETTE.gold
              : s >= 2
              ? PALETTE.mint
              : "rgba(94,234,212,0.55)";
          ctx.fillRect(bx, by, barW, 2);
        }
      }

      // 3.5 Drifting Wuxia plum-blossom pixel petals
      for (const pt of this.petals) {
        const px = Math.round(pt.nx * this.w);
        const py = Math.round(pt.ny * this.h);
        ctx.fillStyle = "#FBCFE8";
        ctx.fillRect(px, py, 2, 1);
        ctx.fillStyle = "#F472B6";
        ctx.fillRect(px + 1, py + 1, 1, 1);
      }

      // 4. Floating spirit wisps (도깨비불)
      for (const w of this.wisps) {
        const wx = Math.round(w.bx * this.w + Math.sin(this.time * w.speed + w.phase) * 10);
        const wy = Math.round(
          w.by * this.h + Math.cos(this.time * (w.speed * 1.3) + w.phase) * 5 - (this.playing ? this.smoothedLevel * 4 : 0)
        );
        ctx.fillStyle = w.glow;
        ctx.fillRect(wx - 3, wy - 3, 7, 7);
        ctx.fillStyle = w.col;
        ctx.fillRect(wx - 1, wy - 2, 3, 4);
        ctx.fillRect(wx, wy - 4, 1, 2);
        ctx.fillStyle = PALETTE.white;
        ctx.fillRect(wx, wy - 1, 1, 2);
      }

      // 5. Magic celebration rings
      for (const ring of this.rings) {
        const p = ring.life / ring.maxLife;
        const r = ring.r + (ring.maxR - ring.r) * (1 - (1 - p) * (1 - p));
        ctx.globalAlpha = Math.max(0, 1 - p);
        drawPixelRing(ctx, ring.x, ring.y, r, 2, ring.color);
      }
      ctx.globalAlpha = 1;

      // 6. Black-Ponytail Pixel Girl Sprite (Full body + boots standing cleanly on grass!)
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
        bobY = Math.floor(this.time * 2) % 2 === 0 ? 0 : -1;
      }

      const sprite = this.images[spriteKey] || this.images.idle;
      const drawSize = 86;
      const cx = Math.round(this.charNormX * this.w);

      // Soft pixel shadow under boots
      const shadowScale = Math.max(0.45, 1 - this.jumpOffset / 48);
      const sw = Math.round(24 * shadowScale);
      ctx.fillStyle = "rgba(8, 10, 20, 0.50)";
      ctx.fillRect(cx - Math.round(sw / 2), grassFootY - 2, sw, 3);

      if (sprite && sprite.complete && sprite.naturalWidth > 0) {
        const drawY = Math.round(grassFootY - drawSize + 2 + bobY - this.jumpOffset);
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

      // 7. Foreground sparkles, hearts, diamonds & musical notes
      for (const p of this.particles) {
        const alpha = 1 - p.life / p.maxLife;
        if (alpha < 0.22 && Math.floor(p.life * 26) % 2 === 0) continue;
        ctx.globalAlpha = Math.min(1, alpha * 1.3);
        if (p.kind === "note") {
          drawBitmap(ctx, BITMAP_NOTE, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "star") {
          drawBitmap(ctx, BITMAP_STAR, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "diamond") {
          drawBitmap(ctx, BITMAP_DIAMOND, p.x - 1, p.y - 1, 1, p.color);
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
