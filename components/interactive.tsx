'use client';

import { useEffect } from 'react';

/**
 * Progressive-enhancement motion layer (Forest + Cream refresh).
 * Everything here is decorative: it never blocks input, respects
 * prefers-reduced-motion, and leaves the page fully usable without JS.
 */
export function Interactive() {
  useEffect(() => {
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
    if (reduced.matches) return;
    const fine = window.matchMedia('(pointer: fine)').matches;
    document.documentElement.classList.add('js-motion');
    const cleanups: Array<() => void> = [];

    /* ---- scroll reveal + count-up ---- */
    const revealSelector =
      '.trust-inner > div, .section-heading, .steps article, .guide-card, .rescuer-cta, .cat-card, .happy-card, .info-card';
    const seen = new WeakSet<Element>();
    const io = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          entry.target.classList.add('revealed');
          io.unobserve(entry.target);
          entry.target.querySelectorAll<HTMLElement>('[data-count]').forEach(countUp);
          if ((entry.target as HTMLElement).dataset?.count) countUp(entry.target as HTMLElement);
        }
      },
      { threshold: 0.12, rootMargin: '0px 0px -6% 0px' },
    );
    function countUp(el: HTMLElement) {
      const target = Number(el.dataset.count);
      if (!Number.isFinite(target) || el.dataset.counted) return;
      el.dataset.counted = '1';
      const start = performance.now();
      const tick = (now: number) => {
        const p = Math.min(1, (now - start) / 900);
        el.textContent = String(Math.round(target * (1 - Math.pow(1 - p, 3))));
        if (p < 1) requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    }
    const scan = () => {
      document.querySelectorAll(revealSelector).forEach((el) => {
        if (seen.has(el)) return;
        seen.add(el);
        el.classList.add('reveal');
        io.observe(el);
      });
      // Admin stat numbers count up when they scroll into view.
      document.querySelectorAll<HTMLElement>('.stats-grid strong').forEach((el) => {
        const n = Number(el.textContent?.replace(/[^\d]/g, ''));
        if (Number.isFinite(n) && n > 0 && !el.dataset.count) {
          el.dataset.count = String(n);
          io.observe(el);
        }
      });
    };
    scan();
    let scanTimer = 0;
    const mo = new MutationObserver(() => {
      window.clearTimeout(scanTimer);
      scanTimer = window.setTimeout(scan, 120);
    });
    mo.observe(document.body, { childList: true, subtree: true });
    cleanups.push(() => {
      io.disconnect();
      mo.disconnect();
      window.clearTimeout(scanTimer);
    });

    if (fine) {
      /* ---- 3D tilt + highlight on cards (delegated) ---- */
      let tiltEl: HTMLElement | null = null;
      const onMove = (event: PointerEvent) => {
        const card = (event.target as HTMLElement).closest<HTMLElement>('.cat-card, .guide-card');
        if (tiltEl && tiltEl !== card) resetTilt(tiltEl);
        tiltEl = card;
        if (!card) return;
        const r = card.getBoundingClientRect();
        const x = (event.clientX - r.left) / r.width;
        const y = (event.clientY - r.top) / r.height;
        card.style.setProperty('--ry', `${(x - 0.5) * 7}deg`);
        card.style.setProperty('--rx', `${(0.5 - y) * 7}deg`);
        card.style.setProperty('--mx', `${x * 100}%`);
        card.style.setProperty('--my', `${y * 100}%`);
      };
      const resetTilt = (el: HTMLElement) => {
        el.style.removeProperty('--rx');
        el.style.removeProperty('--ry');
      };
      const onLeave = () => {
        if (tiltEl) resetTilt(tiltEl);
        tiltEl = null;
      };
      document.addEventListener('pointermove', onMove, { passive: true });
      document.documentElement.addEventListener('pointerleave', onLeave);
      cleanups.push(() => {
        document.removeEventListener('pointermove', onMove);
        document.documentElement.removeEventListener('pointerleave', onLeave);
      });

      /* ---- hero parallax (pointer) ---- */
      const hero = document.querySelector<HTMLElement>('.hero-visual');
      if (hero) {
        const onHero = (event: PointerEvent) => {
          const r = hero.getBoundingClientRect();
          hero.style.setProperty('--px', String((event.clientX - r.left) / r.width - 0.5));
          hero.style.setProperty('--py', String((event.clientY - r.top) / r.height - 0.5));
        };
        const offHero = () => {
          hero.style.setProperty('--px', '0');
          hero.style.setProperty('--py', '0');
        };
        hero.addEventListener('pointermove', onHero, { passive: true });
        hero.addEventListener('pointerleave', offHero);
        cleanups.push(() => {
          hero.removeEventListener('pointermove', onHero);
          hero.removeEventListener('pointerleave', offHero);
        });
      }

      /* ---- yarn cursor trail (desktop only, canvas, brass dots) ---- */
      const canvas = document.createElement('canvas');
      canvas.className = 'yarn-trail';
      canvas.setAttribute('aria-hidden', 'true');
      document.body.appendChild(canvas);
      const ctx = canvas.getContext('2d');
      type Dot = { x: number; y: number; r: number; life: number };
      const dots: Dot[] = [];
      let raf = 0;
      let last = 0;
      const resize = () => {
        canvas.width = window.innerWidth;
        canvas.height = window.innerHeight;
      };
      resize();
      const draw = () => {
        if (!ctx) return;
        ctx.clearRect(0, 0, canvas.width, canvas.height);
        for (let i = dots.length - 1; i >= 0; i--) {
          const d = dots[i];
          d.life -= 0.03;
          d.y -= 0.35;
          if (d.life <= 0) {
            dots.splice(i, 1);
            continue;
          }
          ctx.beginPath();
          ctx.arc(d.x, d.y, d.r * d.life, 0, Math.PI * 2);
          ctx.fillStyle = `rgba(176, 141, 76, ${0.45 * d.life})`;
          ctx.fill();
        }
        raf = dots.length ? requestAnimationFrame(draw) : 0;
      };
      const onTrail = (event: PointerEvent) => {
        const now = performance.now();
        if (now - last < 40 || dots.length > 42) return;
        last = now;
        dots.push({
          x: event.clientX + (Math.random() - 0.5) * 8,
          y: event.clientY + (Math.random() - 0.5) * 8,
          r: 3.5 + Math.random() * 2.5,
          life: 1,
        });
        if (!raf) raf = requestAnimationFrame(draw);
      };
      window.addEventListener('resize', resize);
      document.addEventListener('pointermove', onTrail, { passive: true });
      cleanups.push(() => {
        window.removeEventListener('resize', resize);
        document.removeEventListener('pointermove', onTrail);
        if (raf) cancelAnimationFrame(raf);
        canvas.remove();
      });
    }

    /* ---- gentle hero scroll parallax ---- */
    const heroImg = document.querySelector<HTMLElement>('.hero-image > img');
    if (heroImg) {
      let ticking = false;
      const onScroll = () => {
        if (ticking) return;
        ticking = true;
        requestAnimationFrame(() => {
          ticking = false;
          const y = Math.min(window.scrollY, 600);
          heroImg.style.setProperty('--scroll-shift', `${y * 0.045}px`);
        });
      };
      window.addEventListener('scroll', onScroll, { passive: true });
      cleanups.push(() => window.removeEventListener('scroll', onScroll));
    }

    return () => {
      document.documentElement.classList.remove('js-motion');
      cleanups.forEach((fn) => fn());
    };
  }, []);

  return null;
}
