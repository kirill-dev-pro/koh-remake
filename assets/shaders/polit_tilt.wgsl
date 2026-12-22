// Политическая карта в перспективе оригинала: готовая картинка карты (view/polit_paint.rs) на плоскости,
// уходящей вдаль, и белёсая дымка у горизонта. Обратная формула — та же, что MapView::virtual_to_map.

struct TiltParams {
    // xy: точка карты у ближнего края, zw: размер виртуального экрана
    view: vec4<f32>,
    // xy: размер карты
    map: vec4<f32>,
}

@group(2) @binding(0) var map_tex: texture_2d<f32>;
@group(2) @binding(1) var map_smp: sampler;
@group(2) @binding(2) var<uniform> params: TiltParams;

struct FragIn {
    @builtin(position) position: vec4<f32>,
    @location(2) uv: vec2<f32>,
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    let lo = c / 12.92;
    let hi = pow((max(c, vec3<f32>(0.0)) + 0.055) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

// Доля белого на высоте y (px экрана 768), снята со скриншотов 53–57.
fn haze(y: f32) -> f32 {
    if y < 106.0 {
        return min(0.24 + (106.0 - y) * 0.0022, 0.42);
    }
    if y < 154.0 {
        return mix(0.24, 0.085, (y - 106.0) / 48.0);
    }
    return max(mix(0.085, 0.0, (y - 154.0) / 48.0), 0.0);
}

@fragment
fn fragment(in: FragIn) -> @location(0) vec4<f32> {
    let screen = params.view.zw;
    let k = screen.y / 768.0;
    let s = in.uv.y;
    let t = 2.0 * s / (1.0 + s);
    let half_w = 502.0 - 262.0 * t;
    let m = vec2<f32>(
        params.view.x + (in.uv.x - 0.5) * screen.x / k / 512.0 * half_w,
        params.view.y - 836.0 + 836.0 * t,
    );
    let uv = m / params.map.xy;
    var col = textureSampleLevel(map_tex, map_smp, uv, 0.0).rgb;
    if uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0 {
        col = vec3<f32>(0.0);
    }
    col = mix(col, vec3<f32>(1.0), haze(s * 768.0));
    return vec4<f32>(to_linear(col), 1.0);
}
