// Поле боя (Q28): земля карты-шаблона — смешение текстур по вершинной сетке × свет, как у стратегической
// карты (strat_ground.wgsl), но px в px: клетка 32 px поля = 32 × 18 px экрана, текстуры разного размера
// лежат в одном атласе и повторяются через остаток (textureLoad, без сэмплера). Вода — кадры подряд.
// За краем ромба — отражение земли от края, притемнённое.
// Чистый WGSL без препроцессора Bevy: группа материала 2D — @group(2). Цвет считается в sRGB, в конце —
// в линейный. Собирает web/prepare_battle_maps.py, рисует src/game/battle_rt_view.rs.

struct FieldParams {
    // xy — камера (px экрана от угла поля), z — кадр воды, w — первая ячейка после воды
    a: vec4<f32>,
    // xy — размер окна поля в px, z — первая ячейка воды, w — кадров воды
    b: vec4<f32>,
    // ячейки атласа: x, y, w, h
    cells: array<vec4<f32>, 128>,
}

@group(2) @binding(0) var grid: texture_2d<f32>;  // (16N+1)²: r — ячейка атласа, g — свет, b — высота
@group(2) @binding(1) var atlas: texture_2d<f32>;
@group(2) @binding(2) var<uniform> params: FieldParams;

struct FragIn {
    @builtin(position) position: vec4<f32>,
    @location(2) uv: vec2<f32>,
}

const CELL: vec2<f32> = vec2<f32>(32.0, 18.0);
const LIGHT_NORM: f32 = 240.0;

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    let lo = c / 12.92;
    let hi = pow((max(c, vec3<f32>(0.0)) + 0.055) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

fn byte(v: f32) -> i32 {
    return i32(round(v * 255.0));
}

fn ground(cell: i32, p: vec2<i32>) -> vec3<f32> {
    var k = cell;
    if cell >= i32(params.b.z) && cell < i32(params.a.w) {
        k = cell + i32(params.a.z) % max(i32(params.b.w), 1);
    }
    let r = vec4<i32>(params.cells[clamp(k, 0, 127)]);
    let size = max(r.zw, vec2<i32>(1));
    let q = ((p % size) + size) % size;
    return textureLoad(atlas, r.xy + q, 0).rgb;
}

@fragment
fn fragment(in: FragIn) -> @location(0) vec4<f32> {
    let p = vec2<i32>(floor(in.uv * params.b.xy) + params.a.xy);
    let last = vec2<i32>(textureDimensions(grid)) - vec2<i32>(1);
    let n = vec2<f32>(last);
    var v = (vec2<f32>(p) + vec2<f32>(0.5)) / CELL;
    // ромб |u| + |v| ≤ 1: точка за краем — отражение от него
    let u = v / n * 2.0 - vec2<f32>(1.0);
    let out = abs(u.x) + abs(u.y);
    var dim = 1.0;
    if out > 1.0 {
        let m = clamp(vec2<f32>(1.0) - abs(u.yx), vec2<f32>(0.0), vec2<f32>(1.0));
        let s = select(vec2<f32>(-1.0), vec2<f32>(1.0), u >= vec2<f32>(0.0));
        v = (s * m + vec2<f32>(1.0)) * 0.5 * n;
        dim = 0.45;
    }
    let i = clamp(vec2<i32>(floor(v)), vec2<i32>(0), last - vec2<i32>(1));
    let f = clamp(v - vec2<f32>(i), vec2<f32>(0.0), vec2<f32>(1.0));
    let c00 = textureLoad(grid, i, 0);
    let c10 = textureLoad(grid, i + vec2<i32>(1, 0), 0);
    let c01 = textureLoad(grid, i + vec2<i32>(0, 1), 0);
    let c11 = textureLoad(grid, i + vec2<i32>(1, 1), 0);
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
    let wk = w * sum;
    var color = (ground(l.x, p) * wk.x + ground(l.y, p) * wk.y + ground(l.z, p) * wk.z
        + ground(l.w, p) * wk.w) / max(dot(wk, vec4<f32>(1.0)), 1e-5);
    let light = dot(w, vec4<f32>(c00.g, c10.g, c01.g, c11.g)) * 255.0 / LIGHT_NORM;
    color = color * light * dim;
    return vec4<f32>(to_linear(clamp(color, vec3<f32>(0.0), vec3<f32>(1.0))), 1.0);
}
