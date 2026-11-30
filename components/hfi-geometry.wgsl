// The six original logo rectangles, in logo units. Each edge's index is
// rectangle * 4 + side, with sides ordered top, right, bottom, left.
const SIZE = vec2f(109.01, 69.01);
const HALF_SIZE = SIZE * 0.5;
// Reference LED mesh sits 5 px behind a 164.6 px-high face. Keep that
// setback proportional to the mark, independently of screen size and DPR.
const LED_INSET = SIZE.y * (5.0 / (720.0 * (180.0 / 630.0) * 0.8));
const RECTANGLES = array<vec4f, 6>(
  vec4f(0.0, 0.0, 12.95, 69.01),
  vec4f(15.72, 28.68, 28.92, 12.64),
  vec4f(47.79, 0.0, 13.03, 69.01),
  vec4f(63.69, 0.0, 28.56, 13.63),
  vec4f(63.53, 28.68, 22.81, 12.63),
  vec4f(95.57, 0.0, 13.44, 69.01),
);

export struct View {
  aspect: f32,
  markWidth: f32,
  pixelWidth: f32,
  dpr: f32,
}

export fn logo_size() -> vec2f {
  return SIZE;
}

export fn logo_point(uv: vec2f, view: View) -> vec2f {
  return (uv - 0.5) * vec2f(view.aspect, 1.0) * (SIZE.x / view.markWidth) + HALF_SIZE;
}

fn is_vertical(edge: u32) -> bool {
  return (edge & 1u) != 0u;
}

export fn led_count(edge: u32) -> f32 {
  let size = RECTANGLES[edge / 4u].zw;
  return ceil(select(size.x, size.y, is_vertical(edge)) / 2.6);
}

export fn edge_position(edge: u32, along: f32) -> vec2f {
  let r = RECTANGLES[edge / 4u];
  let side = edge % 4u;
  if (is_vertical(edge)) {
    return r.xy + vec2f(select(0.0, r.z, side == 1u), r.w * along);
  }
  return r.xy + vec2f(r.z * along, select(0.0, r.w, side == 2u));
}

export fn sample_emitter(atlas: texture_2d<f32>, edge: u32, p: vec2f) -> vec3f {
  let r = RECTANGLES[edge / 4u];
  let local = (p - r.xy - LED_INSET) / (r.zw - 2.0 * LED_INSET);
  let count = led_count(edge);
  let cell = min(clamp(select(local.x, local.y, is_vertical(edge)), 0.0, 1.0) * count, count - 0.0001);
  // The reference pads adjacent LED quads to cover the seams and corners.
  return textureLoad(atlas, vec2i(i32(cell), i32(edge)), 0).rgb;
}

export struct Perimeter {
  distance: f32,
  edge: u32,
}

export fn nearest_perimeter(p: vec2f) -> Perimeter {
  var hit = Perimeter(1e6, 0u);
  for (var i = 0u; i < 6u; i += 1u) {
    let r = RECTANGLES[i];
    let h = r.zw * 0.5;
    let local = p - r.xy - h;
    let q = abs(local) - h;
    let d = length(max(q, vec2f(0.0))) + min(max(q.x, q.y), 0.0);
    if (d < hit.distance) {
      let side_x = select(3u, 1u, local.x >= 0.0);
      let side_y = select(0u, 2u, local.y >= 0.0);
      hit = Perimeter(d, i * 4u + select(side_y, side_x, q.x > q.y));
    }
  }
  return hit;
}

export fn inside_mark(p: vec2f) -> bool {
  for (var i = 0u; i < 6u; i += 1u) {
    let r = RECTANGLES[i];
    if (all(p > r.xy) && all(p < r.xy + r.zw)) { return true; }
  }
  return false;
}

export struct RayHit {
  distance: f32,
  edge: u32,
}

// The entry slab identifies the exact side; a dim or unlit first hit still occludes farther LEDs.
export fn first_hit(origin: vec2f, dir: vec2f) -> RayHit {
  let sign_dir = select(vec2f(-1.0), vec2f(1.0), dir >= vec2f(0.0));
  let inv = sign_dir / max(abs(dir), vec2f(0.000001));
  var best = RayHit(1e6, 0u);
  for (var i = 0u; i < 6u; i += 1u) {
    let box = RECTANGLES[i];
    let a = (box.xy + LED_INSET - origin) * inv;
    let b = (box.xy + box.zw - LED_INSET - origin) * inv;
    let entry = min(a, b);
    let exit = max(a, b);
    let t = max(entry.x, entry.y);
    if (t > 0.0001 && t <= min(exit.x, exit.y) && t < best.distance) {
      let side_x = select(1u, 3u, dir.x >= 0.0);
      let side_y = select(2u, 0u, dir.y >= 0.0);
      best = RayHit(t, i * 4u + select(side_y, side_x, entry.x > entry.y));
    }
  }
  return best;
}
