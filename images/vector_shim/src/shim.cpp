// C-ABI shim over ThorVG for `chiib:images` (SVG + Lottie JSON).
//
// Invariant:
// - Odin owns every output RGBA8 pixel buffer (`pixels`, length >= w*h*4).
// - This shim owns the opaque ThorVG handles (`SvgHandle`, `LottieHandle`).
// - No C++ exception or ThorVG allocation crosses the C boundary.
// - ThorVG runs with 0 worker threads (`Initializer::init(0)`) so every call is
//   strictly synchronous on the caller's thread.
// - Output pixel format is premultiplied RGBA8 (ThorVG `ColorSpace::ABGR8888`
//   on little-endian: byte order R, G, B, A).

#include "thorvg.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <mutex>

namespace {

std::once_flag g_tvg_init_once;
bool g_tvg_ready = false;

bool ensure_tvg_init() noexcept {
    std::call_once(g_tvg_init_once, []() {
        g_tvg_ready = (tvg::Initializer::init(0) == tvg::Result::Success);
    });
    return g_tvg_ready;
}

struct SvgHandle {
    tvg::Picture* pic = nullptr;
    tvg::SwCanvas* canvas = nullptr;
    float src_w = 0.0f;
    float src_h = 0.0f;
};

struct LottieHandle {
    tvg::Animation* anim = nullptr;
    tvg::SwCanvas* canvas = nullptr;
    float src_w = 0.0f;
    float src_h = 0.0f;
    float total_frames = 0.0f;
    float duration_s = 0.0f;
};

void fit_and_center(tvg::Picture* pic, float src_w, float src_h, int32_t w, int32_t h) noexcept {
    float fw = static_cast<float>(w);
    float fh = static_cast<float>(h);
    float scale = std::min(fw / src_w, fh / src_h);
    float draw_w = src_w * scale;
    float draw_h = src_h * scale;
    float tx = (fw - draw_w) * 0.5f;
    float ty = (fh - draw_h) * 0.5f;
    pic->size(draw_w, draw_h);
    pic->translate(tx, ty);
}

} // namespace

extern "C" {

void* chiib_svg_parse(const uint8_t* data, uint64_t len) {
    if (!data || len == 0 || len > 0x7fffffffULL) return nullptr;
    if (!ensure_tvg_init()) return nullptr;

    tvg::Picture* pic = tvg::Picture::gen();
    if (!pic) return nullptr;

    auto res = pic->load(reinterpret_cast<const char*>(data), static_cast<uint32_t>(len), "svg", nullptr, true);
    if (res != tvg::Result::Success) {
        tvg::Paint::rel(pic);
        return nullptr;
    }

    float w = 0.0f, h = 0.0f;
    pic->size(&w, &h);
    if (!(w > 0.0f) || !(h > 0.0f)) {
        tvg::Paint::rel(pic);
        return nullptr;
    }

    tvg::SwCanvas* canvas = tvg::SwCanvas::gen(tvg::EngineOption::None);
    if (!canvas) {
        tvg::Paint::rel(pic);
        return nullptr;
    }
    pic->ref();
    if (canvas->add(pic) != tvg::Result::Success) {
        tvg::Paint::rel(pic);
        delete canvas;
        tvg::Paint::rel(pic);
        return nullptr;
    }

    auto* handle = new (std::nothrow) SvgHandle();
    if (!handle) {
        delete canvas;
        tvg::Paint::rel(pic);
        return nullptr;
    }
    handle->pic = pic;
    handle->canvas = canvas;
    handle->src_w = w;
    handle->src_h = h;
    return handle;
}

void chiib_svg_size(void* raw, float* out_w, float* out_h) {
    if (out_w) *out_w = 0.0f;
    if (out_h) *out_h = 0.0f;
    if (!raw) return;
    auto* h = static_cast<SvgHandle*>(raw);
    if (out_w) *out_w = h->src_w;
    if (out_h) *out_h = h->src_h;
}

int32_t chiib_svg_render(void* raw, uint8_t* pixels, int32_t w, int32_t h) {
    if (!raw || !pixels || w <= 0 || h <= 0) return -1;
    auto* sh = static_cast<SvgHandle*>(raw);

    fit_and_center(sh->pic, sh->src_w, sh->src_h, w, h);

    uint32_t uw = static_cast<uint32_t>(w);
    uint32_t uh = static_cast<uint32_t>(h);
    if (sh->canvas->target(reinterpret_cast<uint32_t*>(pixels), uw, uw, uh, tvg::ColorSpace::ABGR8888) != tvg::Result::Success) {
        return -2;
    }
    sh->canvas->update();
    if (sh->canvas->draw(true) != tvg::Result::Success) {
        return -3;
    }
    sh->canvas->sync();
    return 0;
}

void chiib_svg_destroy(void* raw) {
    if (!raw) return;
    auto* sh = static_cast<SvgHandle*>(raw);
    delete sh->canvas;
    tvg::Paint::rel(sh->pic);
    delete sh;
}

void* chiib_lottie_parse(const uint8_t* data, uint64_t len) {
    if (!data || len == 0 || len > 0x7fffffffULL) return nullptr;
    if (!ensure_tvg_init()) return nullptr;

    tvg::Animation* anim = tvg::Animation::gen();
    if (!anim) return nullptr;
    tvg::Picture* pic = anim->picture();
    if (!pic) {
        delete anim;
        return nullptr;
    }

    auto res = pic->load(reinterpret_cast<const char*>(data), static_cast<uint32_t>(len), "lottie+json", nullptr, true);
    if (res != tvg::Result::Success) {
        delete anim;
        return nullptr;
    }

    float w = 0.0f, h = 0.0f;
    pic->size(&w, &h);
    float total_frames = anim->totalFrame();
    float duration_s = anim->duration();
    if (!(w > 0.0f) || !(h > 0.0f) || !(total_frames > 0.0f)) {
        delete anim;
        return nullptr;
    }

    tvg::SwCanvas* canvas = tvg::SwCanvas::gen(tvg::EngineOption::None);
    if (!canvas) {
        delete anim;
        return nullptr;
    }
    pic->ref();
    if (canvas->add(pic) != tvg::Result::Success) {
        tvg::Paint::rel(pic);
        delete canvas;
        delete anim;
        return nullptr;
    }

    auto* handle = new (std::nothrow) LottieHandle();
    if (!handle) {
        delete canvas;
        delete anim;
        return nullptr;
    }
    handle->anim = anim;
    handle->canvas = canvas;
    handle->src_w = w;
    handle->src_h = h;
    handle->total_frames = total_frames;
    handle->duration_s = duration_s;
    return handle;
}

void chiib_lottie_info(
    void* raw,
    float* out_w,
    float* out_h,
    float* out_total_frames,
    float* out_duration_s
) {
    if (out_w) *out_w = 0.0f;
    if (out_h) *out_h = 0.0f;
    if (out_total_frames) *out_total_frames = 0.0f;
    if (out_duration_s) *out_duration_s = 0.0f;
    if (!raw) return;
    auto* lh = static_cast<LottieHandle*>(raw);
    if (out_w) *out_w = lh->src_w;
    if (out_h) *out_h = lh->src_h;
    if (out_total_frames) *out_total_frames = lh->total_frames;
    if (out_duration_s) *out_duration_s = lh->duration_s;
}

int32_t chiib_lottie_render(void* raw, float frame, uint8_t* pixels, int32_t w, int32_t h) {
    if (!raw || !pixels || w <= 0 || h <= 0) return -1;
    auto* lh = static_cast<LottieHandle*>(raw);

    if (frame < 0.0f) frame = 0.0f;
    if (frame > lh->total_frames) frame = lh->total_frames;

    auto fres = lh->anim->frame(frame);
    if (fres != tvg::Result::Success && fres != tvg::Result::InsufficientCondition) {
        return -4;
    }

    fit_and_center(lh->anim->picture(), lh->src_w, lh->src_h, w, h);

    uint32_t uw = static_cast<uint32_t>(w);
    uint32_t uh = static_cast<uint32_t>(h);
    if (lh->canvas->target(reinterpret_cast<uint32_t*>(pixels), uw, uw, uh, tvg::ColorSpace::ABGR8888) != tvg::Result::Success) {
        return -2;
    }
    lh->canvas->update();
    if (lh->canvas->draw(true) != tvg::Result::Success) {
        return -3;
    }
    lh->canvas->sync();
    return 0;
}

void chiib_lottie_destroy(void* raw) {
    if (!raw) return;
    auto* lh = static_cast<LottieHandle*>(raw);
    delete lh->canvas;
    delete lh->anim;
    delete lh;
}

} // extern "C"
