import { View, edge_position, led_count, logo_point, logo_size, nearest_perimeter } from "./hfi-geometry.wgsl";

struct Lighting {
  pointerUV: vec2f,
  hovering: f32,
  side: i32,
  chroma: f32,
  time: f32,
  introGlow: f32,
  ignitionAgeMs: f32,
  decay: vec4f,
  carry: vec4f,
}

@group(0) @binding(0) var<uniform> lighting: Lighting;
@group(0) @binding(1) var<uniform> view: View;

struct LedHistory {
  suppression: vec2f,
  lift: vec2f,
  modeMix: vec2f,
  highlight: vec2f,
  tint: vec2f,
}
@group(0) @binding(2) var<storage, read_write> history: array<LedHistory>;
@group(0) @binding(3) var emitters: texture_storage_2d<rgba16float, write>;

// Exact integration of two cascaded exponential stages for a held goal.
// Keep both stages on retarget, so an interrupted fade starts at the visible value.
fn advance(state: vec2f, goal: f32, channel: u32) -> vec2f {
  let error = state - goal;
  return goal + error * lighting.decay[channel] + vec2f(0.0, error.x * lighting.carry[channel]);
}

// The reference's three 72-slot travelling bands, evaluated at each physical
// LED's arc length. Each has its own velocity, breathing width and fade.
fn lines(phase: f32) -> f32 {
  let t = lighting.time;
  let centers = (6.0 - t * vec3f(3.302, 2.355, 1.636)) / 72.0;
  let d = abs(fract(phase - centers + 0.5) - 0.5);
  let half_width = (1.35 + 0.35 * sin(t * vec3f(0.41, 0.31, 0.23) + vec3f(0.0, 2.1, 4.2))) / 6.0;
  let profile = clamp(2.0 - 2.0 * d / half_width, vec3f(0.0), vec3f(1.0));
  let bands = profile * (0.5 + 0.5 * sin(t * vec3f(0.52, 0.38, 0.28) + vec3f(1.5707963, 0.4, -0.6)));
  return max(bands.x, max(bands.y, bands.z));
}

fn sunset_tint(uv: vec2f) -> vec3f {
  // One Bézier ramp across the mark, with violet and rose as control colors.
  let t = dot(uv, vec2f(0.12, 0.88));
  let s = 1.0 - t;
  let indigo = vec3f(0.075, 0.16, 0.95);
  let violet = vec3f(0.34, 0.065, 0.94);
  let rose = vec3f(1.0, 0.075, 0.22);
  let amber = vec3f(1.0, 0.52, 0.085);
  let tint = s * s * s * indigo + 3.0 * s * t * mix(violet, rose, t) + t * t * t * amber;
  let luminance = dot(tint, vec3f(0.2126, 0.7152, 0.0722));
  return tint / mix(0.24, 1.0, luminance);
}

@compute @workgroup_size(32) fn cs_main(@builtin(global_invocation_id) cell: vec3u) {
  let edge = cell.y;
  let count = led_count(edge);
  let slot = f32(cell.x) + 0.5;
  if (slot >= count) { return; }
  let size = logo_size();
  let along = slot / count;
  let led = edge_position(edge, along);
  let pointer = logo_point(lighting.pointerUV, view);
  let offset = (pointer - led) / size.x;
  let pointer_sdf = nearest_perimeter(pointer).distance / size.y;
  let proximity = (1.0 - smoothstep(0.54, 0.72, pointer_sdf)) * smoothstep(-0.025, 0.0, pointer_sdf) * lighting.hovering;
  let side = edge % 4u;
  let normals = array<vec2f, 4>(vec2f(0,-1), vec2f(1,0), vec2f(0,1), vec2f(-1,0));
  let facing = smoothstep(-0.174, 0.0, dot(normals[side], offset) / max(length(offset), 0.0001));
  let radius = 0.23 / view.markWidth;
  let lift = proximity * (1.0 - smoothstep(0.0, radius, length(offset))) * facing;
  let index = cell.y * 32u + cell.x;
  var state = history[index];
  // The silhouette and facing tests set goals, never the displayed brightness.
  state.suppression = advance(state.suppression, proximity, select(0u, 1u, proximity < state.suppression.y));
  state.lift = advance(state.lift, lift, select(0u, 1u, lift < state.lift.y));
  state.modeMix = advance(state.modeMix, select(0.0, 1.0, lighting.side >= 0), 2u);
  state.highlight = advance(state.highlight, select(0.0, 1.0, lighting.side == i32(side)), 2u);
  state.tint = advance(state.tint, lighting.chroma, 3u);
  history[index] = state;
  // One sweep around the entire HFI silhouette, not a new lap per bar.
  let uv = led / size;
  let q = uv - 0.5;
  let phase = atan2(q.y, -q.x) / 6.2831853 - 0.04;
  let idle = lines(phase) * (1.0 - state.suppression.y);
  let base = (1.0 - state.modeMix.y) * idle + 0.40 * state.highlight.y + 0.00625 * (state.modeMix.y - state.highlight.y);
  let power = mix(0.05, 1.0, mix(base, 1.0, state.lift.y));
  let color = mix(vec3f(1.0), sunset_tint(uv), state.tint.y);
  var emission = color * (power + 0.22 * lighting.introGlow);
  if (lighting.introGlow > 0.0) {
    // Equal vertical distances take equal time, including the last rows.
    let age = lighting.ignitionAgeMs - 620.0 * uv.y;
    let rise_ms = 180.0;
    let reveal = smoothstep(0.0, rise_ms, age);
    // Match the zero slope at the top of smoothstep so the last row eases off its peak.
    let release = max(0.0, age - rise_ms) / 300.0;
    let ignition = reveal * (1.0 + release) * exp(-release);
    let peak_tint = color / max(color.r, max(color.g, color.b));
    emission = emission * reveal + (4.2 * lighting.introGlow * ignition) * peak_tint * peak_tint;
  }
  textureStore(emitters, cell.xy, vec4f(emission, 1.0));
}
