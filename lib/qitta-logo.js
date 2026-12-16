/* Living Qitta logo, adapted from the supplied qitta-logo.js and original rig.
 * One shared WebGL renderer, fixed-step motion, and a slotted static fallback.
 * Artwork is extracted unchanged from Qitta Interactive Logo.html.
 */
import RIG from './qitta-logo-rig.json' with { type: 'json' };

export function registerQittaLogo() {
  if (typeof window === 'undefined' || !window.customElements || customElements.get('qitta-logo'))
    return;

  const BX = 246,
    BY = 74,
    BW = 1557,
    BH = 752;
  const SIL_W = 506,
    SIL_H = 225,
    BL_W = 253,
    BL_H = 113;
  const motion = window.matchMedia?.('(prefers-reduced-motion: reduce)');
  let reduce = !!motion?.matches;
  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  const lerp = (a, b, t) => a + (b - a) * t;
  const smooth = (a, b, x) => {
    const t = clamp((x - a) / (b - a), 0, 1);
    return t * t * (3 - 2 * t);
  };
  const rand = (a, b) => a + Math.random() * (b - a);
  function spr(s, target, omega, zeta, dt) {
    s.v += (omega * omega * (target - s.x) - 2 * zeta * omega * s.v) * dt;
    s.x += s.v * dt;
  }

  const NV = RIG.vx.length,
    TEX = RIG.tex;
  const restX = Float32Array.from(RIG.vx),
    restY = Float32Array.from(RIG.vy);
  const wEL = Float32Array.from(RIG.wel),
    wER = Float32Array.from(RIG.wer);
  const tS = Float32Array.from(RIG.ts),
    tN = Float32Array.from(RIG.tn);
  const uvCat = new Float32Array(NV * 2),
    posCat = new Float32Array(NV * 2);
  for (let i = 0; i < NV; i++) {
    uvCat[2 * i] = (restX[i] - TEX.x) / 1024;
    uvCat[2 * i + 1] = (restY[i] - TEX.y) / 1024;
    posCat[2 * i] = restX[i];
    posCat[2 * i + 1] = restY[i];
  }
  const idxCat = Uint16Array.from(RIG.tri),
    EARL = RIG.earL,
    EARR = RIG.earR;
  const TL = RIG.tail,
    SEG = 12,
    S0 = TL.bend0;
  function tailAt(s) {
    const f = clamp(s / TL.step, 0, TL.x.length - 1.0001),
      i = Math.floor(f),
      u = f - i;
    return [lerp(TL.x[i], TL.x[i + 1], u), lerp(TL.y[i], TL.y[i + 1], u)];
  }
  const NP = Math.floor(((TL.x.length - 1) * TL.step - S0) / SEG) + 1,
    NSEG = NP - 1;
  const rpx = new Float32Array(NP),
    rpy = new Float32Array(NP),
    rang = new Float32Array(NSEG);
  for (let k = 0; k < NP; k++) [rpx[k], rpy[k]] = tailAt(S0 + k * SEG);
  for (let k = 0; k < NSEG; k++) rang[k] = Math.atan2(rpy[k + 1] - rpy[k], rpx[k + 1] - rpx[k]);
  const px = Float32Array.from(rpx),
    py = Float32Array.from(rpy);
  const tang = new Float32Array(NSEG),
    tangV = new Float32Array(NSEG),
    delta = new Float32Array(NSEG),
    tOm = new Float32Array(NSEG);
  for (let k = 0; k < NSEG; k++) tOm[k] = lerp(26, 8.5, Math.pow(k / (NSEG - 1), 0.8));
  const jnx = new Float32Array(NP),
    jny = new Float32Array(NP),
    tmp4 = new Float32Array(4);
  function chainNormals(X, Y) {
    let pnx = 0,
      pny = 0;
    for (let k = 0; k < NSEG; k++) {
      let dx = X[k + 1] - X[k],
        dy = Y[k + 1] - Y[k];
      const l = Math.hypot(dx, dy) || 1;
      dx /= l;
      dy /= l;
      if (k === 0) {
        jnx[0] = -dy;
        jny[0] = dx;
      } else {
        const ax = pnx - dy,
          ay = pny + dx,
          al = Math.hypot(ax, ay) || 1;
        jnx[k] = ax / al;
        jny[k] = ay / al;
      }
      pnx = -dy;
      pny = dx;
    }
    jnx[NP - 1] = pnx;
    jny[NP - 1] = pny;
  }
  function skin(s, X, Y, out) {
    let f = (s - S0) / SEG;
    const k = clamp(Math.floor(f), 0, NSEG - 1);
    f -= k;
    out[0] = lerp(X[k], X[k + 1], f);
    out[1] = lerp(Y[k], Y[k + 1], f);
    const g = Math.min(1, f),
      nx = lerp(jnx[k], jnx[k + 1], g),
      ny = lerp(jny[k], jny[k + 1], g),
      l = Math.hypot(nx, ny) || 1;
    out[2] = nx / l;
    out[3] = ny / l;
  }
  const tailIdx = [],
    offT = new Float32Array(NV),
    offN = new Float32Array(NV);
  chainNormals(rpx, rpy);
  for (let i = 0; i < NV; i++) {
    if (tS[i] < S0) continue;
    tailIdx.push(i);
    skin(tS[i], rpx, rpy, tmp4);
    const dx = restX[i] - (tmp4[0] + tmp4[2] * tN[i]),
      dy = restY[i] - (tmp4[1] + tmp4[3] * tN[i]);
    offT[i] = dx * tmp4[3] - dy * tmp4[2];
    offN[i] = dx * tmp4[2] + dy * tmp4[3];
  }
  const S = (x) => ({ x, v: 0 });
  const cat = {
    eL: S(0),
    eR: S(0),
    arousal: 0.1,
    sleepy: 0,
    blink: 0,
    blinkT: -1,
    blinkDur: 0.17,
    closeU: 0,
    swayPh: 0,
    twPh: 0,
    tw: 0,
    flickT: -1,
    flickAmt: 0,
    flickPeak: 0.6,
    nextFlick: rand(3, 6),
    nextBlink: rand(1.5, 3.5),
    nextTwitch: rand(3, 7),
  };
  let now = 0,
    lastUser = 0,
    near = 0;
  const RING = {
    cx: 605.5,
    cy: 437.0,
    co: [
      288.0203, 1.1206, 0.9432, -16.9176, -0.3453, -2.0627, -1.504, 0.3085, 0.7759, 0.0136, 0.1503,
      0.1321, -0.2275, -0.09, 0.0244, -0.0261, 0.0627,
    ],
  };
  const hyp = Math.hypot,
    EX = -13,
    EY = -18;
  const circ = [
    [571.0, 579.0, 155.2, 0.0],
    [477.0, 474.0, 98.5, 0.0],
    [474.0, 338.0, 74.7, 1.0],
    [681.0, 666.0, 62.9, 0.0],
    [436.0, 395.0, 52.3, 1.0],
    [636.0, 703.0, 40.8, 0.0],
    [706.0, 615.0, 36.2, 0.0],
    [532.0, 303.0, 33.4, 1.0],
    [449.0, 275.0, 32.8, 1.0],
    [559.0, 439.0, 32.0, 0.0],
    [601.0, 716.0, 29.2, 0.0],
    [588.0, 440.0, 29.2, 0.0],
    [451.0, 651.0, 28.0, 0.0],
    [401.0, 428.0, 28.0, 0.14],
    [711.0, 582.0, 27.2, 0.0],
    [513.0, 393.0, 25.6, 0.95],
  ];
  const rhw = [
    23.0, 23.0, 23.1, 24.1, 26.0, 27.6, 28.4, 28.5, 28.2, 27.8, 27.4, 27.1, 26.9, 26.8, 26.5, 25.9,
    24.8, 23.6, 22.5, 21.5, 20.4, 19.1, 17.4, 15.0, 11.5, 8.0, 7.1, 7.1, 7.1,
  ];
  const ox = px.slice(),
    oy = py.slice();
  let ptr = null;
  const RCX = RING.cx,
    RCY = RING.cy,
    RC = RING.co;
  function ringR(th) {
    let r = RC[0];
    for (let k = 1; k <= 8; k++)
      r += RC[2 * k - 1] * Math.cos(k * th) + RC[2 * k] * Math.sin(k * th);
    return r;
  }
  function ringDR(th) {
    let d = 0;
    for (let k = 1; k <= 8; k++)
      d += k * (RC[2 * k] * Math.cos(k * th) - RC[2 * k - 1] * Math.sin(k * th));
    return d;
  }
  // things rest halfway back on the floor of the hole, where its inner wall shows
  function contactR(th) {
    return ringR(th) + 0.5 * Math.min(0, EX * Math.cos(th) + EY * Math.sin(th));
  }
  const hit = [0, 0, 0];
  function contain(x, y, r) {
    const dx = x - RCX,
      dy = y - RCY,
      rho = hyp(dx, dy),
      th = Math.atan2(dy, dx);
    if (rho + r < 245) return false;
    const pen = rho + r - contactR(th);
    if (pen <= 0) return false;
    const R = ringR(th),
      dR = ringDR(th),
      c = Math.cos(th),
      s = Math.sin(th);
    let nx = R * c + dR * s,
      ny = R * s - dR * c;
    const l = hyp(nx, ny) || 1;
    hit[0] = nx / l;
    hit[1] = ny / l;
    hit[2] = pen;
    return true;
  }
  const ball = {
    on: false,
    x: 0,
    y: 0,
    vx: 0,
    vy: 0,
    r: 28,
    spin: 0,
    wx: 0,
    wy: 0,
    M: new Float32Array([1, 0, 0, 0, 1, 0, 0, 0, 1]),
    grabbed: false,
    gx: 0,
    gy: 0,
    appear: 1,
    tailT: 0,
    headT: 0,
    headTouch: false,
    flickWait: 0.5,
    orth: 0,
  };
  const TN = 20,
    TSEG = 7;
  const hx = new Float32Array(TN),
    hy = new Float32Array(TN),
    hox = new Float32Array(TN),
    hoy = new Float32Array(TN);
  function ballNearTail(margin) {
    if (!ball.on) return false;
    for (let k = 0; k <= 12; k++)
      if (hyp(ball.x - px[k], ball.y - py[k]) < ball.r + rhw[k] * 0.78 + margin) return true;
    return false;
  }
  function roll(nx, ny, dt, drag) {
    // n points from the ball's centre to the contact
    const b = ball,
      tnx = -ny,
      tny = nx;
    const vt = b.vx * tnx + b.vy * tny;
    b.spin += (-vt / b.r - b.spin) * Math.min(1, dt * 18);
    const k = vt * drag * dt;
    b.vx -= tnx * k;
    b.vy -= tny * k;
  }
  function rotateBall(dt) {
    const b = ball,
      wz = -b.spin,
      wx = b.wx,
      wy = b.wy;
    const w = Math.sqrt(wx * wx + wy * wy + wz * wz);
    if (w < 1e-4) return;
    const ang = w * dt,
      ax = wx / w,
      ay = wy / w,
      az = wz / w;
    const c = Math.cos(ang),
      s = Math.sin(ang),
      t = 1 - c;
    const R = [
      t * ax * ax + c,
      t * ax * ay - s * az,
      t * ax * az + s * ay,
      t * ax * ay + s * az,
      t * ay * ay + c,
      t * ay * az - s * ax,
      t * ax * az - s * ay,
      t * ay * az + s * ax,
      t * az * az + c,
    ];
    const M = b.M,
      N = new Array(9);
    for (let r = 0; r < 3; r++)
      for (let q = 0; q < 3; q++)
        N[3 * r + q] = R[3 * r] * M[q] + R[3 * r + 1] * M[3 + q] + R[3 * r + 2] * M[6 + q];
    if (++b.orth % 240 === 0) {
      // keep it a rotation
      let l = Math.hypot(N[0], N[1], N[2]);
      N[0] /= l;
      N[1] /= l;
      N[2] /= l;
      let d = N[0] * N[3] + N[1] * N[4] + N[2] * N[5];
      N[3] -= d * N[0];
      N[4] -= d * N[1];
      N[5] -= d * N[2];
      l = Math.hypot(N[3], N[4], N[5]);
      N[3] /= l;
      N[4] /= l;
      N[5] /= l;
      N[6] = N[1] * N[5] - N[2] * N[4];
      N[7] = N[2] * N[3] - N[0] * N[5];
      N[8] = N[0] * N[4] - N[1] * N[3];
    }
    M.set(N);
  }
  function stepBall(dt) {
    const b = ball;
    if (b.appear < 1) b.appear = Math.min(1, b.appear + dt / 0.22);
    b.headTouch = false;
    if (b.grabbed) {
      const gx = ptr.x + b.gx,
        gy = ptr.y + b.gy,
        f = Math.min(1, dt * 35);
      const nx = lerp(b.x, gx, f),
        ny = lerp(b.y, gy, f);
      b.vx = (nx - b.x) / dt;
      b.vy = (ny - b.y) / dt;
      b.x = nx;
      b.y = ny;
      b.spin *= Math.exp(-4 * dt);
    } else {
      b.vy += 2700 * dt;
      const drag = Math.exp(-0.15 * dt);
      b.vx *= drag;
      b.vy *= drag;
      b.x += b.vx * dt;
      b.y += b.vy * dt;
    }
    let contact = false;
    if (contain(b.x, b.y, b.r)) {
      const nx = hit[0],
        ny = hit[1];
      b.x -= nx * hit[2];
      b.y -= ny * hit[2];
      const vn = b.vx * nx + b.vy * ny;
      if (vn > 0) {
        const e = vn > 260 ? 0.55 : 0;
        b.vx -= (1 + e) * vn * nx;
        b.vy -= (1 + e) * vn * ny;
        if (vn > 900 && Math.random() < 0.5) (Math.random() < 0.5 ? cat.eL : cat.eR).v += 6;
      }
      roll(nx, ny, dt, 0.6);
      contact = true;
    }
    for (let i = 0; i < circ.length; i++) {
      const c = circ[i],
        dx = b.x - c[0],
        dy = b.y - c[1],
        d = hyp(dx, dy),
        m = c[2] + b.r;
      if (d >= m || d < 1e-3) continue;
      const nx = dx / d,
        ny = dy / d;
      b.x += nx * (m - d);
      b.y += ny * (m - d);
      const vn = b.vx * nx + b.vy * ny;
      if (vn < 0) {
        b.vx -= 1.35 * vn * nx;
        b.vy -= 1.35 * vn * ny;
        if (c[3] > 0.5 && vn < -380) {
          cat.eL.v += 9;
          cat.eR.v += 9;
          if (cat.blinkT < 0) {
            cat.blinkT = 0;
            cat.blinkDur = 0.15;
          }
        }
      }
      roll(-nx, -ny, dt, 3);

      contact = true;
    }
    for (let k = 0; k < NP; k++) {
      const rr = rhw[k] * 0.78 + b.r,
        dx = b.x - px[k],
        dy = b.y - py[k],
        d = hyp(dx, dy);
      if (d >= rr || d < 1e-3) continue;
      const nx = dx / d,
        ny = dy / d,
        pen = rr - d;
      b.x += nx * pen;
      b.y += ny * pen;
      const pvx = (px[k] - ox[k]) / dt,
        pvy = (py[k] - oy[k]) / dt;
      const vn = (b.vx - pvx) * nx + (b.vy - pvy) * ny;
      if (vn < 0) {
        b.vx -= 1.3 * vn * nx;
        b.vy -= 1.3 * vn * ny;
      }
      roll(-nx, -ny, dt, 3);
      contact = true;
    }
    if (contain(b.x, b.y, b.r)) {
      // nothing pushes the yarn through the ring
      b.x -= hit[0] * hit[2];
      b.y -= hit[1] * hit[2];
      const vn = b.vx * hit[0] + b.vy * hit[1];
      if (vn > 0) {
        b.vx -= vn * hit[0];
        b.vy -= vn * hit[1];
      }
    }
    const sp = hyp(b.vx, b.vy);
    if (sp > 4200) {
      b.vx *= 4200 / sp;
      b.vy *= 4200 / sp;
    }
    if (contact) {
      const f = Math.exp(-6 * dt);
      b.wx *= f;
      b.wy *= f;
    }
    rotateBall(dt);
  }
  function resetThread() {
    for (let i = 0; i < TN; i++) {
      hx[i] = hox[i] = ball.x + (ball.r + i * TSEG) * 0.6;
      hy[i] = hoy[i] = ball.y + (ball.r + i * TSEG) * 0.8;
    }
  }
  function stepThread(dt) {
    const b = ball,
      dt2 = dt * dt,
      rr = Math.max(4, b.r * b.appear - 2);
    for (let i = 1; i < TN; i++) {
      const vx = (hx[i] - hox[i]) * 0.985,
        vy = (hy[i] - hoy[i]) * 0.985;
      hox[i] = hx[i];
      hoy[i] = hy[i];
      hx[i] += vx;
      hy[i] += vy + 2400 * dt2;
    }
    for (let it = 0; it < 6; it++) {
      const ax = hx[1] - b.x,
        ay = hy[1] - b.y,
        al = hyp(ax, ay) || 1;
      hx[0] = hox[0] = b.x + (ax / al) * rr;
      hy[0] = hoy[0] = b.y + (ay / al) * rr;
      for (let i = 0; i < TN - 1; i++) {
        const dx = hx[i + 1] - hx[i],
          dy = hy[i + 1] - hy[i],
          d = hyp(dx, dy) || 1e-6,
          df = (d - TSEG) / d;
        if (i === 0) {
          hx[1] -= dx * df;
          hy[1] -= dy * df;
        } else {
          hx[i] += dx * df * 0.5;
          hy[i] += dy * df * 0.5;
          hx[i + 1] -= dx * df * 0.5;
          hy[i + 1] -= dy * df * 0.5;
        }
      }
      for (let i = 1; i < TN; i++) {
        if (contain(hx[i], hy[i], 1.8)) {
          hx[i] -= hit[0] * hit[2];
          hy[i] -= hit[1] * hit[2];
          hox[i] = lerp(hox[i], hx[i], 0.25);
          hoy[i] = lerp(hoy[i], hy[i], 0.25);
        }
        if (i > 1) {
          const dx = hx[i] - b.x,
            dy = hy[i] - b.y,
            d = hyp(dx, dy),
            m = rr + 2;
          if (d < m && d > 1e-3) {
            hx[i] = b.x + (dx / d) * m;
            hy[i] = b.y + (dy / d) * m;
          }
        }
      }
    }
  }
  function dropYarn() {
    ball.on = true;
    ball.x = 742 + rand(-20, 20);
    ball.y = 236;
    ball.vx = rand(-140, 60);
    ball.vy = rand(-200, 0);
    ball.spin = rand(-3, 3);
    ball.wx = rand(-4, 4);
    ball.wy = rand(-4, 4);
    ball.appear = 0;
    ball.grabbed = false;
    ball.tailT = 0;
    ball.headT = 0;
    ball.flickWait = rand(0.35, 0.7);
    resetThread();
  }

  function flick(peak) {
    if (reduce) return;
    cat.flickT = 0;
    cat.flickPeak = peak;
    cat.flickHit = false;
    cat.nextFlick = now + rand(6, 14);
  }
  function step(dt) {
    now += dt;
    cat.sleepy = clamp(cat.sleepy + (now - lastUser > 45 ? dt / 10 : -dt * 3), 0, 1);
    cat.arousal += ((near > 0 ? 0.6 : 0.1) - cat.arousal) * (near > 0 ? 3 : 0.4) * dt;
    near = Math.max(0, near - dt);
    if (cat.flickT < 0 && now > cat.nextFlick && cat.sleepy < 0.5) flick(rand(0.45, 0.7));
    if (cat.flickT >= 0) {
      cat.flickT += dt;
      if (cat.flickT > 1.3) cat.flickT = -1;
    }
    const ft = cat.flickT;
    cat.flickAmt =
      ft < 0 ? 0 : ft < 0.08 ? 1 - Math.pow(1 - ft / 0.08, 3) : Math.exp(-(ft - 0.08) / 0.22);
    if (cat.blinkT >= 0) {
      cat.blinkT += dt;
      const u = cat.blinkT / cat.blinkDur;
      cat.blink =
        u < 0.42 ? smooth(0, 1, u / 0.42) : u < 0.58 ? 1 : 1 - smooth(0, 1, (u - 0.58) / 0.42);
      if (u >= 1) {
        cat.blinkT = -1;
        cat.blink = 0;
      }
    } else if (now > cat.nextBlink) {
      cat.blinkT = 0;
      cat.blinkDur = Math.random() < 0.15 ? 1.1 : 0.17;
      cat.nextBlink = now + rand(2.2, 6);
    }
    cat.closeU = Math.max(cat.blink, smooth(0.3, 1, cat.sleepy));
    const earOut = -0.05 * cat.arousal + 0.07 * cat.sleepy;
    spr(cat.eL, earOut, 16, 0.32, dt);
    spr(cat.eR, earOut, 16, 0.32, dt);
    if (now > cat.nextTwitch) {
      (Math.random() < 0.5 ? cat.eL : cat.eR).v += rand(6, 10);
      cat.nextTwitch = now + rand(3.5, 9);
    }
    cat.swayPh += dt * 2 * Math.PI * (0.22 + 0.4 * cat.arousal) * (1 - 0.5 * cat.sleepy);
    cat.twPh += dt * 2 * Math.PI * 4;
    cat.tw += ((cat.arousal > 0.4 ? 0.13 : 0) - cat.tw) * 4 * dt;
    const sway = (0.085 + 0.06 * cat.arousal) * (1 - 0.6 * cat.sleepy),
      F = cat.flickAmt * cat.flickPeak;
    for (let k = 0; k < NSEG; k++) {
      const u = k / (NSEG - 1);
      delta[k] =
        sway * Math.sin(cat.swayPh - 2.4 * u) * smooth(0.04, 0.85, u) +
        cat.tw * Math.sin(cat.twPh - 3.2 * u) * smooth(0.62, 1, u) -
        F * smooth(0, 0.19, u) * (1 - 0.3 * u);
    }
    for (let k = 1; k < NSEG; k++) {
      tangV[k] += (tOm[k] * tOm[k] * (delta[k] - tang[k]) - 1.1 * tOm[k] * tangV[k]) * dt;
      tang[k] += tangV[k] * dt;
      const d = tang[k] - tang[k - 1];
      if (d > 0.3) {
        tang[k] = tang[k - 1] + 0.3;
        tangV[k] = Math.min(tangV[k], tangV[k - 1]);
      } else if (d < -0.3) {
        tang[k] = tang[k - 1] - 0.3;
        tangV[k] = Math.max(tangV[k], tangV[k - 1]);
      }
    }
    ox.set(px);
    oy.set(py);
    px[0] = rpx[0];
    py[0] = rpy[0];
    for (let k = 0; k < NSEG; k++) {
      const a = rang[k] + tang[k];
      px[k + 1] = px[k] + SEG * Math.cos(a);
      py[k + 1] = py[k] + SEG * Math.sin(a);
    }
    if (!ball.on && now >= 0.9) dropYarn();
    if (ball.on) {
      if (ft >= 0.05 && !cat.flickHit) {
        cat.flickHit = true;
        if (!ball.grabbed && ballNearTail(12)) {
          ball.vx = rand(40, 240);
          ball.vy = rand(-2000, -1500);
          ball.wx += rand(-6, 6);
          ball.wy += rand(-6, 6);
        }
      }
      if (!ball.grabbed && hyp(ball.vx, ball.vy) < 140 && ballNearTail(4)) ball.tailT += dt;
      else ball.tailT = Math.max(0, ball.tailT - 2 * dt);
      if (ball.tailT > ball.flickWait && ft < 0 && cat.sleepy < 0.4) {
        flick(0.85);
        ball.tailT = 0;
        ball.flickWait = now - lastUser < 12 ? rand(0.3, 0.8) : rand(1.5, 4.5);
      }
      stepBall(dt);
      stepThread(dt);
    }
  }
  function buildCat() {
    chainNormals(px, py);
    const aL = -cat.eL.x,
      aR = cat.eR.x,
      cl = Math.cos(aL),
      sl = Math.sin(aL),
      cr = Math.cos(aR),
      sr = Math.sin(aR);
    for (let i = 0; i < NV; i++) {
      if (tS[i] >= S0) continue;
      let x = restX[i],
        y = restY[i],
        w = wEL[i];
      if (w > 0) {
        const dx = x - EARL[0],
          dy = y - EARL[1];
        x += (EARL[0] + dx * cl - dy * sl - x) * w;
        y += (EARL[1] + dx * sl + dy * cl - y) * w;
      }
      w = wER[i];
      if (w > 0) {
        const dx = x - EARR[0],
          dy = y - EARR[1];
        x += (EARR[0] + dx * cr - dy * sr - x) * w;
        y += (EARR[1] + dx * sr + dy * cr - y) * w;
      }
      posCat[2 * i] = x;
      posCat[2 * i + 1] = y;
    }
    for (const i of tailIdx) {
      skin(tS[i], px, py, tmp4);
      const nx = tmp4[2],
        ny = tmp4[3],
        n = tN[i] + offN[i],
        t = offT[i];
      posCat[2 * i] = tmp4[0] + nx * n + ny * t;
      posCat[2 * i + 1] = tmp4[1] + ny * n - nx * t;
    }
  }

  const VS = `attribute vec2 aPos; attribute vec2 aUV; uniform vec4 uCam; varying vec2 vUV;
    void main() { vUV = aUV; gl_Position = vec4(aPos * uCam.xy + uCam.zw, 0.0, 1.0); }`;
  const FS_BG = `varying vec2 vUV;
    uniform sampler2D uBG; uniform sampler2D uAux; uniform sampler2D uSil; uniform sampler2D uBlur; uniform float uDark;
    void main() {
      vec2 p = vUV, t = p / vec2(2048.0, 1024.0), k = vec2(2024.0, 900.0);
      vec3 A = texture2D(uBG, t).rgb;
      vec2 ax = texture2D(uAux, t).rg;
      float La = ax.r, ds = ax.g;
      vec3 SH = vec3(22.0, 26.0, 34.0) / 255.0;
      // Undo the original white matte using the supplied alpha and shadow data.
      vec3 L = clamp(A - (1.0 - La) * (SH * ds + vec3(1.0 - ds)), 0.0, La);
      if (uDark > 0.5) {
        vec3 s = L / max(La, 1e-3);
        float face = smoothstep(0.08, 0.18, dot(s, vec3(0.3333)));
        L = clamp(mix(s * 0.5 + vec3(0.04), vec3(0.86) + (s - vec3(0.204)) * 0.5, face), 0.0, 1.0) * La;
      }
      float catSh = texture2D(uBlur, (p - vec2(17.0, 23.0)) / k).r;
      float contact = texture2D(uBlur, (p - vec2(5.0, 7.0)) / k).r;
      float tight = texture2D(uSil, (p - vec2(0.5, 3.5)) / k).r;
      float f = (1.0 - 0.42 * contact) * (1.0 - 0.85 * tight);
      float sa = (1.0 - (1.0 - ds) * (1.0 - 0.30 * catSh)) * (uDark > 0.5 ? 0.9 : 1.0);
      gl_FragColor = vec4(L * f + (1.0 - La) * SH * sa, La + (1.0 - La) * sa);
    }`;
  const FS_TEX = `varying vec2 vUV; uniform sampler2D uTex; uniform float uSil;
    void main() { vec4 c = texture2D(uTex, vUV); gl_FragColor = uSil > 0.5 ? vec4(c.a) : c; }`;
  const FS_BLUR = `varying vec2 vUV; uniform sampler2D uTex; uniform vec2 uStep;
    void main() {
      float s = texture2D(uTex, vUV).r * 0.3205;
      s += (texture2D(uTex, vUV + uStep).r + texture2D(uTex, vUV - uStep).r) * 0.2327;
      s += (texture2D(uTex, vUV + 2.0 * uStep).r + texture2D(uTex, vUV - 2.0 * uStep).r) * 0.0891;
      s += (texture2D(uTex, vUV + 3.0 * uStep).r + texture2D(uTex, vUV - 3.0 * uStep).r) * 0.018;
      gl_FragColor = vec4(s);
    }`;
  const FS_BALL = `
varying vec2 vUV;
uniform mat3 uInv; uniform float uPx; uniform float uSil; uniform vec3 uCol;
void belt(vec3 q, vec3 a, float w, float freq, float seed, float tint, inout float shade, inout float tintAcc) {
  a = normalize(a);
  float d = dot(q, a);
  vec3 b = normalize(cross(a, vec3(0.31, 0.83, 0.47)));
  vec3 c = cross(a, b);
  float phi = atan(dot(q, c), dot(q, b));
  float m = 1.0 - smoothstep(w - 0.04, w + 0.01, abs(d));
  float sc = d * freq + 0.22 * sin(phi * 5.0 + seed) + 0.07 * sin(phi * 13.0 + seed * 1.7);
  float f = fract(sc);
  float prof = sqrt(max(1.0 - (2.0 * f - 1.0) * (2.0 * f - 1.0), 0.0));
  float s = 0.5 + 0.5 * prof;
  float edgeSh = (1.0 - smoothstep(w, w + 0.14, abs(d))) * (1.0 - m);
  shade = mix(shade * (1.0 - 0.32 * edgeSh), s, m);
  tintAcc = mix(tintAcc, tint, m);
}
void main() {
  vec2 p = vUV;
  float rr = length(p);
  float ang = atan(p.y, p.x);
  float fuzz = 0.022 * (0.5 * sin(ang * 23.0) + 0.5 * sin(ang * 41.0 + 1.3));
  float edge = 1.0 - smoothstep(1.0 - 1.2 * uPx + fuzz, 1.0 + 1.2 * uPx + fuzz, rr);
  if (edge <= 0.002) discard;
  if (uSil > 0.5) { gl_FragColor = vec4(edge); return; }
  vec2 pp = p / max(rr, 1.0);
  float z = sqrt(max(1.0 - dot(pp, pp), 0.0));
  vec3 n = vec3(pp.x, -pp.y, z);
  vec3 q = uInv * n;
  float shade = 1.0, tint = 1.0;
  belt(q, vec3(0.0, 0.0, 1.0), 2.0, 7.0, 0.0, 1.0, shade, tint);
  belt(q, vec3(1.0, 0.3, 0.2), 0.52, 7.5, 1.3, 0.94, shade, tint);
  belt(q, vec3(-0.3, 0.5, 1.0), 0.46, 7.0, 2.1, 1.05, shade, tint);
  belt(q, vec3(0.6, -0.7, 0.4), 0.44, 7.8, 3.7, 0.97, shade, tint);
  belt(q, vec3(-0.8, -0.2, 0.55), 0.42, 7.2, 5.2, 1.03, shade, tint);
  belt(q, vec3(0.2, 0.9, -0.4), 0.40, 7.6, 0.6, 0.95, shade, tint);
  vec3 L = normalize(vec3(-0.44, 0.61, 0.67));
  float dif = clamp(dot(n, L), 0.0, 1.0);
  float ao = mix(0.5, 1.0, smoothstep(0.0, 0.6, z));
  vec3 c = uCol * tint * shade * (0.36 + 0.74 * dif) * ao;
  float sp = pow(max(dot(reflect(-L, n), vec3(0.0, 0.0, 1.0)), 0.0), 10.0);
  c += vec3(1.0, 0.92, 0.8) * sp * 0.1 * shade;
  gl_FragColor = vec4(c * edge, edge);
}`;
  const FS_THREAD = `
varying vec2 vUV; uniform vec3 uCol; uniform float uAA; uniform float uSil; uniform float uAlpha;
void main() {
  float side = vUV.y;
  float a = (1.0 - smoothstep(1.0 - uAA, 1.0, abs(side))) * uAlpha;
  if (uSil > 0.5) { gl_FragColor = vec4(a * 0.85); return; }
  float prof = sqrt(max(1.0 - side * side, 0.0));
  float ply = 0.86 + 0.14 * sin((vUV.x * 0.9 + side * 2.2) * 3.14159);
  vec3 c = uCol * (0.45 + 0.55 * prof) * ply;
  gl_FragColor = vec4(c * a, a);
}`;

  const FS_LID = `varying vec2 vUV; uniform float uClose; uniform float uAA;
    void main() {
      float inside = 1.0 - smoothstep(1.0 - uAA, 1.0 + uAA, length(vUV));
      float edge = -1.0 + 2.2 * uClose;
      float a = inside * (1.0 - smoothstep(edge - uAA, edge + uAA, vUV.y)) * step(0.01, uClose);
      gl_FragColor = vec4(vec3(0.075, 0.07, 0.072) * a, a);
    }`;
  const all = new Set();
  const R = {
    gl: null,
    canvas: null,
    ready: false,
    failed: false,
    imgs: null,
    P: {},
    B: {},
    T: {},
    F: {},
  };
  let loading = null,
    running = false,
    raf = 0,
    last = 0,
    acc = 0,
    lastDraw = -1,
    frameNo = 0;
  function stop() {
    releaseYarn();
    running = false;
    if (raf) cancelAnimationFrame(raf);
    raf = 0;
    last = 0;
  }
  function fallback(error) {
    if (process.env.NODE_ENV !== 'production' && error)
      console.warn('Qitta logo is using its static fallback:', error);
    stop();
    R.ready = false;
    R.failed = true;
    for (const el of all) el.removeAttribute('data-ready');
  }
  function loadImg(src) {
    return new Promise((resolve, reject) => {
      const im = new Image();
      im.onload = () => resolve(im);
      im.onerror = () => reject(new Error(`Logo artwork unavailable: ${src}`));
      im.src = src;
    });
  }
  function boot() {
    if (loading) return;
    loading = Promise.all(
      ['bg', 'aux', 'cat'].map((key) => loadImg(`/brand/qitta-living-${key}.png`)),
    )
      .then((imgs) => {
        R.imgs = { bg: imgs[0], aux: imgs[1], cat: imgs[2] };
        R.ready = initGL();
        if (!R.ready) {
          fallback();
          return;
        }
        R.failed = false;
        lastUser = now;
        kick(true);
      })
      .catch(fallback);
  }
  function initGL() {
    const c = R.canvas || document.createElement('canvas');
    if (!R.canvas) {
      c.width = 64;
      c.height = 32;
    }
    const gl = c.getContext('webgl', {
      alpha: true,
      premultipliedAlpha: true,
      antialias: true,
      depth: false,
      stencil: false,
      preserveDrawingBuffer: false,
    });
    if (!gl) throw new Error('WebGL unavailable');
    if (!R.canvas) {
      c.addEventListener('webglcontextlost', (e) => {
        e.preventDefault();
        fallback();
      });
      c.addEventListener('webglcontextrestored', () => {
        try {
          R.ready = initGL();
          R.failed = !R.ready;
          kick(true);
        } catch {
          fallback();
        }
      });
    }
    R.gl = gl;
    R.canvas = c;
    const precision = gl.getShaderPrecisionFormat(gl.FRAGMENT_SHADER, gl.HIGH_FLOAT)?.precision
      ? 'highp'
      : 'mediump';
    const mk = (type, src) => {
      const s = gl.createShader(type);
      gl.shaderSource(s, src);
      gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS))
        throw new Error(`Logo shader unavailable: ${gl.getShaderInfoLog(s)}`);
      return s;
    };
    const prog = (fs, names) => {
      const p = gl.createProgram(),
        vs = mk(gl.VERTEX_SHADER, VS),
        fragment = mk(gl.FRAGMENT_SHADER, `precision ${precision} float;\n${fs}`);
      gl.attachShader(p, vs);
      gl.attachShader(p, fragment);
      gl.bindAttribLocation(p, 0, 'aPos');
      gl.bindAttribLocation(p, 1, 'aUV');
      gl.linkProgram(p);
      gl.deleteShader(vs);
      gl.deleteShader(fragment);
      if (!gl.getProgramParameter(p, gl.LINK_STATUS))
        throw new Error(`Logo program unavailable: ${gl.getProgramInfoLog(p)}`);
      const u = {};
      for (const name of ['uCam', ...names]) u[name] = gl.getUniformLocation(p, name);
      return { p, u };
    };
    R.P.bg = prog(FS_BG, ['uBG', 'uAux', 'uSil', 'uBlur', 'uDark']);
    R.P.tex = prog(FS_TEX, ['uTex', 'uSil']);
    R.P.blur = prog(FS_BLUR, ['uTex', 'uStep']);
    R.P.lid = prog(FS_LID, ['uClose', 'uAA']);
    const buf = (data, usage, target = gl.ARRAY_BUFFER) => {
      const b = gl.createBuffer();
      gl.bindBuffer(target, b);
      gl.bufferData(target, data, usage);
      return b;
    };
    R.B.bg = buf(
      new Float32Array([0, 0, 0, 0, 2023, 0, 2023, 0, 0, 897, 0, 897, 2023, 897, 2023, 897]),
      gl.STATIC_DRAW,
    );
    R.B.fs = buf(
      new Float32Array([-1, -1, 0, 0, 1, -1, 1, 0, -1, 1, 0, 1, 1, 1, 1, 1]),
      gl.STATIC_DRAW,
    );
    R.P.ball = prog(FS_BALL, ['uInv', 'uPx', 'uSil', 'uCol']);
    R.P.thread = prog(FS_THREAD, ['uCol', 'uAA', 'uSil', 'uAlpha']);
    R.B.ball = buf(ballData, gl.DYNAMIC_DRAW);
    R.B.thread = buf(threadData, gl.DYNAMIC_DRAW);
    R.B.pos = buf(posCat, gl.DYNAMIC_DRAW);
    R.B.uv = buf(uvCat, gl.STATIC_DRAW);
    R.B.idx = buf(idxCat, gl.STATIC_DRAW, gl.ELEMENT_ARRAY_BUFFER);
    const lids = [];
    for (const [cx, cy, rx, ry] of RIG.eyes)
      lids.push(
        cx - rx,
        cy - ry,
        -1,
        -1,
        cx + rx,
        cy - ry,
        1,
        -1,
        cx - rx,
        cy + ry,
        -1,
        1,
        cx + rx,
        cy + ry,
        1,
        1,
      );
    R.B.lid = buf(new Float32Array(lids), gl.STATIC_DRAW);
    const tex = (img, premultiply) => {
      const t = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, t);
      gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, gl.NONE);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, premultiply);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, img);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.generateMipmap(gl.TEXTURE_2D);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      return t;
    };
    R.T.bg = tex(R.imgs.bg, false);
    R.T.aux = tex(R.imgs.aux, false);
    R.T.cat = tex(R.imgs.cat, true);
    const fb = (w, h) => {
      const t = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, t);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      const f = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, f);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t, 0);
      if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE)
        throw new Error('Logo buffer unavailable');
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      return { f, t, w, h };
    };
    R.F.sil = fb(SIL_W, SIL_H);
    R.F.tmp = fb(BL_W, BL_H);
    R.F.blur = fb(BL_W, BL_H);
    return !gl.isContextLost();
  }
  function attribs(b) {
    const gl = R.gl;
    gl.bindBuffer(gl.ARRAY_BUFFER, b);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 16, 0);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 16, 8);
  }
  function useTex(unit, t, loc) {
    const gl = R.gl;
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.uniform1i(loc, unit);
  }
  function drawCat(cam, sil) {
    const gl = R.gl,
      P = R.P.tex;
    gl.useProgram(P.p);
    gl.uniform4fv(P.u.uCam, cam);
    gl.uniform1f(P.u.uSil, sil);
    useTex(0, R.T.cat, P.u.uTex);
    gl.bindBuffer(gl.ARRAY_BUFFER, R.B.pos);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, R.B.uv);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, R.B.idx);
    gl.drawElements(gl.TRIANGLES, idxCat.length, gl.UNSIGNED_SHORT, 0);
  }
  function blurPass(src, dst, sx, sy) {
    const gl = R.gl,
      P = R.P.blur;
    gl.bindFramebuffer(gl.FRAMEBUFFER, dst.f);
    gl.viewport(0, 0, dst.w, dst.h);
    gl.useProgram(P.p);
    gl.uniform4f(P.u.uCam, 1, 1, 0, 0);
    gl.uniform2f(P.u.uStep, sx, sy);
    useTex(0, src, P.u.uTex);
    attribs(R.B.fs);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }
  const YARN = [0.83, 0.52, 0.17],
    THREAD = [0.74, 0.45, 0.14];
  const ballData = new Float32Array(16),
    threadData = new Float32Array(TN * 8);
  function yarnGeometry(pxScale) {
    if (!ball.on) return;
    const R = ball.r * Math.max(ball.appear, 0.001) * 1.3;
    const q = [
      [-1, -1],
      [1, -1],
      [-1, 1],
      [1, 1],
    ];
    for (let c = 0; c < 4; c++) {
      ballData[c * 4] = ball.x + q[c][0] * R;
      ballData[c * 4 + 1] = ball.y + q[c][1] * R;
      ballData[c * 4 + 2] = q[c][0] * 1.3;
      ballData[c * 4 + 3] = q[c][1] * 1.3;
    }
    const hw = Math.max(1.8, 0.8 / pxScale);
    let along = 0;
    for (let i = 0; i < TN; i++) {
      const a = Math.max(0, i - 1),
        b = Math.min(TN - 1, i + 1);
      let dx = hx[b] - hx[a],
        dy = hy[b] - hy[a];
      const l = hyp(dx, dy) || 1;
      dx /= l;
      dy /= l;
      if (i > 0) along += hyp(hx[i] - hx[i - 1], hy[i] - hy[i - 1]);
      const o = i * 8;
      threadData[o] = hx[i] - dy * hw;
      threadData[o + 1] = hy[i] + dx * hw;
      threadData[o + 2] = along;
      threadData[o + 3] = 1;
      threadData[o + 4] = hx[i] + dy * hw;
      threadData[o + 5] = hy[i] - dx * hw;
      threadData[o + 6] = along;
      threadData[o + 7] = -1;
    }
  }
  function drawBall(camU, sil, pxScale) {
    const { gl, P, B } = R;
    gl.useProgram(P.ball.p);
    gl.uniform4fv(P.ball.u.uCam, camU);
    gl.uniform1f(P.ball.u.uSil, sil);
    gl.uniform1f(P.ball.u.uPx, 1 / Math.max(0.5, ball.r * Math.max(ball.appear, 0.01) * pxScale));
    gl.uniformMatrix3fv(P.ball.u.uInv, false, ball.M);
    gl.uniform3fv(P.ball.u.uCol, YARN);
    attribs(B.ball, 16);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }
  function drawThread(camU, sil, pxScale) {
    const { gl, P, B } = R;
    gl.useProgram(P.thread.p);
    gl.uniform4fv(P.thread.u.uCam, camU);
    gl.uniform1f(P.thread.u.uSil, sil);
    const hwDev = Math.max(1.8, 0.8 / pxScale) * pxScale;
    gl.uniform1f(P.thread.u.uAA, clamp(1 / hwDev, 0.05, 1));
    gl.uniform1f(P.thread.u.uAlpha, ball.appear);
    gl.uniform3fv(P.thread.u.uCol, THREAD);
    attribs(B.thread, 16);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, TN * 2);
  }
  function drawYarn(cam, sil, scale) {
    if (!ball.on || reduce) return;
    yarnGeometry(scale);
    const { gl, B } = R;
    gl.bindBuffer(gl.ARRAY_BUFFER, B.thread);
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, threadData);
    gl.bindBuffer(gl.ARRAY_BUFFER, B.ball);
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, ballData);
    drawThread(cam, sil, scale);
    drawBall(cam, sil, scale);
  }
  function renderShared() {
    const gl = R.gl;
    buildCat();
    gl.bindBuffer(gl.ARRAY_BUFFER, R.B.pos);
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, posCat);
    gl.disable(gl.SCISSOR_TEST);
    gl.bindFramebuffer(gl.FRAMEBUFFER, R.F.sil.f);
    gl.viewport(0, 0, SIL_W, SIL_H);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    drawYarn([2 / 2024, 2 / 900, -1, -1], 1, 0.25);
    drawCat([2 / 2024, 2 / 900, -1, -1], 1);
    gl.disable(gl.BLEND);
    blurPass(R.F.sil.t, R.F.tmp, 1 / BL_W, 0);
    blurPass(R.F.tmp.t, R.F.blur, 0, 1 / BL_H);
  }
  function renderInto(el) {
    const gl = R.gl,
      c = R.canvas,
      w = el._cv.width,
      h = el._cv.height;
    if (!el._ctx || w < 2 || h < 2) return;
    if (c.width < w || c.height < h) {
      c.width = Math.max(c.width, w);
      c.height = Math.max(c.height, h);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, w, h);
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(0, 0, w, h);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    const s = Math.min(w / BW, h / BH),
      sx = (2 * s) / w,
      sy = (-2 * s) / h;
    const cam = [sx, sy, -(BX + BW / 2) * sx, -(BY + BH / 2) * sy],
      P = R.P.bg;
    gl.useProgram(P.p);
    gl.uniform4fv(P.u.uCam, cam);
    gl.uniform1f(P.u.uDark, el._dark ? 1 : 0);
    useTex(0, R.T.bg, P.u.uBG);
    useTex(1, R.T.aux, P.u.uAux);
    useTex(2, R.F.sil.t, P.u.uSil);
    useTex(3, R.F.blur.t, P.u.uBlur);
    attribs(R.B.bg);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    drawYarn(cam, 0, s);
    drawCat(cam, 0);
    if (cat.closeU > 0.01) {
      const L = R.P.lid;
      gl.useProgram(L.p);
      gl.uniform4fv(L.u.uCam, cam);
      gl.uniform1f(L.u.uClose, cat.closeU);
      gl.uniform1f(L.u.uAA, clamp(1 / Math.max(1, RIG.eyes[0][3] * s), 0.05, 0.6));
      attribs(R.B.lid);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      gl.drawArrays(gl.TRIANGLE_STRIP, 4, 4);
    }
    gl.disable(gl.BLEND);
    gl.disable(gl.SCISSOR_TEST);
    if (gl.isContextLost()) {
      fallback();
      return;
    }
    el._ctx.clearRect(0, 0, w, h);
    el._ctx.drawImage(c, 0, c.height - h, w, h, 0, 0, w, h);
    el._hit.hidden = reduce || !ball.on;
    if (!el._hit.hidden) {
      el._hit.style.left = 50 + (((ball.x - BX - BW / 2) * s) / w) * 100 + '%';
      el._hit.style.top = 50 + (((ball.y - BY - BH / 2) * s) / h) * 100 + '%';
    }
    if (!el.hasAttribute('data-ready')) el.setAttribute('data-ready', '');
  }
  function sizeOf(el) {
    const r = el.getBoundingClientRect(),
      d = Math.min(window.devicePixelRatio || 1, 3);
    const w = Math.max(1, Math.round(r.width * d)),
      h = Math.max(1, Math.round(r.height * d));
    if (el._cv.width !== w || el._cv.height !== h) {
      el._cv.width = w;
      el._cv.height = h;
    }
    el._rect = r;
    el._sized = true;
  }
  function themeOf(el) {
    const forced = el.getAttribute('theme');
    if (forced === 'dark' || forced === 'light') {
      el._dark = forced === 'dark';
      return;
    }
    const m = /rgba?\(([\d.]+)[ ,]+([\d.]+)[ ,]+([\d.]+)/.exec(getComputedStyle(el).color || '');
    el._dark = m ? (0.2126 * m[1] + 0.7152 * m[2] + 0.0722 * m[3]) / 255 > 0.55 : false;
  }
  function paint(el) {
    if (!el._sized) sizeOf(el);
    if (R.ready) {
      try {
        renderInto(el);
      } catch {
        fallback();
      }
    }
  }
  function frame(tms) {
    raf = 0;
    if (!running || !R.ready || reduce || document.hidden) {
      stop();
      return;
    }
    const t = tms / 1000,
      dt = clamp(last ? t - last : 1 / 60, 0, 0.05);
    last = t;
    acc += dt;
    while (acc >= 1 / 120) {
      step(1 / 120);
      acc -= 1 / 120;
    }
    frameNo++;
    const lively =
      ball.grabbed ||
      (ball.on && hyp(ball.vx, ball.vy) > 80) ||
      cat.flickT >= 0 ||
      cat.blinkT >= 0 ||
      near > 0 ||
      Math.abs(cat.eL.v) + Math.abs(cat.eR.v) > 0.5;
    const gap = lively ? 0 : cat.sleepy > 0.6 ? 1 / 12 : 1 / 30;
    if (now - lastDraw >= gap - 1e-4) {
      lastDraw = now;
      try {
        renderShared();
        for (const el of all)
          if (el._visible) {
            if (frameNo % 30 === 0) themeOf(el);
            paint(el);
          }
      } catch {
        fallback();
      }
    }
    if (running) raf = requestAnimationFrame(frame);
  }
  function kick(force = false) {
    if (!R.ready) {
      stop();
      return;
    }
    const want = !reduce && !document.hidden && [...all].some((el) => el._visible && el._ctx);
    if (want && !running) {
      running = true;
      last = 0;
      raf = requestAnimationFrame(frame);
    } else if (!want) stop();
    if (force && all.size) {
      try {
        renderShared();
        for (const el of all) {
          themeOf(el);
          paint(el);
        }
      } catch {
        fallback();
      }
    }
  }
  const io =
    'IntersectionObserver' in window
      ? new IntersectionObserver((entries) => {
          for (const e of entries) if (all.has(e.target)) e.target._visible = e.isIntersecting;
          if (ptr && !ptr.el._visible) releaseYarn();
          kick();
        })
      : null;
  const ro =
    'ResizeObserver' in window
      ? new ResizeObserver((entries) => {
          for (const e of entries)
            if (all.has(e.target)) {
              sizeOf(e.target);
              paint(e.target);
            }
        })
      : null;
  document.addEventListener('visibilitychange', () => kick());
  const wake = (e) => {
    if (!all.size || reduce) return;
    lastUser = now;
    if (e?.clientX != null)
      for (const el of all) {
        if (!el._visible) continue;
        const r = el._rect || el.getBoundingClientRect();
        const dx = Math.max(r.left - e.clientX, 0, e.clientX - r.right),
          dy = Math.max(r.top - e.clientY, 0, e.clientY - r.bottom);
        if (Math.hypot(dx, dy) < 120) {
          near = 1.2;
          break;
        }
      }
  };
  window.addEventListener('pointermove', wake, { passive: true });
  window.addEventListener('pointerdown', wake, { passive: true });
  window.addEventListener(
    'scroll',
    () => {
      lastUser = now;
      for (const el of all) el._rect = null;
    },
    { passive: true, capture: true },
  );
  window.addEventListener(
    'keydown',
    () => {
      lastUser = now;
    },
    { passive: true },
  );
  window.addEventListener('resize', () => {
    for (const el of all) el._sized = false;
    kick(true);
  });
  const onMotion = () => {
    reduce = !!motion.matches;
    if (reduce) {
      stop();
      cat.eL.x = cat.eR.x = cat.eL.v = cat.eR.v = cat.closeU = 0;
      cat.blinkT = cat.flickT = -1;
      cat.flickAmt = cat.sleepy = cat.tw = near = 0;
      tang.fill(0);
      tangV.fill(0);
      px.set(rpx);
      py.set(rpy);
    }
    lastUser = now;
    kick(true);
  };
  if (motion?.addEventListener) motion.addEventListener('change', onMotion);
  else if (motion?.addListener) motion.addListener(onMotion);
  new MutationObserver(() => kick(true)).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ['data-theme', 'class', 'style'],
  });

  function releaseYarn() {
    if (!ptr) return;
    const { el, id } = ptr;
    ptr = null;
    ball.grabbed = false;
    if (el._hit.hasPointerCapture(id)) el._hit.releasePointerCapture(id);
  }
  function bindYarn(el) {
    const hitArea = el._hit;
    let suppressUntil = -1;
    el.addEventListener(
      'pointerdown',
      () => {
        suppressUntil = -1;
      },
      true,
    );
    hitArea.addEventListener('pointerdown', (e) => {
      if (ptr || reduce || !R.ready || !ball.on || e.button !== 0 || e.isPrimary === false) return;
      const r = el.getBoundingClientRect(),
        scale = Math.min(r.width / BW, r.height / BH);
      if (!scale) return;
      ptr = {
        el,
        id: e.pointerId,
        x: ball.x,
        y: ball.y,
        startX: ball.x,
        startY: ball.y,
        clientX: e.clientX,
        clientY: e.clientY,
        scale,
        dragged: false,
        samples: [[e.timeStamp, ball.x, ball.y]],
      };
      ball.gx = ball.gy = 0;
      ball.grabbed = true;
      hitArea.setPointerCapture(e.pointerId);
    });
    const track = (e) => {
      if (ptr?.el !== el || e.pointerId !== ptr.id) return;
      const dx = e.clientX - ptr.clientX,
        dy = e.clientY - ptr.clientY;
      if (!ptr.dragged && hyp(dx, dy) < 5) return;
      ptr.dragged = true;
      ptr.x = ptr.startX + dx / ptr.scale;
      ptr.y = ptr.startY + dy / ptr.scale;
      ptr.samples.push([e.timeStamp, ptr.x, ptr.y]);
      while (ptr.samples.length > 1 && e.timeStamp - ptr.samples[0][0] > 120) ptr.samples.shift();
    };
    hitArea.addEventListener('pointermove', track);
    hitArea.addEventListener('pointerup', (e) => {
      if (ptr?.el !== el || e.pointerId !== ptr.id) return;
      track(e);
      if (ptr.dragged) {
        const [t, x, y] = ptr.samples[0],
          dt = Math.max(0.016, (e.timeStamp - t) / 1000);
        ball.vx = clamp((ptr.x - x) / dt, -3600, 3600);
        ball.vy = clamp((ptr.y - y) / dt, -3600, 3600);
        suppressUntil = e.timeStamp + 600;
      }
      releaseYarn();
    });
    for (const event of ['lostpointercapture', 'pointercancel'])
      hitArea.addEventListener(event, (e) => {
        if (ptr?.el === el && ptr.id === e.pointerId) releaseYarn();
      });
    el.addEventListener(
      'click',
      (e) => {
        if (e.detail && e.timeStamp <= suppressUntil) {
          e.preventDefault();
          e.stopImmediatePropagation();
          suppressUntil = -1;
        }
      },
      true,
    );
  }
  class QittaLogo extends HTMLElement {
    static get observedAttributes() {
      return ['theme'];
    }
    constructor() {
      super();
      const root = this.attachShadow({ mode: 'open' });
      root.innerHTML = `<style>
        :host{display:inline-block;position:relative;height:44px;aspect-ratio:${BW / BH};vertical-align:middle;contain:layout paint;-webkit-tap-highlight-color:transparent}
        :host([hidden]){display:none}
        canvas{display:none;position:absolute;inset:0;width:100%;height:100%;pointer-events:none}
        :host([data-ready]) canvas{display:block}
        :host([data-ready]) slot{display:none}
        .yarn-hit{display:none;position:absolute;width:24px;height:24px;border-radius:50%;transform:translate(-50%,-50%);touch-action:none;cursor:grab;user-select:none}
        :host([data-ready]) .yarn-hit:not([hidden]){display:block}
        @media(pointer:coarse){.yarn-hit{width:44px;height:44px}}
        @media(prefers-reduced-motion:reduce){:host([data-ready]) canvas{display:none}:host([data-ready]) slot{display:block}}
      </style><slot></slot><canvas part="canvas" aria-hidden="true"></canvas><span class="yarn-hit" aria-hidden="true" hidden></span>`;
      this._hit = root.querySelector('.yarn-hit');
      bindYarn(this);
      this._cv = root.querySelector('canvas');
      this._ctx = this._cv.getContext('2d');
      this._visible = false;
      this._dark = false;
      this._sized = false;
      this._rect = null;
      const greet = () => {
        lastUser = now;
        near = 1.5;
        if (!reduce && R.ready && cat.flickT < 0) {
          flick(rand(0.6, 0.8));
          cat.eL.v += 7;
          cat.eR.v += 7;
        }
      };
      this.addEventListener('pointerenter', greet, { passive: true });
      this.addEventListener('pointerdown', greet, { passive: true });
    }
    connectedCallback() {
      all.add(this);
      this._visible = !io;
      io?.observe(this);
      ro?.observe(this);
      themeOf(this);
      sizeOf(this);
      boot();
      if (R.ready) kick(true);
    }
    disconnectedCallback() {
      if (ptr?.el === this) releaseYarn();
      all.delete(this);
      this._visible = false;
      io?.unobserve(this);
      ro?.unobserve(this);
      kick();
    }
    attributeChangedCallback() {
      if (this.isConnected) {
        themeOf(this);
        paint(this);
      }
    }
  }
  customElements.define('qitta-logo', QittaLogo);
}
