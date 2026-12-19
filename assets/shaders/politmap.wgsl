// Политическая карта: подложка (base.bmp) × цвет владельца из LUT по id-текстуре (realms.bmp).
// Чистый WGSL без препроцессора Bevy: группа материала 2D — @group(2) (MATERIAL_2D_BIND_GROUP_INDEX).
// LUT 256×4 (см. src/view/polit_lut.rs): строка 0 — владелец, 1 — сюзерен (штриховка),
// 2 — r: под курсором, g: выбрана, b: туман, a: государство под курсором;
// 3 — r: игрок, g: номер владельца + 1, a: государство выбранной.

struct PolitParams {
    // x: раскраска по владельцам (F10), y: туман (G), z: штриховка вассалов, w: время, с
    flags: vec4<f32>,
    // xy: размер карты в текселях, z: зум (виртуальных px экрана на тексель), w: 1 — карта экрана выбора
    view: vec4<f32>,
}

@group(2) @binding(0) var base_tex: texture_2d<f32>;
@group(2) @binding(1) var base_smp: sampler;
@group(2) @binding(2) var ids_tex: texture_2d<f32>;
@group(2) @binding(3) var ids_smp: sampler;
@group(2) @binding(4) var lut_tex: texture_2d<f32>;
@group(2) @binding(5) var lut_smp: sampler;
@group(2) @binding(6) var<uniform> params: PolitParams;

struct FragIn {
    @builtin(position) position: vec4<f32>,
    @location(2) uv: vec2<f32>,
}

// Доля цвета владельца в пастельной заливке и общий подъём яркости — подобраны по скриншоту
// выбора королевства (Высокое Средневековье) из RU 1.05.
const TINT: f32 = 0.45;
const BRIGHT: f32 = 1.08;

fn id_at(uv: vec2<f32>) -> f32 {
    return round(textureSampleLevel(ids_tex, ids_smp, uv, 0.0).r * 255.0);
}

fn lut(id: f32, row: f32) -> vec4<f32> {
    return textureSampleLevel(lut_tex, lut_smp, vec2<f32>((id + 0.5) / 256.0, (row + 0.5) / 4.0), 0.0);
}

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    let lo = c * 12.92;
    let hi = 1.055 * pow(max(c, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.4)) - 0.055;
    return select(hi, lo, c <= vec3<f32>(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    let lo = c / 12.92;
    let hi = pow((max(c, vec3<f32>(0.0)) + 0.055) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

// Штриховка `Images/shtrih.bmp`: диагональ «/» с периодом 10 px карты; центр линии — 30/255
// (сила 0.88), соседи — 193/255 (0.24), остальное — 255 (нет).
fn hatch(p: vec2<f32>) -> f32 {
    let k = (p.x + p.y) % 10.0;
    if k > 8.5 {
        return 0.88;
    }
    if k > 7.5 || k < 0.5 {
        return 0.24;
    }
    return 0.0;
}

@fragment
fn fragment(in: FragIn) -> @location(0) vec4<f32> {
    let size = params.view.xy;
    let uv = in.uv;
    let base = textureSampleLevel(base_tex, base_smp, uv, 0.0);
    var col = to_srgb(base.rgb);
    let id = id_at(uv);
    if id < 0.5 {
        return vec4<f32>(to_linear(col), 1.0);
    }
    let own = lut(id, 0.0);
    let vas = lut(id, 1.0);
    let st = lut(id, 2.0);
    let sel = lut(id, 3.0);

    if params.flags.x > 0.5 && own.a > 0.5 {
        col = col * mix(vec3<f32>(1.0), own.rgb, TINT) * BRIGHT;
        if params.flags.z > 0.5 && vas.a > 0.5 {
            col = mix(col, vas.rgb, hatch(floor(uv * size)));
        }
    }

    // экран выбора державы (view.w = 1, Q4): выбранная держава (строка 3, r) — сплошной тёмно-красный
    // по фактуре подложки, как на кадре VM 21
    if params.view.w > 0.5 && sel.r > 0.5 {
        let l = dot(to_srgb(base.rgb), vec3<f32>(0.299, 0.587, 0.114));
        col = vec3<f32>(0.60, 0.06, 0.05) * (0.7 + 0.45 * l);
    }

    // государство под курсором чуть светлее, сама провинция — ещё светлее
    if st.a > 0.5 {
        col = col * 1.10 + vec3<f32>(0.02);
    }
    if st.r > 0.5 {
        col = mix(col, vec3<f32>(1.0, 0.96, 0.85), 0.22);
    }

    // контуры: выбранная провинция — золотой, граница её государства — тёмное золото
    let w = max(1.0, 1.5 / max(params.view.z, 0.01)) / size;
    let n0 = id_at(uv + vec2<f32>(w.x, 0.0));
    let n1 = id_at(uv - vec2<f32>(w.x, 0.0));
    let n2 = id_at(uv + vec2<f32>(0.0, w.y));
    let n3 = id_at(uv - vec2<f32>(0.0, w.y));
    let prov_edge = n0 != id || n1 != id || n2 != id || n3 != id;
    // граница государств: сосед — суша другого владельца (как тёмные границы политического вида игры)
    let me = sel.g;
    let k0 = n0 > 0.5 && abs(lut(n0, 3.0).g - me) > 0.002;
    let k1 = n1 > 0.5 && abs(lut(n1, 3.0).g - me) > 0.002;
    let k2 = n2 > 0.5 && abs(lut(n2, 3.0).g - me) > 0.002;
    let k3 = n3 > 0.5 && abs(lut(n3, 3.0).g - me) > 0.002;
    if params.flags.x > 0.5 && (k0 || k1 || k2 || k3) {
        col = col * 0.55;
    }
    let realm_edge = lut(n0, 3.0).a < 0.5 || lut(n1, 3.0).a < 0.5
        || lut(n2, 3.0).a < 0.5 || lut(n3, 3.0).a < 0.5;
    if prov_edge && st.g > 0.5 {
        col = vec3<f32>(1.0, 0.84, 0.35);
    } else if realm_edge && sel.a > 0.5 {
        col = mix(col, vec3<f32>(0.55, 0.38, 0.08), 0.85);
    }

    // заглушка тумана войны: чужие дальние земли серые и тёмные
    if params.flags.y > 0.5 && st.b > 0.5 {
        let g = dot(col, vec3<f32>(0.299, 0.587, 0.114));
        col = mix(vec3<f32>(g), col, 0.2) * 0.62;
    }
    return vec4<f32>(to_linear(clamp(col, vec3<f32>(0.0), vec3<f32>(1.0))), 1.0);
}
