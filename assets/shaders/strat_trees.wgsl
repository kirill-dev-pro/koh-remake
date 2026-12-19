// Стратегическая карта, деревья (wtrees.dt): в каждой клетке 16 × 9 страт-px — дерево из листа 5 × 3 кадров
// 60 × 60 (Images/Trees/world), набор — младшие 3 бита клетки, размер (строка листа) — биты 5–7,
// столбец, вариант картинки и сдвиг ±3/±2 px — от хеша клетки. Тот же расчёт — в
// src/data/worldmap.rs (`tree_at`, покрыт тестом), сверено со скриншотом 22 оригинала.
//
// Фрагмент перебирает клетки, чьё дерево может накрыть точку (≈6 × 9), сверху вниз — нижние деревья
// ближе к зрителю и рисуются поверх. Слой прозрачный, лежит над землёй и пятнами (ftree, stone).

struct TreeParams {
    // x: мип листов деревьев; yzw: —
    a: vec4<f32>,
    // точки привязки наборов 1…5 (xy), [0] не используется
    origins: array<vec4<f32>, 6>,
}

@group(2) @binding(0) var cgrid: texture_2d<f32>;           // 1792²: b — дерево
@group(2) @binding(1) var cgrid_s: sampler;
@group(2) @binding(2) var sheets: texture_2d_array<f32>;    // 320×192 × 25 (набор × вариант), кадры 64×64
@group(2) @binding(3) var sheets_s: sampler;
@group(2) @binding(4) var<uniform> params: TreeParams;

struct FragIn {
    @builtin(position) position: vec4<f32>,
    @location(2) uv: vec2<f32>,
}

const MAP: vec2<f32> = vec2<f32>(28672.0, 16128.0);
const SHEET: vec2<f32> = vec2<f32>(320.0, 192.0);
const FRAME: f32 = 64.0;
const SPRITE: f32 = 60.0;

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    let lo = c / 12.92;
    let hi = pow((max(c, vec3<f32>(0.0)) + 0.055) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

@fragment
fn fragment(in: FragIn) -> @location(0) vec4<f32> {
    let s = in.uv * MAP;
    let lod = params.a.x;
    // клетки, чьё дерево (привязка 25…31 × 35…38, разброс ±3 × ±2) может накрыть точку
    let x0 = max(i32(floor((s.x - 46.0) / 16.0)), 0);
    let x1 = min(i32(floor((s.x + 26.0) / 16.0)), 1791);
    let y0 = max(i32(floor((s.y - 31.0) / 9.0)), 0);
    let y1 = min(i32(floor((s.y + 36.0) / 9.0)), 1791);
    var acc = vec4<f32>(0.0); // премультиплицированный цвет + альфа
    for (var gy = y0; gy <= y1; gy++) {
        for (var gx = x0; gx <= x1; gx++) {
            let v = u32(round(textureLoad(cgrid, vec2<i32>(gx, gy), 0).b * 255.0));
            let kind = v & 7u;
            if kind == 0u || kind > 5u {
                continue;
            }
            let h = ((u32(gx) * 73856093u) ^ (u32(gy) * 19349663u)) & 0xffffu;
            let size = v >> 5u;
            let row = select(select(2u, 1u, size <= 5u), 0u, size <= 3u);
            let col = (h >> 3u) % 5u;
            let variant = h % 5u;
            let px = f32(gx * 16 + 8) + f32((h >> 8u) % 7u) - 3.0;
            let py = f32(gy * 9 + 4) + f32((h >> 11u) % 5u) - 2.0;
            let o = params.origins[kind].xy;
            let local = s - vec2<f32>(px - o.x, py - o.y);
            if any(local < vec2<f32>(0.0)) || any(local >= vec2<f32>(SPRITE)) {
                continue;
            }
            let t = (vec2<f32>(f32(col), f32(row)) * FRAME + local) / SHEET;
            let layer = i32((kind - 1u) * 5u + variant);
            let c = textureSampleLevel(sheets, sheets_s, t, layer, lod);
            acc = vec4<f32>(c.rgb * c.a, c.a) + acc * (1.0 - c.a);
        }
    }
    if acc.a <= 0.0 {
        discard;
    }
    return vec4<f32>(to_linear(acc.rgb / acc.a), acc.a);
}
