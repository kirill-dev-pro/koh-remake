// Стратегическая карта, земля: смешение текстур по вершинной сетке textures.dt × освещение (terrain.dt),
// вода с анимацией, тайлы берегов/дорог/рек, границы государств и обводка провинции под курсором/выбранной.
// Всё — по сеткам мира в текстурах (src/game/strat.rs), без потоковой подгрузки: карта целиком в GPU.
// Чистый WGSL без препроцессора Bevy: группа материала 2D — @group(2).
//
// Координаты: uv квада (0…1) × MAP = «страт-px» (x = мировой px, y = мировой × 9/16).
// Клетка мира 16 px = 16 × 9 страт-px; вершины текстур — в углах клеток.
// Цвет считается в sRGB (как в оригинале: 8-битные текстуры), в конце — в линейный для Bevy.

struct GroundParams {
    // x: время, с; y: мип текстур (log2 страт-px на px экрана); z: полуширина полосы границы
    // (доля клетки); w: 1 — рисовать границы государств
    a: vec4<f32>,
    // x: код провинции под курсором (−1 — нет); y: выбранной; z: мип тайлов; w: —
    b: vec4<f32>,
    // атмосфера (Q26), переключатели «Графики»: x — прибой, y — блик солнца, z — анимация воды,
    // w — пасмурность 0…1 (дождь, снег, туман)
    c: vec4<f32>,
    // видимая часть карты в страт-px: xy — левый верхний угол, zw — размер (блик солнца — в экранных координатах)
    d: vec4<f32>,
}

@group(2) @binding(0) var vgrid: texture_2d<f32>;       // 1793²: r — слой текстуры (250/251 — вода), g — свет
@group(2) @binding(1) var vgrid_s: sampler;
@group(2) @binding(2) var cgrid: texture_2d<f32>;       // 1792²: r — код провинции, g — тайл дороги, b — дерево
@group(2) @binding(3) var cgrid_s: sampler;
@group(2) @binding(4) var sgrid: texture_2d<f32>;       // 448²: r — тайл берега, g — тайл реки
@group(2) @binding(5) var sgrid_s: sampler;
@group(2) @binding(6) var terrain: texture_2d_array<f32>; // 640×360 × слоёв, мипы
@group(2) @binding(7) var terrain_s: sampler;
@group(2) @binding(8) var water: texture_2d_array<f32>;   // 192×114 × 60 (30 кадров глубокой + 30 мелкой)
@group(2) @binding(9) var water_s: sampler;
@group(2) @binding(10) var tiles: texture_2d<f32>;        // атлас тайлов: ячейки 64×36, 11 в строке
@group(2) @binding(11) var tiles_s: sampler;
@group(2) @binding(12) var lut: texture_2d<f32>;          // 256×1: rgb — цвет государства, a — № государства/255
@group(2) @binding(13) var lut_s: sampler;
@group(2) @binding(14) var<uniform> params: GroundParams;
@group(2) @binding(15) var foam: texture_2d<f32>;         // пена прибоя worldfoam 1600×870: 32 направления × 29 кадров
@group(2) @binding(16) var foam_s: sampler;
@group(2) @binding(17) var sunshine: texture_2d<f32>;     // маска блика солнца sunshine_way.msk.world 1152×1088
@group(2) @binding(18) var sunshine_s: sampler;

struct FragIn {
    @builtin(position) position: vec4<f32>,
    @location(2) uv: vec2<f32>,
}

const MAP: vec2<f32> = vec2<f32>(28672.0, 16128.0);
const CELL: vec2<f32> = vec2<f32>(16.0, 9.0);
const TERRAIN_SIZE: vec2<f32> = vec2<f32>(640.0, 360.0);
const WATER_SIZE: vec2<f32> = vec2<f32>(192.0, 114.0);
const WATER_FPS: f32 = 20.0; // 87-water deep.in2: duration = 50 (мс на кадр)
const TILE: vec2<f32> = vec2<f32>(64.0, 36.0);
const TILES_SIZE: vec2<f32> = vec2<f32>(704.0, 360.0);
const TILE_COLS: i32 = 11;
// первые ячейки атласа тайлов: дороги 1…33, берега 1…24, реки 1…52
const ROAD0: i32 = 0;
const SHORE0: i32 = 33;
const RIVER0: i32 = 57;
// свет: 240 — ровная земля (prepare_assets.py, light.dt)
const LIGHT_NORM: f32 = 240.0;
// пена прибоя (worldwaves.img): кадр 50×30, точка привязки 24,14, 29 кадров по 100 мс
const FOAM_SIZE: vec2<f32> = vec2<f32>(1600.0, 870.0);
const FOAM_FRAME: vec2<f32> = vec2<f32>(50.0, 30.0);
const FOAM_ORIGIN: vec2<f32> = vec2<f32>(24.0, 14.0);
const FOAM_ROWS: f32 = 29.0;
const FOAM_FPS: f32 = 10.0;
const PI: f32 = 3.14159265;

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    let lo = c / 12.92;
    let hi = pow((max(c, vec3<f32>(0.0)) + 0.055) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

fn byte(v: f32) -> i32 {
    return i32(round(v * 255.0));
}

fn vert(i: vec2<i32>) -> vec4<f32> {
    return textureLoad(vgrid, clamp(i, vec2<i32>(0), vec2<i32>(1792)), 0);
}

fn cell(i: vec2<i32>) -> vec4<f32> {
    return textureLoad(cgrid, clamp(i, vec2<i32>(0), vec2<i32>(1791)), 0);
}

// цвет текстуры слоя в точке s (страт-px); вода — анимированный кадр
fn ground(layer: i32, s: vec2<f32>, lod: f32) -> vec3<f32> {
    if layer >= 250 {
        // «Анимация воды» выключена — стоит первый кадр
        let frame = select(0, i32(floor(params.a.x * WATER_FPS)) % 30, params.c.z > 0.5);
        let wl = (layer - 250) * 30 + frame;
        return textureSampleLevel(water, water_s, s / WATER_SIZE, wl, min(lod, 2.0)).rgb;
    }
    return textureSampleLevel(terrain, terrain_s, s / TERRAIN_SIZE, layer, lod).rgb;
}

// пиксель тайла `index` (ячейка атласа) в локальной точке `local` (px внутри 64×36)
fn tile(index: i32, local: vec2<f32>) -> vec4<f32> {
    let cell_xy = vec2<f32>(f32(index % TILE_COLS), f32(index / TILE_COLS)) * TILE;
    let lod = params.b.z;
    let texel = exp2(lod);
    let p = clamp(local, vec2<f32>(0.5 * texel), TILE - vec2<f32>(0.5 * texel));
    return textureSampleLevel(tiles, tiles_s, (cell_xy + p) / TILES_SIZE, lod);
}

fn over(dst: vec3<f32>, src: vec4<f32>) -> vec3<f32> {
    return mix(dst, src.rgb, src.a);
}

fn kingdom(code: i32) -> vec4<f32> {
    return textureLoad(lut, vec2<i32>(code, 0), 0);
}

@fragment
fn fragment(in: FragIn) -> @location(0) vec4<f32> {
    let s = in.uv * MAP;
    let lod = params.a.y;

    // --- земля: 4 вершины клетки, веса текстур = сумма весов углов с той же текстурой, в квадрате
    let v = s / CELL;
    let i = vec2<i32>(floor(v));
    let f = v - floor(v);
    let c00 = vert(i);
    let c10 = vert(i + vec2<i32>(1, 0));
    let c01 = vert(i + vec2<i32>(0, 1));
    let c11 = vert(i + vec2<i32>(1, 1));
    var w = vec4<f32>((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y);
    var l = vec4<i32>(byte(c00.r), byte(c10.r), byte(c01.r), byte(c11.r));
    var sum = vec4<f32>(0.0);
    for (var k = 0; k < 4; k++) {
        for (var j = 0; j < 4; j++) {
            if l[j] == l[k] {
                sum[k] += w[j];
            }
        }
    }
    let wk = w * sum; // резкость переходов: степень 2 (подобрано по скриншоту 22)
    var color = (ground(l.x, s, lod) * wk.x + ground(l.y, s, lod) * wk.y
        + ground(l.z, s, lod) * wk.z + ground(l.w, s, lod) * wk.w) / max(dot(wk, vec4<f32>(1.0)), 1e-5);
    let light = dot(w, vec4<f32>(c00.g, c10.g, c01.g, c11.g)) * 255.0 / LIGHT_NORM;
    color = color * light;

    // --- вода под пикселем (доля вершин глубокой/мелкой воды) — для блика
    let wet = dot(w, vec4<f32>(select(0.0, 1.0, l.x >= 250), select(0.0, 1.0, l.y >= 250),
        select(0.0, 1.0, l.z >= 250), select(0.0, 1.0, l.w >= 250)));

    // --- блик солнца (Q26, «Блики воды»): маска sunshine_way в экранных координатах — отражение солнца
    // стоит на месте, когда карта едет; рябь — две копии маски со сдвигом во времени
    if params.c.y > 0.5 && wet > 0.0 {
        let su = (s - params.d.xy) / max(params.d.zw, vec2<f32>(1.0));
        let base = su * vec2<f32>(1024.0 / 1152.0, 768.0 / 1088.0);
        let t = params.a.x;
        let m1 = textureSampleLevel(sunshine, sunshine_s, base + vec2<f32>(t * 0.004, 0.0), 0.0).r;
        let m2 = textureSampleLevel(sunshine, sunshine_s, base + vec2<f32>(-t * 0.003, t * 0.002), 0.0).r;
        let glint = max(m1 * m2 * 2.2 - 0.04, 0.0) * (1.0 - params.c.w * 0.85);
        color = color + vec3<f32>(0.95, 0.9, 0.75) * glint * wet;
    }

    // --- тайлы: берега (клетка 64), дороги (16), реки (64)
    let si = vec2<i32>(floor(s / TILE));
    let sg = textureLoad(sgrid, clamp(si, vec2<i32>(0), vec2<i32>(447)), 0);
    let local64 = s - vec2<f32>(si) * TILE;
    let shore = byte(sg.r);
    if shore > 0 {
        color = over(color, tile(SHORE0 + shore - 1, local64));
    }

    // --- прибой (Q26, «Морские волны»): у берега — кадр пены worldfoam, столбец = направление к суше.
    // Волна — у середины клетки 64 px, сдвинута на 14×8 страт-px к суше (к пляжу); кадр 50×30 выходит за
    // клетку, поэтому смотрим 2×2 клетки вокруг ближайшего угла. На мелком зуме пена гаснет.
    if params.c.x > 0.5 && lod < 2.5 {
        let fade = 1.0 - smoothstep(1.5, 2.5, lod);
        let corner = vec2<i32>(floor(s / TILE - vec2<f32>(0.5)));
        for (var k = 0; k < 4; k++) {
            let ci = corner + vec2<i32>(k % 2, k / 2);
            let cg = textureLoad(sgrid, clamp(ci, vec2<i32>(0), vec2<i32>(447)), 0);
            let wave = byte(cg.b);
            if wave == 0 {
                continue;
            }
            let dir = f32(wave - 1);
            let ang = dir * 2.0 * PI / 32.0;
            let toward = vec2<f32>(-sin(ang), cos(ang));
            let center = (vec2<f32>(ci) + vec2<f32>(0.5)) * TILE + toward * vec2<f32>(14.0, 8.0);
            let p = s - center + FOAM_ORIGIN;
            if all(p >= vec2<f32>(0.0)) && all(p < FOAM_FRAME) {
                let row = floor(params.a.x * FOAM_FPS + cg.a * FOAM_ROWS) % FOAM_ROWS;
                let uv = (vec2<f32>(dir, row) * FOAM_FRAME + p) / FOAM_SIZE;
                let f = textureSampleLevel(foam, foam_s, uv, 0.0);
                color = over(color, vec4<f32>(f.rgb, f.a * fade * 0.9));
            }
        }
    }

    let road = byte(cell(i).g);
    if road > 0 {
        color = over(color, tile(ROAD0 + road - 1, s - vec2<f32>(i) * CELL));
    }
    let river = byte(sg.g);
    if river > 0 {
        color = over(color, tile(RIVER0 + river - 1, local64));
    }

    // --- пасмурно (Q26): дождь/снег/туман приглушают солнце — темнее и серее
    let oc = params.c.w;
    let grey = dot(color, vec3<f32>(0.299, 0.587, 0.114));
    color = mix(color, vec3<f32>(grey), oc * 0.22) * (1.0 - oc * 0.16);

    // --- границы: поле принадлежности по центрам 4 ближайших клеток (сглаженные границы клеток)
    let p = s / CELL - vec2<f32>(0.5);
    let q = vec2<i32>(floor(p));
    let g = p - floor(p);
    var bw = vec4<f32>((1.0 - g.x) * (1.0 - g.y), g.x * (1.0 - g.y), (1.0 - g.x) * g.y, g.x * g.y);
    var codes = vec4<i32>(byte(cell(q).r), byte(cell(q + vec2<i32>(1, 0)).r),
        byte(cell(q + vec2<i32>(0, 1)).r), byte(cell(q + vec2<i32>(1, 1)).r));
    let band = params.a.z;

    // тонкая светлая линия между провинциями (как на скриншотах 22, 78 оригинала): суша с сушей
    var pbest = -1.0;
    var pown = 0;
    for (var k = 0; k < 4; k++) {
        var sk = 0.0;
        for (var j = 0; j < 4; j++) {
            if codes[j] == codes[k] {
                sk += bw[j];
            }
        }
        if sk > pbest {
            pbest = sk;
            pown = codes[k];
        }
    }
    var pforeign = false;
    for (var k = 0; k < 4; k++) {
        if codes[k] != pown && codes[k] > 0 && codes[k] < 200 {
            pforeign = true;
        }
    }
    if pown > 0 && pown < 200 && pforeign && pbest < 0.5 + band * 0.45 {
        color = mix(color, vec3<f32>(0.93, 0.92, 0.82), 0.35);
    }

    if params.a.w > 0.5 {
        var ks = vec4<i32>(0);
        var cols: array<vec3<f32>, 4>;
        for (var k = 0; k < 4; k++) {
            let e = kingdom(codes[k]);
            ks[k] = byte(e.a);
            cols[k] = e.rgb;
        }
        var best = -1.0;
        var own = 0;
        var own_col = vec3<f32>(0.0);
        var foreign = false;
        for (var k = 0; k < 4; k++) {
            var sk = 0.0;
            for (var j = 0; j < 4; j++) {
                if ks[j] == ks[k] {
                    sk += bw[j];
                }
            }
            if sk > best {
                best = sk;
                own = ks[k];
                own_col = cols[k];
            }
        }
        for (var k = 0; k < 4; k++) {
            if ks[k] != own && ks[k] > 0 {
                foreign = true;
            }
        }
        // полоса своего цвета с каждой стороны границы, к самой границе — темнее
        if own > 0 && foreign && best < 0.5 + band {
            let t = (best - 0.5) / max(band, 1e-4);
            let edge = mix(own_col * 0.55, own_col, smoothstep(0.0, 0.6, t));
            color = mix(color, edge, 0.85);
        }
    }

    // --- обводка провинции под курсором (светлая) и выбранной (золотая): внутренняя полоса
    for (var h = 0; h < 2; h++) {
        let goal = i32(select(params.b.y, params.b.x, h == 0));
        if goal < 0 {
            continue;
        }
        var sp = 0.0;
        for (var k = 0; k < 4; k++) {
            if codes[k] == goal {
                sp += bw[k];
            }
        }
        let width = band * select(1.6, 1.0, h == 0);
        if sp >= 0.5 && sp < 0.5 + width {
            let hl = select(vec3<f32>(1.0, 0.82, 0.3), vec3<f32>(1.0, 0.97, 0.85), h == 0);
            color = mix(color, hl, select(0.9, 0.75, h == 0));
        }
    }

    return vec4<f32>(to_linear(clamp(color, vec3<f32>(0.0), vec3<f32>(1.0))), 1.0);
}
