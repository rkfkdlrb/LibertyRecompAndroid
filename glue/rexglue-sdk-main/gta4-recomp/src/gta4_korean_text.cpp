// Korean (two-byte) text rendering for the Xbox 360 GTA IV Korean patch
// (hospi0/gta4-x360-kr-patch).  The original patch appends a PowerPC code
// cave to the Title Update 8 executable and redirects five sites into it.
// The recompiled game has no executable to patch, so the cave is ported to
// native code here and the sites are wired by tools/apply_korean_patches.py.
//
// Encoding: a Korean glyph is two bytes, lead C0..FF then trail 80..BF.
//   cell = (lead & 0x3F) << 6 | (trail & 0x3F)
// The glyph images come from the patched fonts.xtd (font4, font5): two
// 2048x1024 pages of 53 columns x 26 rows, 38 px cells.  The pages are
// found by hash in the font dictionary after the game builds its fonts.
//
// Sites (TU8 addresses):
//   0x821F595C  draw   glyph drawing loop in sub_821F5788  -> GTA4_KrDraw
//   0x821F58C0  bind   font rebinding in the same loop     -> GTA4_KrBindSkip
//   0x821F1DA8  width  glyph width, sub_821F1DA8           -> GTA4_KrWidth
//   0x821F5028  load   font build (two call sites)         -> hook below
//   0x821F13D8  upper  upper-casing leaves bytes >= E0 alone (script edit)

#include <cmath>
#include <cstdint>

#include <rex/hook.h>
#include <rex/logging.h>

#include "gta4_init.h"

namespace gta4::korean {
namespace {

constexpr uint32_t kFontDictionary = 0x831C2EF8;  // DICT
constexpr uint32_t kWidthSlot = 0x82A935A4;       // SLOT
constexpr uint32_t kWidthTable = 0x82B9A118;      // TAB (0x44 bytes per slot)
constexpr uint32_t kWidthUnit = 0x82A944A8;       // UNIT (float)
constexpr uint32_t kPageHashes[2] = {0x66B796D3, 0x9D2283A8};

constexpr int kColumns = 53;
constexpr int kRowsPerPage = 26;
constexpr float kScale = 0.92f;
constexpr float kCellU = 38.0f / 2048.0f;  // CU
constexpr float kPadU = 0.0003f;           // DU
constexpr float kCellV = 38.0f / 1024.0f;  // CV
constexpr float kPadV = 0.002f;            // DV
constexpr float kGlyphV = 0.0351f;         // HV
constexpr float kWidth = kScale * 38.0f;   // W
constexpr float kOffsetY = -0.04f;         // DY
constexpr float kHeightScale = kScale;     // SC
constexpr float kLineHeight = 0.06558f;    // LH
constexpr float kNegLineHeight = -0.06558f;// NEG

// Guest pointers of the two Korean font pages (texture objects), refreshed
// every time the game rebuilds its fonts.  Zero until then.
uint32_t g_page_texture[2] = {0, 0};

inline float LoadF32(uint8_t* base, uint32_t address) {
  PPCRegister temp{};
  temp.u32 = REX_LOAD_U32(address);
  return temp.f32;
}

inline void StoreF32(uint8_t* base, uint32_t address, float value) {
  PPCRegister temp{};
  temp.f32 = value;
  REX_STORE_U32(address, temp.u32);
}

}  // namespace
}  // namespace gta4::korean

using namespace gta4::korean;

// Called at 0x821F595C with the loop's registers.  Returns true when the
// byte was consumed as part of a Korean glyph; the caller then continues at
// 0x821F5A38 (next byte).  Returns false to draw the byte as the game does.
//   r28  pointer to the current byte
//   r31  text style block (8: scale x, 0xC: line height, 0x14: colour,
//        0x28: spacing, 0x2C: token state, 0x30: width unit)
//   r26  texture bound for drawing (-1 none, font index, or -2/-3 Korean page)
//   f30  y, f31  x (advanced here)
extern "C" bool GTA4_KrDraw(PPCContext& ctx, uint8_t* base, PPCRegister& r28, PPCRegister& r31,
                            PPCRegister& r26, PPCRegister& f30, PPCRegister& f31) {
  const uint32_t byte = REX_LOAD_U8(r28.u32);
  if (byte < 0x80) return false;
  if (REX_LOAD_U32(r31.u32 + 0x2C) != 0) return false;  // inside a ~token~
  if (byte >= 0xC0) {                                     // lead byte: wait for trail
    r28.u64 = r28.u32 + 1;
    return true;
  }
  const uint32_t lead = REX_LOAD_U8(r28.u32 - 1);
  const uint32_t cell = ((lead & 0x3F) << 6) | (byte & 0x3F);
  int row = static_cast<int>(cell / kColumns);
  const int column = static_cast<int>(cell % kColumns);
  int page = 0;
  if (row >= kRowsPerPage) {
    row -= kRowsPerPage;
    page = 1;
  }
  const int32_t page_id = -2 - page;

  bool drawn = false;
  if (r26.s32 != page_id) {
    const uint32_t texture = g_page_texture[page];
    if (texture == 0) {
      static int logged = 0;
      if (logged < 3) {
        ++logged;
        REXLOG_WARN("gta4-korean: glyph {:#x} skipped: font page {} not found", cell, page);
      }
      r28.u64 = r28.u32 + 1;  // font pages not ready: skip without advancing x
      return true;
    }
    r26.s64 = page_id;
    ctx.r3.u64 = texture;
    ctx.lr = 0x821F595C;
    sub_8227EE00(ctx, base);  // bind texture
  }

  const float u0_base = float(column) * kCellU;
  const float u1 = u0_base + kCellU;
  const float u0 = u0_base + kPadU;
  const float v0 = float(row) * kCellV + kPadV;
  const float v1 = v0 + kGlyphV;

  const float unit = LoadF32(base, r31.u32 + 0x30);
  const float scale_x = LoadF32(base, r31.u32 + 0x08);
  const float spacing = LoadF32(base, r31.u32 + 0x28);
  const float glyph_w = (kWidth / unit) * scale_x;
  const float advance = std::fma(spacing, scale_x, glyph_w);

  const float x = float(f31.f64);
  const float y = float(f30.f64);
  const float x1 = x + glyph_w;
  const bool visible = !(y < kNegLineHeight) && !(y > 1.0f) && !(x > 1.0f) && !(x1 < 0.0f);
  if (visible) {
    const float line = LoadF32(base, r31.u32 + 0x0C) * kLineHeight;
    const float y0 = std::fma(kOffsetY, line, y);
    const float y1 = std::fma(kHeightScale, line, y0);

    // Same guest stack frame as the original cave: uv at +0x50, rect at +0x60.
    const uint32_t saved_sp = ctx.r1.u32;
    const uint32_t sp = saved_sp - 0x90;
    REX_STORE_U32(sp, saved_sp);
    ctx.r1.u64 = sp;
    StoreF32(base, sp + 0x50, u0);
    StoreF32(base, sp + 0x54, v1);
    StoreF32(base, sp + 0x58, u1);
    StoreF32(base, sp + 0x5C, v0);
    StoreF32(base, sp + 0x60, x);
    StoreF32(base, sp + 0x64, y1);
    StoreF32(base, sp + 0x68, x1);
    StoreF32(base, sp + 0x6C, y0);
    ctx.r3.u64 = sp + 0x60;
    ctx.r4.u64 = sp + 0x50;
    ctx.r5.u64 = REX_LOAD_U32(r31.u32 + 0x14);
    ctx.lr = 0x821F595C;
    sub_821F1670(ctx, base);  // draw quad
    ctx.r1.u64 = saved_sp;
    drawn = true;
  }
  (void)drawn;
  f31.f64 = double(float(x + advance));
  r28.u64 = r28.u32 + 1;
  return true;
}

// Called at 0x821F58C0.  True skips the font rebinding (continue at
// 0x821F58E8) so the Korean page stays bound while Korean bytes are drawn.
extern "C" bool GTA4_KrBindSkip(uint8_t* base, PPCRegister& r28) {
  return REX_LOAD_U8(r28.u32) >= 0x80;
}

// Called at the start of sub_821F1DA8 (glyph width, r3 = byte - 0x20).
// True means f1 holds the width and the function returns at once.
extern "C" bool GTA4_KrWidth(PPCContext& ctx, uint8_t* base) {
  const uint32_t code = ctx.r3.u32 & 0xFF;
  if (code < 0x60 || code >= 0xE0) return false;
  if (code >= 0xA0) {  // lead byte: no width of its own
    ctx.f1.f64 = 0.0;
    return true;
  }
  int32_t slot = static_cast<int32_t>(REX_LOAD_U32(kWidthSlot));
  if (slot == -1) {
    const uint32_t tls = REX_LOAD_U32(ctx.r13.u32);
    slot = static_cast<int32_t>((REX_LOAD_U32(tls + 8) >> 2) & 1);
  }
  const uint32_t table = kWidthTable + static_cast<uint32_t>(slot) * 0x44;
  const float unit = LoadF32(base, kWidthUnit);
  const float width = (kWidth / unit) + LoadF32(base, table + 0x34);
  ctx.f1.f64 = double(float(width * LoadF32(base, table + 4)));
  return true;
}

// Font build: after the game has made its fonts, look up the two Korean
// pages in the font dictionary (both call sites of the original).
REX_HOOK_RAW(sub_821F5028) {
  const uint32_t return_address = ctx.lr;
  __imp__sub_821F5028(ctx, base);
  // The original patch redirects only the two calls at 0x821F544C and 0x821F6290; the
  // function is called from elsewhere too, so other calls leave the pages alone.
  const bool font_build_site = return_address == 0x821F5450 || return_address == 0x821F6294;
  const uint32_t dictionary = REX_LOAD_U32(kFontDictionary);
  uint32_t found[2] = {0, 0};
  if (dictionary != 0) {
    for (int page = 0; page < 2; ++page) {
      ctx.r3.u64 = dictionary;
      ctx.r4.u64 = kPageHashes[page];
      ctx.lr = 0x821F5028;
      sub_827A9A20(ctx, base);  // dictionary find
      found[page] = ctx.r3.u32;
    }
  }
  if (font_build_site || (found[0] != 0 && found[1] != 0)) {
    g_page_texture[0] = found[0];
    g_page_texture[1] = found[1];
  }
  REXLOG_INFO("gta4-korean: font build from {:#x} dict {:#x}: pages {:#x} {:#x} (kept {:#x} {:#x})",
              return_address, dictionary, found[0], found[1], g_page_texture[0], g_page_texture[1]);
}
