#version 300 es
precision highp float;
precision highp int;
uniform vec2 extent;
uniform vec3 deep, body, pale;
uniform float flow, energy;
uniform vec4 bands[4];
out vec4 color;

vec3 pigment(float t) {
  t = clamp(t, 0.0, 1.0);
  return t < 0.5 ? mix(deep, body, smoothstep(0.0, 0.5, t)) : mix(body, pale, smoothstep(0.5, 1.0, t));
}

vec2 waveSlope(vec2 q, float t) {
  vec4 x = bands[0], y = bands[1], drift = bands[2], lift = bands[3];
  vec2 stream = vec2(0.52 * t + 0.3 * x.x, -0.37 * t + 0.33 * y.x);
  vec2 warp = vec2(2.6 * q.y, 3.2 * q.x) + stream + vec2(1.7, -0.5);
  vec2 u = q + vec2(0.21, 0.22) * sin(warp);
  vec4 kx = vec4(3.1, -2.8, 5.5, 9.3);
  vec4 ky = vec4(3.7, 4.7, 2.1, -7.2);
  vec4 theta = kx * u.x + ky * u.y + vec4(0.7, -1.2, 0.9, -1.6) * t
    + vec4(2.6, -0.8, 0.7, 1.3) + 0.56 * x + 0.71 * lift;
  vec4 weight = vec4(0.071, 0.046, 0.029, 0.009) * (1.0 + 0.23 * energy);
  vec4 wave = weight * cos(theta + 0.52 * y - 0.61 * drift);
  vec2 du = vec2(dot(wave, kx), dot(wave, ky));
  return du + du.yx * vec2(0.704, 0.546) * cos(warp.yx);
}

float folds(vec3 r) {
  float e = -0.92 * r.y - 0.39 * r.x + 0.12;
  float bounce = smoothstep(0.0, 1.0, -e);
  float under = 0.03 + 0.4 * bounce * bounce;
  float above = 0.5 + 0.34 * exp(-2.6 * max(e, 0.0));
  float key = dot(r, normalize(vec3(-0.49, -0.74, 0.48)));
  return mix(under, above, smoothstep(-0.17, 0.17, e)) + 0.3 * smoothstep(0.4, 1.0, key);
}

vec2 outline(vec2 p) {
  float radial = length(p);
  vec2 dir = p / max(radial, 0.0001);
  vec2 tangent = vec2(-dir.y, dir.x);
  vec2 m2 = vec2(dot(dir, vec2(dir.x, -dir.y)), 2.0 * dir.x * dir.y);
  vec2 m3 = dir * m2.x + tangent * m2.y;
  vec2 m4 = dir * m3.x + tangent * m3.y;
  vec2 m5 = dir * m4.x + tangent * m4.y;
  vec4 a = vec4(m2.x, m3.x, m4.x, m5.x);
  vec4 b = vec4(m2.y, m3.y, m4.y, m5.y);
  vec4 x = bands[0], y = bands[1];
  float slope = dot(a * y - b * x, vec4(2.0, 3.0, 4.0, 5.0));
  return vec2(12.35 + 5.3 * energy + dot(a * x + b * y, vec4(1.0)), slope);
}

vec4 drop(vec2 p, float aa) {
  vec2 rim = outline(p);
  float radial = length(p), radius = rim.x, slope = rim.y;
  float base = 12.35 + 5.3 * energy;
  vec2 q = p - vec2(0.0, 1.5);
  float fall = length(q) - outline(q).x;
  float shade = 0.3 * (1.0 - smoothstep(-1.6, 2.4, fall));
  vec4 ground = vec4(deep * shade, shade);
  vec2 dir = p / max(radial, 0.0001);
  vec2 tangent = vec2(-dir.y, dir.x);
  float coverage = 1.0 - smoothstep(-aa, aa, radial - radius);
  float s = min(radial / radius, 1.0);
  float z = sqrt(max(0.0, 1.0 - s * s));
  vec2 normalXY = dir * s - tangent * (s * s * s * slope / radius);
  vec2 grad = waveSlope(p / base, flow);
  vec3 n = normalize(vec3(normalXY * (0.62 + 0.38 * s * s) - grad * z * z, z));
  vec3 ray = 2.0 * n.z * n - vec3(0.0, 0.0, 1.0);
  vec3 c = pigment(folds(ray) + 0.03 - 0.26 * pow(1.0 - n.z, 3.0));
  return vec4(c * coverage, coverage) + ground * (1.0 - coverage);
}

void main() {
  float scale = extent.y / 40.0;
  vec2 p = (gl_FragCoord.xy - extent * 0.5) / scale * vec2(1.0, -1.0);
  float aa = 0.64 / scale;
  if (aa < 0.12) { color = drop(p, aa); return; }
  vec2 offset = vec2(0.58, 0.19) * aa;
  vec2 across = vec2(-offset.y, offset.x);
  color = 0.25 * (drop(p + offset, aa * 0.52) + drop(p - offset, aa * 0.52)
    + drop(p + across, aa * 0.52) + drop(p - across, aa * 0.52));
}
