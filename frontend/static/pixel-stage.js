(() => {
  // 16-bit Pixel Art Goblin-World Stage + Ultra-Prismatic Screen-Edge Cascade FX Engine
  // Battery-friendly: auto-pauses when document is hidden; FX overlay stops RAF completely at 0 active FX.

  // Octopath Traveler HD-2D Bardic Golden-Emerald-Lantern Palette!
  const PRISM = [
    "#FBBF24", // lantern gold
    "#FEF08A", // sunlit cream
    "#FB923C", // warm sunset amber
    "#34D399", // bard emerald
    "#5EEAD4", // mint breeze
    "#FFFDF7", // pure boost white
  ];

  // Twilight Nocturne Rest Palette (Disconnect)
  const ICE_DISCONNECT = [
    "#38BDF8", // twilight sky
    "#7DD3FC", // frost mist
    "#CBD5E1", // moonlight silver
    "#60A5FA", // evening azure
    "#93C5FD", // soft nocturne blue
    "#E2E8F0", // starlight
  ];

  const PALETTE = {
    mint: "#5EEAD4",
    cyan: "#38BDF8",
    ice: "#7DD3FC",
    silver: "#E2E8F0",
    gold: "#FBBF24",
    goldBright: "#FEF08A",
    crimson: "#F43F5E",
    coral: "#FB7185",
    blush: "#FDA4AF",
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
  const BITMAP_PETAL = [
    ".11.",
    "1111",
    ".11.",
  ];
  const BITMAP_BLOSSOM = [
    "..1..",
    ".1.1.",
    "1.1.1",
    ".1.1.",
    "..1..",
  ];
  const BITMAP_SNOW = [
    "1.1.1",
    ".111.",
    "11.11",
    ".111.",
    "1.1.1",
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
      this.lightPillars = [];
      this.flashAlpha = 0;
      this.flashColor = PALETTE.blush;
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

    // ULTRA-CODE + MOUNT HUA PLUM BLOSSOM AWAKENING CASCADE ("연결: 매화폭풍 + 프리즘 + 빛기둥 / 해제: 청월 빙결 소멸")
    triggerEdgeCascade(intensity = "connect") {
      if (document.hidden) return;
      const isDisconnect = intensity === "disconnect";
      const duration = isDisconnect ? 1.35 : intensity === "connect" ? 1.75 : 1.1;
      this.edgeCascades.push({
        life: 0,
        maxLife: duration,
        emitAccum: 0,
        hitTopCorners: false,
        hitBottomCorners: false,
        hitBottomMerge: false,
        intensity,
        reverse: isDisconnect,
      });

      if (isDisconnect) {
        this.flashAlpha = 0.14;
        this.flashColor = PALETTE.cyan;
        this.spawnDisconnectBurst(this.w * 0.5, this.h - 2, 0, -1, 22);
      } else {
        // Octopath Traveler MAX BOOST + Golden Bardic Melody Cascade!
        this.flashAlpha = 0.20;
        this.flashColor = PALETTE.goldBright;
        this.spawnEdgeBurst(this.w * 0.5, 2, 0, 1, 24);
        this.spawnLightPillars();
        this.spawnBardMelodyStorm(34);
      }
      this.ensureRunning();
    }

    spawnLightPillars() {
      // Warm Octopath golden god-ray pillars framing left & right screen edges
      const xs = [0.04, 0.12, 0.88, 0.96, 0.25, 0.75];
      const cols = [PALETTE.gold, "#FB923C", PALETTE.gold, "#FB923C", PALETTE.goldBright, PALETTE.mint];
      for (let i = 0; i < xs.length; i++) {
        this.lightPillars.push({
          x: Math.round(this.w * xs[i]),
          width: i < 4 ? 4 : 2,
          life: -i * 0.04,
          maxLife: 0.60 + (i % 2) * 0.14,
          color: cols[i],
        });
      }
    }

    spawnBardMelodyStorm(count) {
      // Flowing golden musical notes & sunlit HD-2D lantern sparks sweeping across the screen!
      const melodyCols = [PALETTE.gold, PALETTE.goldBright, "#FB923C", "#34D399", PALETTE.white];
      for (let i = 0; i < count; i++) {
        const fromLeft = i % 2 === 0;
        const startX = fromLeft ? -2 : this.w + 2;
        const startY = this.h * (0.15 + Math.random() * 0.75);
        const vx = (fromLeft ? 1 : -1) * (40 + Math.random() * 82);
        const vy = -18 - Math.random() * 26;
        this.particles.push({
          x: startX,
          y: startY,
          vx,
          vy,
          gravity: 8,
          sway: 2.8 + Math.random() * 3.0,
          swayPhase: Math.random() * Math.PI * 2,
          life: -(Math.random() * 0.45),
          maxLife: 0.95 + Math.random() * 0.80,
          size: 2,
          color: melodyCols[i % melodyCols.length],
          kind: i % 3 === 0 ? "note" : i % 3 === 1 ? "star" : "diamond",
          trail: i % 2 === 0,
        });
      }
    }

    triggerDisconnect() {
      this.triggerEdgeCascade("disconnect");
    }

    spawnDisconnectBurst(x, y, nx, ny, count) {
      for (let i = 0; i < count; i++) {
        const baseAngle = Math.atan2(ny, nx);
        const a = baseAngle + (Math.random() - 0.5) * 1.9;
        const speed = 14 + Math.random() * 46;
        const r = Math.random();
        this.particles.push({
          x,
          y,
          vx: Math.cos(a) * speed,
          vy: Math.sin(a) * speed - 6,
          gravity: 26,
          sway: 2.2,
          swayPhase: Math.random() * Math.PI * 2,
          life: 0,
          maxLife: 0.62 + Math.random() * 0.72,
          size: Math.random() < 0.6 ? 2 : 1,
          color: ICE_DISCONNECT[i % ICE_DISCONNECT.length],
          kind: r < 0.34 ? "snow" : r < 0.62 ? "diamond" : "px",
          trail: Math.random() < 0.35,
        });
      }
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
          this.lightPillars.length = 0;
          this.flashAlpha = 0;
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
          this.edgeCascades.length > 0 ||
          this.lightPillars.length > 0 ||
          this.flashAlpha > 0.005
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

      // 0. Subtle Translucent Pixel Rim Flash & Vertical Golden-Blossom Light Pillars
      if (this.flashAlpha > 0.005) {
        this.flashAlpha = Math.max(0, this.flashAlpha - dt * 0.72);
        ctx.globalAlpha = this.flashAlpha;
        drawPixelRectOutline(ctx, 0, 0, this.w, this.h, 6, this.flashColor);
        ctx.globalAlpha = this.flashAlpha * 0.35;
        ctx.fillStyle = this.flashColor;
        ctx.fillRect(0, 0, this.w, this.h);
        ctx.globalAlpha = 1;
      }

      for (let i = this.lightPillars.length - 1; i >= 0; i--) {
        const lp = this.lightPillars[i];
        lp.life += dt;
        if (lp.life < 0) continue;
        if (lp.life >= lp.maxLife) {
          this.lightPillars.splice(i, 1);
          continue;
        }
        const p = lp.life / lp.maxLife;
        const env = p < 0.25 ? p / 0.25 : 1 - (p - 0.25) / 0.75;
        const curW = Math.max(1, Math.round(lp.width * env));
        ctx.globalAlpha = env * 0.55;
        ctx.fillStyle = lp.color;
        ctx.fillRect(lp.x - Math.floor(curW / 2), 0, curW, this.h);
        ctx.globalAlpha = env * 0.85;
        ctx.fillStyle = PALETTE.white;
        ctx.fillRect(lp.x, 0, 1, this.h);
      }
      ctx.globalAlpha = 1;

      // 1. ULTRA-CODE PRISMATIC SCREEN-EDGE CASCADE (Connect = Plum-Gold Prism, Disconnect = Ice-Moonlight Frost)
      for (let i = this.edgeCascades.length - 1; i >= 0; i--) {
        const c = this.edgeCascades[i];
        c.life += dt;
        if (c.life >= c.maxLife) {
          this.edgeCascades.splice(i, 1);
          continue;
        }

        const p = c.life / c.maxLife;
        const leadU = Math.min(1, p / 0.68);
        const trailU = Math.max(0, (p - 0.16) / 0.68);
        const fade = p < 0.72 ? 1 : Math.max(0, 1 - (p - 0.72) / 0.28);
        const palette = c.reverse ? ICE_DISCONNECT : PRISM;

        const hw = this.w * 0.5;
        const total = hw + this.h + hw;
        const uTopCorner = hw / total;
        const uBottomCorner = (hw + this.h) / total;

        if (!c.reverse) {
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
        } else {
          // Reverse upward corner shatter milestones
          if (!c.hitBottomCorners && leadU >= uTopCorner) {
            c.hitBottomCorners = true;
            this.spawnDisconnectBurst(2, this.h - 3, 1, -1, 14);
            this.spawnDisconnectBurst(this.w - 3, this.h - 3, -1, -1, 14);
          }
          if (!c.hitTopCorners && leadU >= uBottomCorner) {
            c.hitTopCorners = true;
            this.spawnDisconnectBurst(2, 2, 1, 1, 14);
            this.spawnDisconnectBurst(this.w - 3, 2, -1, 1, 14);
          }
          if (!c.hitBottomMerge && leadU >= 0.99) {
            c.hitBottomMerge = true;
            this.spawnDisconnectBurst(this.w * 0.5, 2, 0, 1, 18);
          }
        }

        if (leadU < 1) {
          c.emitAccum += dt * (c.reverse ? 52 : 75);
          while (c.emitAccum >= 1) {
            c.emitAccum -= 1;
            for (const side of [-1, 1]) {
              const sampleU = c.reverse ? 1 - leadU : leadU;
              const pt = this.sampleHalfPerimeter(sampleU, side);
              const speed = c.reverse ? 12 + Math.random() * 34 : 18 + Math.random() * 52;
              const spread = (Math.random() - 0.5) * 1.3;
              const baseA = Math.atan2(pt.ny, pt.nx) + spread;
              const r = Math.random();
              this.particles.push({
                x: pt.x,
                y: pt.y,
                vx: Math.cos(baseA) * speed,
                vy: Math.sin(baseA) * speed,
                gravity: c.reverse ? 32 : 10,
                life: 0,
                maxLife: 0.36 + Math.random() * 0.48,
                size: Math.random() < 0.6 ? 2 : 1,
                color: palette[Math.floor(c.life * 24 + Math.random() * 3) % palette.length],
                kind: c.reverse ? (r < 0.32 ? "snow" : r < 0.6 ? "diamond" : "px") : r < 0.30 ? "note" : r < 0.58 ? "star" : r < 0.78 ? "diamond" : "px",
                trail: Math.random() < 0.4,
              });
            }
          }
        }

        const steps = 110;
        const colorShift = Math.floor(c.life * 24);
        for (const side of [-1, 1]) {
          for (let s = 0; s <= steps; s++) {
            const u = (s / steps) * leadU;
            if (u < trailU * 0.65) continue;
            const sampleU = c.reverse ? 1 - u : u;
            const pt = this.sampleHalfPerimeter(sampleU, side);
            const distFromHead = Math.max(0, leadU - u);
            const isHead = distFromHead < 0.045 && leadU < 1;
            const colIdx = (Math.floor(s * 0.35) + colorShift) % palette.length;
            const col = isHead ? (c.reverse ? PALETTE.silver : PALETTE.white) : palette[colIdx];

            ctx.globalAlpha = fade * (isHead ? 1 : c.reverse ? 0.76 : 0.90);
            ctx.fillStyle = col;
            ctx.fillRect(Math.round(pt.x) - 1, Math.round(pt.y) - 1, 3, 3);

            ctx.globalAlpha = fade * (isHead ? 0.55 : 0.30);
            ctx.fillStyle = palette[(colIdx + 1) % palette.length];
            ctx.fillRect(
              Math.round(pt.x + pt.nx * 3) - 1,
              Math.round(pt.y + pt.ny * 3) - 1,
              3,
              3
            );
          }

          if (leadU < 1) {
            const head = this.sampleHalfPerimeter(c.reverse ? 1 - leadU : leadU, side);
            ctx.globalAlpha = 1;
            drawBitmap(
              ctx,
              c.reverse ? BITMAP_SNOW : BITMAP_BIG_STAR,
              head.x - (c.reverse ? 2 : 3),
              head.y - (c.reverse ? 2 : 3),
              1,
              c.reverse ? PALETTE.silver : PALETTE.white
            );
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

      // 4. Particles (with crisp pixel comet tails, plum petals, blossoms & ice snowflakes)
      for (let i = this.particles.length - 1; i >= 0; i--) {
        const p = this.particles[i];
        p.life += dt;
        if (p.life < 0) continue;
        if (p.life >= p.maxLife) {
          this.particles.splice(i, 1);
          continue;
        }
        const prevX = p.x;
        const prevY = p.y;
        p.vy += p.gravity * dt;
        p.vx *= 0.96;
        p.vy *= 0.975;
        if (p.sway) {
          p.x += Math.sin(p.life * p.sway + (p.swayPhase || 0)) * 18 * dt;
        }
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
        } else if (p.kind === "blossom") {
          drawBitmap(ctx, BITMAP_BLOSSOM, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "petal") {
          drawBitmap(ctx, BITMAP_PETAL, p.x - 2, p.y - 1, 1, p.color);
        } else if (p.kind === "snow") {
          drawBitmap(ctx, BITMAP_SNOW, p.x - 2, p.y - 2, 1, p.color);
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
        ["bg1", "/static/pixel/bg1.png?v=21"],
        ["bg2", "/static/pixel/bg2.png?v=21"],
        ["bg3", "/static/pixel/bg3.png?v=21"],
        ["bg4", "/static/pixel/bg4.png?v=21"],
        ["char1", "/static/pixel/char1_sheet.png?v=21"],
        ["char2", "/static/pixel/char2_sheet.png?v=21"],
        ["char3", "/static/pixel/char3_sheet.png?v=21"],
        ["char4", "/static/pixel/char4_sheet.png?v=21"],
      ];
      for (const [key, src] of assetList) {
        const img = new Image();
        img.src = src;
        this.images[key] = img;
      }

      // Active character ("1".."4", default "2") & background ("1".."4", default "1" Cyberpunk)
      let savedChar = "2";
      let savedBg = "1";
      try {
        const sc = localStorage.getItem("audiocast_char");
        if (sc && ["1", "2", "3", "4"].includes(sc)) savedChar = sc;
        const sb = localStorage.getItem("audiocast_bg");
        if (sb && ["1", "2", "3", "4"].includes(sb)) savedBg = sb;
      } catch {}
      this.charId = savedChar;
      this.bgId = savedBg;

      // Live state
      this.connected = false;
      this.playing = false;
      this.audioLevel = 0;
      this.smoothedLevel = 0;
      this.eqBars = new Array(22).fill(0);
      this.eqPeaks = new Array(22).fill(0);

      // Character smooth 60fps calm kinematics (NO body aura, NO dash — chic breathing, blink & calm stroll!)
      this.charNormX = 0.44;
      this.charTargetNormX = 0.64;
      this.charVelX = 0;
      this.charDir = 1;
      this.charMode = "walk"; // "walk" | "idle" | "dance"
      this.modeTimer = 2.6;
      this.blinkTimer = 0;
      this.nextBlinkIn = 2.8;
      this.nodTimer = 0;
      this.walkPhase = 0;
      this.walkBlend = 0;

      // Warm Octopath golden lantern dust & emerald melody sparks
      this.wisps = [
        { bx: 0.14, by: 0.44, phase: 0.2, speed: 1.1, col: PALETTE.gold, glow: "rgba(251,191,36,0.24)" },
        { bx: 0.30, by: 0.35, phase: 1.8, speed: 0.9, col: PALETTE.goldBright, glow: "rgba(254,240,138,0.22)" },
        { bx: 0.50, by: 0.28, phase: 2.4, speed: 0.8, col: PALETTE.mint, glow: "rgba(94,234,212,0.20)" },
        { bx: 0.70, by: 0.37, phase: 3.1, speed: 1.25, col: "#FB923C", glow: "rgba(251,146,60,0.24)" },
        { bx: 0.86, by: 0.46, phase: 4.5, speed: 0.95, col: PALETTE.gold, glow: "rgba(251,191,36,0.24)" },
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

    setCharacter(id) {
      const next = String(id);
      if (!["1", "2", "3", "4"].includes(next)) return;
      this.charId = next;
      try {
        localStorage.setItem("audiocast_char", next);
      } catch {}
      this.blinkTimer = 0.14;
      this.nodTimer = 0.28;
    }

    getCharacter() {
      return this.charId;
    }

    setBackground(id) {
      const next = String(id);
      if (!["1", "2", "3", "4"].includes(next)) return;
      this.bgId = next;
      try {
        localStorage.setItem("audiocast_bg", next);
      } catch {}
    }

    getBackground() {
      return this.bgId;
    }

    handleTap(ev) {
      const rect = this.canvas.getBoundingClientRect();
      const nx = Math.max(0.10, Math.min(0.90, (ev.clientX - rect.left) / rect.width));

      if (Math.abs(nx - this.charNormX) < 0.11) {
        // Subtle chic reaction: soft blink + gentle nod + 2-3 quiet music notes (NO loud body aura!)
        this.blinkTimer = 0.16;
        this.nodTimer = 0.35;
        this.spawnMusicNote();
        this.spawnMusicNote();
      } else {
        // Calm relaxed stroll to the clicked spot (NO dash or afterimages!)
        this.charTargetNormX = nx;
        this.charDir = nx >= this.charNormX ? 1 : -1;
        this.charMode = "walk";
        this.modeTimer = 5.0;
      }
    }

    celebrate() {
      // Trigger ONLY the screen-edge Connect FX + calm blink (NO body aura ring or dash!)
      this.blinkTimer = 0.16;
      this.nodTimer = 0.4;
      if (window.PixelFX) {
        window.PixelFX.triggerEdgeCascade("connect");
      }
    }

    spawnPlumSwirl(x, y, count, includeNotes) {
      // Octopath Traveler "MAX BOOST!" golden-amber rising flame aura + sparks!
      const cols = [PALETTE.gold, PALETTE.goldBright, "#F59E0B", PALETTE.white, PALETTE.coral];
      for (let i = 0; i < count; i++) {
        const spreadX = (Math.random() - 0.5) * (includeNotes ? 44 : 28);
        const vx = spreadX * 1.4 + (Math.random() - 0.5) * 24;
        const vy = -(32 + Math.random() * (includeNotes ? 76 : 48));
        const r = Math.random();
        const kind =
          includeNotes && r < 0.18
            ? "note"
            : r < 0.48
            ? "star"
            : r < 0.78
            ? "diamond"
            : "px";
        this.particles.push({
          x: x + spreadX * 0.45,
          y: y + 12 - Math.random() * 24,
          vx,
          vy,
          gravity: -18, // Boost flames surge UPWARD like Octopath Traveler BP Boost!
          sway: 4.0 + Math.random() * 2.5,
          swayPhase: Math.random() * Math.PI * 2,
          life: 0,
          maxLife: 0.55 + Math.random() * 0.55,
          color: cols[i % cols.length],
          kind,
          size: Math.random() < 0.6 ? 2 : 1,
        });
      }
    }

    spawnMusicNote() {
      const cx = this.charNormX * this.w;
      const groundY = this.h - 22;
      this.particles.push({
        x: cx + (Math.random() - 0.5) * 24,
        y: groundY - 92 - Math.random() * 10,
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
        // Full buttery-smooth 60fps rendering when tab is visible!
        const dt = Math.min(0.05, Math.max(0.001, (now - this.lastFrame) / 1000));
        this.lastFrame = now;
        this.update(dt);
        this.draw();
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
      const activeAudio = this.playing && (this.audioLevel > 0.008 || this.connected);
      const percLvl = this.audioLevel > 0.004 ? Math.min(1, Math.pow(this.audioLevel, 0.50) * 1.15) : 0;
      const targetLvl = this.playing ? Math.max(percLvl, this.connected ? 0.34 : 0) : 0;
      this.smoothedLevel += (targetLvl - this.smoothedLevel) * Math.min(1, dt * 6.5);

      for (let i = 0; i < this.eqBars.length; i++) {
        // Symmetrical musical spectrum arch + smooth peak-hold caps
        const centerWeight = 1.0 - Math.abs((i / (this.eqBars.length - 1)) - 0.5) * 0.42;
        const wave = 0.42 + 0.58 * Math.abs(Math.sin(this.time * (2.5 + (i % 5) * 0.48) + i * 0.68));
        const targetBar = activeAudio ? Math.min(1, this.smoothedLevel * centerWeight * (0.68 + wave * 0.65)) : 0;
        const rate = targetBar > this.eqBars[i] ? 9.5 : 5.2;
        this.eqBars[i] += (targetBar - this.eqBars[i]) * Math.min(1, dt * rate);
        if (this.eqBars[i] >= this.eqPeaks[i]) {
          this.eqPeaks[i] = this.eqBars[i];
        } else {
          this.eqPeaks[i] = Math.max(this.eqBars[i], this.eqPeaks[i] - dt * 0.34);
        }
      }

      // Natural eye-blink cycle (every 2.8 - 5.2s, blink lasts 0.13s)
      if (this.blinkTimer > 0) {
        this.blinkTimer = Math.max(0, this.blinkTimer - dt);
      } else {
        this.nextBlinkIn -= dt;
        if (this.nextBlinkIn <= 0) {
          this.blinkTimer = 0.13;
          this.nextBlinkIn = 2.6 + Math.random() * 2.8;
        }
      }
      if (this.nodTimer > 0) {
        this.nodTimer = Math.max(0, this.nodTimer - dt);
      }

      this.modeTimer -= dt;
      const stageW = Math.max(240, this.w);
      if (this.charMode === "walk") {
        const maxSpeed = activeAudio ? 42 : 34;
        const dxPx = (this.charTargetNormX - this.charNormX) * stageW;
        const distPx = Math.abs(dxPx);
        if (distPx < 2.2) {
          this.charNormX = this.charTargetNormX;
          this.charVelX *= 0.5;
          this.charMode = activeAudio ? "dance" : "idle";
          this.modeTimer = activeAudio ? 3.2 + Math.random() * 2.4 : 2.6 + Math.random() * 2.6;
        } else {
          this.charDir = dxPx > 0 ? 1 : -1;
          const desiredSpeed = maxSpeed * Math.min(1, Math.max(0.24, distPx / 28));
          const targetVel = this.charDir * desiredSpeed;
          this.charVelX += (targetVel - this.charVelX) * Math.min(1, dt * 8);
          this.charNormX += (this.charVelX * dt) / stageW;
          this.walkPhase += Math.abs(this.charVelX * dt) * 0.15;
        }
      } else {
        this.charVelX += (0 - this.charVelX) * Math.min(1, dt * 10);
        if (activeAudio && this.charMode === "idle") this.charMode = "dance";
        else if (!activeAudio && this.charMode === "dance") this.charMode = "idle";
        if (this.modeTimer <= 0) {
          let nextX = 0.16 + Math.random() * 0.68;
          if (Math.abs(nextX - this.charNormX) < 0.16) {
            nextX = this.charNormX > 0.5 ? 0.18 + Math.random() * 0.22 : 0.60 + Math.random() * 0.22;
          }
          this.charTargetNormX = nextX;
          this.charDir = nextX >= this.charNormX ? 1 : -1;
          this.charMode = "walk";
          this.modeTimer = 7.0;
        }
      }
      const targetBlend = this.charMode === "walk" && Math.abs(this.charVelX) > 4 ? 1 : 0;
      this.walkBlend += (targetBlend - this.walkBlend) * Math.min(1, dt * 10);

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

      // 1. CRISP 16-BIT ARTIST PIXEL ART BACKGROUND (bg1..bg4, seamless wide 768x196, zero blur!)
      const bg = this.images["bg" + this.bgId] || this.images.bg1;
      if (bg && bg.complete && bg.naturalWidth > 0) {
        ctx.imageSmoothingEnabled = false;
        const tileH = this.h;
        const tileW = Math.round(tileH * (bg.naturalWidth / bg.naturalHeight));
        const centerX = Math.round((this.w - tileW) / 2);

        ctx.drawImage(bg, 0, 0, bg.naturalWidth, bg.naturalHeight, centerX, 0, tileW, tileH);

        if (centerX > 0) {
          ctx.drawImage(bg, 0, 0, bg.naturalWidth, bg.naturalHeight, centerX - tileW, 0, tileW, tileH);
          const rightStart = centerX + tileW;
          if (rightStart < this.w) {
            ctx.drawImage(bg, 0, 0, bg.naturalWidth, bg.naturalHeight, rightStart, 0, tileW, tileH);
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

      // 3. Background-Matched Neon Hologram Equalizer (Floating Peak Caps + Wet Floor Reflection!)
      const grassFootY = Math.round(this.h * 0.905);
      const eqPalettes = {
        "1": ["#F97316", "#FB7185", "#F472B6", "#38BDF8", "#FFF7ED"], // Cyberpunk Amber-Rose-Cyan
        "2": ["#6366F1", "#38BDF8", "#A855F7", "#F472B6", "#F8FAFC"], // Synthwave Indigo-Cyan-Violet-Magenta
        "3": ["#7E22CE", "#C026D3", "#E11D48", "#FDA4AF", "#FFF1F2"], // Gothic Plum-Crimson-Rose
        "4": ["#7C3AED", "#EC4899", "#FB7185", "#FDE68A", "#FFFDF7"], // Midnight Violet-Magenta-Gold
      };
      const eqPal = eqPalettes[this.bgId] || eqPalettes["2"];
      const barW = this.w >= 460 ? 8 : 6;
      const gap = 3;
      const maxSegs = 14;
      const segH = 3;
      const segStep = 5;
      const totalEqW = this.eqBars.length * (barW + gap) - gap;
      const eqStartX = Math.round((this.w - totalEqW) / 2);

      ctx.save();
      for (let i = 0; i < this.eqBars.length; i++) {
        const val = this.eqBars[i];
        const peakVal = this.eqPeaks[i];
        if (val < 0.035 && peakVal < 0.05) continue;
        const bx = eqStartX + i * (barW + gap);
        const segs = val >= 0.035 ? Math.max(2, Math.min(maxSegs, Math.round(val * maxSegs))) : 0;

        // Subtle wet-walkway neon reflection right beneath the bar
        if (segs >= 2) {
          ctx.globalAlpha = 0.24;
          ctx.fillStyle = eqPal[1];
          ctx.fillRect(bx, grassFootY + 1, barW, 2);
          ctx.globalAlpha = 0.12;
          ctx.fillStyle = eqPal[0];
          ctx.fillRect(bx + 1, grassFootY + 4, Math.max(2, barW - 2), 2);
        }

        for (let s = 0; s < segs; s++) {
          const by = grassFootY - 12 - s * segStep;
          const ratio = s / (maxSegs - 1);
          const col =
            ratio >= 0.78
              ? eqPal[3]
              : ratio >= 0.50
              ? eqPal[2]
              : ratio >= 0.24
              ? eqPal[1]
              : eqPal[0];

          // Soft outer neon halo + crisp translucent lit bar + top specular pixel line
          ctx.globalAlpha = 0.18;
          ctx.fillStyle = col;
          ctx.fillRect(bx - 1, by - 1, barW + 2, segH + 2);

          ctx.globalAlpha = 0.66 + ratio * 0.16;
          ctx.fillStyle = col;
          ctx.fillRect(bx, by, barW, segH);

          ctx.globalAlpha = 0.34;
          ctx.fillStyle = eqPal[4];
          ctx.fillRect(bx, by, barW, 1);
        }

        // Floating slow-falling peak-hold neon cap!
        if (peakVal >= 0.08) {
          const pSeg = Math.max(segs, Math.min(maxSegs, Math.round(peakVal * maxSegs)));
          const py = grassFootY - 12 - pSeg * segStep + 1;
          ctx.globalAlpha = 0.88;
          ctx.fillStyle = eqPal[4];
          ctx.fillRect(bx, py, barW, 2);
        }
      }
      ctx.restore();

      // 3.5 Mood-matched subtle 16-bit atmosphere (Neon rain for city scenes, crimson moonlit motes for gothic!)
      if (this.bgId === "3") {
        for (const pt of this.petals) {
          const px = Math.round(pt.nx * this.w);
          const py = Math.round(pt.ny * this.h);
          const alpha = 0.26 + Math.abs(Math.sin(this.time * 1.8 + pt.phase)) * 0.36;
          ctx.fillStyle = `rgba(244, 114, 182, ${alpha * 0.45})`;
          ctx.fillRect(px - 1, py - 1, 2, 2);
          ctx.fillStyle = `rgba(253, 164, 175, ${alpha})`;
          ctx.fillRect(px, py, 1, 1);
        }
      } else {
        const rainCol = this.bgId === "1" ? "rgba(125, 211, 252, 0.24)" : this.bgId === "2" ? "rgba(94, 234, 212, 0.26)" : "rgba(244, 114, 182, 0.24)";
        ctx.fillStyle = rainCol;
        for (let i = 0; i < 18; i++) {
          const rx = Math.round(((i * 0.067 + this.time * 0.08 + (i % 3) * 0.13) % 1) * this.w);
          const ry = Math.round(((i * 0.11 + this.time * (0.48 + (i % 4) * 0.09)) % 0.90) * this.h);
          ctx.fillRect(rx, ry, 1, 4);
        }
      }

      // 4. Subtle distant twinkling neon/moon sparks (clean, non-intrusive)
      for (const w of this.wisps) {
        const wx = Math.round(w.bx * this.w + Math.sin(this.time * w.speed + w.phase) * 8);
        const wy = Math.round(
          w.by * this.h + Math.cos(this.time * (w.speed * 1.3) + w.phase) * 4 - (this.playing ? this.smoothedLevel * 3 : 0)
        );
        const pulse = 0.25 + Math.abs(Math.sin(this.time * 2.2 + w.phase)) * 0.45;
        ctx.fillStyle = `rgba(255, 253, 247, ${pulse})`;
        ctx.fillRect(wx, wy, 1, 1);
      }

      // 5. Magic celebration rings
      for (const ring of this.rings) {
        const p = ring.life / ring.maxLife;
        const r = ring.r + (ring.maxR - ring.r) * (1 - (1 - p) * (1 - p));
        ctx.globalAlpha = Math.max(0, 1 - p);
        drawPixelRing(ctx, ring.x, ring.y, r, 2, ring.color);
      }
      ctx.globalAlpha = 1;

      // 6. Chic Painterly Character Sprite (exact 1:1 64x96 pixel-locked, zero subpixel wriggle!)
      let frameIdx = 0;
      let bobY = 0;
      if (this.blinkTimer > 0) {
        frameIdx = 2;
      } else if (this.walkBlend > 0.20) {
        frameIdx = 3 + (Math.floor(this.walkPhase) % 4);
        bobY = Math.round(-Math.abs(Math.sin((this.walkPhase / 2) * Math.PI)) * 1.0);
      } else if (this.charMode === "dance") {
        // Planted boots, calm musical breathing rhythm (NO subpixel sway or wriggle!)
        frameIdx = Math.sin(this.time * 2.0) > 0.30 ? 1 : 0;
      } else {
        // Slow natural idle breathing (~4.3s per breath cycle)
        frameIdx = Math.sin(this.time * 1.45) > 0.35 ? 1 : 0;
      }
      if (this.nodTimer > 0) {
        frameIdx = 1;
        bobY += 1;
      }

      const drawW = 84;
      const drawH = 128;
      const sheet = this.images["char" + this.charId] || this.images.char2;
      const rx = Math.round(this.charNormX * this.w);

      // Clean grounded shadow under boots
      const sw = 28;
      ctx.fillStyle = "rgba(12, 10, 18, 0.46)";
      ctx.fillRect(rx - Math.round(sw / 2), grassFootY - 2, sw, 3);

      if (sheet && sheet.complete && sheet.naturalWidth > 0) {
        const drawY = Math.round(grassFootY - drawH + 3 + bobY);
        ctx.save();
        if (this.charDir < 0) {
          ctx.translate(rx, 0);
          ctx.scale(-1, 1);
          ctx.drawImage(sheet, frameIdx * 84, 0, 84, 128, -42, drawY, drawW, drawH);
        } else {
          ctx.drawImage(sheet, frameIdx * 84, 0, 84, 128, rx - 42, drawY, drawW, drawH);
        }
        ctx.restore();
      }

      // 7. Foreground plum blossoms, petals, sparkles & musical notes
      for (const p of this.particles) {
        const alpha = 1 - p.life / p.maxLife;
        if (alpha < 0.22 && Math.floor(p.life * 26) % 2 === 0) continue;
        ctx.globalAlpha = Math.min(1, alpha * 1.3);
        if (p.kind === "blossom") {
          drawBitmap(ctx, BITMAP_BLOSSOM, p.x - 2, p.y - 2, 1, p.color);
        } else if (p.kind === "petal") {
          drawBitmap(ctx, BITMAP_PETAL, p.x - 2, p.y - 1, 1, p.color);
        } else if (p.kind === "note") {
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
