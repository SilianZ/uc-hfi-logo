import { View, inside_mark, logo_point } from "./hfi-geometry.wgsl";
import { incident_light } from "./hfi-transport.wgsl";

@group(0) @binding(0) var<uniform> view: View;
@group(0) @binding(1) var emitters: texture_2d<f32>;

@fragment fn fs_main(@location(0) uv: vec2f, @builtin(position) pixel: vec4f) -> @location(0) vec4f {
  let p = logo_point(uv, view);
  if (inside_mark(p)) { return vec4f(0.0); }
  return vec4f(incident_light(p, emitters, pixel.xy, 24u), 1.0);
}
