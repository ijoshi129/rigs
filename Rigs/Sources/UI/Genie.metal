#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The genie: a panel is drawn into a small target, like a window being
// minimized. For each pixel on screen this returns the pixel of the flat
// panel that should be drawn there.
//
// The panel first pinches toward the target (its sides curve in, widest at
// the far edges), then the part above the target slides down into it and
// the part below slides up.
//
// size:     the panel, in points
// target:   x, y of the point it is drawn into, z its width there
// progress: 0 flat, 1 gone
[[ stitchable ]] float2 genie(float2 position, float2 size, float3 target, float progress) {
    const float2 nowhere = float2(-20000.0, -20000.0);
    float pinch = smoothstep(0.0, 0.55, progress);
    float slide = smoothstep(0.2, 1.0, progress);
    slide = slide * slide;

    bool above = position.y < target.y;
    float extent = max(above ? target.y : size.y - target.y, 1.0);

    float sourceY = position.y + (above ? -1.0 : 1.0) * slide * extent;
    if (sourceY < 0.0 || sourceY > size.y) { return nowhere; }

    // 0 at the target's row, 1 at the far edge of this half.
    float distance = clamp(abs(position.y - target.y) / extent, 0.0, 1.0);
    float open = mix(1.0, smoothstep(0.0, 1.0, distance), pinch);
    float width = mix(target.z, size.x, open);
    float center = mix(target.x, size.x * 0.5, open);

    float sourceX = (position.x - center) / width * size.x + size.x * 0.5;
    if (sourceX < 0.0 || sourceX > size.x) { return nowhere; }
    return float2(sourceX, sourceY);
}
