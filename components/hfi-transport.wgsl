import { first_hit, logo_size, sample_emitter } from "./hfi-geometry.wgsl";

const PI = 3.14159265359;
const TAU = 2.0 * PI;

fn relative_angle(axis: vec2f, v: vec2f) -> f32 {
  return atan2(axis.x * v.y - axis.y * v.x, dot(axis, v));
}

fn visible_arc(p: vec2f, size: vec2f) -> vec2f {
  // A point in a gap inside the bounding box can see edges in every direction.
  if (all(p >= vec2f(0.0)) && all(p <= size)) { return vec2f(-PI, TAU); }
  let axis = size * 0.5 - p;
  let a = relative_angle(axis, -p);
  let b = relative_angle(axis, vec2f(size.x, 0.0) - p);
  let c = relative_angle(axis, size - p);
  let d = relative_angle(axis, vec2f(0.0, size.y) - p);
  let lo = min(min(a, b), min(c, d));
  let hi = max(max(a, b), max(c, d));
  return vec2f(atan2(axis.y, axis.x) + lo, hi - lo);
}

export fn incident_light(p: vec2f, atlas: texture_2d<f32>, pixel: vec2f, rays: u32) -> vec3f {
  let size = logo_size();

  let arc = visible_arc(p, size);
  let step = arc.y / f32(rays);
  // Fixed spatial jitter avoids aligned LED gaps without temporal flicker.
  let jitter = fract(52.9829189 * fract(dot(pixel, vec2f(0.06711056, 0.00583715)))) - 0.5;
  let start = arc.x + (0.5 + jitter * 0.7) * step;
  let turn = mat2x2f(vec2f(cos(step), sin(step)), vec2f(-sin(step), cos(step)));
  var ray = vec2f(cos(start), sin(start));
  var radiance = vec3f(0.0);
  var hits = 0u;
  for (var i = 0u; i < rays; i += 1u) {
    let hit = first_hit(p, ray);
    if (hit.distance < 1e6) {
      // The reference calibrates falloff with a mark 180/630 * 0.8 of
      // simulation height. Framing it larger must not shorten its halo.
      let t = hit.distance / size.y * ((180.0 / 630.0) * 0.8);
      hits += 1u;
      let light = sample_emitter(atlas, hit.edge, p + ray * hit.distance);
      radiance += light * (exp(-2.0 * t) / max(720.0 * t, 1.0));
    }
    ray = turn * ray;
  }
  // Every ray in the triangle's visible interval intersects the triangle.
  // For disjoint bars, exclude empty angular gaps from that same average;
  // dim and occluding edges still count. No box-shaped jump in brightness.
  return radiance * (50.0 / f32(max(hits, 1u)));
}
