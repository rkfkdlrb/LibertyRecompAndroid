#version 450
// LibertyRecomp CRT presenter effect ("CRT 보정"), ported from the author's TotK Native QQ
// / Eden LL CRT filter. Drawn by the presenter's final pass in place of the bilinear copy, so
// it adds no pass and no frame of delay. Phosphor grains on a square grid laid over the picture:
// one grid cell is 2 x 2 pixels of the 1280x720 picture (360 cells down the picture: 3 px on
// a 1080p screen). Each grain glows with the picture underneath it, swells when bright and
// shows R, G, B phosphor sub-stripes, with a little glow around bright areas.
//
// Interface identical to guest_output_bilinear_ps: the guest output image and sampler, and the
// bilinear push constants (output offset and 1 / output size at offset 16).
layout(set = 0, binding = 0) uniform texture2D xe_texture;
layout(set = 0, binding = 1) uniform sampler xe_sampler;
layout(push_constant) uniform XeCrtConstants {
  layout(offset = 16) ivec2 xe_output_offset;
  layout(offset = 24) vec2 xe_output_size_inv;
};
layout(location = 0) out vec4 xe_frag_color;

vec2 uv;   // position in the picture, 0..1
vec2 pos;  // position on the output rect, 0..1

vec3 Read(vec2 p) {
  return textureLod(sampler2D(xe_texture, xe_sampler), p, 0.0).rgb;
}

const float BEAM_MIN = 0.20;          // grain size of dark colours (share of the grain, as a beam width)
const float BEAM_MAX = 0.34;          // grain size of bright colours (bright grains fill the gaps)
const float BEAM_SOFT_X = 0.50;       // horizontal softness of the picture, in source pixels
const float MASK_DARK = 0.60;         // phosphor sub-stripes: brightness of the other two colours (1.0 = none)
const float GLOW = 0.06;              // halation: light spreading around bright areas
const float GLOW_RADIUS = 2.0;        // in source pixels
const float BRIGHTNESS = 1.64;        // keeps the overall brightness close to the original picture

// Horizontal softness [w, 1, w] done with two bilinear reads at +-SPOT_OFFSET texels.
const float SPOT_W = 0.1353352832;    // exp(-0.5 / (BEAM_SOFT_X * BEAM_SOFT_X))
const float SPOT_OFFSET = SPOT_W / (SPOT_W + 0.5);

vec3 SrgbEncode(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    return mix(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, 12.92 * c, lessThanEqual(c, vec3(0.0031308)));
}
vec3 SrgbDecode(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThanEqual(c, vec3(0.04045)));
}
vec3 ToLinear(vec3 c) {
    return pow(max(c, vec3(0.0)), vec3(2.2));
}

// Length of [a, b] inside [lo, hi].
float Cover(float lo, float hi, float a, float b) {
    return max(0.0, min(hi, b) - max(lo, a));
}

// R, G, B sub-stripes across each grain, box-filtered over the pixel footprint (lo to hi, in grains).
vec3 SubStripes(float lo, float hi) {
    vec3 cov = vec3(0.0);
    float first = floor(lo);
    for (int k = 0; k < 3; ++k) {
        float c = first + float(k);
        cov += vec3(Cover(lo, hi, c, c + 1.0 / 3.0), Cover(lo, hi, c + 1.0 / 3.0, c + 2.0 / 3.0),
                    Cover(lo, hi, c + 2.0 / 3.0, c + 1.0));
    }
    cov /= (hi - lo);
    vec3 m = cov.r * vec3(1.0, MASK_DARK, MASK_DARK) + cov.g * vec3(MASK_DARK, 1.0, MASK_DARK) +
             cov.b * vec3(MASK_DARK, MASK_DARK, 1.0);
    return m / ((1.0 + 2.0 * MASK_DARK) / 3.0);
}

// Light of this grain and the nearer neighbour along one axis (t = distance from the grain centre, in grains).
vec3 Profile(float t, vec3 width) {
    vec3 a0 = vec3(t) / width;
    vec3 a1 = vec3(1.0 - t) / width;
    return exp(-0.5 * a0 * a0) + exp(-0.5 * a1 * a1);
}

// ---- Smooth grains (grain sizes that are not a whole or half number of screen pixels) -----------------------------
// Such a grain lands on the pixels a little differently each time and the difference repeats every few grains: faint
// vertical lines (moire). In that case the grains are drawn only as sharp as the screen can show them at any position
// (band-limited), and each pixel averages 4 x 2 points of its own area, so every grain gives the same light wherever
// it lands. Same look and brightness.

// Grain width (in screen pixels) is whole or half: every grain, or every second one, lands the same way.
bool CrtLL_EvenPitch(float fw) {
    float p2 = 2.0 / fw;
    return abs(p2 - floor(p2 + 0.5)) < 0.02;
}

// Grain light along the screen's x axis, pre-blurred by a 0.5 px gaussian (s = blurred width, same light per grain).
vec3 CrtLL_ProfileSoft(float t, vec3 width, vec3 s) {
    vec3 a0 = vec3(t) / s;
    vec3 a1 = vec3(1.0 - t) / s;
    return (width / s) * (exp(-0.5 * a0 * a0) + exp(-0.5 * a1 * a1));
}

// Weight of a harmonic at f cycles per screen pixel: kept while the screen can draw it, faded out before the limit.
float CrtLL_Keep(float f) {
    float x = clamp((f - 0.34) / 0.13, 0.0, 1.0);
    return 0.5 + 0.5 * cos(3.14159265 * x);
}

vec2 CrtLL_Mul(vec2 a, vec2 b) {
    return vec2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x);
}

// R, G, B sub-stripes rebuilt from their harmonics (only those the screen can draw), at the four points
// u - 3/8, u - 1/8, u + 1/8, u + 3/8 pixel (u in grains, fw = one pixel in grains). Same average as SubStripes.
void CrtLL_MaskSoft4(float u, float fw, out vec3 m0, out vec3 m1, out vec3 m2, out vec3 m3) {
    float base = MASK_DARK + (1.0 - MASK_DARK) / 3.0;
    m0 = vec3(base);
    m1 = m0;
    m2 = m0;
    m3 = m0;
    float q = 0.25 * fw;
    float a0 = 6.28318531 * (fract(u) - 1.5 * q);
    vec2 e0 = vec2(cos(a0), sin(a0));
    vec2 rot = vec2(cos(6.28318531 * q), sin(6.28318531 * q));
    vec2 e1 = CrtLL_Mul(e0, rot);
    vec2 e2 = CrtLL_Mul(e1, rot);
    vec2 e3 = CrtLL_Mul(e2, rot);
    vec2 h0 = e0;
    vec2 h1 = e1;
    vec2 h2 = e2;
    vec2 h3 = e3;
    vec2 ph = vec2(0.5, 0.8660254);
    float sg = -1.0;
    for (int k = 1; k <= 8; ++k) {
        float fk = float(k);
        float keep = CrtLL_Keep(fk * fw);
        if (keep <= 0.0) {
            break;
        }
        // stripe one third of a grain wide: harmonic k = (1 - dark) * 2 / (pi k) * sin(k pi / 3)
        float a = keep * (1.0 - MASK_DARK) * 0.63661977 / fk * ph.y;
        vec3 cr = a * vec3(ph.x, sg, ph.x);
        vec3 ci = a * vec3(ph.y, 0.0, -ph.y);
        m0 += cr * h0.x + ci * h0.y;
        m1 += cr * h1.x + ci * h1.y;
        m2 += cr * h2.x + ci * h2.y;
        m3 += cr * h3.x + ci * h3.y;
        h0 = CrtLL_Mul(h0, e0);
        h1 = CrtLL_Mul(h1, e1);
        h2 = CrtLL_Mul(h2, e2);
        h3 = CrtLL_Mul(h3, e3);
        ph = CrtLL_Mul(ph, vec2(0.5, 0.8660254));
        sg = -sg;
    }
    float norm = 3.0 / (1.0 + 2.0 * MASK_DARK);
    m0 *= norm;
    m1 *= norm;
    m2 *= norm;
    m3 *= norm;
}

vec3 CrtLL_Lit(vec3 c, vec3 bx, vec3 by, vec3 glow, vec3 m) {
    return clamp((c * bx * by + glow) * (BRIGHTNESS * m), 0.0, 1.0);
}

// The grains of one pixel, averaged over 4 x 2 points of its area (fw = one pixel in grains, along both axes).
vec3 CrtLL_SmoothGrains(vec2 cell, float fw, vec3 c, vec3 width, vec3 glow) {
    vec3 s = sqrt(width * width + vec3(0.25 * fw * fw));
    float q = 0.25 * fw;
    vec3 bx0 = CrtLL_ProfileSoft(abs(fract(cell.x - 1.5 * q) - 0.5), width, s);
    vec3 bx1 = CrtLL_ProfileSoft(abs(fract(cell.x - 0.5 * q) - 0.5), width, s);
    vec3 bx2 = CrtLL_ProfileSoft(abs(fract(cell.x + 0.5 * q) - 0.5), width, s);
    vec3 bx3 = CrtLL_ProfileSoft(abs(fract(cell.x + 1.5 * q) - 0.5), width, s);
    vec3 by0 = Profile(abs(fract(cell.y - 0.25 * fw) - 0.5), width);
    vec3 by1 = Profile(abs(fract(cell.y + 0.25 * fw) - 0.5), width);
    vec3 m0;
    vec3 m1;
    vec3 m2;
    vec3 m3;
    CrtLL_MaskSoft4(cell.x, fw, m0, m1, m2, m3);
    vec3 acc = CrtLL_Lit(c, bx0, by0, glow, m0) + CrtLL_Lit(c, bx1, by0, glow, m1) +
               CrtLL_Lit(c, bx2, by0, glow, m2) + CrtLL_Lit(c, bx3, by0, glow, m3) +
               CrtLL_Lit(c, bx0, by1, glow, m0) + CrtLL_Lit(c, bx1, by1, glow, m1) +
               CrtLL_Lit(c, bx2, by1, glow, m2) + CrtLL_Lit(c, bx3, by1, glow, m3);
    // +-half a step of 8-bit noise (fixed per screen pixel) so rounding doesn't repeat with the grains either
    float n = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    return pow(acc * 0.125, vec3(1.0 / 2.2)) + vec3((n - 0.5) / 255.0);
}


void main() {
  vec2 pixel = vec2(gl_FragCoord.xy) - vec2(xe_output_offset);
  pos = pixel * xe_output_size_inv;
  uv = pos;
  vec2 tex_size = vec2(textureSize(sampler2D(xe_texture, xe_sampler), 0));
  vec2 texel = 1.0 / tex_size;
  float dx = SPOT_OFFSET * texel.x;
  vec3 c = ToLinear(0.5 * (Read(uv - vec2(dx, 0.0)) + Read(uv + vec2(dx, 0.0))));

  vec2 grains = tex_size * 0.5;                  // one grain = 2 x 2 picture pixels
  vec2 g = pos * grains;                         // position in grains
  float fw = grains.x * xe_output_size_inv.x;    // one screen pixel in grains
  vec2 t = abs(fract(g) - 0.5);                  // distance from the grain centre, in grains
  vec3 width = mix(vec3(BEAM_MIN), vec3(BEAM_MAX), sqrt(c));

  vec2 r = 0.7 * GLOW_RADIUS * texel;
  vec3 h = Read(uv + r) + Read(uv - r) + Read(uv + vec2(r.x, -r.y)) + Read(uv + vec2(-r.x, r.y));
  vec3 glow = GLOW * ToLinear(h * 0.25);

  vec3 shown;
  if (!CrtLL_EvenPitch(fw)) {
    shown = CrtLL_SmoothGrains(g, fw, c, width, glow);
  } else {
    vec3 col = c * Profile(t.x, width) * Profile(t.y, width) + glow;
    col *= BRIGHTNESS * SubStripes(g.x - 0.5 * fw, g.x + 0.5 * fw);
    shown = pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2));
  }
  xe_frag_color = vec4(clamp(shown, 0.0, 1.0), 1.0);
}
