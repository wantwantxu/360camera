#version 460 core

#include <flutter/runtime_effect.glsl>

const float PI = 3.14159265359;
const float TWO_PI = 6.28318530718;

uniform vec2 uSize;
uniform vec2 uTexSize;
uniform float uYaw;
uniform float uPitch;
uniform float uFovY;
uniform float uMode;
uniform float uFade;
uniform float uFilter;
uniform float uDpr;

uniform sampler2D uTexture;

out vec4 fragColor;

// Manual seam-free bilinear sampling with horizontal wrap-around (u=0 <-> u=1)
// and clamped vertical poles (v=0 zenith, v=1 nadir).
vec3 sampleEquirectBilinear(vec2 uv) {
  float tw = max(uTexSize.x, 1.0);
  float th = max(uTexSize.y, 1.0);

  // Convert normalized UV to texel-center space
  float fx = fract(uv.x) * tw - 0.5;
  float fy = clamp(uv.y, 0.0, 1.0) * th - 0.5;

  float x0 = floor(fx);
  float y0 = floor(fy);
  float tx = fx - x0;
  float ty = fy - y0;

  // Wrap X indices cleanly across the 360-degree seam
  float ix0 = mod(x0 + tw, tw);
  float ix1 = mod(ix0 + 1.0, tw);

  // Clamp Y indices cleanly at zenith & nadir
  float iy0 = clamp(y0, 0.0, th - 1.0);
  float iy1 = clamp(y0 + 1.0, 0.0, th - 1.0);

  vec2 inv = vec2(1.0 / tw, 1.0 / th);
  vec3 c00 = texture(uTexture, vec2((ix0 + 0.5) * inv.x, (iy0 + 0.5) * inv.y)).rgb;
  vec3 c10 = texture(uTexture, vec2((ix1 + 0.5) * inv.x, (iy0 + 0.5) * inv.y)).rgb;
  vec3 c01 = texture(uTexture, vec2((ix0 + 0.5) * inv.x, (iy1 + 0.5) * inv.y)).rgb;
  vec3 c11 = texture(uTexture, vec2((ix1 + 0.5) * inv.x, (iy1 + 0.5) * inv.y)).rgb;

  vec3 top = mix(c00, c10, tx);
  vec3 bot = mix(c01, c11, tx);
  return mix(top, bot, ty);
}

vec2 pixelToEquirectUv(vec2 px) {
  vec2 safeSize = max(uSize, vec2(1.0));
  float aspect = safeSize.x / safeSize.y;
  float nx = (px.x / safeSize.x) * 2.0 - 1.0;
  float ny = (px.y / safeSize.y) * 2.0 - 1.0;

  vec3 wDir;
  if (uMode < 0.5) {
    // True rectilinear pinhole perspective projection:
    // straight architectural lines stay strictly straight everywhere in frame.
    float halfH = tan(clamp(uFovY, 0.35, 2.35) * 0.5);
    float halfW = halfH * aspect;
    vec3 dir = normalize(vec3(nx * halfW, -ny * halfH, 1.0));

    // Pitch around X axis (+pitch looks UP toward zenith)
    float cp = cos(uPitch);
    float sp = sin(uPitch);
    vec3 pDir = vec3(
      dir.x,
      dir.y * cp + dir.z * sp,
      -dir.y * sp + dir.z * cp
    );

    // Yaw around Y axis (+yaw turns RIGHT, increasing u)
    float cy = cos(uYaw);
    float sy = sin(uYaw);
    wDir = vec3(
      pDir.x * cy + pDir.z * sy,
      pDir.y,
      -pDir.x * sy + pDir.z * cy
    );
  } else {
    // Seamless stereographic Little Planet projection centered on nadir.
    vec2 sp2 = vec2(nx * aspect, -ny);
    float scale = tan(clamp(uFovY, 0.5, 2.2) * 0.5) * 1.15;
    float r2 = dot(sp2, sp2) * scale * scale;
    vec3 dir = vec3(
      2.0 * sp2.x * scale / (1.0 + r2),
      (r2 - 1.0) / (1.0 + r2),
      -2.0 * sp2.y * scale / (1.0 + r2)
    );
    float cy = cos(uYaw);
    float sy = sin(uYaw);
    wDir = vec3(
      dir.x * cy + dir.z * sy,
      dir.y,
      -dir.x * sy + dir.z * cy
    );
  }

  float theta = atan(wDir.x, wDir.z);
  float phi = asin(clamp(wDir.y, -1.0, 1.0));
  float u = fract(theta / TWO_PI);
  float v = clamp(0.5 - phi / PI, 0.0, 1.0);
  return vec2(u, v);
}

vec3 applyColorGrade(vec3 c, float filterId) {
  if (filterId < 0.5) {
    return c;
  } else if (filterId < 1.5) {
    // Cinema teal/orange
    vec3 outC = vec3(
      c.r * 1.12 + c.g * 0.04 - c.b * 0.04 + 0.025,
      -c.r * 0.03 + c.g * 1.06 + c.b * 0.03 + 0.012,
      -c.r * 0.06 + c.g * 0.02 + c.b * 1.10 - 0.012
    );
    return clamp(outC, 0.0, 1.0);
  } else if (filterId < 2.5) {
    // Cyber neon
    vec3 outC = vec3(
      c.r * 1.04 + c.b * 0.16 + 0.02,
      c.g * 1.12 + c.b * 0.12 + 0.012,
      c.r * 0.12 + c.g * 0.04 + c.b * 1.28 + 0.032
    );
    return clamp(outC, 0.0, 1.0);
  } else if (filterId < 3.5) {
    // Warm film
    vec3 outC = vec3(
      c.r * 1.14 + c.g * 0.06 + 0.03,
      c.r * 0.03 + c.g * 1.04 + 0.018,
      c.b * 0.90 - 0.012
    );
    return clamp(outC, 0.0, 1.0);
  } else {
    // High-contrast B&W
    float yv = dot(c, vec3(0.2126, 0.7152, 0.0722));
    float k = clamp((yv - 0.5) * 1.32 + 0.515, 0.0, 1.0);
    return vec3(k);
  }
}

void main() {
  vec2 px = FlutterFragCoord().xy;
  float safeDpr = max(uDpr, 1.0);
  float invDpr = 1.0 / safeDpr;

  // Estimate vertical source texels per physical screen pixel (uniform branch = free on GPU).
  float texelsPerPx = (uTexSize.y * (uFovY / PI)) / max(uSize.y * safeDpr, 1.0);

  vec3 col;
  if (texelsPerPx > 1.15 && uMode < 0.5) {
    // 4-tap rotated-grid supersampling (RGSS) to eliminate sawtooth aliasing
    // on straight architectural lines (ceiling coves, door frames, window edges).
    vec3 c0 = sampleEquirectBilinear(pixelToEquirectUv(px + vec2(0.125, 0.375) * invDpr));
    vec3 c1 = sampleEquirectBilinear(pixelToEquirectUv(px + vec2(0.375, -0.125) * invDpr));
    vec3 c2 = sampleEquirectBilinear(pixelToEquirectUv(px + vec2(-0.125, -0.375) * invDpr));
    vec3 c3 = sampleEquirectBilinear(pixelToEquirectUv(px + vec2(-0.375, 0.125) * invDpr));
    col = (c0 + c1 + c2 + c3) * 0.25;
  } else {
    // Crisp center sample + subtle micro-contrast sharpening when 1:1 or zoomed in.
    vec3 center = sampleEquirectBilinear(pixelToEquirectUv(px));
    vec3 blur = (
      sampleEquirectBilinear(pixelToEquirectUv(px + vec2(0.85, 0.0) * invDpr)) +
      sampleEquirectBilinear(pixelToEquirectUv(px + vec2(-0.85, 0.0) * invDpr)) +
      sampleEquirectBilinear(pixelToEquirectUv(px + vec2(0.0, 0.85) * invDpr)) +
      sampleEquirectBilinear(pixelToEquirectUv(px + vec2(0.0, -0.85) * invDpr))
    ) * 0.25;
    float sharpAmt = clamp((1.2 - texelsPerPx) * 0.32, 0.0, 0.28);
    col = clamp(center + (center - blur) * sharpAmt, 0.0, 1.0);
  }

  col = applyColorGrade(col, uFilter);
  fragColor = vec4(col, clamp(uFade, 0.0, 1.0));
}
