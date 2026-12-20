#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The only sampled layer is the app's translucent artwork. WindowServer
// handles the desktop independently through the system glass behind it.
[[ stitchable ]] half4 mareRim(float2 p, SwiftUI::Layer layer, float2 size, float2 pointer) {
    float2 center = size * 0.5;
    float radius = min(43.0f, min(center.x, center.y));
    float2 q = abs(p-center) - center + radius;
    float2 delta = max(q, 0.0f);
    float distance = length(delta) + min(max(q.x,q.y),0.0f) - radius;
    if (distance > 0.0f) return half4(0);
    if (distance < -22.0f) return layer.sample(p);
    float2 normal = sign(p-center) * (length(delta) > 0.001f ? normalize(delta)
                          : (q.x > q.y ? float2(1,0) : float2(0,1)));
    float2 ray = pointer - p;
    float shine = pow(abs(dot(ray / max(1.0f, length(ray)),normal)),9.0f);
    float bevel = 1.0f - smoothstep(0.0f,22.0f,-distance);
    float2 base = p - normal * bevel * bevel * (18.0f+20.0f*shine);
    float2 dispersion = normal * (2.0f*bevel);
    half4 tint = layer.sample(base);
    tint.r = layer.sample(base+dispersion).r;
    tint.b = layer.sample(base-dispersion).b;
    float lip = exp(-abs(distance+1.4f)*1.36f);
    half reflection = half(clamp(lip*(0.31f+shine*0.67f) + bevel*shine*0.26f,0.0f,1.0f));
    half shadow = half(0.16f*exp(-abs(distance+6.0f)*0.55f));
    tint = mix(tint,half4(0.03h,0.10h,0.14h,1.0h),shadow);
    return mix(tint,half4(0.96h,1.0h,1.0h,1.0h),reflection);
}
