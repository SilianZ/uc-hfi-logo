import { View, logo_point, logo_size, nearest_perimeter } from "./hfi-geometry.wgsl";
import { incident_light } from "./hfi-transport.wgsl";

@group(0) @binding(0) var<uniform> view: View;
@group(0) @binding(1) var emitters: texture_2d<f32>;
@group(0) @binding(2) var radiance: texture_2d<f32>;
@group(0) @binding(3) var linear_sampler: sampler;

// The reference's separable cubic B-spline, combining each neighboring
// pair of taps with hardware bilinear filtering (4 fetches instead of 16).
fn cubic_pair(f: vec2f) -> mat3x2f {
  let inv = 1.0 - f;
  let w0 = inv * inv * inv / 6.0;
  let w1 = (4.0 - 6.0 * f * f + 3.0 * f * f * f) / 6.0;
  let w3 = f * f * f / 6.0;
  let right = 1.0 - w0 - w1;
  return mat3x2f(-w0 / (w0 + w1), 1.0 + w3 / right, right);
}

fn filtered_radiance(uv: vec2f) -> vec3f {
  let dims = vec2f(textureDimensions(radiance));
  let p = uv * dims - 0.5;
  let pair = cubic_pair(fract(p));
  let texel = floor(p) + 0.5;
  let lo = (texel + pair[0]) / dims;
  let hi = (texel + pair[1]) / dims;
  let a = textureSampleLevel(radiance, linear_sampler, lo, 0.0).rgb;
  let b = textureSampleLevel(radiance, linear_sampler, vec2f(hi.x, lo.y), 0.0).rgb;
  let c = textureSampleLevel(radiance, linear_sampler, vec2f(lo.x, hi.y), 0.0).rgb;
  let d = textureSampleLevel(radiance, linear_sampler, hi, 0.0).rgb;
  return mix(mix(a, b, pair[2].x), mix(c, d, pair[2].x), pair[2].y);
}

fn hash(p: vec2f, seed: f32) -> f32 {
  var h = fract(p.xyx * seed);
  h += dot(h, h.yzx + 33.33);
  return fract((h.x + h.y) * h.z);
}

fn tonemap(hdr: vec3f) -> vec3f {
  // Lottes display curve, anchored at 0.18 mid-gray and 8.0 peak.
  const a = 1.6;
  const d = 0.977;
  const peak = 8.0;
  const mid = 0.18;
  const out_mid = 0.267;
  const b = (pow(peak, a) * out_mid - pow(mid, a)) / ((pow(peak, a*d) - pow(mid, a*d)) * out_mid);
  const c = pow(peak, a) - pow(peak, a*d) * b;
  let x = clamp(hdr, vec3f(0.0), vec3f(65504.0));
  return pow(clamp(pow(x, vec3f(a)) / (pow(x, vec3f(a*d)) * b + c), vec3f(0.0), vec3f(1.0)), vec3f(1.0 / 2.2));
}

@fragment fn fs_main(@location(0) uv: vec2f, @builtin(position) pixel: vec4f) -> @location(0) vec4f {
  let size = logo_size();
  let p = logo_point(uv, view);
  let luma = vec3f(0.2126, 0.7152, 0.0722);

  let edge = nearest_perimeter(p);
  let pixel_width = size.x * view.pixelWidth;
  let coverage = clamp(0.5 + edge.distance / pixel_width, 0.0, 1.0);
  if (coverage == 0.0) { return vec4f(0.0, 0.0, 0.0, 1.0); }

  // A coarse texel can straddle a black face and its brightest LED. Never
  // reconstruct contact light from that texel; trace from the visible floor.
  let floor_texel = size.x / (view.markWidth * f32(textureDimensions(radiance).y));
  let blend = smoothstep(2.0 * floor_texel, 6.0 * floor_texel, edge.distance);
  var light = vec3f(0.0);
  if (blend < 1.0) {
    let normals = array<vec2f, 4>(vec2f(0,-1), vec2f(1,0), vec2f(0,1), vec2f(-1,0));
    let origin = p + normals[edge.edge % 4u] * max(0.0, 0.01 * pixel_width - edge.distance);
    light = incident_light(origin, emitters, pixel.xy, 64u);
  }
  if (blend > 0.0) {
    var floor_light = filtered_radiance(uv);
    let dim = clamp((0.2 - dot(floor_light, luma)) / 0.1, 0.0, 1.0);
    let offset_scale = dim * clamp(edge.distance / (size.y * 0.6), 0.0, 1.0);
    if (offset_scale > 0.0) {
      let angle = 6.2831853 * hash(pixel.xy, 0.1031);
      let height = 1.0 / (view.markWidth * view.pixelWidth);
      let reach = 16.0 * min(view.dpr / height, 1.0 / 720.0);
      let offset = vec2f(cos(angle) / view.aspect, sin(angle)) * (reach * offset_scale);
      floor_light = mix(floor_light, filtered_radiance(uv + offset), hash(pixel.xy, 0.1531));
    }
    light = mix(light, floor_light, blend);
  }
  let energy = dot(light, luma);
  let band = clamp(1.0 - max(edge.distance, 0.0) / (size.y * 0.046 * 2.0 / 3.0), 0.0, 1.0);
  let near = 1.2 * clamp((energy - 2.74) / (5.0 - 2.74), 0.0, 1.0) * pow(band, 4.0);
  let far = 0.65 * pow(clamp(energy / 8.85, 0.0, 1.0), 0.05);
  let gain = 1.0 - (1.0 - min(near, 1.0)) * (1.0 - far) + max(near - 1.0, 0.0);
  let grain_px = floor((pixel.xy / view.dpr) * 2.0);
  let grain = 0.3 * (hash(grain_px, 0.1031) + hash(floor(grain_px * 2.12), 0.1031) + hash(floor(grain_px * 3.15), 0.1031));
  var color = light * (1.0 - grain * select(0.25, 0.5, view.dpr >= 1.5));
  color = max(vec3f(0.0), mix(vec3f(dot(color, luma)), color, 1.0 + gain));
  let display = max((tonemap(color * (0.25 * gain)) - 0.5) * 1.05 + 0.5, vec3f(0.0));
  let fade_width = select(0.2, 0.4, view.aspect < 1.25);
  let fade = sqrt(clamp(min(uv.y, 1.0 - uv.y) / fade_width, 0.0, 1.0));
  return vec4f(display * fade * coverage, 1.0);
}
