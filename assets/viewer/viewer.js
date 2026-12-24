import * as THREE from './three.module.min.js';

/* ==========================================================================
 * PANO 360 Pro — VR 实景漫游查看器 (three.js r160)
 * 设计基准：vr.fang.com 移动端全屏全景（顶部渐变标题栏 / 底部场景卡片条 /
 * 白色选中描边 / 信息行 / 品牌页脚），并扩展：惯性拖拽、双指缩放、小行星、
 * 3D 户型、平面图、滤镜、热点与标签编辑、场景列表、本地桥接。
 * ========================================================================== */

const DEG = Math.PI / 180;
const $ = (id) => document.getElementById(id);
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const norm360 = (v) => ((v % 360) + 360) % 360;
const round1 = (v) => Math.round(v * 10) / 10;
const lerp = (a, b, t) => a + (b - a) * t;
const damp = (a, b, lambda, dt) => a + (b - a) * (1 - Math.exp(-lambda * dt));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const escAttr = esc;

/* ------------------------------ 图标 ------------------------------ */
const ICON = (paths, extra = '') => `<svg viewBox="0 0 24 24" ${extra}>${paths}</svg>`;
const ICONS = {
  back: ICON('<path d="M15 4.5L7.5 12l7.5 7.5"/>'),
  refresh: ICON('<path d="M20 12a8 8 0 1 1-2.35-5.65"/><path d="M20 4.5V10h-5.5"/>'),
  close: ICON('<path d="M6 6l12 12M18 6L6 18"/>'),
  plus: ICON('<path d="M12 5v14M5 12h14"/>'),
  arrowRight: ICON('<path d="M4.5 12h14M12.5 6l6 6-6 6"/>'),
  auto: ICON('<circle cx="12" cy="12" r="9"/><path d="M15.6 8.4l-2.1 5.1-5.1 2.1 2.1-5.1z"/>'),
  planet: ICON('<circle cx="12" cy="12" r="4.6"/><ellipse cx="12" cy="12" rx="10" ry="3.4" transform="rotate(-22 12 12)"/>'),
  dollhouse: ICON('<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9z"/><path d="M12 12l8-4.5M12 12v9M12 12L4 7.5"/>'),
  plan: ICON('<path d="M3 6l6-2 6 2 6-2v14l-6 2-6-2-6 2z"/><path d="M9 4v14M15 6v14"/>'),
  filter: ICON('<path d="M4 7h9M18.5 7H20M4 17h1.5M11 17h9"/><circle cx="15.8" cy="7" r="2.4"/><circle cx="8.2" cy="17" r="2.4"/>'),
  hotspot: ICON('<path d="M12 21s7-5.2 7-11a7 7 0 1 0-14 0c0 5.8 7 11 7 11z"/><circle cx="12" cy="10" r="2.3"/>'),
  label: ICON('<path d="M3.5 12.2l8.6-8.7h8.2v8.2l-8.7 8.6z"/><circle cx="16" cy="8" r="1.4"/>'),
  download: ICON('<path d="M12 4v11M7.6 10.8L12 15.2l4.4-4.4"/><path d="M4.5 20h15"/>'),
  share: ICON('<circle cx="6" cy="12" r="2.5"/><circle cx="17.2" cy="5.8" r="2.5"/><circle cx="17.2" cy="18.2" r="2.5"/><path d="M8.2 10.8l6.8-3.7M8.2 13.2l6.8 3.7"/>'),
  pano: ICON('<rect x="3" y="6" width="18" height="12" rx="3.2"/><circle cx="8.4" cy="11" r="1.5"/><path d="M4 17l5-4 3 2.5 4-3 4 3.5"/>'),
};

const TOOL_DEFS = [
  { id: 'auto', icon: ICONS.auto, label: '自动巡航' },
  { id: 'planet', icon: ICONS.planet, label: '小行星' },
  { id: 'dollhouse', icon: ICONS.dollhouse, label: '3D 户型' },
  { id: 'plan', icon: ICONS.plan, label: '平面图' },
  { id: 'filter', icon: ICONS.filter, label: '滤镜' },
  { id: 'hotspot', icon: ICONS.hotspot, label: '热点编辑' },
  { id: 'label', icon: ICONS.label, label: '添加标签' },
];

const FILTERS = {
  none: 'none',
  cinema: 'saturate(1.16) contrast(1.08) brightness(1.03)',
  cyber: 'saturate(1.32) contrast(1.1) hue-rotate(-10deg) brightness(1.02)',
  warm: 'sepia(0.2) saturate(1.2) brightness(1.05) contrast(1.02)',
  bw: 'grayscale(1) contrast(1.2) brightness(1.04)',
};
const FILTER_LABELS = [
  ['none', '原图'],
  ['cinema', '电影'],
  ['cyber', '赛博'],
  ['warm', '暖阳'],
  ['bw', '黑白'],
];

/* ------------------------------ DOM ------------------------------ */
const app = $('app');
const canvas = $('gl');
const overlay = $('overlay');
const dhLabelsEl = $('dh-labels');
const topbar = $('topbar');
const btnBack = $('btn-back');
const btnTitle = $('btn-title');
const btnRefresh = $('btn-refresh');
const titleText = $('title-text');
const toolsEl = $('tools');
const filterPanel = $('filter-panel');
const planPanel = $('plan-panel');
const planCanvas = $('plan-canvas');
const watermarkEl = $('watermark');
const stripEl = $('strip');
const avatarBtn = $('avatar-btn');
const avatarEl = $('avatar');
const infoTitleEl = $('info-title');
const infoSubEl = $('info-sub');
const actionBtn = $('action-btn');
const footerLeftEl = $('footer-left');
const footerRightEl = $('footer-right');
const sceneSheet = $('scene-sheet');
const sheetTitle = $('sheet-title');
const sheetGrid = $('sheet-grid');
const sheetClose = $('sheet-close');
const toastEl = $('toast');
const fadeEl = $('fade');
const loadingEl = $('loading');
const loadingText = $('loading-text');
const retryBtn = $('retry-btn');
const emptyEl = $('empty');
const emptyText = $('empty-text');
const editBar = $('edit-bar');
const btnPlace = $('btn-place-hotspot');

/* ------------------------------ 桥接 ------------------------------ */
const channel = typeof window.PanoBridge !== 'undefined' ? window.PanoBridge : null;
const bridge = {
  available: !!channel,
  post(type, payload = {}) {
    const msg = JSON.stringify({ type, ...payload });
    if (channel && typeof channel.postMessage === 'function') {
      try {
        channel.postMessage(msg);
      } catch (_) {
        /* ignore */
      }
    }
    // 便于独立浏览器调试与自动化测试
    window.__panoEvents = window.__panoEvents || [];
    window.__panoEvents.push({ type, ...payload });
    if (window.__panoEvents.length > 60) window.__panoEvents.shift();
  },
};

/* ------------------------------ 状态 ------------------------------ */
const state = {
  manifest: null,
  ui: {},
  features: {},
  scenes: [],
  sceneById: new Map(),
  sceneId: null,
  runtime: null,
  markers: [],
  ready: false,
  paused: false,
  transitioning: false,

  // 相机（度）
  yaw: 0,
  pitch: 0,
  fov: 75,
  targetFov: 75,
  vYaw: 0,
  vPitch: 0,
  savedView: null,

  // 小行星
  planet: 0,
  planetTarget: 0,
  planetYaw: 0,
  planetTilt: 0,
  planetZoom: 1.15,
  planetZoomTarget: 1.15,
  vPlanet: 0,
  vTilt: 0,

  autoRotate: false,
  filter: 'none',
  editHotspots: false,
  mode: 'pano',

  // 3D 户型
  dh: null,
  dollhouseReady: false,
  vAz: 0,

  w: window.innerWidth,
  h: window.innerHeight,
  aspect: 1,
};

/* ------------------------------ three.js ------------------------------ */
let renderer;
let fsScene;
let fsCam;
let fsMesh;
let uCube;
let uFwd;
let uRight;
let uUp;
let uTanHalf;
let uAspect;
let uPlanet;
let uPlanetZoom;
let uPlanetRot;

let dhScene;
let dhCam;
let dhGroup = null;
let dhGrid = null;
const dhRooms = [];
const dhPickables = [];
const texCache = new Map();
const planetMat = new THREE.Matrix4();
const tmpMat = new THREE.Matrix4();
const raycaster = new THREE.Raycaster();
const ndcVec = new THREE.Vector2();

const FRAG = `
uniform samplerCube uCube;
uniform vec3 uFwd;
uniform vec3 uRight;
uniform vec3 uUp;
uniform float uTanHalf;
uniform float uAspect;
uniform float uPlanet;
uniform mat3 uPlanetRot;
uniform float uPlanetZoom;
varying vec2 vUv;

void main() {
  vec2 ndc = vUv * 2.0 - 1.0;
  vec3 dNormal = normalize(
    uFwd + uRight * (ndc.x * uAspect * uTanHalf) + uUp * (ndc.y * uTanHalf)
  );

  vec2 p = vec2((vUv.x - 0.5) * uAspect, (vUv.y - 0.5)) * (2.0 / max(uPlanetZoom, 0.05));
  float r = length(p);
  float theta = 2.0 * atan(r);
  float phi = atan(p.y, p.x);
  vec3 dPlanet = vec3(sin(theta) * cos(phi), -cos(theta), sin(theta) * sin(phi));
  dPlanet = uPlanetRot * dPlanet;

  vec3 dir = normalize(mix(dNormal, dPlanet, uPlanet));
  vec3 col = textureCube(uCube, dir).rgb;
  gl_FragColor = vec4(col, 1.0);
  #include <colorspace_fragment>
}
`;

const VERT = `
varying vec2 vUv;
void main() {
  vUv = uv;
  gl_Position = vec4(position.xy, 0.0, 1.0);
}
`;

function setupRenderer() {
  renderer = new THREE.WebGLRenderer({
    canvas,
    antialias: false,
    alpha: false,
    powerPreference: 'high-performance',
    preserveDrawingBuffer: false,
  });
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  renderer.autoClear = true;
  renderer.setClearColor(0x07090d, 1);

  uCube = { value: null };
  uFwd = { value: new THREE.Vector3(1, 0, 0) };
  uRight = { value: new THREE.Vector3(0, 0, 1) };
  uUp = { value: new THREE.Vector3(0, 1, 0) };
  uTanHalf = { value: Math.tan(37.5 * DEG) };
  uAspect = { value: 1 };
  uPlanet = { value: 0 };
  uPlanetZoom = { value: 1.15 };
  uPlanetRot = { value: new THREE.Matrix3() };

  fsScene = new THREE.Scene();
  fsCam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
  fsMesh = new THREE.Mesh(
    new THREE.PlaneGeometry(2, 2),
    new THREE.ShaderMaterial({
      uniforms: {
        uCube,
        uFwd,
        uRight,
        uUp,
        uTanHalf,
        uAspect,
        uPlanet,
        uPlanetZoom,
        uPlanetRot,
      },
      vertexShader: VERT,
      fragmentShader: FRAG,
      depthTest: false,
      depthWrite: false,
    })
  );
  fsMesh.frustumCulled = false;
  fsScene.add(fsMesh);

  dhScene = new THREE.Scene();
  dhCam = new THREE.PerspectiveCamera(42, 1, 0.1, 600);
  dhGrid = new THREE.GridHelper(80, 40, 0x2a3a55, 0x16202f);
  dhGrid.material.transparent = true;
  dhGrid.material.opacity = 0.55;
  dhGrid.material.depthWrite = false;
  dhGrid.position.y = -0.03;
  dhScene.add(dhGrid);

  canvas.addEventListener('webglcontextlost', (e) => {
    e.preventDefault();
    toast('图形上下文丢失，正在恢复…');
  });
  canvas.addEventListener('webglcontextrestored', () => {
    window.location.reload();
  });

  resize();
}

function resize() {
  state.w = window.innerWidth;
  state.h = window.innerHeight;
  state.aspect = state.w / Math.max(1, state.h);
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  renderer.setPixelRatio(dpr);
  renderer.setSize(state.w, state.h, false);
  if (dhCam) {
    dhCam.aspect = state.aspect;
    dhCam.updateProjectionMatrix();
  }
}

/* ------------------------------ 数学工具 ------------------------------ */
function camBasis(yawDeg, pitchDeg) {
  const y = yawDeg * DEG;
  const p = pitchDeg * DEG;
  const cp = Math.cos(p);
  const sp = Math.sin(p);
  const cy = Math.cos(y);
  const sy = Math.sin(y);
  return {
    f: [cp * cy, sp, cp * sy],
    r: [-sy, 0, cy],
    u: [-cy * sp, cp, -sy * sp],
  };
}

function dirFromYawPitch(yawDeg, pitchDeg) {
  const y = yawDeg * DEG;
  const p = pitchDeg * DEG;
  const cp = Math.cos(p);
  return [cp * Math.cos(y), Math.sin(p), cp * Math.sin(y)];
}

function gradientFor(data) {
  const c = data && data.colors;
  if (Array.isArray(c) && c.length >= 2) {
    return `linear-gradient(135deg, ${escAttr(c[0])} 0%, ${escAttr(c[1])} 100%)`;
  }
  if (Array.isArray(c) && c.length === 1) return escAttr(c[0]);
  return 'linear-gradient(135deg, #2b3345 0%, #1a1f2b 100%)';
}

/* ------------------------------ 图像 / 立方体贴图 ------------------------------ */
function loadImage(url) {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.decoding = 'async';
    img.onload = () => resolve(img);
    img.onerror = () => reject(new Error('图片载入失败'));
    img.src = url;
  });
}

function appendQuery(url, key, value) {
  if (!url) return url;
  return url + (url.includes('?') ? '&' : '?') + encodeURIComponent(key) + '=' + encodeURIComponent(value);
}

function pickCubeSize(img) {
  const w = img.naturalWidth || 2048;
  const dpr = window.devicePixelRatio || 1;
  const bigScreen = Math.max(window.innerWidth, window.innerHeight) * dpr >= 1600;
  const lowMem = typeof navigator.deviceMemory === 'number' && navigator.deviceMemory < 4;
  const coarse = window.matchMedia && window.matchMedia('(pointer: coarse)').matches;
  if (w >= 3600 && bigScreen && !lowMem && !coarse) return 2048;
  return 1024;
}

function makeAutoThumb(img) {
  try {
    const c = document.createElement('canvas');
    c.width = 256;
    c.height = 160;
    const g = c.getContext('2d');
    const W = img.naturalWidth || 2048;
    const H = img.naturalHeight || 1024;
    const sw = W * 0.33;
    const sh = H * 0.42;
    const sx = (W - sw) / 2;
    const sy = H * 0.5 - sh / 2;
    g.drawImage(img, sx, sy, sw, sh, 0, 0, 256, 160);
    return c.toDataURL('image/jpeg', 0.84);
  } catch (_) {
    return null;
  }
}

function thumbSrcOf(scene) {
  if (!scene) return null;
  if (scene.data.thumb) return scene.data.thumb;
  return scene.autoThumb || null;
}

function refreshThumbEverywhere(scene) {
  const src = thumbSrcOf(scene);
  if (!src) return;
  document.querySelectorAll(`.scene-card[data-id="${cssEsc(scene.id)}"]`).forEach((card) => {
    let img = card.querySelector('img');
    if (!img) {
      img = document.createElement('img');
      img.alt = '';
      img.onerror = () => img.remove();
      card.insertBefore(img, card.querySelector('.name'));
    }
    img.src = src;
  });
  document.querySelectorAll(`.sheet-tile[data-id="${cssEsc(scene.id)}"]`).forEach((tile) => {
    const img = tile.querySelector('img');
    if (img) img.src = src;
  });
}

function cssEsc(s) {
  if (window.CSS && CSS.escape) return CSS.escape(s);
  return String(s).replace(/["\\]/g, '\\$&');
}

async function ensureSceneLoaded(scene, { bust = false } = {}) {
  if (scene.cubeRT && !bust) return scene.cubeRT;
  if (!bust && scene._pending) return scene._pending;
  const task = (async () => {
    const base = scene.data.image;
    if (!base) throw new Error('缺少全景图地址');
    const url = bust ? appendQuery(base, 'r', String(Date.now())) : base;
    const img = await loadImage(url);
    const tex = new THREE.Texture(img);
    tex.colorSpace = THREE.SRGBColorSpace;
    tex.wrapS = THREE.RepeatWrapping;
    tex.wrapT = THREE.ClampToEdgeWrapping;
    tex.generateMipmaps = true;
    tex.minFilter = THREE.LinearMipmapLinearFilter;
    tex.magFilter = THREE.LinearFilter;
    tex.needsUpdate = true;
    const size = pickCubeSize(img);
    const rt = new THREE.WebGLCubeRenderTarget(size, {
      generateMipmaps: true,
      minFilter: THREE.LinearMipmapLinearFilter,
      magFilter: THREE.LinearFilter,
    });
    rt.fromEquirectangularTexture(renderer, tex);
    tex.dispose();

    const old = scene.cubeRT;
    scene.cubeRT = rt;
    scene.img = img;
    scene.status = 'ready';
    scene.lastUsed = performance.now();
    if (old) {
      if (scene.id === state.sceneId) uCube.value = rt.texture;
      setTimeout(() => {
        try {
          old.dispose();
        } catch (_) {
          /* ignore */
        }
      }, 160);
    }
    if (!scene.data.thumb && !scene.autoThumb) {
      scene.autoThumb = makeAutoThumb(img);
      refreshThumbEverywhere(scene);
      if (scene.id === state.sceneId) drawPlanSoon();
    }
    trimCubeCache();
    return rt;
  })();
  scene._pending = task;
  try {
    return await task;
  } finally {
    if (scene._pending === task) scene._pending = null;
  }
}

/** 控制同时驻留的立方体贴图数量（每张 1024 面约 33MB 显存）。 */
function trimCubeCache() {
  const loaded = state.scenes.filter((s) => s.cubeRT);
  const MAX = 3;
  if (loaded.length <= MAX) return;
  loaded.sort((a, b) => (a.lastUsed || 0) - (b.lastUsed || 0));
  for (const s of loaded) {
    if (loaded.length <= MAX) break;
    if (s.id === state.sceneId || s._pending) continue;
    if (s === state.runtime) continue;
    try {
      s.cubeRT.dispose();
    } catch (_) {
      /* ignore */
    }
    s.cubeRT = null;
    s.status = 'idle';
    loaded.splice(loaded.indexOf(s), 1);
  }
}

/* ------------------------------ 清单 ------------------------------ */
const params = new URLSearchParams(window.location.search);
const token = params.get('m');
const manifestUrl = params.get('manifest') || (token ? `/m/${encodeURIComponent(token)}/manifest.json` : './manifest.json');

async function fetchManifest() {
  const url = appendQuery(manifestUrl, 'r', String(Date.now()));
  const res = await fetch(url, { cache: 'no-store' });
  if (!res.ok) throw new Error('HTTP ' + res.status);
  return res.json();
}

async function refreshFromServer() {
  try {
    const manifest = await fetchManifest();
    await applyManifest(manifest);
    return true;
  } catch (e) {
    toast('刷新失败，请稍后重试');
    return false;
  }
}

function normalizeFilter(id) {
  return FILTERS[id] ? id : null;
}

async function applyManifest(manifest, { initial = false } = {}) {
  if (!manifest || !Array.isArray(manifest.scenes)) throw new Error('全景清单格式错误');
  const prevSceneId = state.sceneId;
  state.manifest = manifest;

  const nextScenes = [];
  const nextById = new Map();
  for (const raw of manifest.scenes) {
    if (!raw || !raw.id) continue;
    const old = state.sceneById.get(raw.id);
    let rt;
    if (old && old.data.image === raw.image) {
      old.data = raw;
      rt = old;
    } else {
      if (old && old.cubeRT) {
        try {
          old.cubeRT.dispose();
        } catch (_) {
          /* ignore */
        }
      }
      rt = {
        id: raw.id,
        data: raw,
        img: null,
        cubeRT: null,
        status: 'idle',
        autoThumb: old && old.data.image === raw.image ? old.autoThumb : null,
        _pending: null,
        lastUsed: 0,
      };
    }
    nextScenes.push(rt);
    nextById.set(rt.id, rt);
  }
  for (const [id, rt] of state.sceneById) {
    if (!nextById.has(id) && rt.cubeRT) {
      try {
        rt.cubeRT.dispose();
      } catch (_) {
        /* ignore */
      }
    }
  }
  state.scenes = nextScenes;
  state.sceneById = nextById;
  state.runtime = state.runtime && nextById.get(state.runtime.id) ? nextById.get(state.runtime.id) : null;
  state.markers = [];

  applyUi(manifest);
  const mf = normalizeFilter(manifest.filter);
  if (mf && mf !== state.filter) setFilter(mf);

  renderTools();
  renderStrip();
  renderInfo();
  updateTitle();
  updateFilterChips();
  syncToolStates();
  drawPlanSoon();

  if (!state.scenes.length) {
    emptyEl.classList.add('show');
    emptyText.textContent = (manifest.emptyText || '暂无可预览的全景');
    hideLoading();
    return;
  }
  emptyEl.classList.remove('show');

  const startId =
    manifest.startScene && nextById.has(manifest.startScene)
      ? manifest.startScene
      : state.scenes[0].id;

  if (initial) {
    showLoading(true, '正在载入全景…');
    await selectScene(startId, { via: 'init', silent: true, resetCamera: true, instant: true });
    document.documentElement.dataset.ready = '1';
    window.__panoReady = true;
    bridge.post('ready', {
      sceneId: state.sceneId,
      scenes: state.scenes.map((s) => s.id),
    });
    return;
  }

  if (startId !== prevSceneId || !nextById.has(prevSceneId) || !state.runtime) {
    await selectScene(startId, { via: 'manifest', silent: true, resetCamera: true });
  } else {
    // 同一场景：保留当前视角，只刷新热点 / 标签 / 房间数据
    if (state.editHotspots && !state.features.editHotspots) setEditHotspots(false);
    rebuildOverlay();
    updateSheetActive();
    updateStripActive();
    if (state.mode === 'dh') {
      buildDollhouse().catch(() => {});
    }
  }
}

function applyUi(manifest) {
  const ui = Object.assign(
    {
      back: true,
      refresh: true,
      topbar: true,
      strip: true,
      info: true,
      watermark: true,
      footer: true,
      addScene: false,
      gallery: false,
    },
    manifest.ui || {}
  );
  state.ui = ui;
  state.features = Object.assign(
    {
      autoRotate: true,
      planet: true,
      dollhouse: false,
      plan: false,
      filter: true,
      editHotspots: false,
      addLabel: false,
    },
    manifest.features || {}
  );
  const hasMap = state.scenes.some((s) => s.data && s.data.map);
  if (!hasMap) {
    state.features.dollhouse = false;
    state.features.plan = false;
  }
  document.body.classList.toggle('no-back', !ui.back);
  document.body.classList.toggle('no-refresh', !ui.refresh);
  document.body.classList.toggle('no-topbar', ui.topbar === false);
  document.body.classList.toggle('no-strip', !ui.strip);
  document.body.classList.toggle('no-watermark', !ui.watermark);
  document.body.classList.toggle('no-info', !ui.info);
  document.body.classList.toggle('no-footer', !ui.footer);
  if (!state.features.editHotspots && state.editHotspots) setEditHotspots(false);
}

function updateTitle() {
  const t = (state.manifest && state.manifest.title) || '实景全景';
  titleText.textContent = t;
  document.title = t + ' · PANO 360 Pro';
}

function renderInfo() {
  const m = state.manifest || {};
  const info = m.info || {};
  infoTitleEl.textContent = info.title || m.title || '';
  infoSubEl.textContent = info.subtitle || '';
  infoSubEl.style.display = info.subtitle ? '' : 'none';
  if (info.avatar) {
    avatarEl.innerHTML = `<img src="${escAttr(info.avatar)}" alt="">`;
  } else {
    avatarEl.innerHTML = ICONS.pano;
  }
  avatarBtn.classList.toggle('static', !state.ui.gallery);
  const action = info.action || 'none';
  if (action === 'none') {
    actionBtn.hidden = true;
  } else {
    actionBtn.hidden = false;
    const icon = action === 'share' ? ICONS.share : ICONS.download;
    const label = info.actionLabel || (action === 'share' ? '分享' : '导出');
    actionBtn.innerHTML = `${icon}<span>${esc(label)}</span>`;
  }
  const wm = m.watermark == null ? 'PANO 360 Pro' : String(m.watermark);
  watermarkEl.innerHTML = wm ? esc(wm).replace(/\bPro\b/, '<b>Pro</b>') : '';
  const footer = m.footer || {};
  footerLeftEl.textContent = footer.left || 'PANO 360 Pro';
  footerRightEl.textContent = footer.right || '360° 实景漫游';
}

/* ------------------------------ 场景切换 ------------------------------ */
let switchSeq = 0;
let loadingTimer = null;

function showLoading(on, text) {
  if (loadingTimer) {
    clearTimeout(loadingTimer);
    loadingTimer = null;
  }
  if (on) {
    if (text) loadingText.textContent = text;
    loadingEl.classList.remove('error');
    loadingEl.classList.add('show');
  } else {
    loadingEl.classList.remove('show');
  }
}

function hideLoading() {
  showLoading(false);
}

function showLoadingError(message) {
  if (loadingTimer) {
    clearTimeout(loadingTimer);
    loadingTimer = null;
  }
  loadingEl.classList.remove('show');
  void loadingEl.offsetWidth;
  loadingText.textContent = message;
  loadingEl.classList.add('show', 'error');
}

function defaultFov() {
  if (state.aspect >= 1) return 75;
  // 竖屏：保持约 64° 水平视场，竖屏纵向视场自适应（贴近移动端 VR 漫游观感）
  const hf = 64 * DEG;
  const v = (2 * Math.atan(Math.tan(hf / 2) / Math.max(0.3, state.aspect))) / DEG;
  return clamp(v, 75, 104);
}

function resetViewToScene(scene) {
  const d = scene.data || {};
  state.yaw = norm360(Number.isFinite(+d.yaw) ? +d.yaw : 0);
  state.pitch = clamp(Number.isFinite(+d.pitch) ? +d.pitch : 0, -86, 86);
  const sceneFov = Number.isFinite(+d.fov) && +d.fov > 0 ? +d.fov : defaultFov();
  state.targetFov = clamp(sceneFov, 28, 110);
  state.fov = state.targetFov;
  state.vYaw = 0;
  state.vPitch = 0;
}

function animateCameraTo({ yaw, pitch, fov, ms = 190 }) {
  return new Promise((resolve) => {
    const sYaw = state.yaw;
    const sPitch = state.pitch;
    const sFov = state.targetFov;
    const dYaw = yaw == null ? 0 : ((yaw - sYaw + 540) % 360) - 180;
    const tPitch = pitch == null ? sPitch : pitch;
    const tFov = fov == null ? sFov : fov;
    const t0 = performance.now();
    const tick = (now) => {
      const t = clamp((now - t0) / ms, 0, 1);
      const e = 1 - Math.pow(1 - t, 3);
      state.yaw = norm360(sYaw + dYaw * e);
      state.pitch = lerp(sPitch, tPitch, e);
      state.targetFov = lerp(sFov, tFov, e);
      state.fov = state.targetFov;
      if (t < 1) requestAnimationFrame(tick);
      else resolve();
    };
    requestAnimationFrame(tick);
  });
}

async function selectScene(id, { via = 'strip', hotspot = null, silent = false, resetCamera = true, instant = false, skipFadeIn = false } = {}) {
  const target = state.sceneById.get(id);
  if (!target) return false;
  const alreadyCurrent = state.sceneId === id && state.runtime === target && target.cubeRT;
  if (alreadyCurrent) {
    if (resetCamera) resetViewToScene(target);
    return true;
  }
  const seq = ++switchSeq;
  state.transitioning = true;
  const animate = !instant && state.ready;

  try {
    if (animate) {
      if (hotspot && via === 'hotspot' && state.planet < 0.5) {
        await animateCameraTo({ yaw: hotspot.yaw, pitch: hotspot.pitch, fov: 52, ms: 190 });
        if (seq !== switchSeq) return false;
      }
      if (!skipFadeIn) {
        fadeEl.classList.add('on');
        await sleep(210);
        if (seq !== switchSeq) return false;
      }
    }

    if (!target.cubeRT && !instant) {
      loadingTimer = setTimeout(() => {
        if (seq === switchSeq) showLoading(true, '正在载入全景…');
      }, 140);
    }

    try {
      await ensureSceneLoaded(target);
    } catch (err) {
      if (seq !== switchSeq) return false;
      if (loadingTimer) {
        clearTimeout(loadingTimer);
        loadingTimer = null;
      }
      loadingEl.classList.remove('show');
      fadeEl.classList.remove('on');
      if (!state.ready) {
        showLoadingError('全景载入失败，请检查图片资源后重试');
      } else {
        toast('场景载入失败，请稍后重试');
      }
      bridge.post('error', { message: String((err && err.message) || err), sceneId: id });
      return false;
    }
    if (seq !== switchSeq) return false;

    state.sceneId = id;
    state.runtime = target;
    uCube.value = target.cubeRT.texture;
    target.lastUsed = performance.now();
    if (resetCamera) resetViewToScene(target);
    if (state.editHotspots) setEditHotspots(false);
    rebuildOverlay();
    updateStripActive();
    updateSheetActive();
    updateDollhouseHighlight();
    drawPlanSoon();
    hideLoading();

    const firstReady = !state.ready;
    state.ready = true;
    if (animate) await sleep(40);
    fadeEl.classList.remove('on');

    if (!silent && !firstReady) {
      bridge.post('sceneChanged', {
        sceneId: id,
        name: target.data.name || '',
        via,
        yaw: round1(state.yaw),
        pitch: round1(state.pitch),
      });
    }
    preloadNeighbors(target);
    return true;
  } finally {
    if (seq === switchSeq) state.transitioning = false;
  }
}

function preloadNeighbors(scene) {
  const ids = [];
  for (const hs of scene.data.hotspots || []) {
    if (hs && hs.target) ids.push(hs.target);
  }
  const idx = state.scenes.findIndex((s) => s.id === scene.id);
  if (idx > 0) ids.push(state.scenes[idx - 1].id);
  if (idx >= 0 && idx < state.scenes.length - 1) ids.push(state.scenes[idx + 1].id);
  let budget = 1;
  for (const id of ids) {
    if (budget <= 0) break;
    if (id === scene.id) continue;
    const rt = state.sceneById.get(id);
    if (rt && !rt.cubeRT && !rt._pending) {
      budget -= 1;
      setTimeout(() => {
        if (state.sceneById.get(id) === rt && !rt.cubeRT) {
          ensureSceneLoaded(rt).catch(() => {});
        }
      }, 420);
    }
  }
}

async function reloadCurrent() {
  btnRefresh.classList.remove('spin');
  void btnRefresh.offsetWidth;
  btnRefresh.classList.add('spin');
  const rt = state.runtime;
  if (!rt) {
    await refreshFromServer();
    return;
  }
  const seq = ++switchSeq;
  state.transitioning = true;
  showLoading(true, '正在重新载入全景…');
  try {
    await ensureSceneLoaded(rt, { bust: true });
    if (seq !== switchSeq) return;
    uCube.value = rt.cubeRT.texture;
    if (state.planetTarget > 0.5 || state.planet > 0.01) {
      state.planetTarget = 0;
      state.planet = 0;
      state.planetZoomTarget = 1.15;
    }
    resetViewToScene(rt);
    hideLoading();
    toast('已重新载入并重置视角');
    bridge.post('reload', { sceneId: rt.id });
  } catch (e) {
    if (seq !== switchSeq) return;
    hideLoading();
    toast('重新载入失败，请稍后重试');
  } finally {
    if (seq === switchSeq) state.transitioning = false;
  }
}

/* ------------------------------ 热点 / 标签 ------------------------------ */
function currentScene() {
  return state.sceneById.get(state.sceneId) || null;
}

function rebuildOverlay() {
  overlay.innerHTML = '';
  state.markers = [];
  const scene = currentScene();
  if (!scene) return;
  const data = scene.data;
  for (const hs of data.hotspots || []) {
    if (!hs) continue;
    const m = document.createElement('div');
    m.className = 'marker';
    m.innerHTML =
      `<div class="hs">` +
      `<button class="hs-ring" type="button" aria-label="${escAttr(hs.label || '前往')}">${ICONS.arrowRight}</button>` +
      `<button class="hs-label" type="button">${esc(hs.label || '前往')}</button>` +
      `<button class="hs-del" type="button" aria-label="删除热点">${ICONS.close}</button>` +
      `</div>`;
    const go = (e) => {
      e.preventDefault();
      e.stopPropagation();
      onHotspotClick(hs);
    };
    m.querySelector('.hs-ring').addEventListener('click', go);
    m.querySelector('.hs-label').addEventListener('click', go);
    m.querySelector('.hs-del').addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      bridge.post('hotspotDelete', { id: hs.id, sceneId: state.sceneId });
    });
    overlay.appendChild(m);
    state.markers.push({ el: m, yaw: +hs.yaw || 0, pitch: +hs.pitch || 0, kind: 'hs' });
  }
  for (const lb of data.labels || []) {
    if (!lb) continue;
    const m = document.createElement('div');
    m.className = 'marker';
    m.innerHTML = `<div class="lb"><button class="lb-pill" type="button"><i class="lb-dot"></i><span>${esc(lb.text || '')}</span></button></div>`;
    m.querySelector('.lb-pill').addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      bridge.post('labelTap', { id: lb.id, text: lb.text || '', sceneId: state.sceneId });
    });
    overlay.appendChild(m);
    state.markers.push({ el: m, yaw: +lb.yaw || 0, pitch: +lb.pitch || 0, kind: 'label' });
  }
}

function onHotspotClick(hs) {
  if (state.editHotspots) {
    bridge.post('hotspotDelete', { id: hs.id, sceneId: state.sceneId });
    return;
  }
  bridge.post('hotspotTap', { id: hs.id, target: hs.target || null, sceneId: state.sceneId });
  if (hs.target && state.sceneById.has(hs.target)) {
    selectScene(hs.target, { via: 'hotspot', hotspot: hs });
  } else if (hs.target) {
    toast('目标场景不存在');
  }
}

function setEditHotspots(on) {
  on = !!on;
  if (on && (!state.features.editHotspots || state.mode !== 'pano')) return;
  if (state.editHotspots === on) return;
  state.editHotspots = on;
  document.body.classList.toggle('edit', on);
  if (on) {
    closePanels();
    toast('热点编辑：对准门口，点击下方按钮放置');
  }
  syncToolStates();
}

/* ------------------------------ 底部条 / 列表 ------------------------------ */
function renderStrip() {
  stripEl.innerHTML = '';
  for (const scene of state.scenes) {
    const card = document.createElement('button');
    card.type = 'button';
    card.className = 'scene-card' + (scene.id === state.sceneId ? ' active' : '');
    card.dataset.id = scene.id;
    const thumb = thumbSrcOf(scene);
    card.innerHTML =
      `<div class="fallback" style="background:${gradientFor(scene.data)}"></div>` +
      (thumb ? `<img src="${escAttr(thumb)}" alt="">` : '') +
      `<div class="name">${esc(scene.data.name || '场景')}</div>`;
    const img = card.querySelector('img');
    if (img) {
      img.onerror = () => {
        img.remove();
      };
    }
    card.addEventListener('click', () => {
      if (scene.id !== state.sceneId) selectScene(scene.id, { via: 'strip' });
    });
    stripEl.appendChild(card);
  }
  if (state.ui.addScene) {
    const add = document.createElement('button');
    add.type = 'button';
    add.className = 'scene-card add';
    add.innerHTML = `${ICONS.plus}<span>新增房间</span>`;
    add.addEventListener('click', () => bridge.post('addScene', {}));
    stripEl.appendChild(add);
  }
  scrollStripToActive(state.ready ? 'smooth' : 'auto');
}

function scrollStripToActive(behavior = 'smooth') {
  const active = stripEl.querySelector('.scene-card.active');
  if (!active) return;
  const target = active.offsetLeft - (stripEl.clientWidth - active.offsetWidth) / 2;
  try {
    stripEl.scrollTo({ left: Math.max(0, target), behavior });
  } catch (_) {
    stripEl.scrollLeft = Math.max(0, target);
  }
}

function updateStripActive() {
  stripEl.querySelectorAll('.scene-card[data-id]').forEach((card) => {
    card.classList.toggle('active', card.dataset.id === state.sceneId);
  });
  scrollStripToActive(state.ready ? 'smooth' : 'auto');
}

function openSheet() {
  if (!state.scenes.length) return;
  sheetTitle.textContent = `选择场景 · ${state.scenes.length}`;
  sheetGrid.innerHTML = '';
  for (const scene of state.scenes) {
    const tile = document.createElement('button');
    tile.type = 'button';
    tile.className = 'sheet-tile' + (scene.id === state.sceneId ? ' active' : '');
    tile.dataset.id = scene.id;
    const thumb = thumbSrcOf(scene);
    tile.innerHTML =
      `<div class="sheet-thumb" style="background:${gradientFor(scene.data)}">` +
      (thumb ? `<img src="${escAttr(thumb)}" alt="">` : '') +
      `</div><div class="name">${esc(scene.data.name || '场景')}</div>`;
    const img = tile.querySelector('img');
    if (img) {
      img.onerror = () => {
        img.remove();
      };
    }
    tile.addEventListener('click', () => {
      closeSheet();
      if (scene.id !== state.sceneId) selectScene(scene.id, { via: 'sheet' });
    });
    sheetGrid.appendChild(tile);
  }
  sceneSheet.classList.add('open');
}

function closeSheet() {
  sceneSheet.classList.remove('open');
}

function updateSheetActive() {
  if (!sceneSheet.classList.contains('open')) return;
  sheetGrid.querySelectorAll('.sheet-tile').forEach((tile) => {
    tile.classList.toggle('active', tile.dataset.id === state.sceneId);
  });
}

/* ------------------------------ 工具 / 面板 ------------------------------ */
const toolBtns = new Map();

function renderTools() {
  toolsEl.innerHTML = '';
  toolBtns.clear();
  const f = state.features;
  const visible = {
    auto: f.autoRotate,
    planet: f.planet,
    dollhouse: f.dollhouse,
    plan: f.plan,
    filter: f.filter,
    hotspot: f.editHotspots,
    label: f.addLabel,
  };
  for (const def of TOOL_DEFS) {
    if (!visible[def.id]) continue;
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'tool';
    b.dataset.tool = def.id;
    b.title = def.label;
    b.setAttribute('aria-label', def.label);
    b.innerHTML = def.icon;
    b.addEventListener('click', (e) => {
      e.stopPropagation();
      onToolClick(def.id);
    });
    toolsEl.appendChild(b);
    toolBtns.set(def.id, b);
  }
}

function syncToolStates() {
  const set = (id, on) => {
    const b = toolBtns.get(id);
    if (b) b.classList.toggle('on', !!on);
  };
  set('auto', state.autoRotate);
  set('planet', state.planetTarget > 0.5);
  set('dollhouse', state.mode === 'dh');
  set('plan', planPanel.classList.contains('open'));
  set('filter', filterPanel.classList.contains('open') || state.filter !== 'none');
  set('hotspot', state.editHotspots);
}

function onToolClick(id) {
  switch (id) {
    case 'auto': {
      state.autoRotate = !state.autoRotate;
      toast(state.autoRotate ? '自动巡航已开启' : '已停止自动巡航');
      syncToolStates();
      break;
    }
    case 'planet':
      togglePlanet();
      break;
    case 'dollhouse':
      if (state.mode === 'dh') setMode('pano');
      else setMode('dh');
      break;
    case 'plan':
      togglePlan();
      break;
    case 'filter':
      toggleFilterPanel();
      break;
    case 'hotspot':
      setEditHotspots(!state.editHotspots);
      break;
    case 'label':
      bridge.post('addLabel', {
        yaw: round1(state.yaw),
        pitch: round1(state.pitch),
        sceneId: state.sceneId,
      });
      toast('已对准当前视角，请在应用中填写标签');
      break;
    default:
      break;
  }
}

function closePanels() {
  planPanel.classList.remove('open');
  filterPanel.classList.remove('open');
  syncToolStates();
}

function togglePlan() {
  const open = planPanel.classList.contains('open');
  closePanels();
  if (!open) {
    planPanel.classList.add('open');
    drawPlan();
  }
  syncToolStates();
}

function toggleFilterPanel() {
  const open = filterPanel.classList.contains('open');
  closePanels();
  if (!open) filterPanel.classList.add('open');
  syncToolStates();
}

function updateFilterChips() {
  filterPanel.querySelectorAll('.chip').forEach((chip) => {
    chip.classList.toggle('on', chip.dataset.filter === state.filter);
  });
}

function buildFilterPanel() {
  filterPanel.innerHTML = '';
  for (const [id, label] of FILTER_LABELS) {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'chip' + (state.filter === id ? ' on' : '');
    chip.dataset.filter = id;
    chip.textContent = label;
    chip.addEventListener('click', (e) => {
      e.stopPropagation();
      setFilter(id);
      bridge.post('filterChanged', { filter: id });
    });
    filterPanel.appendChild(chip);
  }
}

function setFilter(id) {
  const next = normalizeFilter(id) || 'none';
  state.filter = next;
  canvas.style.filter = FILTERS[next] || 'none';
  updateFilterChips();
  syncToolStates();
}

function planetFitZoom() {
  // 让地平线圆（r = 1）半径约为屏幕短边的 36%
  const r = Math.min(state.w, state.h) * 0.36;
  return clamp((2 * r) / Math.max(1, state.h), 0.15, 3.5);
}

function togglePlanet() {
  const entering = state.planetTarget < 0.5;
  closePanels();
  if (entering) {
    state.savedView = { yaw: state.yaw, pitch: state.pitch, fov: state.targetFov };
    state.planetYaw = 0;
    state.planetTilt = 0;
    state.planetZoom = planetFitZoom();
    state.planetZoomTarget = state.planetZoom;
    state.vPlanet = 0;
    state.vTilt = 0;
    state.planetTarget = 1;
    if (state.editHotspots) setEditHotspots(false);
    toast('小行星视角 · 拖动旋转，双指缩放');
  } else {
    state.planetTarget = 0;
    if (state.savedView) {
      state.yaw = state.savedView.yaw;
      state.pitch = state.savedView.pitch;
      state.targetFov = state.savedView.fov;
      state.vYaw = 0;
      state.vPitch = 0;
    }
  }
  syncToolStates();
}

/* ------------------------------ 平面图（2D 示意） ------------------------------ */
let planHit = [];
let planDirty = true;

function drawPlanSoon() {
  planDirty = true;
}

function roundRectPath(g, x, y, w, h, r) {
  const rr = Math.min(r, w / 2, h / 2);
  g.beginPath();
  g.moveTo(x + rr, y);
  g.arcTo(x + w, y, x + w, y + h, rr);
  g.arcTo(x + w, y + h, x, y + h, rr);
  g.arcTo(x, y + h, x, y, rr);
  g.arcTo(x, y, x + w, y, rr);
  g.closePath();
}

function fitText(g, text, maxWidth) {
  if (g.measureText(text).width <= maxWidth) return text;
  let s = text;
  while (s.length > 1 && g.measureText(s + '…').width > maxWidth) s = s.slice(0, -1);
  return s + '…';
}

function drawPlan() {
  if (!planPanel.classList.contains('open')) return;
  const c = planCanvas;
  const g = c.getContext('2d');
  const W = c.width;
  const H = c.height;
  g.clearRect(0, 0, W, H);
  const items = state.scenes.filter((s) => s.data && s.data.map);
  if (!items.length) return;
  const isPoints = items.some((s) => s.data.map.kind === 'point');

  if (isPoints) {
    drawPointPlan(g, items, W, H);
    return;
  }

  let minX = Infinity;
  let maxX = -Infinity;
  let minZ = Infinity;
  let maxZ = -Infinity;
  for (const s of items) {
    const m = s.data.map;
    const w = +m.w || 2.4;
    const d = +m.d || 2.4;
    minX = Math.min(minX, +m.x - w / 2);
    maxX = Math.max(maxX, +m.x + w / 2);
    minZ = Math.min(minZ, +m.z - d / 2);
    maxZ = Math.max(maxZ, +m.z + d / 2);
  }
  const pad = 30;
  const spanX = Math.max(0.2, maxX - minX);
  const spanZ = Math.max(0.2, maxZ - minZ);
  const scale = Math.min((W - pad * 2) / spanX, (H - pad * 2) / spanZ);
  const ox = (W - spanX * scale) / 2;
  const oy = (H - spanZ * scale) / 2;
  const px = (x) => ox + (x - minX) * scale;
  const pz = (z) => oy + (z - minZ) * scale;
  const fontStack = '"PingFang SC","Microsoft YaHei",sans-serif';
  planHit = [];

  const active = items.find((s) => s.id === state.sceneId);

  // 1) 当前点位视角扇形
  if (active) {
    const m = active.data.map;
    const cx = px(+m.x);
    const cz = pz(+m.z);
    const w = (+m.w || 2.4) * scale;
    const d = (+m.d || 2.4) * scale;
    const ang = (state.yaw + (+active.data.yaw || 0)) * DEG;
    const half = 30 * DEG;
    const len = Math.max(w, d) * 0.78;
    const grad = g.createRadialGradient(cx, cz, 2, cx, cz, len);
    grad.addColorStop(0, 'rgba(245,158,11,0.62)');
    grad.addColorStop(1, 'rgba(245,158,11,0)');
    g.beginPath();
    g.moveTo(cx, cz);
    g.arc(cx, cz, len, ang - half, ang + half);
    g.closePath();
    g.fillStyle = grad;
    g.fill();
  }

  // 2) 房间
  for (const s of items) {
    const m = s.data.map;
    const w = (+m.w || 2.4) * scale;
    const d = (+m.d || 2.4) * scale;
    const x = px(+m.x) - w / 2;
    const y = pz(+m.z) - d / 2;
    const isActive = s.id === state.sceneId;
    roundRectPath(g, x, y, w, d, 12);
    g.fillStyle = isActive ? 'rgba(245,158,11,0.3)' : 'rgba(255,255,255,0.08)';
    g.fill();
    g.lineWidth = isActive ? 3.5 : 1.8;
    g.strokeStyle = isActive ? '#f59e0b' : 'rgba(255,255,255,0.34)';
    g.stroke();
    g.fillStyle = isActive ? '#ffffff' : 'rgba(255,255,255,0.76)';
    g.font = `${isActive ? '700 ' : '500 '}22px ${fontStack}`;
    g.textAlign = 'center';
    g.textBaseline = 'middle';
    g.fillText(fitText(g, s.data.name || '点位', w - 10), x + w / 2, y + d / 2);
    planHit.push({ id: s.id, x, y, w, d });
  }

  // 3) 当前点位中心点
  if (active) {
    const m = active.data.map;
    g.beginPath();
    g.arc(px(+m.x), pz(+m.z), 7, 0, Math.PI * 2);
    g.fillStyle = '#f59e0b';
    g.fill();
    g.lineWidth = 2.5;
    g.strokeStyle = 'rgba(0,0,0,0.5)';
    g.stroke();
  }
}

// 采集点位平面示意：编号圆点 + 连线 + 下方标签（避免互相遮挡）
function drawPointPlan(g, items, W, H) {
  const fontStack = '"PingFang SC","Microsoft YaHei",sans-serif';
  const ordered = items.slice();
  let minX = Infinity;
  let maxX = -Infinity;
  let minZ = Infinity;
  let maxZ = -Infinity;
  for (const s of ordered) {
    const m = s.data.map;
    minX = Math.min(minX, +m.x || 0);
    maxX = Math.max(maxX, +m.x || 0);
    minZ = Math.min(minZ, +m.z || 0);
    maxZ = Math.max(maxZ, +m.z || 0);
  }
  const padX = 58;
  const padTop = 46;
  const padBottom = 68;
  const spanX = Math.max(1, maxX - minX);
  const spanZ = Math.max(1, maxZ - minZ);
  const scale = Math.min((W - padX * 2) / spanX, (H - padTop - padBottom) / spanZ);
  const ox = (W - spanX * scale) / 2;
  const oz = padTop + ((H - padTop - padBottom) - spanZ * scale) / 2;
  const px = (x) => ox + (x - minX) * scale;
  const pz = (z) => oz + (z - minZ) * scale;

  const pts = ordered.map((s, i) => ({
    s,
    x: px(+s.data.map.x || 0),
    y: pz(+s.data.map.z || 0),
    label: (s.data.name || `点位${i + 1}`).replace(/^(点位\s*)?/, '点位 ') || s.data.name,
    idx: +s.data.map.index || i + 1,
  }));
  planHit = [];

  // 连接线（按顺序）
  if (pts.length > 1) {
    g.beginPath();
    g.moveTo(pts[0].x, pts[0].y);
    for (let i = 1; i < pts.length; i++) g.lineTo(pts[i].x, pts[i].y);
    g.strokeStyle = 'rgba(255,255,255,0.28)';
    g.lineWidth = 2.5;
    g.setLineDash([7, 6]);
    g.stroke();
    g.setLineDash([]);
  }

  // 当前点位视角扇形
  const activePt = pts.find((p) => p.s.id === state.sceneId);
  if (activePt) {
    const ang = (state.yaw + (+activePt.s.data.yaw || 0)) * DEG;
    const half = 32 * DEG;
    const len = 58;
    const grad = g.createRadialGradient(activePt.x, activePt.y, 4, activePt.x, activePt.y, len);
    grad.addColorStop(0, 'rgba(245,158,11,0.55)');
    grad.addColorStop(1, 'rgba(245,158,11,0)');
    g.beginPath();
    g.moveTo(activePt.x, activePt.y);
    g.arc(activePt.x, activePt.y, len, ang - half, ang + half);
    g.closePath();
    g.fillStyle = grad;
    g.fill();
  }

  for (const p of pts) {
    const isActive = p.s.id === state.sceneId;
    const r = isActive ? 18 : 15;
    g.beginPath();
    g.arc(p.x, p.y, r, 0, Math.PI * 2);
    g.fillStyle = isActive ? '#f59e0b' : 'rgba(20,24,32,0.88)';
    g.fill();
    g.lineWidth = isActive ? 3 : 2.2;
    g.strokeStyle = isActive ? '#ffffff' : 'rgba(255,255,255,0.55)';
    g.stroke();
    g.fillStyle = isActive ? '#18130a' : '#ffffff';
    g.font = `700 ${isActive ? 19 : 16}px ${fontStack}`;
    g.textAlign = 'center';
    g.textBaseline = 'middle';
    g.fillText(String(p.idx), p.x, p.y + 1);

    const label = fitText(g, p.s.data.name || `点位 ${p.idx}`, 110);
    g.font = `${isActive ? '700 ' : '500 '}18px ${fontStack}`;
    g.fillStyle = isActive ? '#fbbf24' : 'rgba(255,255,255,0.86)';
    g.fillText(label, p.x, p.y + r + 18);

    planHit.push({
      id: p.s.id,
      x: p.x - 24,
      y: p.y - 24,
      w: 48,
      d: r * 2 + 48,
    });
  }
}

function onPlanClick(e) {
  if (!planPanel.classList.contains('open')) return;
  const r = planCanvas.getBoundingClientRect();
  const x = (e.clientX - r.left) * (planCanvas.width / r.width);
  const y = (e.clientY - r.top) * (planCanvas.height / r.height);
  for (let i = planHit.length - 1; i >= 0; i--) {
    const h = planHit[i];
    if (x >= h.x - 6 && x <= h.x + h.w + 6 && y >= h.y - 6 && y <= h.y + h.d + 6) {
      if (h.id !== state.sceneId) selectScene(h.id, { via: 'plan' });
      return;
    }
  }
}

/* ------------------------------ 3D 户型 ------------------------------ */
function drawCoverRect(g, img, sx, sy, sw, sh, cw, ch) {
  const srcAspect = sw / sh;
  const dstAspect = cw / ch;
  if (srcAspect > dstAspect) {
    const nw = sh * dstAspect;
    sx += (sw - nw) / 2;
    sw = nw;
  } else {
    const nh = sw / dstAspect;
    sy += (sh - nh) / 2;
    sh = nh;
  }
  g.drawImage(img, sx, sy, sw, sh, 0, 0, cw, ch);
}

function floorTextureFor(scene) {
  const key = scene.id;
  if (texCache.has(key)) return texCache.get(key);
  const c = document.createElement('canvas');
  c.width = 320;
  c.height = 200;
  const g = c.getContext('2d');
  const cols = (scene.data.colors || []).slice();
  const mapColor = scene.data.map && scene.data.map.color;
  const grad = g.createLinearGradient(0, 0, 320, 200);
  grad.addColorStop(0, cols[0] || mapColor || '#3a4256');
  grad.addColorStop(1, cols[1] || '#1d2230');
  g.fillStyle = grad;
  g.fillRect(0, 0, 320, 200);
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.needsUpdate = true;
  texCache.set(key, tex);

  const paint = (url, fromImage) => {
    const img = new Image();
    img.onload = () => {
      try {
        if (fromImage) {
          const W = img.naturalWidth || 2048;
          const H = img.naturalHeight || 1024;
          const sw = W * 0.33;
          const sh = H * 0.42;
          drawCoverRect(g, img, (W - sw) / 2, H * 0.5 - sh / 2, sw, sh, 320, 200);
        } else {
          drawCoverRect(g, img, 0, 0, img.naturalWidth || 256, img.naturalHeight || 160, 320, 200);
        }
        tex.needsUpdate = true;
      } catch (_) {
        /* ignore */
      }
    };
    img.onerror = () => {};
    img.src = url;
  };

  if (scene.data.thumb) paint(scene.data.thumb, false);
  else if (scene.autoThumb) paint(scene.autoThumb, false);
  else paint(scene.data.image, true);
  return tex;
}

function disposeGroup(group) {
  if (!group) return;
  group.traverse((o) => {
    if (o.geometry) o.geometry.dispose();
    if (o.material) {
      const mats = Array.isArray(o.material) ? o.material : [o.material];
      mats.forEach((m) => {
        if (m.map && !texCacheHas(m.map)) m.map.dispose();
        m.dispose();
      });
    }
  });
}

function texCacheHas(tex) {
  for (const t of texCache.values()) if (t === tex) return true;
  return false;
}

async function buildDollhouse() {
  state.dollhouseReady = false;
  if (dhGroup) {
    dhScene.remove(dhGroup);
    disposeGroup(dhGroup);
    dhGroup = null;
  }
  dhRooms.length = 0;
  dhPickables.length = 0;
  dhLabelsEl.innerHTML = '';

  const items = state.scenes.filter((s) => s.data && s.data.map && Number.isFinite(+s.data.map.x));
  if (!items.length) throw new Error('缺少户型数据');

  let minX = Infinity;
  let maxX = -Infinity;
  let minZ = Infinity;
  let maxZ = -Infinity;
  let maxH = 2.8;
  for (const s of items) {
    const m = s.data.map;
    const w = +m.w || 4;
    const d = +m.d || 4;
    const h = +m.h || 2.8;
    minX = Math.min(minX, +m.x - w / 2);
    maxX = Math.max(maxX, +m.x + w / 2);
    minZ = Math.min(minZ, +m.z - d / 2);
    maxZ = Math.max(maxZ, +m.z + d / 2);
    maxH = Math.max(maxH, h);
  }
  const cx = (minX + maxX) / 2;
  const cz = (minZ + maxZ) / 2;
  const spanX = Math.max(2, maxX - minX);
  const spanZ = Math.max(2, maxZ - minZ);
  const radius = Math.max(5, Math.hypot(spanX, spanZ) * 0.56);
  state.dh = {
    az: 0.74,
    el: 0.82,
    radius,
    dist: radius * 2.2,
    targetY: maxH * 0.34,
    minDist: radius * 0.8,
    maxDist: radius * 6,
    auto: true,
    userMoved: false,
    zoomed: false,
  };
  state.vAz = 0;

  dhGroup = new THREE.Group();
  for (const s of items) {
    const m = s.data.map;
    const w = +m.w || 4;
    const d = +m.d || 4;
    const h = +m.h || 2.8;
    const lx = +m.x - cx;
    const lz = +m.z - cz;
    const room = new THREE.Group();
    room.position.set(lx, 0, lz);

    const floorMat = new THREE.MeshBasicMaterial({
      map: floorTextureFor(s),
      color: 0xffffff,
      transparent: true,
      opacity: 0.96,
      side: THREE.DoubleSide,
    });
    const floor = new THREE.Mesh(new THREE.PlaneGeometry(w, d), floorMat);
    floor.rotation.x = -Math.PI / 2;
    floor.position.y = 0.03;
    floor.userData.sceneId = s.id;
    room.add(floor);
    dhPickables.push(floor);

    const boxGeo = new THREE.BoxGeometry(w, h, d);
    const wallMat = new THREE.MeshBasicMaterial({
      color: 0xcfe0ff,
      transparent: true,
      opacity: 0.075,
      depthWrite: false,
      side: THREE.DoubleSide,
    });
    const box = new THREE.Mesh(boxGeo, wallMat);
    box.position.y = h / 2;
    room.add(box);

    const edgeMat = new THREE.LineBasicMaterial({
      color: 0xffffff,
      transparent: true,
      opacity: 0.5,
    });
    const edges = new THREE.LineSegments(new THREE.EdgesGeometry(boxGeo), edgeMat);
    edges.position.y = h / 2;
    room.add(edges);

    // 房间顶部柔光描边（提升 3D 户型可读性）
    const rimGeo = new THREE.EdgesGeometry(new THREE.BoxGeometry(w * 1.002, 0.001, d * 1.002));
    const rim = new THREE.LineSegments(rimGeo, edgeMat);
    rim.position.y = h + 0.005;
    room.add(rim);

    dhGroup.add(room);
    dhRooms.push({ id: s.id, name: s.data.name || '', lx, lz, w, d, h, room, floor, floorMat, wallMat, edgeMat, labelEl: null });
  }
  dhScene.add(dhGroup);

  for (const r of dhRooms) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'dh-label';
    b.textContent = r.name;
    b.addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      openRoomFromDollhouse(r.id);
    });
    dhLabelsEl.appendChild(b);
    r.labelEl = b;
  }

  updateDollhouseHighlight();
  state.dollhouseReady = true;
}

function updateDollhouseHighlight() {
  const activeId = state.sceneId;
  for (const r of dhRooms) {
    const active = r.id === activeId;
    r.edgeMat.color.set(active ? 0xf59e0b : 0xffffff);
    r.edgeMat.opacity = active ? 1 : 0.42;
    r.floorMat.opacity = active ? 1 : 0.8;
    r.wallMat.opacity = active ? 0.15 : 0.065;
    if (r.labelEl) r.labelEl.classList.toggle('active', active);
  }
}

function dollhouseFitDistance(d) {
  const halfV = 21 * DEG;
  const halfH = Math.atan(Math.tan(halfV) * Math.max(0.2, state.aspect));
  const half = Math.min(halfV, halfH);
  return (d.radius * 1.06) / Math.max(0.08, Math.sin(half));
}

function updateDollhouseCamera() {
  const d = state.dh;
  if (!d) return;
  const el = clamp(d.el, 0.1, 1.46);
  const fit = dollhouseFitDistance(d);
  d.minDist = fit * 0.42;
  d.maxDist = fit * 2.3;
  if (!d.zoomed) d.dist = fit;
  const dist = clamp(d.dist, d.minDist, d.maxDist);
  const cy = Math.cos(el) * Math.sin(d.az);
  const sy = Math.sin(el);
  const cz = Math.cos(el) * Math.cos(d.az);
  dhCam.position.set(cy * dist, d.targetY + sy * dist, cz * dist);
  dhCam.lookAt(0, d.targetY, 0);
}

function updateDollhouseLabels() {
  if (state.mode !== 'dh' || !dhGroup) return;
  const w = state.w;
  const h = state.h;
  const v = new THREE.Vector3();
  for (const r of dhRooms) {
    if (!r.labelEl) continue;
    v.set(r.lx, r.h + 0.55, r.lz);
    v.project(dhCam);
    if (v.z > 1 || v.z < -1) {
      r.labelEl.style.display = 'none';
      continue;
    }
    const x = (v.x * 0.5 + 0.5) * w;
    const y = (1 - (v.y * 0.5 + 0.5)) * h;
    r.labelEl.style.display = '';
    r.labelEl.style.left = x.toFixed(1) + 'px';
    r.labelEl.style.top = y.toFixed(1) + 'px';
  }
}

async function setMode(mode) {
  if (state.mode === mode) return;
  if (mode === 'dh') {
    if (!state.dollhouseReady) {
      try {
        await buildDollhouse();
      } catch (e) {
        toast('3D 户型生成失败');
        return;
      }
    }
    fadeEl.classList.add('on');
    await sleep(180);
    state.mode = 'dh';
    app.dataset.mode = 'dh';
    document.body.classList.add('mode-dh');
    closePanels();
    closeSheet();
    setEditHotspots(false);
    state.vAz = 0;
    updateDollhouseHighlight();
    fadeEl.classList.remove('on');
  } else {
    fadeEl.classList.add('on');
    await sleep(180);
    state.mode = 'pano';
    app.dataset.mode = 'pano';
    document.body.classList.remove('mode-dh');
    fadeEl.classList.remove('on');
  }
  syncToolStates();
}

async function openRoomFromDollhouse(id) {
  if (state.transitioning) return;
  fadeEl.classList.add('on');
  await sleep(180);
  state.mode = 'pano';
  app.dataset.mode = 'pano';
  document.body.classList.remove('mode-dh');
  syncToolStates();
  await selectScene(id, { via: 'dollhouse', skipFadeIn: true });
}

function handleDollhouseTap(clientX, clientY) {
  if (!dhGroup || state.mode !== 'dh') return;
  const rect = canvas.getBoundingClientRect();
  ndcVec.x = ((clientX - rect.left) / rect.width) * 2 - 1;
  ndcVec.y = -((clientY - rect.top) / rect.height) * 2 + 1;
  raycaster.setFromCamera(ndcVec, dhCam);
  const hits = raycaster.intersectObjects(dhPickables, false);
  if (hits.length && hits[0].object.userData.sceneId) {
    const id = hits[0].object.userData.sceneId;
    if (id !== state.sceneId) openRoomFromDollhouse(id);
  }
}

/* ------------------------------ 输入 ------------------------------ */
const pointers = new Map();
let dragLast = null;
let dragMoved = 0;
let pinchState = null;

function pinchDist() {
  const arr = Array.from(pointers.values());
  if (arr.length < 2) return 0;
  return Math.hypot(arr[0].x - arr[1].x, arr[0].y - arr[1].y);
}

function onPointerDown(e) {
  if (state.transitioning) return;
  if (e.pointerType === 'mouse' && e.button !== 0) return;
  try {
    canvas.setPointerCapture(e.pointerId);
  } catch (_) {
    /* ignore */
  }
  pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  if (pointers.size === 1) {
    dragMoved = 0;
    dragLast = { x: e.clientX, y: e.clientY, t: performance.now() };
    state.vYaw = 0;
    state.vPitch = 0;
    state.vPlanet = 0;
    state.vTilt = 0;
    state.vAz = 0;
    if (state.mode === 'dh' && state.dh) state.dh.userMoved = true;
    closePanels();
  } else if (pointers.size === 2) {
    pinchState = {
      dist: pinchDist(),
      fov: state.targetFov,
      zoom: state.planetZoomTarget,
      dhDist: state.dh ? state.dh.dist : 0,
    };
    dragLast = null;
  }
}

function onPointerMove(e) {
  const p = pointers.get(e.pointerId);
  if (!p) return;
  const dx = e.clientX - p.x;
  const dy = e.clientY - p.y;
  p.x = e.clientX;
  p.y = e.clientY;

  if (pointers.size === 2 && pinchState) {
    const dist = pinchDist();
    const ratio = dist / Math.max(1, pinchState.dist);
    if (state.mode === 'dh' && state.dh) {
      state.dh.zoomed = true;
      state.dh.dist = clamp(pinchState.dhDist / Math.max(0.2, ratio), state.dh.minDist, state.dh.maxDist);
    } else if (state.planetTarget > 0.5) {
      state.planetZoomTarget = clamp(pinchState.zoom * ratio, 0.15, 3.5);
    } else {
      state.targetFov = clamp(pinchState.fov / Math.max(0.2, ratio), 28, 110);
    }
    dragMoved += Math.abs(dx) + Math.abs(dy);
    return;
  }
  if (pointers.size !== 1 || !dragLast) return;
  const now = performance.now();
  const dtms = Math.max(4, now - dragLast.t);
  dragLast = { x: e.clientX, y: e.clientY, t: now };
  dragMoved += Math.abs(dx) + Math.abs(dy);
  const frames = dtms / 16.667;

  if (state.mode === 'dh') {
    const d = state.dh;
    if (!d) return;
    const dAz = -dx * 0.0062;
    d.az += dAz;
    d.el = clamp(d.el + dy * 0.005, 0.1, 1.46);
    state.vAz = lerp(state.vAz, dAz / frames, 0.5);
    return;
  }
  if (state.planet > 0.5) {
    const dY = dx * 0.0052;
    const dT = dy * 0.0042;
    state.planetYaw += dY;
    state.planetTilt = clamp(state.planetTilt + dT, -1.2, 1.2);
    state.vPlanet = lerp(state.vPlanet, dY / frames, 0.5);
    state.vTilt = lerp(state.vTilt, dT / frames, 0.5);
  } else {
    const degPerPx = state.fov / Math.max(1, state.h);
    const dYaw = -dx * degPerPx;
    const dPitch = dy * degPerPx;
    state.yaw = norm360(state.yaw + dYaw);
    state.pitch = clamp(state.pitch + dPitch, -86, 86);
    state.vYaw = lerp(state.vYaw, dYaw / frames, 0.55);
    state.vPitch = lerp(state.vPitch, dPitch / frames, 0.55);
  }
}

function onPointerEnd(e) {
  if (!pointers.has(e.pointerId)) return;
  pointers.delete(e.pointerId);
  if (pointers.size < 2) pinchState = null;
  if (pointers.size === 1) {
    const only = pointers.values().next().value;
    dragLast = { x: only.x, y: only.y, t: performance.now() };
    return;
  }
  if (pointers.size === 0) {
    dragLast = null;
    const wasTap = dragMoved < 9 && e.type === 'pointerup';
    if (wasTap && state.mode === 'dh') handleDollhouseTap(e.clientX, e.clientY);
    if (Math.abs(state.vYaw) < 0.05) state.vYaw = 0;
    if (Math.abs(state.vPitch) < 0.05) state.vPitch = 0;
  }
}

function onWheel(e) {
  e.preventDefault();
  if (state.transitioning) return;
  const delta = clamp(e.deltaY, -240, 240);
  const factor = Math.exp(delta * 0.0014);
  if (state.mode === 'dh' && state.dh) {
    state.dh.zoomed = true;
    state.dh.dist = clamp(state.dh.dist * factor, state.dh.minDist, state.dh.maxDist);
    state.dh.userMoved = true;
    return;
  }
  if (state.planetTarget > 0.5) {
    state.planetZoomTarget = clamp(state.planetZoomTarget / factor, 0.15, 3.5);
  } else {
    state.targetFov = clamp(state.targetFov * factor, 28, 110);
  }
}

function onKeyDown(e) {
  const tag = (e.target && e.target.tagName) || '';
  if (tag === 'INPUT' || tag === 'TEXTAREA') return;
  switch (e.key) {
    case 'ArrowLeft':
      state.yaw = norm360(state.yaw - 6);
      break;
    case 'ArrowRight':
      state.yaw = norm360(state.yaw + 6);
      break;
    case 'ArrowUp':
      state.pitch = clamp(state.pitch + 4, -86, 86);
      break;
    case 'ArrowDown':
      state.pitch = clamp(state.pitch - 4, -86, 86);
      break;
    case '+':
    case '=':
      state.targetFov = clamp(state.targetFov - 5, 28, 110);
      break;
    case '-':
    case '_':
      state.targetFov = clamp(state.targetFov + 5, 28, 110);
      break;
    case 'p':
    case 'P':
      togglePlanet();
      break;
    case 'Escape':
      if (sceneSheet.classList.contains('open')) closeSheet();
      else if (planPanel.classList.contains('open') || filterPanel.classList.contains('open')) closePanels();
      else if (state.editHotspots) setEditHotspots(false);
      break;
    default:
      break;
  }
}

/* ------------------------------ 事件绑定 ------------------------------ */
function viewInfo() {
  const sc = currentScene();
  return {
    sceneId: state.sceneId,
    name: sc ? sc.data.name || '' : '',
    yaw: round1(state.yaw),
    pitch: round1(state.pitch),
    fov: round1(state.targetFov),
  };
}

function bindUi() {
  canvas.addEventListener('pointerdown', onPointerDown);
  canvas.addEventListener('pointermove', onPointerMove);
  canvas.addEventListener('pointerup', onPointerEnd);
  canvas.addEventListener('pointercancel', onPointerEnd);
  canvas.addEventListener('wheel', onWheel, { passive: false });
  canvas.addEventListener('dblclick', () => {
    if (state.mode !== 'pano' || state.planet > 0.5) return;
    state.targetFov = state.targetFov > 55 ? 44 : 75;
  });
  canvas.addEventListener('contextmenu', (e) => e.preventDefault());

  btnBack.addEventListener('click', () => bridge.post('exit', viewInfo()));
  btnRefresh.addEventListener('click', () => reloadCurrent());
  btnTitle.addEventListener('click', () => {
    if (sceneSheet.classList.contains('open')) closeSheet();
    else openSheet();
  });
  sheetClose.addEventListener('click', closeSheet);
  sceneSheet.addEventListener('click', (e) => {
    if (e.target === sceneSheet) closeSheet();
  });

  actionBtn.addEventListener('click', () => {
    const info = (state.manifest && state.manifest.info) || {};
    const action = info.action || 'none';
    if (action === 'export') bridge.post('export', viewInfo());
    else if (action === 'share') bridge.post('share', viewInfo());
  });
  avatarBtn.addEventListener('click', () => {
    if (state.ui.gallery) bridge.post('gallery', viewInfo());
  });

  btnPlace.addEventListener('click', () => {
    bridge.post('hotspotAdd', {
      yaw: round1(state.yaw),
      pitch: round1(state.pitch),
      sceneId: state.sceneId,
    });
  });

  retryBtn.addEventListener('click', async () => {
    hideLoading();
    if (state.runtime) {
      try {
        await ensureSceneLoaded(state.runtime, { bust: true });
        uCube.value = state.runtime.cubeRT.texture;
        resetViewToScene(state.runtime);
        state.ready = true;
        document.documentElement.dataset.ready = '1';
        bridge.post('ready', { sceneId: state.sceneId, scenes: state.scenes.map((s) => s.id) });
      } catch (_) {
        showLoadingError('全景载入失败，请检查图片资源后重试');
      }
    } else {
      await refreshFromServer();
    }
  });

  planCanvas.addEventListener('click', onPlanClick);

  window.addEventListener('keydown', onKeyDown);
  window.addEventListener('resize', resize);
  window.addEventListener('orientationchange', () => setTimeout(resize, 120));

  document.addEventListener('visibilitychange', () => {
    lastT = performance.now();
  });

  buildFilterPanel();
}

/* ------------------------------ 渲染循环 ------------------------------ */
let lastT = performance.now();
let frameCount = 0;

function updateUniforms() {
  const b = camBasis(state.yaw, state.pitch);
  uFwd.value.set(b.f[0], b.f[1], b.f[2]);
  uRight.value.set(b.r[0], b.r[1], b.r[2]);
  uUp.value.set(b.u[0], b.u[1], b.u[2]);
  uTanHalf.value = Math.tan(state.fov * DEG * 0.5);
  uAspect.value = state.aspect;
  uPlanet.value = state.planet;
  uPlanetZoom.value = state.planetZoom;
  planetMat.makeRotationY(state.planetYaw).multiply(tmpMat.makeRotationX(state.planetTilt));
  uPlanetRot.value.setFromMatrix4(planetMat);
}

function updateMarkers() {
  if (state.mode !== 'pano' || state.planet > 0.035) {
    overlay.classList.add('hidden');
    return;
  }
  overlay.classList.remove('hidden');
  if (!state.markers.length) return;
  const b = camBasis(state.yaw, state.pitch);
  const tanHalf = Math.tan(state.fov * DEG * 0.5);
  const aspect = state.aspect;
  const w = state.w;
  const h = state.h;
  for (const m of state.markers) {
    const d = dirFromYawPitch(m.yaw, m.pitch);
    const z = d[0] * b.f[0] + d[1] * b.f[1] + d[2] * b.f[2];
    if (z <= 0.12) {
      m.el.classList.add('hide');
      continue;
    }
    const nx = (d[0] * b.r[0] + d[1] * b.r[1] + d[2] * b.r[2]) / (z * tanHalf * aspect);
    const ny = (d[0] * b.u[0] + d[1] * b.u[1] + d[2] * b.u[2]) / (z * tanHalf);
    const edge = Math.max(Math.abs(nx), Math.abs(ny));
    if (edge > 1.06) {
      m.el.classList.add('hide');
      continue;
    }
    m.el.classList.remove('hide');
    const sx = (nx * 0.5 + 0.5) * w;
    const sy = (1 - (ny * 0.5 + 0.5)) * h;
    m.el.style.transform = `translate3d(${sx.toFixed(1)}px, ${sy.toFixed(1)}px, 0)`;
    m.el.style.opacity = edge > 0.86 ? Math.max(0, 1 - (edge - 0.86) / 0.2).toFixed(2) : '1';
  }
}

function update(dt) {
  const k = dt * 60;
  state.planet = damp(state.planet, state.planetTarget, 11, dt);
  if (Math.abs(state.planet - state.planetTarget) < 0.002) state.planet = state.planetTarget;
  state.fov = damp(state.fov, state.targetFov, 18, dt);
  state.planetZoom = damp(state.planetZoom, state.planetZoomTarget, 14, dt);

  const idle = pointers.size === 0 && !state.transitioning;

  if (state.mode === 'dh') {
    const d = state.dh;
    if (d) {
      if (idle && d.auto && !d.userMoved) d.az += 0.11 * dt;
      if (idle) {
        d.az += state.vAz * k;
        state.vAz *= Math.exp(-3.6 * dt);
        if (Math.abs(state.vAz) < 0.0002) state.vAz = 0;
      }
      updateDollhouseCamera();
    }
  } else if (idle) {
    if (state.planet < 0.5) {
      state.yaw = norm360(state.yaw + state.vYaw * k);
      state.pitch = clamp(state.pitch + state.vPitch * k, -86, 86);
      const decay = Math.exp(-3.2 * dt);
      state.vYaw *= decay;
      state.vPitch *= decay;
      if (Math.abs(state.vYaw) < 0.015) state.vYaw = 0;
      if (Math.abs(state.vPitch) < 0.015) state.vPitch = 0;
      if (state.autoRotate) state.yaw = norm360(state.yaw + 5.2 * dt);
    } else {
      state.planetYaw += state.vPlanet * k;
      state.planetTilt = clamp(state.planetTilt + state.vTilt * k, -1.2, 1.2);
      const decay = Math.exp(-3.4 * dt);
      state.vPlanet *= decay;
      state.vTilt *= decay;
      if (Math.abs(state.vPlanet) < 0.0004) state.vPlanet = 0;
      if (Math.abs(state.vTilt) < 0.0004) state.vTilt = 0;
    }
  }
  updateUniforms();
}

function render() {
  if (state.mode === 'dh') {
    renderer.setClearColor(0x080b12, 1);
    renderer.render(dhScene, dhCam);
  } else {
    renderer.setClearColor(0x07090d, 1);
    renderer.render(fsScene, fsCam);
  }
}

function frame(now) {
  requestAnimationFrame(frame);
  if (document.hidden || state.paused) {
    lastT = now;
    return;
  }
  const dt = Math.min(0.05, Math.max(0.001, (now - lastT) / 1000));
  lastT = now;
  frameCount += 1;
  update(dt);
  render();
  if (state.mode === 'dh') {
    updateDollhouseLabels();
  } else {
    updateMarkers();
    if (planPanel.classList.contains('open') && (planDirty || frameCount % 4 === 0)) {
      planDirty = false;
      drawPlan();
    }
  }
}

/* ------------------------------ 提示 ------------------------------ */
let toastTimer = null;
function toast(msg) {
  if (!msg) return;
  toastEl.textContent = msg;
  toastEl.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toastEl.classList.remove('show'), 2000);
}

/* ------------------------------ 公共 API ------------------------------ */
window.Pano = {
  version: '1.0.0',
  setTour(manifest) {
    const data = typeof manifest === 'string' ? JSON.parse(manifest) : manifest;
    return applyManifest(data);
  },
  refresh() {
    return refreshFromServer();
  },
  reload() {
    return reloadCurrent();
  },
  setScene(id) {
    return selectScene(id, { via: 'api', silent: true });
  },
  setFilter(id) {
    setFilter(id);
  },
  setEditMode(on) {
    setEditHotspots(!!on);
  },
  setPaused(paused) {
    state.paused = !!paused;
  },
  togglePlanet() {
    togglePlanet();
  },
  setAutoRotate(on) {
    state.autoRotate = !!on;
    syncToolStates();
  },
  getState() {
    const sc = currentScene();
    return {
      ready: state.ready,
      sceneId: state.sceneId,
      sceneName: sc ? sc.data.name || '' : '',
      yaw: round1(state.yaw),
      pitch: round1(state.pitch),
      fov: round1(state.targetFov),
      mode: state.mode,
      planet: state.planetTarget > 0.5,
      filter: state.filter,
      autoRotate: state.autoRotate,
      scenes: state.scenes.map((s) => ({ id: s.id, name: s.data.name || '', loaded: !!s.cubeRT })),
    };
  },
  _debug: {
    state,
    get renderer() {
      return renderer;
    },
  },
};

/* ------------------------------ 启动 ------------------------------ */
function applySafeAreaFromUrl() {
  const params = new URLSearchParams(location.search);
  const sat = parseFloat(params.get('sat') || '0');
  const sab = parseFloat(params.get('sab') || '0');
  if (Number.isFinite(sat) && sat > 0) {
    document.documentElement.style.setProperty('--sat', sat.toFixed(0) + 'px');
  }
  if (Number.isFinite(sab) && sab > 0) {
    document.documentElement.style.setProperty('--sab', sab.toFixed(0) + 'px');
  }
}

async function boot() {
  applySafeAreaFromUrl();
  try {
    setupRenderer();
    bindUi();
  } catch (e) {
    showLoadingError('当前环境不支持 WebGL2，无法预览全景');
    bridge.post('error', { message: 'webgl-unavailable: ' + String((e && e.message) || e) });
    return;
  }
  try {
    const manifest = await fetchManifest();
    await applyManifest(manifest, { initial: true });
  } catch (e) {
    showLoadingError('全景清单载入失败：' + String((e && e.message) || e));
    bridge.post('error', { message: String((e && e.message) || e) });
  }
  requestAnimationFrame(frame);
}

boot();
