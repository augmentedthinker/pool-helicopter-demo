(function () {
  const $ = (id) => document.getElementById(id);

  const stage = $('stage');
  const theater = $('theater');
  const filmVideo = $('film-video');
  const playCover = $('play-cover');
  const handoffOverlay = $('handoff-overlay');
  const handoffEnter = $('handoff-enter');
  const handoffReplay = $('handoff-replay');
  const webglFallback = $('webgl-fallback');
  const fallbackBack = $('fallback-back');
  const liveCanvas = $('live-canvas');
  const liveHint = $('live-hint');

  const tabFilm = $('tab-film');
  const tabLive = $('tab-live');
  const modeStatus = $('mode-status');
  const filmBar = $('film-bar');
  const liveBar = $('live-bar');
  const quickEnter = $('quick-enter');
  const iterEnterLive = $('iter-enter-live');

  const btnDive = $('btn-dive');
  const btnAudio = $('btn-audio');
  const btnReset = $('btn-reset');
  const btnFullscreen = $('btn-fullscreen');
  const depthReadout = $('depth-readout');

  // Preview modal elements (for Iteration 1 & Iteration 2 cuts)
  const previewModal = $('preview-modal');
  const modalTitle = $('modal-title');
  const modalDesc = $('modal-desc');
  const modalVideo = $('modal-video');
  const modalClose = $('modal-close');

  let mode = 'film'; // 'film' | 'live'
  let audioEnabled = true;

  // ---- Live 3D State ----
  let userYaw = 0.05;
  let userPitch = 0.06;
  let userEyeY = 0.44;
  let targetEyeY = 0.44;
  let userPosX = 0.0;
  let userPosZ = 0.55;
  let freeTime = 8.8;
  let breachFlash = 0.0;
  let lastEyeY = 0.44;
  let rafId = null;
  let lastNow = performance.now();
  let frameNum = 0;

  // ---- Procedural Helicopter & Underwater Web Audio ----
  let audioCtx = null;
  let liveFilter = null;
  let liveGain = null;

  function ensureLiveAudio() {
    if (audioCtx) {
      if (audioCtx.state === 'suspended') audioCtx.resume().catch(() => {});
      return;
    }
    try {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) return;
      audioCtx = new AC();
      const dur = 3.0;
      const sr = audioCtx.sampleRate;
      const buf = audioCtx.createBuffer(2, sr * dur, sr);
      for (let ch = 0; ch < 2; ch++) {
        const d = buf.getChannelData(ch);
        let lp = 0;
        for (let i = 0; i < d.length; i++) {
          const t = i / sr;
          const phase = 2 * Math.PI * 19.6 * t + ch * 0.3;
          const slap = Math.pow(0.5 + 0.5 * Math.sin(phase), 3.6);
          const wn = Math.random() * 2 - 1;
          lp = lp * 0.85 + wn * 0.15;
          const turb = Math.sin(2 * Math.PI * 1410 * t) * 0.04 + Math.sin(2 * Math.PI * 124 * t) * 0.05;
          const sub = Math.sin(2 * Math.PI * 36.7 * t) * 0.12;
          d[i] = (lp * (0.2 + 0.8 * slap) * 0.6 + wn * slap * 0.14 + turb + sub) * 0.45;
        }
      }
      const src = audioCtx.createBufferSource();
      src.buffer = buf;
      src.loop = true;
      liveFilter = audioCtx.createBiquadFilter();
      liveFilter.type = 'lowpass';
      liveFilter.frequency.value = 14000;
      liveGain = audioCtx.createGain();
      liveGain.gain.value = 0.0;
      src.connect(liveFilter);
      liveFilter.connect(liveGain);
      liveGain.connect(audioCtx.destination);
      src.start();
    } catch (_) {}
  }

  function syncAudioGain() {
    if (!liveGain || !audioCtx) return;
    const want = (mode === 'live' && audioEnabled && !document.hidden) ? 0.5 : 0.0;
    liveGain.gain.setTargetAtTime(want, audioCtx.currentTime, 0.16);
  }

  // ---- WebGL2 Live Renderer (lazy init + background shader preload) ----
  let gl = null;
  let glReady = false;
  let glFailed = false;
  let glInitPromise = null;
  let progScene, progBloom, progPost, uS, uB, uP;
  let texSky, texMetal;
  let hasSky = 0.0, hasMetal = 0.0;
  let fboScene, fboBloomA, fboBloomB, fboStreakA, fboStreakB, fboDefA, fboDefB;
  let curW = 0, curH = 0;

  async function loadText(url) {
    const r = await fetch(url);
    if (!r.ok) throw new Error('Failed to load ' + url);
    return await r.text();
  }

  function compileShader(type, src, label) {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) {
      throw new Error(label + ': ' + gl.getShaderInfoLog(s));
    }
    return s;
  }

  function makeProgram(vsSrc, fsSrc, label) {
    const p = gl.createProgram();
    gl.attachShader(p, compileShader(gl.VERTEX_SHADER, vsSrc, label + '.vs'));
    gl.attachShader(p, compileShader(gl.FRAGMENT_SHADER, fsSrc, label + '.fs'));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) {
      throw new Error(label + ': ' + gl.getProgramInfoLog(p));
    }
    return p;
  }

  function initWebGL() {
    if (glReady) return Promise.resolve(true);
    if (glFailed) return Promise.resolve(false);
    if (glInitPromise) return glInitPromise;

    glInitPromise = (async () => {
      try {
        gl = liveCanvas.getContext('webgl2', {
          antialias: false,
          powerPreference: 'high-performance',
          preserveDrawingBuffer: false
        });
        if (!gl) {
          glFailed = true;
          return false;
        }

        const hasHalfFloat = !!(gl.getExtension('EXT_color_buffer_float') || gl.getExtension('EXT_color_buffer_half_float'));
        const hasLinearHalf = !!gl.getExtension('OES_texture_half_float_linear');
        let fboIntFmt = hasHalfFloat ? gl.RGBA16F : gl.RGBA8;
        let fboType = hasHalfFloat ? gl.HALF_FLOAT : gl.UNSIGNED_BYTE;
        let fboFilter = (hasHalfFloat && !hasLinearHalf) ? gl.NEAREST : gl.LINEAR;

        const [vsSrc, sceneSrc, bloomSrc, postSrc] = await Promise.all([
          loadText('shaders/quad.vert'),
          loadText('shaders/scene_core.glsl'),
          loadText('shaders/bloom.frag'),
          loadText('shaders/post.frag')
        ]);

        progScene = makeProgram(vsSrc, sceneSrc, 'scene');
        progBloom = makeProgram(vsSrc, bloomSrc, 'bloom');
        progPost = makeProgram(vsSrc, postSrc, 'post');

        const vao = gl.createVertexArray();
        gl.bindVertexArray(vao);

        const uLoc = (p, names) => Object.fromEntries(names.map((n) => [n, gl.getUniformLocation(p, n)]));
        uS = uLoc(progScene, ['uRes', 'uTime', 'uFrame', 'uWeight', 'uJitter', 'uQuality', 'uSkyTex', 'uHasSkyTex', 'uMetalTex', 'uHasMetalTex', 'uInteractive', 'uUserYaw', 'uUserPitch', 'uUserEyeY', 'uUserPosXZ']);
        uB = uLoc(progBloom, ['uTex', 'uTexel', 'uMode', 'uSpread']);
        uP = uLoc(progPost, ['uScene', 'uBloom', 'uStreak', 'uDefocus', 'uRes', 'uTime', 'uFrame', 'uBreachBlur', 'uWetAmount', 'uUnderFactor', 'uFadeIn']);

        function createTex(url, onReady) {
          const tex = gl.createTexture();
          gl.bindTexture(gl.TEXTURE_2D, tex);
          gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
          const img = new Image();
          img.crossOrigin = 'anonymous';
          img.onload = () => {
            gl.bindTexture(gl.TEXTURE_2D, tex);
            gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, img);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
            onReady();
          };
          img.src = url;
          return tex;
        }

        texSky = createTex('assets/sky_pano.jpg', () => { hasSky = 1.0; });
        texMetal = createTex('assets/metal_plate.jpg', () => { hasMetal = 1.0; });

        function makeFBO(w, h) {
          const fbo = gl.createFramebuffer();
          gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
          const tex = gl.createTexture();
          gl.bindTexture(gl.TEXTURE_2D, tex);
          gl.texImage2D(gl.TEXTURE_2D, 0, fboIntFmt, w, h, 0, gl.RGBA, fboType, null);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, fboFilter);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, fboFilter);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
          gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
          if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
            fboIntFmt = gl.RGBA8;
            fboType = gl.UNSIGNED_BYTE;
            fboFilter = gl.LINEAR;
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
          }
          gl.bindFramebuffer(gl.FRAMEBUFFER, null);
          return { fbo, tex, w, h };
        }

        const isMobile = window.innerWidth < 760;
        const w = isMobile ? 640 : 800;
        const h = isMobile ? 400 : 336;
        curW = w;
        curH = h;
        liveCanvas.width = w;
        liveCanvas.height = h;

        fboScene = makeFBO(w, h);
        fboBloomA = makeFBO(Math.max(1, w >> 1), Math.max(1, h >> 1));
        fboBloomB = makeFBO(Math.max(1, w >> 1), Math.max(1, h >> 1));
        fboStreakA = makeFBO(Math.max(1, w >> 1), Math.max(1, h >> 2));
        fboStreakB = makeFBO(Math.max(1, w >> 1), Math.max(1, h >> 2));
        fboDefA = makeFBO(Math.max(1, w >> 1), Math.max(1, h >> 1));
        fboDefB = makeFBO(Math.max(1, w >> 1), Math.max(1, h >> 1));

        glReady = true;
        return true;
      } catch (err) {
        console.error('WebGL2 initialization failed:', err);
        glFailed = true;
        return false;
      }
    })();

    return glInitPromise;
  }

  function renderLiveFrame(t) {
    if (!glReady) return;
    const W = curW;
    const H = curH;

    // Pass 1: Unified 3D Scene
    gl.bindFramebuffer(gl.FRAMEBUFFER, fboScene.fbo);
    gl.viewport(0, 0, W, H);
    gl.useProgram(progScene);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, texSky);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, texMetal);
    gl.uniform1i(uS.uSkyTex, 0);
    gl.uniform1i(uS.uMetalTex, 1);
    gl.uniform1f(uS.uHasSkyTex, hasSky);
    gl.uniform1f(uS.uHasMetalTex, hasMetal);
    gl.uniform2f(uS.uRes, W, H);
    gl.uniform1f(uS.uTime, t);
    gl.uniform1i(uS.uFrame, frameNum);
    gl.uniform1f(uS.uWeight, 1.0);
    gl.uniform2f(uS.uJitter, 0.0, 0.0);
    gl.uniform1i(uS.uQuality, 1);
    gl.uniform1f(uS.uInteractive, 1.0);
    gl.uniform1f(uS.uUserYaw, userYaw);
    gl.uniform1f(uS.uUserPitch, userPitch);
    gl.uniform1f(uS.uUserEyeY, userEyeY);
    gl.uniform2f(uS.uUserPosXZ, userPosX, userPosZ);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    // Pass 2: Bloom + Wet-Lens Defocus + Anamorphic Streak
    gl.useProgram(progBloom);
    gl.uniform1i(uB.uTex, 0);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboBloomA.fbo);
    gl.viewport(0, 0, fboBloomA.w, fboBloomA.h);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, fboScene.tex);
    gl.uniform2f(uB.uTexel, 1 / fboBloomA.w, 1 / fboBloomA.h);
    gl.uniform1i(uB.uMode, 0);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboBloomB.fbo);
    gl.bindTexture(gl.TEXTURE_2D, fboBloomA.tex);
    gl.uniform1i(uB.uMode, 1); gl.uniform1f(uB.uSpread, 2.2);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboBloomA.fbo);
    gl.bindTexture(gl.TEXTURE_2D, fboBloomB.tex);
    gl.uniform1i(uB.uMode, 2); gl.uniform1f(uB.uSpread, 2.2);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboDefA.fbo);
    gl.viewport(0, 0, fboDefA.w, fboDefA.h);
    gl.bindTexture(gl.TEXTURE_2D, fboScene.tex);
    gl.uniform2f(uB.uTexel, 1 / fboDefA.w, 1 / fboDefA.h);
    gl.uniform1i(uB.uMode, 1); gl.uniform1f(uB.uSpread, 2.4);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboDefB.fbo);
    gl.bindTexture(gl.TEXTURE_2D, fboDefA.tex);
    gl.uniform1i(uB.uMode, 2); gl.uniform1f(uB.uSpread, 2.4);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboStreakA.fbo);
    gl.viewport(0, 0, fboStreakA.w, fboStreakA.h);
    gl.bindTexture(gl.TEXTURE_2D, fboScene.tex);
    gl.uniform2f(uB.uTexel, 1 / fboStreakA.w, 1 / fboStreakA.h);
    gl.uniform1i(uB.uMode, 3);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboStreakB.fbo);
    gl.bindTexture(gl.TEXTURE_2D, fboStreakA.tex);
    gl.uniform1i(uB.uMode, 4); gl.uniform1f(uB.uSpread, 4.5);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.bindFramebuffer(gl.FRAMEBUFFER, fboStreakA.fbo);
    gl.bindTexture(gl.TEXTURE_2D, fboStreakB.tex);
    gl.uniform1i(uB.uMode, 4); gl.uniform1f(uB.uSpread, 7.5);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    // Pass 3: Filmic Composite
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, W, H);
    gl.useProgram(progPost);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, fboScene.tex);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, fboBloomA.tex);
    gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, fboStreakA.tex);
    gl.activeTexture(gl.TEXTURE3); gl.bindTexture(gl.TEXTURE_2D, fboDefB.tex);
    gl.uniform1i(uP.uScene, 0);
    gl.uniform1i(uP.uBloom, 1);
    gl.uniform1i(uP.uStreak, 2);
    gl.uniform1i(uP.uDefocus, 3);
    gl.uniform2f(uP.uRes, W, H);
    gl.uniform1f(uP.uTime, t);
    gl.uniform1i(uP.uFrame, frameNum);
    gl.uniform1f(uP.uBreachBlur, breachFlash);
    gl.uniform1f(uP.uWetAmount, userEyeY > 0.0 ? Math.min(1.0, 0.35 + breachFlash * 0.65) : 0.0);
    gl.uniform1f(uP.uUnderFactor, userEyeY < 0.0 ? 1.0 : 0.0);
    gl.uniform1f(uP.uFadeIn, 1.0);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    frameNum++;
  }

  // ---- Input Controls (Pointer Drag, Keyboard, Gamepad) ----
  let dragging = false;
  let lastPX = 0;
  let lastPY = 0;

  liveCanvas.addEventListener('pointerdown', (e) => {
    if (mode !== 'live') return;
    dragging = true;
    lastPX = e.clientX;
    lastPY = e.clientY;
    liveCanvas.setPointerCapture(e.pointerId);
  });

  liveCanvas.addEventListener('pointermove', (e) => {
    if (mode !== 'live' || !dragging) return;
    const dx = e.clientX - lastPX;
    const dy = e.clientY - lastPY;
    lastPX = e.clientX;
    lastPY = e.clientY;
    userYaw += dx * 0.0055;
    userPitch = Math.max(-1.05, Math.min(1.05, userPitch - dy * 0.0045));
  });

  liveCanvas.addEventListener('pointerup', () => { dragging = false; });
  liveCanvas.addEventListener('pointercancel', () => { dragging = false; });

  const keys = {};
  window.addEventListener('keydown', (e) => {
    if (!previewModal.hidden) {
      if (e.key === 'Escape') closePreview();
      return;
    }
    if (mode !== 'live') return;
    keys[e.code] = true;
    if (e.code === 'Space') {
      e.preventDefault();
      toggleDive();
    }
  });

  window.addEventListener('keyup', (e) => {
    keys[e.code] = false;
  });

  function updateDepthUI() {
    const under = targetEyeY < 0.0;
    btnDive.textContent = under ? 'Come Up for Air' : 'Dive Underwater';
    depthReadout.textContent = under ? 'Underwater' : 'Above water';
    depthReadout.classList.toggle('underwater', under);
  }

  function toggleDive() {
    if (mode !== 'live') return;
    targetEyeY = (targetEyeY > 0.0) ? -0.48 : 0.44;
    updateDepthUI();
  }

  function resetCamera() {
    userYaw = 0.05;
    userPitch = 0.06;
    userEyeY = 0.44;
    targetEyeY = 0.44;
    userPosX = 0.0;
    userPosZ = 0.55;
    breachFlash = 0.0;
    updateDepthUI();
  }

  function startLoop() {
    if (rafId !== null) return;
    lastNow = performance.now();
    rafId = requestAnimationFrame(tick);
  }

  function stopLoop() {
    if (rafId !== null) {
      cancelAnimationFrame(rafId);
      rafId = null;
    }
  }

  function tick(now) {
    if (mode !== 'live' || document.hidden) {
      rafId = null;
      return;
    }
    const dt = Math.min(0.1, (now - lastNow) / 1000);
    lastNow = now;
    freeTime += dt;

    // Smooth dive / rise + waterline breach flash
    userEyeY += (targetEyeY - userEyeY) * Math.min(1, dt * 5.0);
    if ((lastEyeY < 0 && userEyeY >= 0) || (lastEyeY >= 0 && userEyeY < 0)) {
      breachFlash = 0.95;
    }
    breachFlash = Math.max(0, breachFlash - dt * 1.4);
    lastEyeY = userEyeY;

    // Keyboard & optional Gamepad movement
    const speed = 1.85 * dt;
    const sy = Math.sin(userYaw);
    const cy = Math.cos(userYaw);
    if (keys.KeyW || keys.ArrowUp)    { userPosX += sy * speed; userPosZ += cy * speed; }
    if (keys.KeyS || keys.ArrowDown)  { userPosX -= sy * speed; userPosZ -= cy * speed; }
    if (keys.KeyA || keys.ArrowLeft)  { userPosX -= cy * speed; userPosZ += sy * speed; }
    if (keys.KeyD || keys.ArrowRight) { userPosX += cy * speed; userPosZ -= sy * speed; }

    const pads = navigator.getGamepads ? navigator.getGamepads() : [];
    const gp = pads && pads[0];
    if (gp) {
      if (Math.abs(gp.axes[2]) > 0.12) userYaw += gp.axes[2] * 2.1 * dt;
      if (Math.abs(gp.axes[3]) > 0.12) userPitch = Math.max(-1.05, Math.min(1.05, userPitch - gp.axes[3] * 1.65 * dt));
      if (Math.abs(gp.axes[0]) > 0.14) { userPosX += cy * gp.axes[0] * speed; userPosZ -= sy * gp.axes[0] * speed; }
      if (Math.abs(gp.axes[1]) > 0.14) { userPosX -= sy * gp.axes[1] * speed; userPosZ -= cy * gp.axes[1] * speed; }
      const lt = gp.buttons[6]?.value || 0;
      const rt = gp.buttons[7]?.value || 0;
      if (lt > 0.08 || rt > 0.08) {
        targetEyeY = Math.max(-1.15, Math.min(1.35, targetEyeY + (rt - lt) * 1.45 * dt));
        updateDepthUI();
      }
      const aDown = Boolean(gp.buttons[0]?.pressed);
      if (aDown && !keys._gpA) { toggleDive(); keys._gpA = true; }
      if (!aDown) keys._gpA = false;
    }

    userPosX = Math.max(-4.3, Math.min(4.3, userPosX));
    userPosZ = Math.max(-3.6, Math.min(4.8, userPosZ));

    if (liveFilter && audioCtx) {
      const fc = userEyeY < 0.0 ? 185 : 14000;
      liveFilter.frequency.setTargetAtTime(fc, audioCtx.currentTime, 0.08);
    }

    renderLiveFrame(freeTime);
    rafId = requestAnimationFrame(tick);
  }

  // ---- Mode Switching (Film <-> Live 3D) ----
  async function setMode(nextMode) {
    mode = nextMode;
    stage.dataset.mode = nextMode;
    const isLive = nextMode === 'live';

    tabFilm.classList.toggle('active', !isLive);
    tabFilm.setAttribute('aria-selected', !isLive ? 'true' : 'false');
    tabLive.classList.toggle('active', isLive);
    tabLive.setAttribute('aria-selected', isLive ? 'true' : 'false');

    filmBar.hidden = isLive;
    liveBar.hidden = !isLive;

    if (isLive) {
      filmVideo.pause();
      handoffOverlay.hidden = true;
      modeStatus.textContent = 'Running live on your device';
      const ok = await initWebGL();
      if (!ok) {
        webglFallback.hidden = false;
        liveHint.hidden = true;
        liveBar.hidden = true;
        return;
      }
      webglFallback.hidden = true;
      liveHint.hidden = false;
      resetCamera();
      ensureLiveAudio();
      syncAudioGain();
      startLoop();
    } else {
      stopLoop();
      webglFallback.hidden = true;
      liveHint.hidden = true;
      syncAudioGain();
      modeStatus.textContent = '10-second cut with sound';
    }
  }

  tabFilm.addEventListener('click', () => setMode('film'));
  tabLive.addEventListener('click', () => setMode('live'));
  quickEnter.addEventListener('click', () => setMode('live'));
  handoffEnter.addEventListener('click', () => setMode('live'));
  fallbackBack.addEventListener('click', () => setMode('film'));

  iterEnterLive.addEventListener('click', () => {
    theater.scrollIntoView({ behavior: 'smooth', block: 'start' });
    setMode('live');
  });

  // Film playback hooks
  function playMainFilm(fromStart) {
    playCover.hidden = true;
    handoffOverlay.hidden = true;
    filmVideo.controls = true;
    if (fromStart) filmVideo.currentTime = 0;
    filmVideo.play().catch(() => {});
  }

  playCover.addEventListener('click', () => playMainFilm(true));
  handoffReplay.addEventListener('click', () => playMainFilm(true));

  filmVideo.addEventListener('play', () => {
    playCover.hidden = true;
    handoffOverlay.hidden = true;
    filmVideo.controls = true;
  });

  filmVideo.addEventListener('ended', () => {
    if (mode === 'film') {
      handoffOverlay.hidden = false;
    }
  });

  // Live 3D controls
  btnDive.addEventListener('click', toggleDive);
  btnReset.addEventListener('click', resetCamera);

  btnAudio.addEventListener('click', () => {
    audioEnabled = !audioEnabled;
    btnAudio.textContent = audioEnabled ? 'Sound: On' : 'Sound: Muted';
    btnAudio.setAttribute('aria-pressed', audioEnabled ? 'true' : 'false');
    if (audioEnabled) ensureLiveAudio();
    syncAudioGain();
  });

  btnFullscreen.addEventListener('click', () => {
    if (document.fullscreenElement) {
      document.exitFullscreen?.().catch(() => {});
    } else {
      theater.requestFullscreen?.().catch(() => {});
    }
  });

  document.addEventListener('fullscreenchange', () => {
    btnFullscreen.textContent = document.fullscreenElement ? 'Exit Fullscreen' : 'Fullscreen';
  });

  document.addEventListener('visibilitychange', () => {
    syncAudioGain();
    if (!document.hidden && mode === 'live' && glReady) {
      startLoop();
    }
  });

  // ---- Iteration 1 & 2 Lightbox Preview Modal ----
  function openPreview(src, title, desc) {
    filmVideo.pause();
    if (mode === 'live') {
      stopLoop();
      if (liveGain && audioCtx) liveGain.gain.setTargetAtTime(0.0, audioCtx.currentTime, 0.08);
    }
    modalTitle.textContent = title;
    modalDesc.textContent = desc;
    modalVideo.src = src;
    previewModal.hidden = false;
    modalVideo.currentTime = 0;
    modalVideo.play().catch(() => {});
  }

  function closePreview() {
    modalVideo.pause();
    modalVideo.removeAttribute('src');
    modalVideo.load();
    previewModal.hidden = true;
    if (mode === 'live' && glReady) {
      syncAudioGain();
      startLoop();
    }
  }

  document.querySelectorAll('[data-preview-src]').forEach((btn) => {
    btn.addEventListener('click', () => {
      openPreview(btn.dataset.previewSrc, btn.dataset.previewTitle, btn.dataset.previewDesc);
    });
  });

  modalClose.addEventListener('click', closePreview);
  previewModal.addEventListener('click', (e) => {
    if (e.target === previewModal) closePreview();
  });

  // Quietly warm up WebGL2 shader compilation after page settles so "Step Inside" is instant
  const warmUp = () => { initWebGL(); };
  if ('requestIdleCallback' in window) {
    window.requestIdleCallback(warmUp, { timeout: 1500 });
  } else {
    setTimeout(warmUp, 900);
  }
})();
