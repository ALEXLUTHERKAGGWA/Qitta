import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const rig = JSON.parse(readFileSync(new URL('../lib/qitta-logo-rig.json', import.meta.url)));
const source = readFileSync(new URL('../lib/qitta-logo.js', import.meta.url), 'utf8')
  .replace(/import RIG[^;]+;/, '')
  .replace('export function registerQittaLogo', 'function registerQittaLogo');

// Exercise the real renderer lifecycle with controlled browser events and a GL sink.
function fixture({ reduced = false, webgl = true, imageFailure = false } = {}) {
  const callbacks = new Map(),
    definitions = new Map(),
    frames = [],
    balls = [],
    threads = [],
    canvases = [];
  let id = 0,
    time = 0,
    loads = 0,
    intersection;
  const motion = Object.assign(new EventTarget(), { matches: reduced });
  const gl = new Proxy(
    {
      lost: false,
      getShaderPrecisionFormat: () => ({ precision: 23 }),
      getShaderParameter: () => true,
      getProgramParameter: () => true,
      checkFramebufferStatus: () => 'FRAMEBUFFER_COMPLETE',
      isContextLost() {
        return this.lost;
      },
      bufferSubData(_target, _offset, data) {
        assert(data.every(Number.isFinite), 'the animated mesh must remain finite');
        if (data.length === 16) balls.push(Array.from(data));
        else if (data.length === 160) threads.push(Array.from(data));
        else frames.push(Array.from(data));
      },
    },
    {
      get(target, name) {
        if (name in target) return target[name];
        if (/^[A-Z_0-9]+$/.test(name)) return name;
        return () => ({});
      },
    },
  );
  class Canvas extends EventTarget {
    width = 300;
    height = 150;
    copies = 0;
    getContext(type) {
      if (type === 'webgl') return webgl ? gl : null;
      return {
        clearRect() {},
        drawImage: () => {
          this.copies++;
        },
      };
    }
  }
  class Element extends EventTarget {
    attributes = new Map();
    isConnected = false;
    attachShadow() {
      const canvas = new Canvas();
      const hit = Object.assign(new EventTarget(), {
        style: {},
        setPointerCapture(id) {
          this.capture = id;
        },
        hasPointerCapture(id) {
          return this.capture === id;
        },
        releasePointerCapture() {
          this.capture = null;
        },
      });
      return (this.shadowRoot = {
        querySelector: (selector) => (selector === 'canvas' ? canvas : hit),
      });
    }
    getBoundingClientRect() {
      return { left: 0, top: 0, right: 176, bottom: 85, width: 176, height: 85 };
    }
    hasAttribute(name) {
      return this.attributes.has(name);
    }
    getAttribute(name) {
      return this.attributes.get(name) ?? null;
    }
    setAttribute(name, value) {
      this.attributes.set(name, value);
    }
    removeAttribute(name) {
      this.attributes.delete(name);
    }
  }
  class IO {
    constructor(callback) {
      intersection = callback;
    }
    observe() {}
    unobserve() {}
  }
  class Observer {
    observe() {}
    unobserve() {}
  }
  class Image {
    set src(value) {
      this.url = value;
      loads++;
      queueMicrotask(() => (imageFailure ? this.onerror() : this.onload()));
    }
  }
  const document = Object.assign(new EventTarget(), {
    hidden: false,
    documentElement: {},
    createElement: () => {
      const canvas = new Canvas();
      canvases.push(canvas);
      return canvas;
    },
  });
  const customElements = {
    get: (name) => definitions.get(name),
    define: (name, value) => definitions.set(name, value),
  };
  const window = Object.assign(new EventTarget(), {
    customElements,
    IntersectionObserver: IO,
    ResizeObserver: Observer,
    matchMedia: () => motion,
    devicePixelRatio: 1,
  });
  const context = vm.createContext({
    RIG: rig,
    Math: Object.assign(Object.create(Math), { random: () => 0.5 }),
    window,
    document,
    customElements,
    HTMLElement: Element,
    Image,
    IntersectionObserver: IO,
    ResizeObserver: Observer,
    MutationObserver: Observer,
    getComputedStyle: () => ({ color: 'rgb(30, 30, 30)' }),
    requestAnimationFrame: (callback) => {
      callbacks.set(++id, callback);
      return id;
    },
    cancelAnimationFrame: (key) => callbacks.delete(key),
    process: { env: { NODE_ENV: 'production' } },
  });
  vm.runInContext(source + '\nregisterQittaLogo(); registerQittaLogo();', context);
  const connect = (element = new (definitions.get('qitta-logo'))()) => {
    element.isConnected = true;
    element.connectedCallback();
    intersection([{ target: element, isIntersecting: true }]);
    return element;
  };
  return {
    connect,
    gl,
    frames,
    balls,
    threads,
    canvases,
    callbacks,
    motion,
    document,
    get loads() {
      return loads;
    },
    ready: () => new Promise((resolve) => setImmediate(resolve)),
    disconnect(element) {
      element.isConnected = false;
      element.disconnectedCallback();
    },
    visible(element, visible) {
      intersection([{ target: element, isIntersecting: visible }]);
    },
    tick(count = 1) {
      for (let i = 0; i < count; i++) {
        time += 1000 / 60;
        const pending = [...callbacks.values()];
        callbacks.clear();
        for (const callback of pending) callback(time);
      }
    },
  };
}

test('header and footer share assets and one renderer across reconnects', async () => {
  const f = fixture(),
    header = f.connect(),
    footer = f.connect();
  await f.ready();
  assert(header.hasAttribute('data-ready'));
  assert(footer.hasAttribute('data-ready'));
  assert.equal(f.loads, 3);
  assert.equal(f.canvases.length, 1);
  assert.equal(f.callbacks.size, 1);
  const rest = f.frames.at(-1);
  f.tick(180);
  assert.notDeepEqual(f.frames.at(-1), rest, 'tail and ear vertices should move');
  f.disconnect(header);
  f.disconnect(footer);
  assert.equal(f.callbacks.size, 0);
  f.connect(header);
  f.tick();
  assert.equal(f.loads, 3);
  assert.equal(f.canvases.length, 1);
  assert.equal(f.callbacks.size, 1);
});

test('off-screen copies and hidden tabs suspend the animation loop', async () => {
  const f = fixture(),
    logo = f.connect();
  await f.ready();
  f.visible(logo, false);
  assert.equal(f.callbacks.size, 0);
  f.visible(logo, true);
  assert.equal(f.callbacks.size, 1);
  f.document.hidden = true;
  f.document.dispatchEvent(new Event('visibilitychange'));
  assert.equal(f.callbacks.size, 0);
  f.document.hidden = false;
  f.document.dispatchEvent(new Event('visibilitychange'));
  assert.equal(f.callbacks.size, 1);
});

test('reduced motion stays still initially and after preference changes', async () => {
  const f = fixture({ reduced: true }),
    logo = f.connect();
  await f.ready();
  const rest = f.frames.at(-1);
  assert(logo.hasAttribute('data-ready'));
  logo.dispatchEvent(new Event('pointerenter'));
  f.tick(30);
  assert.equal(f.callbacks.size, 0);
  assert.deepEqual(f.frames.at(-1), rest);
  f.motion.matches = false;
  f.motion.dispatchEvent(new Event('change'));
  f.tick(30);
  assert.notDeepEqual(f.frames.at(-1), rest);
  f.motion.matches = true;
  f.motion.dispatchEvent(new Event('change'));
  assert.equal(f.callbacks.size, 0);
  assert.deepEqual(f.frames.at(-1), rest);
});

for (const options of [{ imageFailure: true }, { webgl: false }])
  test(`static artwork remains available on ${options.imageFailure ? 'asset' : 'WebGL'} failure`, async () => {
    const f = fixture(options),
      logo = f.connect();
    await f.ready();
    assert.equal(logo.hasAttribute('data-ready'), false);
    assert.equal(f.callbacks.size, 0);
  });

test('context loss reveals fallback and restoration resumes the shared renderer', async () => {
  const f = fixture(),
    logo = f.connect();
  await f.ready();
  f.gl.lost = true;
  f.canvases[0].dispatchEvent(new Event('webglcontextlost', { cancelable: true }));
  assert.equal(logo.hasAttribute('data-ready'), false);
  assert.equal(f.callbacks.size, 0);
  f.gl.lost = false;
  f.canvases[0].dispatchEvent(new Event('webglcontextrestored'));
  assert(logo.hasAttribute('data-ready'));
  assert.equal(f.callbacks.size, 1);
  assert.equal(f.canvases.length, 1);
});

test('yarn drops into both logos with its strand and distinguishes a toss from a tap', async () => {
  const f = fixture(),
    h = f.connect(),
    footer = f.connect();
  await f.ready();
  f.tick(45);
  assert.equal(f.balls.length, 0);
  f.tick(18);
  assert(f.balls.length > 0 && f.threads.length > 0);
  assert.deepEqual(h._hit.style, footer._hit.style);
  const position = () => (f.balls.at(-1)[1] + f.balls.at(-1)[13]) / 2;
  const y = position();
  f.tick(12);
  assert(position() > y);
  const pointer = (type, x, y, t) => {
    const event = Object.assign(new Event(type), {
      pointerId: 1,
      button: 0,
      clientX: x,
      clientY: y,
    });
    Object.defineProperty(event, 'timeStamp', { value: t });
    h._hit.dispatchEvent(event);
  };
  const click = (time) => {
    const e = Object.assign(new Event('click', { cancelable: true }), { detail: 1 });
    Object.defineProperty(e, 'timeStamp', { value: time });
    return h.dispatchEvent(e);
  };
  pointer('pointerdown', 50, 40, 10);
  pointer('pointerup', 50, 40, 20);
  assert(click(21));
  pointer('pointerdown', 50, 40, 30);
  pointer('pointermove', 57, 25, 60);
  f.tick(4);
  pointer('pointerup', 60, 17, 90);
  assert.equal(h._hit.capture, null);
  assert.equal(click(91), false);
  const before = position();
  f.tick(3);
  assert(position() < before);
});
